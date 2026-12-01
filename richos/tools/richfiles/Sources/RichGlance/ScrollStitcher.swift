import CoreGraphics
import Foundation
import Vision

/// Registration finds the integer translation between two views of a scrolling page. Pixels that do
/// not follow it are expected on real pages and never refuse a capture: a scroll bar's thumb, a link
/// or row highlighted under the resting pointer, a blinking caret, an animation. Bands that stay put
/// while the content moves (a sticky header, a bottom bar, a side bar) are kept out of the page and
/// drawn once, and a scroll bar strip along the trailing edge is left out of the image.
struct ScrollStitcher {
    enum Update: Equatable {
        case initial, unchanged, moved(dx: Int, dy: Int), unmatched, conflict, limit

        var isMove: Bool {
            if case .moved = self { return true }
            return false
        }
    }

    fileprivate struct Offset: Hashable {
        let x: Int
        let y: Int
        static let zero = Offset(x: 0, y: 0)
    }

    private struct Match {
        let offset: Offset
        let matches: Int
        let samples: Int
        /// The bands left out of the comparison that placed this move.
        var bands = Fixed.none
        var exactTranslation = false
        var comparesShadedPage = false
        var quality: Double { samples == 0 ? 0 : Double(matches) / Double(samples) }
    }

    fileprivate struct Fixed: Equatable {
        var top = 0
        var bottom = 0
        var left = 0
        var right = 0
        var width = 0
        var height = 0
        static let none = Fixed()

        static let sides = [\Fixed.top, \Fixed.bottom, \Fixed.left, \Fixed.right]

        func row(_ y: Int) -> Bool { y < top || (bottom > 0 && y >= height - bottom) }
        func covers(_ x: Int, _ y: Int) -> Bool { row(y) || x < left || (right > 0 && x >= width - right) }
        func body(_ raster: Raster, at origin: Offset) -> CGRect {
            CGRect(x: origin.x + left, y: origin.y + top,
                   width: raster.width - left - right, height: raster.height - top - bottom)
        }
    }

    fileprivate struct Frame {
        let raster: Raster
        let origin: Offset
        var rightThumb: [Int: Range<Int>] = [:]

        var viewport: CGRect { Fixed.none.body(raster, at: origin) }
    }

    private struct Row {
        let x: Int
        // Screen pixels are opaque, so 0 (fully transparent) means no frame showed this place, as at the
        // corner of a diagonal pan. Four bytes a pixel: an optional would take eight.
        var pixels: ContiguousArray<UInt32>
        /// The row came from a view that had the pointer over it, where a row or a link can light up.
        var underPointer = false
    }

    // A known overlay hid the page here. This cannot be a premultiplied source pixel:
    // it has zero alpha and a nonzero blue component.
    private static let behindThumb: UInt32 = 1

    /// The largest picture, measured in the test VM with glance-image-limits.swift (2026-11-30): at
    /// 2880 px wide, pictures 40,000 to 160,000 px tall (115 M to 460.8 M px) were all made, encoded to
    /// PNG, copied to the pasteboard and drawn; at 240,000 px (691 M px) the copy to the pasteboard
    /// failed. So a picture is at most the largest measured size that worked for all four. A page longer
    /// than this is captured as several pictures, each continuing where the one before ended.
    static let pixelLimit = 460_800_000
    static let measuredDimensionLimit = 160_000
    /// The longest side of a picture. A debug build can lower it with the
    /// RichGlanceScrollingPictureLimitForTesting default, so the test VM reaches it on an ordinary page.
    static var dimensionLimit: Int {
        #if DEBUG
        let testing = UserDefaults.standard.integer(forKey: "RichGlanceScrollingPictureLimitForTesting")
        if testing >= 1_000, testing < measuredDimensionLimit { return testing }
        #endif
        return measuredDimensionLimit
    }

    /// What a later part needs to begin at the first row (or column) after the part before it: the
    /// view furthest along, the bands that stood still and where the next part begins.
    struct Continuation {
        /// Whether the next part goes on sideways rather than down or up.
        var sideways: Bool { !start.vertical }
        /// Whether the next part goes on up (or to the left): the capture was scrolled that way by hand
        /// when the picture filled.
        var backward: Bool { start.backward }
        fileprivate let frame: Frame
        fileprivate let fixed: Fixed
        fileprivate let indicatorRight: Int
        fileprivate let indicatorBottom: Int
        fileprivate let thumbRight: Set<Int>
        fileprivate let thumbBottom: Set<Int>
        fileprivate let start: Start
    }

    /// Where this part begins: rows (or columns, sideways) before `from` belong to the part before it.
    /// `backward`: the part before lies from `from` on, and this part holds what is before it.
    fileprivate struct Start {
        let vertical: Bool
        let from: Int
        var backward = false
    }

    private let limit: Int
    private var start: Start?
    private var last: Frame?
    private var fixed: Fixed?
    private var rows: [Int: Row] = [:]
    private var top: Frame?
    private var bottom: Frame?
    private var left: Frame?
    private var right: Frame?
    /// The scroll bar strips along the right side (vertical scrolling) and the bottom (sideways).
    private var indicatorRight = 0
    private var indicatorBottom = 0
    /// How far in from the edge a scroll bar's thumb was seen, in those strips: only there is the strip
    /// the first view's. The rest of a strip is the page as it was captured.
    private var thumbRight: Set<Int> = []
    private var thumbBottom: Set<Int> = []
    /// The view that did not fit when the picture reached the limit, and where it lay.
    private var beyond: (image: CGImage, origin: Offset)?
    /// The last view that could not be placed, until a later view is placed again.
    private(set) var issue: Update?
    private(set) var bounds = CGRect.null
    init(dimensionLimit: Int = ScrollStitcher.dimensionLimit) {
        limit = dimensionLimit
    }

    /// Keep the full width when the scrollbar floats between two areas of page content.
    private var leftOutRight: Int {
        guard indicatorRight > 0, let top, let outermost = thumbRight.min(), outermost > 1 else { return indicatorRight }
        let (width, height) = (top.raster.width, top.raster.height)
        // Page beside the thumb: a column with marks down it, above the view's last rows (the corner and
        // the shadow of a window's edge are no page).
        let judged = max(1, height - min(60, height / 8))
        for depth in 1..<outermost {
            var counts: [UInt32: Int] = [:]
            for y in 0..<judged { counts[top.raster.pixels[y * width + width - depth], default: 0] += 1 }
            let marks = judged - (counts.values.max() ?? judged)
            if marks >= max(3, judged / 100) { return 0 }
        }
        return indicatorRight
    }

    /// The next part of a page too long for one picture. It takes the view the part before ended on
    /// as already captured: its picture begins at the first row below that view (the first column
    /// after it, sideways), so nothing is in both pictures and nothing is missing.
    init(continuing part: Continuation, dimensionLimit: Int = ScrollStitcher.dimensionLimit) {
        limit = dimensionLimit
        fixed = part.fixed
        indicatorRight = part.indicatorRight
        indicatorBottom = part.indicatorBottom
        thumbRight = part.thumbRight
        thumbBottom = part.thumbBottom
        start = part.start
        keep(part.frame)
    }

    /// Where the next part begins, once this one reached the limit.
    var continuation: Continuation? {
        guard let fixed, let top, let bottom, let left, let right, let last, !bounds.isNull else { return nil }
        // Sideways only when the page moved sideways and never down.
        var vertical = Int(bounds.height) != bottom.raster.height || Int(bounds.width) == right.raster.width
        // A capture that went both ways goes on along the way it was going when the picture filled.
        if let beyond {
            let grown = bounds.union(CGRect(x: beyond.origin.x, y: beyond.origin.y, width: last.raster.width, height: last.raster.height))
            // The side that grew past the longest picture; a move both ways fills one of them first.
            if grown.width > CGFloat(limit), grown.height <= CGFloat(limit) { vertical = false }
            else if grown.height > bounds.height { vertical = true } else if grown.width > bounds.width { vertical = false }
        }
        // The way the capture was going when the picture filled: the view that did not fit lies before
        // the picture when the page was being scrolled up (or to the left) by hand.
        let backward = beyond.map { vertical ? $0.origin.y < Int(bounds.minY) : $0.origin.x < Int(bounds.minX) } ?? false
        let from = vertical ? (backward ? Int(bounds.minY) + fixed.top : Int(bounds.maxY) - fixed.bottom)
            : (backward ? Int(bounds.minX) + fixed.left : Int(bounds.maxX) - fixed.right)
        // The view the capture ended on when it is the one furthest along (a wide sheet ends at its
        // right side), so the live view still overlaps it.
        let edge = vertical ? (backward ? top : bottom) : (backward ? left : right)
        let furthest = (vertical ? last.origin.y == edge.origin.y : last.origin.x == edge.origin.x) ? last : edge
        return Continuation(frame: furthest, fixed: fixed, indicatorRight: indicatorRight,
                            indicatorBottom: indicatorBottom, thumbRight: thumbRight, thumbBottom: thumbBottom,
                            start: Start(vertical: vertical, from: from, backward: backward))
    }

    /// Round 120.2: the first rows of what the next part will begin with, from the view the capture
    /// stopped on, as wide as the picture (`page`: as the page only). For the preview only.
    func nextRows(_ count: Int, page: Bool) -> CGImage? {
        guard let beyond, let next = continuation, next.start.vertical, !next.start.backward, let fixed, let last else { return nil }
        let top = next.start.from - beyond.origin.y
        let bar = Int(bounds.width) == last.raster.width ? leftOutRight : 0
        let rows = min(count, beyond.image.height - fixed.bottom - top)
        guard top >= 0, rows > 0 else { return nil }
        let x = page ? fixed.left : 0
        let width = page ? beyond.image.width - fixed.left - max(fixed.right, bar) : beyond.image.width
        guard width > 0 else { return nil }
        return beyond.image.cropping(to: CGRect(x: x, y: top, width: width, height: rows))
    }

    /// A later part that holds nothing beyond the part before it: the page ended there.
    var addsNothing: Bool {
        guard let start, let fixed, !bounds.isNull else { return false }
        if start.backward {
            return start.vertical ? Int(bounds.minY) + fixed.top >= start.from : Int(bounds.minX) + fixed.left >= start.from
        }
        return start.vertical ? Int(bounds.maxY) - fixed.bottom <= start.from : Int(bounds.maxX) - fixed.right <= start.from
    }

    /// The rows (columns, sideways) a later part leaves out because the part before it holds them:
    /// from the end of the header band to where this part begins (going up or left: from where the part
    /// before begins to the band at the far edge).
    private func skipped(in rect: CGRect) -> Range<Int> {
        guard let start, let fixed, !rect.isNull else { return 0..<0 }
        let first = start.vertical ? Int(rect.minY) + fixed.top : Int(rect.minX) + fixed.left
        if start.backward {
            let end = start.vertical ? Int(rect.maxY) - fixed.bottom : Int(rect.maxX) - fixed.right
            let low = max(first, start.from)
            return low..<max(low, end)
        }
        return first..<max(first, start.from)
    }

    /// The size of the picture with every still part once.
    var size: CGSize {
        guard !bounds.isNull else { return .zero }
        let skip = CGFloat(skipped(in: bounds).count)
        let vertical = start?.vertical ?? true
        return CGSize(width: bounds.width - (vertical ? 0 : skip), height: bounds.height - (vertical ? skip : 0))
    }

    private func fits(_ rect: CGRect) -> Bool {
        let skip = CGFloat(skipped(in: rect).count)
        let vertical = start?.vertical ?? true
        let (width, height) = (rect.width - (vertical ? 0 : skip), rect.height - (vertical ? skip : 0))
        return width <= CGFloat(limit) && height <= CGFloat(limit) && width * height <= CGFloat(Self.pixelLimit)
    }

    var movingShare: CGSize? {
        guard let fixed, let last else { return nil }
        let body = fixed.body(last.raster, at: last.origin)
        return CGSize(width: body.width / last.viewport.width, height: body.height / last.viewport.height)
    }

    var hasVisibleOverlayThumb: Bool { leftOutRight == 0 && last?.rightThumb.isEmpty == false }

    /// How far automatic scrolling moves in one step, in points: at most a little over a third of the
    /// view and 300 points, so every place is seen in two or three views and one with something
    /// lit over it is seen in another without (round 120: faster is better; at 220 points a step
    /// the CEO's page came close to the two-minute end).
    static func automaticStep(along length: Double, moving share: Double?) -> Double {
        max(4, min(300, length * (share.map { min(0.35, $0 * 0.5) } ?? 0.1)))
    }

    /// `expected` is the move automatic scrolling sent, in pixels, when it is known. `pointer` is the
    /// rows of the view around the pointer, when it is over the view: what is under it can light up
    /// (a row, a link, a picture), so those rows are left out of placing the view and give the picture
    /// a place only when no view without the pointer over it showed that place.
    mutating func append(_ image: CGImage, final: Bool = false, resampling: Bool = false,
                         expected: (dx: Int, dy: Int)? = nil, pointer: Range<Int>? = nil, placing: Bool = true,
                         stationaryOnly: Bool = false) -> Update {
        guard image.width >= 24, image.height >= 24 else { return refuse(.conflict) }
        guard fits(CGRect(x: 0, y: 0, width: image.width, height: image.height)) else { return .limit }
        guard var next = Raster(image) else { return refuse(.conflict) }
        // While it scrolls by itself the pointer rests at the edge: its rows are kept out of the picture
        // where another view shows them, but every row still places the view (`placing` false).
        next.lit = pointer.map { $0.clamped(to: 0..<image.height) }
        // Over a short selection the rows around the pointer can be most of the view: then they place it
        // too, as nothing else could.
        next.pointer = placing && (next.lit?.count ?? 0) * 2 <= image.height ? next.lit : nil
        // For the picture the rows around the pointer reach half as far again: an entry of a list can be
        // taller than the pointer's rows (the CEO's page: the bottom 20 rows of a lit entry four lines
        // tall were in every picture from the top).
        next.kept = placing
            ? pointer.map { ($0.lowerBound - $0.count / 2)..<($0.upperBound + $0.count / 2) }?.clamped(to: 0..<image.height)
            : next.lit
        guard let last else {
            let first = Frame(raster: next, origin: .zero)
            keepBody(first, in: first.viewport)
            keep(first)
            return .initial
        }
        guard next.width == last.raster.width, next.height == last.raster.height else { return refuse(.conflict) }
        if next.pixels == last.raster.pixels { return .unchanged }
        let stood = Self.stoodStill(last.raster, next)
        let sent = expected.map { Offset(x: $0.dx, y: $0.dy) }
        guard let match = Self.registration(from: last.raster, to: next, expected: sent, stood: stood, known: fixed) else {
            return resampling || stationaryOnly ? .unmatched : refuse(.unmatched)
        }
        let offset = match.offset
        guard offset != .zero else {
            // Something changed in place (a highlight under the pointer, a caret, a scroll bar fading).
            // The page did not move. Later views are compared with what is on screen now, and the
            // newest view of a place wins, as for a moved view.
            // Under the user's pointer a change in place is most likely a lit row, and so is one in the rows
            // the page has taken past the pointer: not taken. What changes ahead of the pointer (a picture
            // that finished loading) is: round 120 shows changing content as it last looked.
            next.kept = next.lit
            let rightThumb = repaintedThumb(last, in: next)
            let frame = Frame(raster: next, origin: last.origin, rightThumb: rightThumb)
            let body = fixed?.body(next, at: frame.origin) ?? frame.viewport
            let hover = Self.hoverRepaintRows(from: last.raster, to: next)
            keepBody(frame, in: body, changedFrom: last.raster, excluding: hover)
            keep(frame)
            issue = nil
            return .unchanged
        }
        if stationaryOnly { return .unmatched }
        // Scrolled by hand, the row lit under the pointer can be one the page has already taken past it:
        // Chrome leaves a row lit until the pointer moves, for as many scrolls as it takes (the CEO's page:
        // lit rows in 2,378 of the picture's 19,892 rows). So for the picture, everything from the
        // pointer's rows back to the edge the page is moving toward is given only where no other view
        // shows it: a row comes from a view in which it had not reached the pointer yet.
        if next.pointer != nil, let around = next.kept, offset.y != 0 {
            next.kept = offset.y > 0 ? 0..<around.upperBound : around.lowerBound..<next.height
        }
        var frame = Frame(raster: next, origin: Offset(x: last.origin.x + offset.x, y: last.origin.y + offset.y))
        // At the limit the picture keeps every view placed so far; the next part begins after them.
        guard fits(bounds.union(frame.viewport)) else {
            beyond = (next.original, frame.origin)
            return .limit
        }
        // Bands that stay put while the content moves are not page. Once seen, a band stays out of the
        // page: a sticky header that appears later is drawn from the first view only.
        // Along the move, a band is what the registration left out (a see-through header) or what is
        // the same in both views (an opaque bar). Beside the move only an unchanged bar with detail
        // counts: a side bar, never a blank page margin.
        var besides = match.exactTranslation ? .none : Self.stationaryEdges(last.raster, next, moved: offset, known: .none)
        if offset.x == 0 { (besides.top, besides.bottom) = (0, 0) }
        if offset.y == 0 { (besides.left, besides.right) = (0, 0) }
        var moving = match.bands == .none ? Fixed.none : Self.fixedEdges(last.raster, next, moved: offset, beside: besides)
        moving = Self.heldBands(last.raster, next, moving)
        // Lines that do not line up around the pointer are what lit up under it (the CEO's page in Chrome,
        // scrolled by hand: a highlight that lagged a scroll behind made 327 rows of a list look like a
        // header). A band reaching into those rows is not taken from this move; a real one is taken from
        // a move with the pointer elsewhere.
        moving = Self.clearOfPointer(moving, last.raster.lit, next.lit)
        if offset.y == 0 { (moving.top, moving.bottom) = (0, 0) }
        if offset.x == 0 { (moving.left, moving.right) = (0, 0) }
        let still = match.exactTranslation ? .none : Self.stationaryEdges(last.raster, next, moved: offset, known: moving)
        var layout = fixed ?? Fixed(width: next.width, height: next.height)
        // A band along the top or bottom whose rows now move with the page was never a bar: a row lit
        // under the pointer near the edge of a short selection stays put for a few views, then the
        // pointer moves on. It is page again, and the rows of the view at that end, kept out of the page
        // while it looked like a bar, are given back where no other view shows them.
        if let known = fixed, offset.y != 0, !match.exactTranslation {
            let found = Fixed(top: max(moving.top, still.top), bottom: max(moving.bottom, still.bottom))
            let bands = Fixed(top: max(known.top, found.top), bottom: max(known.bottom, found.bottom),
                              width: next.width, height: next.height)
            if known.top > found.top, Self.follows(last.raster, next, moved: offset, rows: found.top..<known.top, outside: bands) {
                layout.top = found.top
                if let top {
                    keepMissing(top, in: CGRect(x: top.origin.x + layout.left, y: top.origin.y + found.top,
                                                width: next.width - layout.left - layout.right, height: known.top - found.top))
                }
            }
            if known.bottom > found.bottom,
               Self.follows(last.raster, next, moved: offset, rows: (next.height - known.bottom)..<(next.height - found.bottom), outside: bands) {
                layout.bottom = found.bottom
                if let bottom {
                    keepMissing(bottom, in: CGRect(x: bottom.origin.x + layout.left, y: bottom.origin.y + next.height - known.bottom,
                                                   width: next.width - layout.left - layout.right, height: known.bottom - found.bottom))
                }
            }
        }
        for side in Fixed.sides {
            layout[keyPath: side] = max(layout[keyPath: side], moving[keyPath: side], still[keyPath: side])
        }
        if offset.x == 0 {
            let bar = Self.indicator(last.raster, next, offset, vertical: true, outside: layout)
            indicatorRight = max(indicatorRight, bar.depth)
            thumbRight.formUnion(bar.thumb)
            frame.rightThumb = bar.occluded.filter { last.rightThumb[$0.key] == nil }
            for (depth, span) in Self.followedThumb(last, in: next, shift: offset.y) {
                frame.rightThumb[depth] = span
            }
            if fixed == nil, !bar.previous.isEmpty {
                var initial = last
                initial.rightThumb = bar.previous
                discardInitialThumb(initial)
                keep(initial)
            }
        }
        if offset.y == 0 {
            let bar = Self.indicator(last.raster, next, offset, vertical: false, outside: layout)
            indicatorBottom = max(indicatorBottom, bar.depth)
            thumbBottom.formUnion(bar.thumb)
        }
        if fixed == nil {
            // The baseline collected stationary repaints before the first move revealed the fixed
            // bands. Keep only its page pixels so a header cannot appear inside a later sweep.
            let body = layout.body(last.raster, at: last.origin)
            let left = Int(body.minX)
            let right = Int(body.maxX)
            for (y, row) in rows {
                if y < Int(body.minY) || y >= Int(body.maxY) {
                    rows.removeValue(forKey: y)
                } else if left != row.x || right != row.x + row.pixels.count {
                    rows[y] = Row(x: left, pixels: ContiguousArray(row.pixels[(left - row.x)..<(right - row.x)]),
                                  underPointer: row.underPointer)
                }
            }
        }
        fixed = layout
        // The newest view of a place wins: a picture that finished loading replaces its placeholder.
        keepBody(frame, in: layout.body(next, at: frame.origin),
                 preserveOverlap: match.exactTranslation && !match.comparesShadedPage,
                 protectHoverOverlap: !placing)
        keep(frame)
        issue = nil
        return .moved(dx: offset.x, dy: offset.y)
    }

    private mutating func refuse(_ update: Update) -> Update {
        issue = update
        return update
    }

    /// The rows along the top and bottom and the columns along the left and right that are exactly the
    /// same in both views while the content between them moved: an opaque bar, including its blank
    /// margins, which carry no detail for fixedEdges to follow. A run counts only when it has detail in
    /// it, as a bar with labels: a blank page margin looks the same in both views and is page.
    private static func stationaryEdges(_ old: Raster, _ new: Raster, moved: Offset, known: Fixed) -> Fixed {
        // Every helper below takes the lines it judges as arguments and captures no variable: the
        // optimizer of Swift 6.2 crashes (AllocBoxToStack) on closures that capture one once this is
        // inlined into append.
        let edges = StillEdges(old, new)
        var still = Fixed(width: old.width, height: old.height)
        // A line beside the move is judged between the bands along the move: a header across the top of
        // a blank page margin does not make the margin a side bar.
        let across = 0..<old.width
        let down = 0..<old.height
        // Beside the move first, so a blank page line next to a side bar is not taken for a bar along
        // it; then along the move between those; then beside it again between the bands along it, so a
        // header across a blank page margin does not make the margin a side bar.
        if moved.y != 0 {
            (still.left, still.right) = edges.columns(down: down)
            var between = still.left..<max(still.left, old.width - still.right)
            if between.isEmpty { between = across }
            (still.top, still.bottom) = edges.rows(across: between)
            let (top, bottom) = (max(still.top, known.top), max(still.bottom, known.bottom))
            let inside = top..<max(top, old.height - bottom)
            (still.left, still.right) = inside.isEmpty ? (0, 0) : edges.columns(down: inside)
        } else {
            (still.top, still.bottom) = edges.rows(across: across)
            var between = still.top..<max(still.top, old.height - still.bottom)
            if between.isEmpty { between = down }
            (still.left, still.right) = edges.columns(down: between)
            let (left, right) = (max(still.left, known.left), max(still.right, known.right))
            let inside = left..<max(left, old.width - right)
            (still.top, still.bottom) = inside.isEmpty ? (0, 0) : edges.rows(across: inside)
        }
        return still
    }

    /// The runs of lines along each edge that are exactly the same in both views and have detail.
    private struct StillEdges {
        let old: Raster
        let new: Raster
        /// The page's own background: the commonest pixel in the middle of the view, away from bars.
        let background: UInt32?
        /// The rows (columns) where something differs between the two views. A column beside a vertical
        /// move is judged only on those rows: a row that is the same across the whole view (a plain line
        /// along the top of the page area, a blank stretch) says nothing about a column, and must not
        /// make a blank page margin look like a side bar with detail.
        let changedRows: [Bool]
        let changedColumns: [Bool]

        init(_ old: Raster, _ new: Raster) {
            self.old = old
            self.new = new
            var changedRows = [Bool](repeating: false, count: old.height)
            var changedColumns = [Bool](repeating: false, count: old.width)
            for y in 0..<old.height {
                for x in 0..<old.width where old.pixels[y * old.width + x] != new.pixels[y * old.width + x] {
                    changedRows[y] = true
                    changedColumns[x] = true
                }
            }
            self.changedRows = changedRows
            self.changedColumns = changedColumns
            var counts: [UInt32: Int] = [:]
            for y in stride(from: old.height / 4, to: old.height * 3 / 4, by: max(1, old.height / 64)) {
                for x in stride(from: old.width / 4, to: old.width * 3 / 4, by: max(1, old.width / 64)) {
                    counts[old.pixels[y * old.width + x], default: 0] += 1
                }
            }
            var best: (key: UInt32, value: Int)?
            for entry in counts where best == nil || entry.value > best!.value { best = (entry.key, entry.value) }
            background = best?.key
        }

        func rows(across: Range<Int>) -> (Int, Int) {
            (run(column: false, span: across, reach: old.height / 2, fromEnd: false),
             run(column: false, span: across, reach: old.height / 2, fromEnd: true))
        }

        /// A column is judged above the view's last rows: what a browser shows over the page's bottom
        /// corner while the pointer is on a link (the link's address) stays put between two views and
        /// has detail, and made the blank page margin above it a side bar (the CEO's page in Chrome,
        /// scrolled by hand: 230 px of margin left out of the picture on the left).
        func columns(down: Range<Int>) -> (Int, Int) {
            let above = down.clamped(to: 0..<max(1, old.height - min(60, old.height / 8)))
            return (run(column: true, span: above, reach: old.width / 2, fromEnd: false),
                    run(column: true, span: above, reach: old.width / 2, fromEnd: true))
        }

        private func index(_ line: Int, _ along: Int, column: Bool) -> Int {
            column ? along * old.width + line : line * old.width + along
        }

        private func run(column: Bool, span: Range<Int>, reach: Int, fromEnd: Bool) -> Int {
            let changed = column ? changedRows : changedColumns
            let judged = span.filter { changed[$0] }
            guard !judged.isEmpty else { return 0 }
            let last = (column ? old.width : old.height) - 1
            // A line has detail when enough of it clearly differs from the page's ground, as a bar's
            // labels do: never one or two places, as the corner of a window, the shadow along the edge
            // of the view or a plain line across it.
            let enough = max(8, judged.count / 50)
            let ground = background ?? old.pixels[0]
            func marked(_ line: Int) -> Int {
                var count = 0
                for along in judged where ScrollStitcher.distance(old.pixels[index(line, along, column: column)], ground) > 24 {
                    count += 1
                }
                return count
            }
            var depth = 0
            var detail = false
            while depth < reach {
                let line = fromEnd ? last - depth : depth
                var same = true
                for along in judged {
                    let at = index(line, along, column: column)
                    if old.pixels[at] != new.pixels[at] { same = false; break }
                }
                guard same else { break }
                detail = detail || marked(line) >= enough
                depth += 1
            }
            // A blank run is page margin that looks the same in both views, never a bar. Blank page next
            // to a bar is page too.
            guard detail else { return 0 }
            while depth > 0, marked(fromEnd ? last - (depth - 1) : depth - 1) < enough { depth -= 1 }
            return depth
        }
    }

    /// The bands whose detailed pixels mostly stayed where they were, as a header's labels do. A band that
    /// holds page text which moved is no bar: it came from lines that do not line up in the middle of the
    /// view, as under a highlighted row the pointer rests on.
    private static func heldBands(_ old: Raster, _ new: Raster, _ bands: Fixed) -> Fixed {
        func holds(_ xs: Range<Int>, _ ys: Range<Int>) -> Bool {
            guard !xs.isEmpty, !ys.isEmpty else { return true }
            var samples = 0
            var still = 0
            for y in stride(from: ys.lowerBound, to: min(ys.upperBound, old.height - 2), by: max(1, ys.count / 48)) {
                for x in stride(from: xs.lowerBound, to: min(xs.upperBound, old.width - 2), by: max(1, xs.count / 64)) {
                    guard clear(old, x, y) || clear(new, x, y) else { continue }
                    samples += 1
                    if near(old.pixels[y * old.width + x], new.pixels[y * old.width + x]) { still += 1 }
                }
            }
            return samples < 12 || still * 5 >= samples * 2
        }
        var held = bands
        if !holds(0..<old.width, 0..<bands.top) { held.top = 0 }
        if !holds(0..<old.width, (old.height - bands.bottom)..<old.height) { held.bottom = 0 }
        if !holds(0..<bands.left, 0..<old.height) { held.left = 0 }
        if !holds((old.width - bands.right)..<old.width, 0..<old.height) { held.right = 0 }
        return held
    }

    /// Whether what is in `rows` (rows of the view, a band along the top or bottom) moved with the page:
    /// nearly every place with clear detail on the page beside the band shows the same in the band's
    /// rows of the other view, where the page's move put it, and little of it stayed where it was. A
    /// bar's own rows never do, and neither does page seen through a fade.
    private static func follows(_ old: Raster, _ new: Raster, moved: Offset, rows: Range<Int>, outside bands: Fixed) -> Bool {
        var samples = 0
        var matches = 0
        var stayed = 0
        let step = max(1, old.width / 160)
        for row in rows where row + 2 < old.height {
            // The band's row in the new view against where the page had it in the old one, and the band's
            // row in the old view against where the page took it in the new one.
            for inNew in [true, false] {
                let other = inNew ? row + moved.y : row - moved.y
                guard other >= 0, other + 2 < old.height, !bands.row(other), !rows.contains(other) else { continue }
                let (page, band) = inNew ? (old, new) : (new, old)
                for x in stride(from: 0, to: old.width - 2, by: step) where clear(page, x, other) {
                    samples += 1
                    if same(page, x, other, band, x, row) { matches += 1 }
                    if near(old.pixels[row * old.width + x], new.pixels[row * old.width + x]) { stayed += 1 }
                }
            }
        }
        return samples >= 64 && matches * 10 >= samples * 9 && stayed * 2 < samples
    }

    /// `bands` without a band along the move that reaches into the rows lit around the pointer in either
    /// view. Not over a short selection, where those rows are most of the view.
    private static func clearOfPointer(_ bands: Fixed, _ old: Range<Int>?, _ new: Range<Int>?) -> Fixed {
        var clear = bands
        let lit = [old, new].compactMap { $0 }.filter { $0.count * 2 <= bands.height }
        if lit.contains(where: { $0.lowerBound < bands.top }) { clear.top = 0 }
        if lit.contains(where: { $0.upperBound > bands.height - bands.bottom }), bands.bottom > 0 { clear.bottom = 0 }
        return clear
    }

    /// The widest strip taken for a scroll bar: a legacy scroll bar on a Retina display is 30 pixels.
    private static func indicatorReach(_ length: Int) -> Int { min(48, length / 8) }

    /// The width of a scroll bar along the trailing edge: the columns (rows, for sideways scrolling)
    /// next to the right (bottom) edge, within a scroll bar's width, where pixels do not follow the
    /// content, as a thumb that moves less than the page or an overlay thumb shown while scrolling.
    /// `thumb` is how far in from the edge the thumb itself was seen: an overlay thumb can sit a little
    /// inside the edge, with page on both sides of it.
    private static func indicator(_ old: Raster, _ new: Raster, _ moved: Offset, vertical: Bool, outside bands: Fixed)
        -> (depth: Int, thumb: Set<Int>, occluded: [Int: Range<Int>], previous: [Int: Range<Int>]) {
        let length = vertical ? old.width : old.height
        let reach = indicatorReach(length)
        let shift = vertical ? moved.y : moved.x
        let along = vertical ? old.height : old.width
        let span = max(0, shift)..<min(along, along + shift)
        guard reach > 0, span.count >= 6 else { return (0, [], [:], [:]) }
        var differing = [Int](repeating: 0, count: reach + 1)
        // Only where both views show page: a header moving over the page is no scroll bar.
        let band: (Int) -> Bool = { vertical ? bands.row($0) : ($0 < bands.left || (bands.right > 0 && $0 >= bands.width - bands.right)) }
        // Nor where the pointer is: what lights up under it is no scroll bar either.
        let oldPointer = vertical ? old.pointer : nil
        let newPointer = vertical ? new.pointer : nil
        let positions = span.filter {
            !band($0) && !band($0 - shift) && oldPointer?.contains($0) != true && newPointer?.contains($0 - shift) != true
        }
        guard positions.count >= 6 else { return (0, [], [:], [:]) }
        func stationary(_ line: Int) -> Bool {
            (0..<along).allSatisfy {
                let index = vertical ? $0 * old.width + line : line * old.width + $0
                return old.pixels[index] == new.pixels[index]
            }
        }
        // The thumb has a run of nearly the same color down its length. A few
        // unrelated pixels at a text edge do not establish a scrollbar.
        let minimumRun = max(6, min(12, along / 12))
        var occluded: [Int: Range<Int>] = [:]
        var previous: [Int: Range<Int>] = [:]
        func pixel(_ raster: Raster, at line: Int, _ position: Int) -> UInt32 {
            raster.pixels[vertical ? position * raster.width + line : line * raster.width + position]
        }
        func extent(_ raster: Raster, at line: Int, end: Int, color: UInt32) -> Range<Int>? {
            var start = end - minimumRun
            var stop = end
            while start > 0, near(pixel(raster, at: line, start - 1), color) { start -= 1 }
            while stop < along, near(pixel(raster, at: line, stop), color) { stop += 1 }
            // A plain page margin can differ from every thumb pixel in the other
            // view. A nearly full column of that margin is no thumb.
            return stop - start <= along - minimumRun ? start..<stop : nil
        }
        for depth in 1...reach {
            let line = length - depth
            if stationary(line) { continue }
            var previousPosition = Int.min
            var firstRun = 0
            var secondRun = 0
            var firstColor: UInt32 = 0
            var secondColor: UInt32 = 0
            for position in positions {
                let (ox, oy) = vertical ? (line, position) : (position, line)
                let (nx, ny) = vertical ? (line, position - shift) : (position - shift, line)
                let first = old.pixels[oy * old.width + ox]
                let second = new.pixels[ny * new.width + nx]
                let interior = vertical ? reach : reach * old.width
                let oldIndex = oy * old.width + ox
                let newIndex = ny * new.width + nx
                // A highlight or repaint across the page can also have a flat color.
                // The thumb must differ from the page beside the edge in the same view.
                let firstEdge = !near(first, old.pixels[oldIndex - interior]) &&
                    !near(first, old.pixels[oldIndex - 2 * interior])
                let secondEdge = !near(second, new.pixels[newIndex - interior]) &&
                    !near(second, new.pixels[newIndex - 2 * interior])
                guard !near(first, second) else {
                    firstRun = 0
                    secondRun = 0
                    continue
                }
                if firstRun == 0 || previousPosition != position - 1 || !near(firstColor, first) {
                    firstRun = 0
                    firstColor = first
                }
                if secondRun == 0 || previousPosition != position - 1 || !near(secondColor, second) {
                    secondRun = 0
                    secondColor = second
                }
                previousPosition = position
                firstRun = firstEdge ? firstRun + 1 : 0
                secondRun = secondEdge ? secondRun + 1 : 0
                differing[depth] = max(differing[depth], firstRun, secondRun)
                if firstRun == minimumRun, previous[depth] == nil {
                    previous[depth] = extent(old, at: line, end: position + 1, color: firstColor)
                }
                if secondRun == minimumRun, occluded[depth] == nil {
                    // The comparison found part of the new thumb. Follow its color beyond
                    // the shared part of the two views so it cannot cover real page pixels.
                    occluded[depth] = extent(new, at: line, end: position - shift + 1, color: secondColor)
                }
            }
        }
        var thumb: Set<Int> = []
        for depth in 1...reach where differing[depth] >= minimumRun {
            // Adjacent columns need the same evidence; an isolated vertical stroke is page content.
            if (depth > 1 && differing[depth - 1] >= minimumRun) || (depth < reach && differing[depth + 1] >= minimumRun) {
                thumb.insert(depth)
            }
        }
        guard var depth = thumb.max() else { return (0, [], [:], [:]) }
        // The rest of the scroll bar's track inside the thumb, and any blank margin beside it, is one
        // flat color the length of the view in both views: nothing of the page is lost with it.
        func flat(_ raster: Raster, _ line: Int) -> Bool {
            let first = vertical ? raster.pixels[line] : raster.pixels[line * raster.width]
            return (0..<along).allSatisfy {
                (vertical ? raster.pixels[$0 * raster.width + line] : raster.pixels[line * raster.width + $0]) == first
            }
        }
        while depth < reach, flat(old, length - depth - 1), flat(new, length - depth - 1) { depth += 1 }
        previous = previous.filter { line, before in
            guard let after = occluded[line], before.count <= 2 * after.count, after.count <= 2 * before.count
            else { return false }
            return near(pixel(old, at: length - line, before.lowerBound + before.count / 2),
                        pixel(new, at: length - line, after.lowerBound + after.count / 2))
        }
        return (depth, thumb, occluded.filter { thumb.contains($0.key) }, previous.filter { thumb.contains($0.key) })
    }

    /// Find a thumb already detected by registration after it moves out of the shared
    /// part of the views. This happens when the last wheel step takes it to the end.
    private static func followedThumb(_ last: Frame, in raster: Raster, shift: Int) -> [Int: Range<Int>] {
        var mask: [Int: Range<Int>] = [:]
        for (depth, span) in last.rightThumb {
            let x = raster.width - depth
            let color = last.raster.pixels[(span.lowerBound + span.count / 2) * raster.width + x]
            let minimumRun = max(6, span.count / 4)
            let first = shift > 0 ? max(0, span.lowerBound - minimumRun) : 0
            let end = shift < 0 ? min(raster.height, span.upperBound + minimumRun) : raster.height
            func pixel(_ y: Int) -> UInt32 { raster.pixels[y * raster.width + x] }
            var start = first
            for y in first..<end {
                guard near(pixel(y), color) else { start = y + 1; continue }
                guard y - start + 1 == minimumRun else { continue }
                var stop = y + 1
                while stop < end, near(pixel(stop), pixel(stop - 1)) { stop += 1 }
                if stop - start <= span.count * 2 { mask[depth] = start..<stop }
                break
            }
        }
        return mask
    }

    /// Keep the mask across stationary repaints while the same thumb is visible, including during
    /// its fade. Once its long edge disappears, the new view can fill the covered pixels.
    private func repaintedThumb(_ last: Frame, in raster: Raster) -> [Int: Range<Int>] {
        let width = raster.width
        let reach = Self.indicatorReach(width)
        return last.rightThumb.filter { depth, span in
            let x = width - depth
            let middle = (span.lowerBound + span.upperBound) / 2
            let color = raster.pixels[middle * width + x]
            let matches = span.count(where: { y in
                let i = y * width + x
                return Self.near(raster.pixels[i], color) && !Self.near(raster.pixels[i], raster.pixels[i - reach]) &&
                    !Self.near(raster.pixels[i], raster.pixels[i - 2 * reach])
            })
            return matches * 3 >= span.count * 2 || showsFadingThumb(last, in: raster, column: x, span: span)
        }
    }

    /// A translucent thumb takes on the texture beneath it. Where earlier views showed
    /// the page, test for the same amount of fade over those known pixels.
    private func showsFadingThumb(_ last: Frame, in raster: Raster, column x: Int, span: Range<Int>) -> Bool {
        var samples = 0
        var oldEnergy = 0.0
        var newEnergy = 0.0
        var dot = 0.0
        for y in span {
            guard let row = rows[last.origin.y + y] else { continue }
            let column = last.origin.x + x - row.x
            guard row.pixels.indices.contains(column), row.pixels[column] > Self.behindThumb else { continue }
            let clean = row.pixels[column]
            let index = y * raster.width + x
            for shift in [0, 8, 16] {
                let base = Int((clean >> shift) & 255)
                let old = Double(Int((last.raster.pixels[index] >> shift) & 255) - base)
                let new = Double(Int((raster.pixels[index] >> shift) & 255) - base)
                samples += 1
                oldEnergy += old * old
                newEnergy += new * new
                dot += old * new
            }
        }
        guard samples >= 12, oldEnergy > Double(samples * 16) else { return false }
        let remaining = dot / oldEnergy
        let squaredError = newEnergy - dot * remaining
        return (0.03...1.05).contains(remaining) && squaredError <= Double(samples * 16)
    }

    private mutating func discardInitialThumb(_ frame: Frame) {
        for (depth, span) in frame.rightThumb {
            let column = frame.origin.x + frame.raster.width - depth
            for line in span {
                let y = frame.origin.y + line
                guard var row = rows.removeValue(forKey: y) else { continue }
                let index = column - row.x
                if row.pixels.indices.contains(index) { row.pixels[index] = Self.behindThumb }
                rows[y] = row
            }
        }
    }

    /// A hover repaint can extend past the rows around the pointer (for example, a tall
    /// link highlighted from its first line). Keep a separate repaint across unchanged rows.
    private static func hoverRepaintRows(from old: Raster, to new: Raster) -> [Range<Int>] {
        func changed(_ y: Int) -> Bool {
            let row = (y * old.width)..<((y + 1) * old.width)
            return !old.pixels[row].elementsEqual(new.pixels[row])
        }
        guard let pointer = new.lit, !pointer.isEmpty else { return [] }
        var first = pointer.lowerBound
        var end = pointer.upperBound
        while first > 0, changed(first), changed(first - 1) { first -= 1 }
        while end < new.height, changed(end - 1), changed(end) { end += 1 }
        return [first..<end]
    }

    /// A stationary repaint only replaces the pixels that changed, away from the pointer.
    private mutating func keepBody(_ frame: Frame, in body: CGRect, changedFrom previous: Raster? = nil,
                                   excluding repaintExclusions: [Range<Int>] = [], preserveOverlap: Bool = false,
                                   protectHoverOverlap: Bool = false) {
        let (start, end) = (Int(body.minX), Int(body.maxX))
        let thumbStart = frame.origin.x + frame.raster.width - (frame.rightThumb.keys.max() ?? 0)
        let thumbOverlap = min(end, max(start, thumbStart))
        frame.raster.pixels.withUnsafeBufferPointer { source in
            for y in Int(body.minY)..<Int(body.maxY) {
                let offset = (y - frame.origin.y) * frame.raster.width - frame.origin.x
                let underPointer = frame.raster.kept?.contains(y - frame.origin.y) ?? false
                if let previous {
                    if repaintExclusions.contains(where: { $0.contains(y - frame.origin.y) }) { continue }
                    let range = (offset + start)..<(offset + end)
                    if frame.raster.pixels[range].elementsEqual(previous.pixels[range]) { continue }
                }
                // A place a view showed away from the pointer is not replaced by one under it.
                // Automatic steps first see the page at its leading edge, away from the wheel
                // target. Preserve that overlap even if the preceding frame was also marked as
                // potentially lit, since Chrome can repaint a hover late in the next view.
                if underPointer, let kept = rows[y], !kept.underPointer || protectHoverOverlap,
                   kept.x <= start, kept.x + kept.pixels.count >= end {
                    continue
                }
                var row = rows.removeValue(forKey: y) ?? Row(x: start, pixels: [])
                let rowEnd = row.x + row.pixels.count
                if start >= row.x {
                    row.pixels.append(contentsOf: repeatElement(0, count: max(0, end - rowEnd)))
                } else {
                    let low = min(start, row.x)
                    let high = max(end, rowEnd)
                    var grown = ContiguousArray<UInt32>(repeating: 0, count: high - low)
                    grown.replaceSubrange((row.x - low)..<(rowEnd - low), with: row.pixels)
                    row = Row(x: low, pixels: grown)
                }
                if previous == nil, !preserveOverlap {
                    for x in start..<thumbOverlap { row.pixels[x - row.x] = source[offset + x] }
                    row.underPointer = underPointer
                } else {
                    for x in start..<thumbOverlap {
                        if row.pixels[x - row.x] <= Self.behindThumb || previous.map({ $0.pixels[offset + x] != source[offset + x] }) == true {
                            row.pixels[x - row.x] = source[offset + x]
                        }
                    }
                }
                for x in thumbOverlap..<end {
                    let depth = frame.origin.x + frame.raster.width - x
                    let column = x - row.x
                    if frame.rightThumb[depth]?.contains(y - frame.origin.y) == true {
                        if row.pixels[column] == 0 { row.pixels[column] = Self.behindThumb }
                    } else if row.pixels[column] <= Self.behindThumb ||
                                (previous.map { $0.pixels[offset + x] != source[offset + x] } ?? !preserveOverlap) {
                        row.pixels[column] = source[offset + x]
                    }
                }
                rows[y] = row
            }
        }
    }

    /// The rows of `frame` in `body` that no view has given the page yet. A later view of them wins.
    private mutating func keepMissing(_ frame: Frame, in body: CGRect) {
        let (start, end) = (Int(body.minX), Int(body.maxX))
        guard end > start else { return }
        for y in Int(body.minY)..<Int(body.maxY) where rows[y] == nil {
            let offset = (y - frame.origin.y) * frame.raster.width - frame.origin.x
            rows[y] = Row(x: start, pixels: ContiguousArray(frame.raster.pixels[(offset + start)..<(offset + end)]), underPointer: true)
        }
    }

    private mutating func keep(_ frame: Frame) {
        let (x, y) = (frame.origin.x, frame.origin.y)
        if top.map({ (y, x) <= ($0.origin.y, $0.origin.x) }) ?? true { top = frame }
        if bottom.map({ (-y, x) <= (-$0.origin.y, $0.origin.x) }) ?? true { bottom = frame }
        if left.map({ (x, y) <= ($0.origin.x, $0.origin.y) }) ?? true { left = frame }
        if right.map({ (-x, y) <= (-$0.origin.x, $0.origin.y) }) ?? true { right = frame }
        bounds = bounds.union(frame.viewport)
        last = frame
    }

    private func edgeTiles(_ fixed: Fixed, in raster: Raster) -> [(Frame?, CGRect)] {
        [
            (top, CGRect(x: 0, y: 0, width: raster.width, height: fixed.top)),
            (bottom, CGRect(x: 0, y: raster.height - fixed.bottom, width: raster.width, height: fixed.bottom)),
            (left, CGRect(x: 0, y: 0, width: fixed.left, height: raster.height)),
            (right, CGRect(x: raster.width - fixed.right, y: 0, width: fixed.right, height: raster.height))
        ]
    }

    /// Where parts of the selection stood still while the page scrolled, in the words of the result:
    /// "at the top", "at the bottom", "on the left", "on the right".
    var stillParts: [String] {
        guard let fixed, let last else { return [] }
        let vertical = Int(bounds.width) == last.raster.width
        let horizontal = Int(bounds.height) == last.raster.height
        var parts: [String] = []
        if fixed.top > 0 { parts.append("at the top") }
        if fixed.bottom > 0 || (horizontal && indicatorBottom > 0) { parts.append("at the bottom") }
        if fixed.left > 0 { parts.append("on the left") }
        if fixed.right > 0 || (vertical && leftOutRight > 0) { parts.append("on the right") }
        return parts
    }

    /// Where the page only lies in `picture`, the picture with every still part: the same pixels as
    /// `image(page: true)`, so the page only is a crop of it rather than a second copy.
    func pageRect(in picture: CGImage) -> CGRect? {
        guard let fixed, let last else { return nil }
        let barRight = Int(bounds.width) == last.raster.width ? leftOutRight : 0
        let barBottom = Int(bounds.height) == last.raster.height ? indicatorBottom : 0
        let rect = CGRect(x: fixed.left, y: fixed.top, width: picture.width - fixed.left - max(fixed.right, barRight),
                          height: picture.height - fixed.top - max(fixed.bottom, barBottom))
        return rect.width >= 1 && rect.height >= 1 ? rect : nil
    }

    /// The stitched picture. `page` leaves out everything that stood still while the page scrolled (bars,
    /// side bars, the scroll bar): the part that moved. Otherwise each still part is in it once, where it
    /// was, a strip beside the move continued down (or across) the picture from its last line.
    func image(previewLimit: Int? = nil, requireComplete: Bool = false, page pageOnly: Bool = false) -> CGImage? {
        guard let last else { return nil }
        if fixed == nil, previewLimit != nil { return nil }
        let fixed = fixed ?? Fixed(width: last.raster.width, height: last.raster.height)
        let vertical = Int(bounds.width) == last.raster.width
        let horizontal = Int(bounds.height) == last.raster.height
        // A scroll bar along the trailing edge of a capture that scrolled one way.
        // What the page only leaves out on the right: not the strip when page lies beside the thumb.
        let cutRight = vertical ? leftOutRight : 0
        let barRight = cutRight
        let barBottom = horizontal ? indicatorBottom : 0
        var outer = pageOnly
            ? CGRect(x: Int(bounds.minX) + fixed.left, y: Int(bounds.minY) + fixed.top,
                     width: Int(bounds.width) - fixed.left - max(fixed.right, cutRight),
                     height: Int(bounds.height) - fixed.top - max(fixed.bottom, barBottom))
            : bounds
        // A later part: the page begins where the part before ended. With everything selected the
        // header band stays at the top and the rows between it and that place are left out.
        var skip = 0..<0
        if let start {
            if pageOnly, start.backward {
                if start.vertical, outer.maxY > CGFloat(start.from) {
                    outer = CGRect(x: outer.minX, y: outer.minY, width: outer.width, height: CGFloat(start.from) - outer.minY)
                } else if !start.vertical, outer.maxX > CGFloat(start.from) {
                    outer = CGRect(x: outer.minX, y: outer.minY, width: CGFloat(start.from) - outer.minX, height: outer.height)
                }
            } else if pageOnly {
                if start.vertical, outer.minY < CGFloat(start.from) {
                    outer = CGRect(x: outer.minX, y: CGFloat(start.from), width: outer.width, height: outer.maxY - CGFloat(start.from))
                } else if !start.vertical, outer.minX < CGFloat(start.from) {
                    outer = CGRect(x: CGFloat(start.from), y: outer.minY, width: outer.maxX - CGFloat(start.from), height: outer.height)
                }
            } else {
                skip = skipped(in: bounds)
            }
        }
        let skipsRows = start?.vertical ?? true
        guard outer.width >= 1, outer.height >= 1 else { return nil }
        let (minX, minY) = (Int(outer.minX), Int(outer.minY))
        let width = Int(outer.width) - (skipsRows ? 0 : skip.count)
        let height = Int(outer.height) - (skipsRows ? skip.count : 0)
        guard width >= 1, height >= 1 else { return nil }
        /// The row (column) of the stitched page shown at a place in the picture.
        func source(_ offset: Int, from origin: Int, skipping: Bool) -> Int {
            let line = origin + offset
            return skipping && line >= skip.lowerBound ? line + skip.count : line
        }

        // Each bar is drawn from a single original viewport on its own outside edge. In particular,
        // a sidebar beside a long vertical capture never contributes more copies of its controls; its
        // last line continues down the picture.
        var tiles = edgeTiles(fixed, in: last.raster)
        if barRight > fixed.right { tiles.append((top, CGRect(x: last.raster.width - barRight, y: 0, width: barRight, height: last.raster.height))) }
        if barBottom > fixed.bottom { tiles.append((left, CGRect(x: 0, y: last.raster.height - barBottom, width: last.raster.width, height: barBottom))) }
        let bars = tiles
        func edgePixel(x: Int, y: Int) -> UInt32? {
            for (owner, rect) in bars {
                guard let owner, !rect.isEmpty else { continue }
                var (column, row) = (x - owner.origin.x, y - owner.origin.y)
                let beside = rect.height == CGFloat(owner.raster.height) ? vertical : horizontal
                if beside, rect.height == CGFloat(owner.raster.height) { row = min(max(row, 0), owner.raster.height - 1) }
                if beside, rect.width == CGFloat(owner.raster.width) { column = min(max(column, 0), owner.raster.width - 1) }
                if rect.contains(CGPoint(x: column, y: row)) {
                    if owner.rightThumb[owner.raster.width - column]?.contains(row) == true { return nil }
                    return owner.raster.pixels[row * owner.raster.width + column]
                }
            }
            return nil
        }
        let barColumns = vertical && barRight > 0 ? (Int(bounds.maxX) - barRight)..<Int(bounds.maxX) : 0..<0
        let barRows = horizontal && barBottom > 0 ? (Int(bounds.maxY) - barBottom)..<Int(bounds.maxY) : 0..<0
        // A legacy scroll bar's track is one flat color down the first view, but for its thumb.
        func flatShare(_ raster: Raster, column: Int?, row: Int?) -> Bool {
            var counts: [UInt32: Int] = [:]
            let total = column != nil ? raster.height : raster.width
            for index in 0..<total {
                let value = column.map { raster.pixels[index * raster.width + $0] } ?? raster.pixels[row! * raster.width + index]
                counts[value, default: 0] += 1
            }
            return (counts.values.max() ?? 0) * 3 >= total * 2
        }
        // Only where the thumb was: page beside an overlay thumb is the page as it was captured.
        let trackColumns = Set(barColumns.filter { column in
            guard let top, thumbRight.contains(Int(bounds.maxX) - column) else { return false }
            let x = column - top.origin.x
            return x >= 0 && x < top.raster.width && flatShare(top.raster, column: x, row: nil)
        })
        let trackRows = Set(barRows.filter { row in
            guard let left, thumbBottom.contains(Int(bounds.maxY) - row) else { return false }
            let y = row - left.origin.y
            return y >= 0 && y < left.raster.height && flatShare(left.raster, column: nil, row: y)
        })

        let scale = min(1, Double(previewLimit ?? max(width, height)) / Double(max(width, height)))
        let outWidth = max(1, Int((Double(width) * scale).rounded(.up)))
        let outHeight = max(1, Int((Double(height) * scale).rounded(.up)))
        let page = CGRect(x: Int(bounds.minX) + fixed.left, y: Int(bounds.minY) + fixed.top,
                          width: max(0, Int(bounds.width) - fixed.left - max(fixed.right, cutRight)),
                          height: max(0, Int(bounds.height) - fixed.top - max(fixed.bottom, barBottom)))
        var data = Data(count: outWidth * outHeight * 4)
        let tracks = trackColumns.sorted()
        let complete = data.withUnsafeMutableBytes { buffer -> Bool in
            let pixels = buffer.bindMemory(to: UInt32.self)
            guard scale < 1 else {
                // Full size: each row of the page is copied as a whole; only the places it does not
                // cover (a still part, the scroll bar's strip, a corner no view showed) go one by one.
                for y in 0..<outHeight {
                    let row = source(y, from: minY, skipping: skipsRows)
                    let out = y * outWidth
                    if let body = rows[row] {
                        for (start, end) in skipsRows || skip.isEmpty ? [(0, outWidth)] : [(0, skip.lowerBound - minX), (skip.lowerBound - minX, outWidth)] {
                            let first = source(start, from: minX, skipping: !skipsRows)
                            let low = max(first, body.x)
                            let high = min(first + (end - start), body.x + body.pixels.count)
                            guard high > low else { continue }
                            body.pixels.withUnsafeBufferPointer { line in
                                for index in 0..<(high - low) { pixels[out + start + low - first + index] = line[low - body.x + index] }
                            }
                        }
                    }
                    if !pageOnly || cutRight == 0 {
                        for column in tracks {
                            let x = column - minX
                            if x >= 0, x < outWidth, let value = edgePixel(x: column, y: row) { pixels[out + x] = value }
                        }
                        // A sideways scroll bar's strip, too, is the first view's, never pieces of a thumb.
                        if !pageOnly, trackRows.contains(row) {
                            for x in 0..<outWidth {
                                if let value = edgePixel(x: source(x, from: minX, skipping: !skipsRows), y: row) { pixels[out + x] = value }
                            }
                        }
                    }
                    guard requireComplete || !pageOnly else { continue }
                    for x in 0..<outWidth where pixels[out + x] == 0 {
                        let column = source(x, from: minX, skipping: !skipsRows)
                        if requireComplete, page.contains(CGPoint(x: column, y: row)) { return false }
                        if !pageOnly, let value = edgePixel(x: column, y: row) { pixels[out + x] = value }
                    }
                }
                if !thumbRight.isEmpty {
                    for i in pixels.indices where pixels[i] == Self.behindThumb { pixels[i] = 0 }
                }
                return true
            }
            for y in 0..<outHeight {
                let row = source(y * height / outHeight, from: minY, skipping: skipsRows)
                let body = rows[row]
                for x in 0..<outWidth {
                    let column = source(x * width / outWidth, from: minX, skipping: !skipsRows)
                    // The scroll bar's strip shows the first view's, continued, never pieces of a thumb.
                    if ((!pageOnly || cutRight == 0) && trackColumns.contains(column)) || (!pageOnly && trackRows.contains(row)),
                       let value = edgePixel(x: column, y: row) {
                        pixels[y * outWidth + x] = value
                    } else if let body, body.pixels.indices.contains(column - body.x), case let value = body.pixels[column - body.x], value != 0 {
                        pixels[y * outWidth + x] = value == Self.behindThumb ? 0 : value
                    } else if requireComplete, page.contains(CGPoint(x: column, y: row)) {
                        return false
                    } else if !pageOnly, let value = edgePixel(x: column, y: row) {
                        pixels[y * outWidth + x] = value
                    }
                }
            }
            return true
        }
        return complete ? Raster.image(data, width: outWidth, height: outHeight) : nil
    }


    private static func registration(from old: Raster, to new: Raster, expected: Offset? = nil, stood: Bool = false,
                                     known: Fixed? = nil) -> Match? {
        if expected == nil, let move = sparseVerticalMove(from: old, to: new) { return move }
        let stationary = score(.zero, from: old, to: new)
        let still = stood || (stationary.samples >= 6 && stationary.quality >= 0.985)
        // Each proposed move is judged without the bands that stay put while the content moves that way.
        // When the bands found for a move leave too little to compare (lines that do not line up in the
        // middle of the view, as under a box that stays put), the whole view is compared instead.
        func scored(_ offset: Offset) -> Match {
            let bands = fixedEdges(old, new, moved: offset)
            var banded = score(offset, from: old, to: new, fixed: bands)
            banded.bands = bands
            let whole = score(offset, from: old, to: new)
            // Bands are taken only when they explain lines the whole view cannot, and leave most of
            // the view to compare: lines in the middle of the view are no band.
            let kept = banded.samples >= 9 && banded.samples * 3 >= whole.samples
            return kept && banded.quality > whole.quality + 0.05 ? banded : whole
        }

        // A wheel step can be shortened at the scroll boundary. It cannot move the page
        // backward or along the other axis.
        func followsWheel(_ offset: Offset) -> Bool {
            guard let expected else { return true }
            if expected.x != 0 { return offset.y == 0 && (offset.x > 0) == (expected.x > 0) }
            return offset.x == 0 && (offset.y > 0) == (expected.y > 0)
        }

        var candidates = [stationary]
        if let expected, expected != .zero { candidates.append(scored(expected)) }
        // Matching scan lines make short stops at a scroll boundary precise, even
        // with long flat runs or repeating rows. Check every proposed overlap.
        for horizontal in [false, true] {
            for offset in offsets(from: old, to: new, horizontal: horizontal)
                where followsWheel(offset) && !candidates.contains(where: { $0.offset == offset }) {
                candidates.append(scored(offset))
            }
        }
        if still {
            // Almost every sampled pixel is where it was: something changed in place (a highlight, a
            // caret), or the page moved by exactly one row of a list whose rows differ only in a number.
            // Only every pixel tells those apart.
            // The sampled score leaves out places that look the same where they were, which here is
            // nearly all of them, so the strongest proposed moves are compared on every pixel instead.
            var moves = candidates.dropFirst().filter { $0.offset != .zero }.prefix(3).map { $0 }
            if moves.isEmpty { return stationary }
            if let expected, !moves.contains(where: { $0.offset == expected }), let sent = candidates.first(where: { $0.offset == expected }) {
                moves.append(sent)
            }
            let inPlace = mismatches(old, new, .zero, bands: .none)
            let counted = moves.map { ($0, mismatches(old, new, $0.offset, bands: .none)) }.sorted { $0.1 < $1.1 }
            if let expected, let sent = counted.first(where: { $0.0.offset == expected }), sent.1 <= counted[0].1 * 1.15 + 0.05, sent.1 * 1.25 + 0.05 < inPlace {
                return sent.0
            }
            // A real one-row move can be exact even though the identifiers that distinguish
            // repeating rows account for very few changed pixels.
            guard counted[0].1 * 2 + 0.05 < inPlace else { return stationary }
            var best = counted[0].0
            let exact = exactOverlap(old, new, at: best.offset)
            if inPlace - counted[0].1 < 100, !exact { return stationary }
            guard counted.count == 1 || counted[1].1 > counted[0].1 * 1.25 + 0.05 else { return nil }
            // Repeating detail can be identical in place and in translation. In an exact
            // translation, that detail belongs to the page instead of a fixed header or sidebar.
            if exact {
                best.bands = .none
                best.exactTranslation = true
            }
            return best
        }
        if candidates.dropFirst().allSatisfy({ $0.quality < 0.97 || $0.matches < 26 }) {
            // Vision handles simultaneous panning and cases where exact scan line
            // signatures are disrupted by animation or a narrow fixed overlay.
            let request = VNTranslationalImageRegistrationRequest(targetedCGImage: new.original)
            if (try? VNImageRequestHandler(cgImage: old.original).perform([request])) != nil,
               let transform = request.results?.first?.alignmentTransform,
               transform.tx.isFinite, transform.ty.isFinite,
               abs(transform.tx) < CGFloat(old.width), abs(transform.ty) < CGFloat(old.height) {
                let x = Int(transform.tx.rounded())
                let y = Int(transform.ty.rounded())
                for offset in [Offset(x: x, y: -y), Offset(x: -x, y: y),
                               Offset(x: x, y: y), Offset(x: -x, y: -y)] where offset != .zero && followsWheel(offset) {
                    if !candidates.contains(where: { $0.offset == offset }) {
                        candidates.append(scored(offset))
                    }
                }
            }
        }
        // Content that changes as it scrolls (a picture loading, a block appearing) lowers the share
        // that matches. The ambiguity check below still refuses a move that another explains as well.
        let plausible = candidates.filter { $0.matches >= 9 && $0.quality >= 0.75 }.sorted(by: stronger)
        if plausible.isEmpty, let expected, let sent = candidates.first(where: { $0.offset == expected }) {
            // Nothing sampled well, but automatic scrolling knows what it sent: taken when every pixel
            // agrees with it clearly better than with no move at all.
            let (moved, inPlace) = (mismatches(old, new, expected, bands: .none), mismatches(old, new, .zero, bands: .none))
            if moved * 1.25 + 0.05 < inPlace { return sent }
            // A changing region inside a stable viewport can be an animation at the
            // boundary. In the absence of a translation, keep it at its screen position.
            // A hover outline can repaint several strips even though nearly all of the
            // foreground stays in place. Require a clear advantage over the sent offset.
            if inPlace <= 150, inPlace * 3 + 0.05 < moved { return stationary }
            return hasStationaryBorder(old, new) ? stationary : nil
        }
        // Moves whose scan lines line up, however their sampled pixels judged them: a highlight that
        // followed the user's pointer, or a link's address shown over the page, can spoil the sample of
        // the real move (the CEO's page in Chrome, scrolled by hand: the real 120 px sampled at 0.38, and
        // at 0.77 in another view, while a wrong 355 or 472 px sampled near 1 on a sixth of the pixels).
        // Every pixel decides between them.
        let doubtful = candidates.filter { $0.offset != .zero && $0.matches >= 9 && $0.quality >= 0.3 }
            .sorted(by: stronger)
        guard let best = plausible.first else {
            guard !doubtful.isEmpty else { return nil }
            let held = heldEdges(old, new, known: known)
            let counted = doubtful.prefix(8).map { ($0, mismatches(old, new, $0.offset, bands: held)) }.sorted { $0.1 < $1.1 }
            // Only a move that every pixel prefers clearly, to the others and to no move at all.
            guard counted[0].1 * 2 + 0.05 < mismatches(old, new, .zero, bands: held) else { return nil }
            return counted.count == 1 || counted[1].1 > counted[0].1 * 1.25 + 0.05 ? counted[0].0 : nil
        }
        if best.offset == .zero { return best }
        guard best.quality > stationary.quality + 0.035 || stationary.samples < 9 else { return nil }
        // Entries that repeat (a list whose rows differ only in a number) let a move by a few entries'
        // heights score as well as the real move on the sampled pixels, or better where a highlight
        // under the pointer spoils the real one. So the strongest moves are compared on every pixel;
        // automatic scrolling also knows the step it sent, which wins unless every pixel says clearly
        // otherwise.
        var close = plausible.filter { $0.offset != .zero && $0.quality >= best.quality - 0.2 }.prefix(8).map { $0 }
        for move in doubtful where close.count < 8 && !close.contains(where: { $0.offset == move.offset }) {
            close.append(move)
        }
        // The sent step is compared even when the sampled pixels judged it poorly (a highlight, a
        // picture still loading): every pixel decides.
        if let expected, !close.contains(where: { $0.offset == expected }),
           let sent = candidates.first(where: { $0.offset == expected }) {
            close.append(sent)
        }
        guard close.count > 1 else { return best }
        // Every move is judged on the same pixels: without the bands along the top and bottom that stay
        // put, those already found while the page moved (a bar, a fade over the page's bottom edge) and
        // the rows that are the same in both views where they are. Compared at a move, a band differs the
        // more the longer the move, which favored a move one entry too short (the CEO's page in Safari:
        // the fade along its bottom made 120 px look worse than 4).
        let held = heldEdges(old, new, known: known)
        let counted = close.map { ($0, mismatches(old, new, $0.offset, bands: held)) }
            .sorted { $0.1 < $1.1 }
        let fewest = counted[0].1
        if let expected, let sent = counted.first(where: { $0.0.offset == expected }) {
            if sent.1 <= fewest * 1.15 + 0.05 { return sent.0 }
            // A move that leaves less than half as much of the two views to compare as the sent step is
            // not taken over it while the sent step fits half its strips: on a selection a few rows tall,
            // an entry further on can show the same words in the little that overlaps.
            func overlap(_ offset: Offset) -> Int { max(0, old.height - abs(offset.y)) * max(0, old.width - abs(offset.x)) }
            if fewest > 0, overlap(counted[0].0.offset) * 2 < overlap(expected), sent.1 < 500,
               sent.1 * 1.25 + 0.05 < mismatches(old, new, .zero, bands: held) { return sent.0 }
        }
        return counted[1].1 > fewest * 1.25 + 0.05 ? counted[0].0 : nil
    }

    /// A list can have the same ink in nearly every row except for a few identifier glyphs.
    /// Compare their positions exactly before sampled registration can confuse whole entries.
    private static func sparseVerticalMove(from old: Raster, to new: Raster) -> Match? {
        let height = old.height
        guard old.width >= 400, height >= 240,
              let before = sparseStrokeRows(old), let after = sparseStrokeRows(new) else { return nil }
        let top = 2
        // At the bottom of a browser window the compositor can shade the page's last lines.
        let bottom = height - min(48, height / 16)
        guard !before[top..<bottom].elementsEqual(after[top..<bottom]) else { return nil }
        var result: Match?
        let reach = height * 3 / 4
        for move in -reach...reach where move != 0 {
            let first = max(top, top + move)
            let last = min(bottom, bottom + move)
            guard first < last else { continue }
            let from = before[first..<last]
            guard from.elementsEqual(after[(first - move)..<(last - move)]) else { continue }
            let detail = from.count(where: { $0 != 0 })
            guard detail >= 12 else { continue }
            // A genuinely fixed footer has detail held in place. Let the normal band
            // registration judge it before trusting a translation of the rest of the view.
            if before[bottom..<(height - 2)].elementsEqual(after[bottom..<(height - 2)]),
               before[bottom..<(height - 2)].contains(where: { $0 != 0 }) { continue }
            guard result == nil else { return nil }
            result = Match(offset: Offset(x: 0, y: move), matches: detail, samples: detail,
                           exactTranslation: true, comparesShadedPage: true)
        }
        return result
    }

    private static func sparseStrokeRows(_ raster: Raster) -> [UInt64]? {
        let width = raster.width
        let right = width - indicatorReach(width)
        var rows: [UInt64] = []
        rows.reserveCapacity(raster.height)
        for y in 0..<raster.height {
            let start = y * width
            let ground = raster.pixels[start + width / 2]
            var hash: UInt64 = 0
            var detail = 0
            for x in 2..<right where distance(raster.pixels[start + x], ground) >= 80 {
                detail += 1
                hash = (hash ^ UInt64(x)) &* 1_099_511_628_211
            }
            guard detail * 4 <= width else { return nil }
            rows.append(hash)
        }
        return rows
    }

    private static func hasStationaryBorder(_ old: Raster, _ new: Raster) -> Bool {
        let horizontal = max(2, old.width / 32)
        let vertical = max(2, old.height / 32)
        for y in 0..<old.height {
            let row = y * old.width
            if y < vertical || y >= old.height - vertical {
                let range = row..<(row + old.width)
                if !old.pixels[range].elementsEqual(new.pixels[range]) { return false }
            } else {
                for x in 0..<horizontal {
                    let left = row + x
                    let right = row + old.width - x - 1
                    if old.pixels[left] != new.pixels[left] || old.pixels[right] != new.pixels[right] { return false }
                }
            }
        }
        return true
    }

    private static func exactOverlap(_ old: Raster, _ new: Raster, at offset: Offset) -> Bool {
        // The compositor can paint a one-pixel border at the viewport edge.
        let left = max(1, 1 + offset.x)
        let right = min(old.width - 1, old.width - 1 + offset.x)
        let top = max(1, 1 + offset.y)
        let bottom = min(old.height - 1, old.height - 1 + offset.y)
        guard left < right, top < bottom else { return false }
        let columns = left..<right
        for y in top..<bottom {
            let from = y * old.width
            let to = (y - offset.y) * new.width - offset.x
            // Keep the identifiers that the sampled and banded comparisons may miss.
            if !old.pixels[(from + columns.lowerBound)..<(from + columns.upperBound)]
                .elementsEqual(new.pixels[(to + columns.lowerBound)..<(to + columns.upperBound)]) { return false }
        }
        return true
    }

    /// The pixels with detail that do not match when `new` is placed at `offset` from `old`, leaving
    /// out the bands that stay put, per thousand pixels of the overlap: every pixel is compared, for a
    /// close call. A share, so a long move with less overlap is not favored for having fewer to compare.
    /// With the user's pointer over the views, the share is taken both with and without the rows around
    /// it, and the lower one counts: the real move is clean on one of them, whether the row lit under
    /// the pointer stayed with it or lagged behind, while a move a few rows off is clean on neither.
    private static func mismatches(_ old: Raster, _ new: Raster, _ offset: Offset, bands: Fixed) -> Double {
        // A move down or up is judged on the columns where something changed between the two views: a pane
        // beside the page that stands still (a side bar full of words) is the same in both where it is,
        // differs at every move, and counted against the real one in every strip (a page beside a side
        // bar, scrolled by itself: the real 86 px was not taken, and the steps halved to 11 px).
        var columns: [Bool]?
        if offset.x == 0, offset.y != 0 {
            var changed = [Bool](repeating: false, count: old.width)
            var count = 0
            for y in 0..<old.height {
                let row = y * old.width
                for x in 0..<old.width where !changed[x] && old.pixels[row + x] != new.pixels[row + x] {
                    changed[x] = true
                    count += 1
                }
                if count == old.width { break }
            }
            // Only a block along the left or the right edge, at least a seventh of the width, with detail in
            // it: a blank page margin says nothing either way, and columns in the middle of a page that
            // happen to look the same in both views are page (rows that repeat).
            func block(_ run: Range<Int>) -> Range<Int>? {
                guard run.count * 7 >= old.width else { return nil }
                var detail = 0
                for x in stride(from: run.lowerBound, to: run.upperBound, by: 4) {
                    let first = old.pixels[x]
                    for y in stride(from: 0, to: old.height, by: 2) where old.pixels[y * old.width + x] != first { detail += 1 }
                }
                return detail >= 200 ? run : nil
            }
            let left = changed.firstIndex(of: true) ?? old.width
            let right = changed.lastIndex(of: true).map { $0 + 1 } ?? 0
            var side = [Bool](repeating: true, count: old.width)
            var any = false
            for run in [block(0..<left), right >= left ? block(right..<old.width) : nil].compactMap({ $0 }) {
                for x in run { side[x] = false }
                any = true
            }
            if any, count * 8 >= old.width { columns = side }
        }
        let around = share(old, new, offset, bands: bands, leavingOutPointer: true, changed: columns)
        guard old.pointer != nil || new.pointer != nil else { return around }
        return min(around, share(old, new, offset, bands: bands, leavingOutPointer: false, changed: columns))
    }

    /// Counted in strips of a few rows, each of which either agrees or does not: the share is of the
    /// strips with detail in them. What changes in one place while the page moves (a row lit under the
    /// pointer, or the one it was on a scroll or two earlier, which Chrome leaves lit until the pointer
    /// moves; the address of a link shown over the page's corner) spoils the strips it lies in and no
    /// more, while a move one or more entries off, on a list whose entries differ only in a number, has a
    /// wrong digit in nearly every strip of text. So the two longest unbroken stretches of wrong strips
    /// (of each, at most two fifths of all the strips) hardly count: a fifth of what the others do. Counted by pixels, the lit rows outweighed the digits (the CEO's page in Chrome,
    /// scrolled by hand: the real 120 px had 21 pixels in a thousand wrong, a move four entries too far
    /// 13; counted this way the real move has 100 in a thousand and every other move over 700).
    private static func share(_ old: Raster, _ new: Raster, _ offset: Offset, bands: Fixed, leavingOutPointer: Bool,
                              changed: [Bool]? = nil) -> Double {
        let rows = max(0, offset.y)..<min(old.height, old.height + offset.y)
        var columns = max(0, offset.x)..<min(old.width, old.width + offset.x)
        // A scroll bar's thumb along the right edge moves less than the page: not compared.
        if offset.x == 0 { columns = columns.lowerBound..<max(columns.lowerBound, columns.upperBound - indicatorReach(old.width)) }
        // The row lit under the pointer can be the one it was on before this scroll (Chrome leaves it
        // lit until the pointer moves): the rows around the pointer reach that far back, too.
        let lag = (above: max(0, offset.y), below: max(0, -offset.y))
        func lit(_ raster: Raster, _ y: Int) -> Bool {
            guard let pointer = raster.pointer else { return false }
            return y >= pointer.lowerBound - lag.above && y < pointer.upperBound + lag.below
        }
        let strip = max(4, old.height / 106)
        var compared = 0
        var strips = 0
        var wrong = 0
        /// The lengths of the unbroken stretches of wrong strips; a strip without detail breaks none.
        var stretches: [Int] = []
        var stretch = 0
        var (inStrip, detailed, differing) = (0, 0, 0)
        func close() {
            if detailed >= 6 {
                strips += 1
                if differing >= 3 {
                    wrong += 1
                    stretch += 1
                } else if stretch > 0 {
                    stretches.append(stretch)
                    stretch = 0
                }
            }
            (inStrip, detailed, differing) = (0, 0, 0)
        }
        var before = rows.lowerBound - 1
        for y in rows where !bands.row(y) && !bands.row(y - offset.y)
            && (!leavingOutPointer || (!lit(old, y) && !lit(new, y - offset.y))) {
            // A strip never spans rows that were left out.
            if y != before + 1 || inStrip == strip { close() }
            before = y
            // Every other column: a letter's stroke is wider than one pixel.
            for x in stride(from: columns.lowerBound, to: columns.upperBound, by: 2) {
                if let changed, !changed[x] { continue }
                guard clear(old, x, y) || clear(new, x - offset.x, y - offset.y) else { continue }
                detailed += 1
                // The same detail on another ground agrees: a row lit under the pointer keeps its words
                // and changes its ground, and on a selection a few rows tall that is all there is to see.
                let (a, b) = (old.pixels[y * old.width + x], new.pixels[(y - offset.y) * new.width + x - offset.x])
                if clear(old, x, y) != clear(new, x - offset.x, y - offset.y) || distance(a, b) > 64 { differing += 1 }
            }
            inStrip += 1
            compared += 1
        }
        close()
        if stretch > 0 { stretches.append(stretch) }
        // Too few rows left to compare (the pointer's rows in both views cover the rest) say nothing.
        if compared * 6 < old.height || columns.isEmpty { return .infinity }
        guard strips > 0 else { return 0 }
        let inPlace = stretches.sorted(by: >).prefix(2).reduce(0) { $0 + min($1, strips * 2 / 5) }
        return (Double(wrong - inPlace) + Double(inPlace) * 0.2) * 1_000 / Double(strips)
    }

    /// The bands along the top and the bottom found while the page moved (`known`), widened to the runs
    /// of rows that are exactly the same in both views where they are, each at most a quarter of the view.
    private static func heldEdges(_ old: Raster, _ new: Raster, known: Fixed?) -> Fixed {
        var held = Fixed(width: old.width, height: old.height)
        held.top = max(known?.top ?? 0, heldRun(old, new, from: 0, step: 1, count: old.height / 4))
        held.bottom = max(known?.bottom ?? 0, heldRun(old, new, from: old.height - 1, step: -1, count: old.height / 4))
        return held
    }

    private static func heldRun(_ old: Raster, _ new: Raster, from start: Int, step: Int, count: Int) -> Int {
        var run = 0
        while run < count {
            let row = (start + run * step) * old.width
            var same = true
            for x in 0..<old.width where old.pixels[row + x] != new.pixels[row + x] { same = false; break }
            if !same { break }
            run += 1
        }
        return run
    }

    private static func offsets(from old: Raster, to new: Raster, horizontal: Bool) -> [Offset] {
        let before = lineSignatures(old, horizontal: horizontal)
        let after = lineSignatures(new, horizontal: horizontal)
        var positions: [UInt64: [Int]] = [:]
        for i in 0..<(after.count - 5) where after[i] != after[i + 2] || after[i] != after[i + 5] {
            positions[lineKey(after, at: i), default: []].append(i)
        }
        var votes: [Int: Int] = [:]
        let maximum = before.count * 3 / 4
        for i in 0..<(before.count - 5) where before[i] != before[i + 2] || before[i] != before[i + 5] {
            guard let matches = positions[lineKey(before, at: i)], matches.count <= 24 else { continue }
            for j in matches where i != j && abs(i - j) <= maximum {
                votes[i - j, default: 0] += 1
            }
        }
        return votes.sorted { lhs, rhs in
            lhs.value == rhs.value ? abs(lhs.key) < abs(rhs.key) : lhs.value > rhs.value
        }.prefix(10).map { horizontal ? Offset(x: $0.key, y: 0) : Offset(x: 0, y: $0.key) }
    }

    private static func lineSignatures(_ raster: Raster, horizontal: Bool) -> [UInt64] {
        let lines = horizontal ? raster.width : raster.height
        let across = horizontal ? raster.height : raster.width
        let step = max(1, across / 28)
        let probes = Array(stride(from: step / 2, to: across, by: step))
        return (0..<lines).map { line in
            var signature = UInt64(14_695_981_039_346_656_037)
            for probe in probes {
                let index = horizontal ? probe * raster.width + line : line * raster.width + probe
                signature = (signature ^ UInt64(raster.pixels[index])) &* 1_099_511_628_211
            }
            return signature
        }
    }

    private static func lineKey(_ signatures: [UInt64], at line: Int) -> UInt64 {
        (signatures[line] &* 31 ^ signatures[line + 2]) &* 31 ^ signatures[line + 5]
    }

    private static func stronger(_ a: Match, _ b: Match) -> Bool {
        let aScore = a.quality * Double(min(a.matches, 40))
        let bScore = b.quality * Double(min(b.matches, 40))
        return aScore == bScore ? a.matches > b.matches : aScore > bScore
    }

    /// The rows along the top and bottom and the columns along the left and right that stay put
    /// while the content between them moves by `moved`: a sticky header, a bottom bar, a frozen
    /// column, a side bar. Such a band matches only when nothing moved, so it is left out of the
    /// comparison. Rows are found first across the columns, then columns between those rows, then rows
    /// again beside any side bar.
    private static func fixedEdges(_ old: Raster, _ new: Raster, moved: Offset, beside: Fixed = .none) -> Fixed {
        guard moved != .zero else { return .none }
        // A side bar already known to stand still beside the move is left out of finding the bands
        // along it: its labels do not line up and are no header.
        // No nested function or closure here captures a variable: the optimizer of Swift 6.2 crashes
        // (AllocBoxToStack) specializing such closures once this is inlined into append.
        var fixed = Fixed(top: 0, bottom: 0, left: beside.left, right: beside.right,
                          width: old.width, height: old.height)
        (fixed.top, fixed.bottom) = bandRows(old, new, moved: moved, outside: fixed)
        let rowsFound = fixed
        (fixed.left, fixed.right) = edges(old.width, moved.x) { differs(old, new, moved, line: $0, column: true, outside: rowsFound) }
        if fixed.left + fixed.right > 0 {
            (fixed.top, fixed.bottom) = (0, 0)
            (fixed.top, fixed.bottom) = bandRows(old, new, moved: moved, outside: fixed)
        }
        return fixed
    }

    private static func bandRows(_ old: Raster, _ new: Raster, moved: Offset, outside across: Fixed) -> (start: Int, end: Int) {
        edges(old.height, moved.y) { differs(old, new, moved, line: $0, column: false, outside: across) }
    }

    /// Whether most of the rows with detail (and a tenth of all rows) are exactly the same in both views.
    private static func stoodStill(_ old: Raster, _ new: Raster) -> Bool {
        var still = 0
        var detailed = 0
        for y in 0..<old.height {
            let row = y * old.width
            var same = true
            var detail = false
            let first = old.pixels[row]
            for x in 0..<old.width {
                let pixel = old.pixels[row + x]
                if pixel != new.pixels[row + x] { same = false; break }
                if !detail, distance(pixel, first) > 32 { detail = true }
            }
            if !same, !detail {
                for x in 0..<old.width where distance(old.pixels[row + x], first) > 32 { detail = true; break }
            }
            if detail { detailed += 1 }
            if same, detail { still += 1 }
        }
        return still * 10 >= old.height && still * 2 >= detailed
    }

    /// The narrowest bands at the start and the end of `length` lines that hold at least one line of
    /// every pair that does not line up: old line i and new line i - `shift`, where the content moved.
    /// Lines of a fixed bar never line up with the content beside them, so each such pair has a line in
    /// a bar; a translucent header's own rows can line up with each other while the content under them
    /// moves, and need not. A band may fill half the view, as a site header does in a short selection.
    private static func edges(_ length: Int, _ shift: Int, _ differs: (Int) -> Bool) -> (start: Int, end: Int) {
        let reach = length / 2
        var pairs: [(low: Int, high: Int)] = []
        for line in max(0, shift)..<min(length, length + shift) {
            let low = min(line, line - shift)
            let high = max(line, line - shift)
            if low < reach || high >= length - reach, differs(line) { pairs.append((low, high)) }
        }
        guard !pairs.isEmpty else { return (0, 0) }
        pairs.sort { $0.low < $1.low }
        // The end band each start band leaves to hold: every pair whose low line it does not reach.
        var needed = [Int](repeating: 0, count: pairs.count + 1)
        for index in pairs.indices.reversed() { needed[index] = max(needed[index + 1], length - pairs[index].high) }
        var best = (start: 0, end: 0)
        var found = false
        var next = 0
        var starts = [0]
        for pair in pairs { starts.append(pair.low + 1) }
        for start in starts where start <= reach {
            while next < pairs.count, pairs[next].low < start { next += 1 }
            let end = needed[next]
            if end <= reach, !found || start + end < best.start + best.end {
                best = (start, end)
                found = true
            }
        }
        // No bands at the edges explain lines that do not line up in the middle of the view (a box or
        // a highlight that stays put, a block that appeared). Those are not bands.
        return best
    }

    /// Whether old line `line` and the new line where its content moved do not line up: fewer than
    /// half of their clearly detailed pixels match, leaving out pixels in a band of `outside`. A pair
    /// without detail is not evidence either way.
    private static func differs(_ old: Raster, _ new: Raster, _ moved: Offset, line: Int, column: Bool,
                                outside fixed: Fixed) -> Bool {
        let length = column ? old.height : old.width
        let shift = column ? moved.y : moved.x
        var samples = 0
        var matches = 0
        for along in stride(from: max(0, shift), to: min(length, length + shift), by: max(1, length / 160)) {
            let (x, y) = column ? (line, along) : (along, line)
            let (nx, ny) = (x - moved.x, y - moved.y)
            // Within two pixels of the far edges a pixel's neighbor lies the other way, and never matches.
            guard max(x, nx) + 2 < old.width, max(y, ny) + 2 < old.height else { continue }
            guard !fixed.covers(x, y), !fixed.covers(nx, ny), clear(old, x, y) || clear(new, nx, ny) else { continue }
            samples += 1
            if same(old, x, y, new, nx, ny) { matches += 1 }
        }
        return samples >= 4 && matches * 2 < samples
    }

    /// A pixel that clearly differs from its neighbor two rows down and two columns across. The faint
    /// edge of a letter is left out: it can look like a light header as much as like the page.
    private static func clear(_ raster: Raster, _ x: Int, _ y: Int) -> Bool {
        distance(raster.pixels[y * raster.width + x], neighbor(raster, x, y)) > 32
    }

    /// Two pixels and their neighbors match, as in score(): a white page beside a letter is not a
    /// light header beside nothing.
    private static func same(_ a: Raster, _ ax: Int, _ ay: Int, _ b: Raster, _ bx: Int, _ by: Int) -> Bool {
        near(a.pixels[ay * a.width + ax], b.pixels[by * b.width + bx]) && near(neighbor(a, ax, ay), neighbor(b, bx, by))
    }

    private static func neighbor(_ raster: Raster, _ x: Int, _ y: Int) -> UInt32 {
        let nx = x + 2 < raster.width ? x + 2 : x - 2
        let ny = y + 2 < raster.height ? y + 2 : y - 2
        return raster.pixels[ny * raster.width + nx]
    }

    /// The largest difference in any one color channel.
    private static func distance(_ a: UInt32, _ b: UInt32) -> Int {
        max(abs(Int(a & 255) - Int(b & 255)), abs(Int((a >> 8) & 255) - Int((b >> 8) & 255)),
            abs(Int((a >> 16) & 255) - Int((b >> 16) & 255)))
    }

    private static func score(_ offset: Offset, from old: Raster, to new: Raster, fixed: Fixed = .none,
                              density: Int = 32) -> Match {
        // Sample only where neither frame shows its fixed band.
        let left = max(fixed.left, fixed.left + offset.x)
        let top = max(0, offset.y)
        let right = min(old.width - fixed.right, old.width - fixed.right + offset.x) - 2
        let bottom = min(old.height, old.height + offset.y) - 2
        guard right - left >= max(6, old.width / 4 - 2),
              bottom - top >= max(6, old.height / 4 - 2) else { return Match(offset: offset, matches: 0, samples: 0) }
        let stepX = max(1, (right - left) / density)
        let stepY = max(1, (bottom - top) / density)
        // Evenly spaced rows can match the pitch of text lines and all land between them.
        // Golden-ratio spacing spreads the same number of rows over every part of a line.
        let rows = (bottom - top + stepY - 1) / stepY
        var matches = 0
        var samples = 0
        for row in 0..<rows {
            let y = top + Int((0.5 + Double(row) * 0.618_033_988_749_895)
                .truncatingRemainder(dividingBy: 1) * Double(bottom - top))
            if fixed.row(y) || fixed.row(y - offset.y) { continue }
            if old.pointer?.contains(y) == true || new.pointer?.contains(y - offset.y) == true { continue }
            for x in stride(from: left, to: right, by: stepX) {
                let ox = x + y * old.width
                let nx = x - offset.x + (y - offset.y) * old.width
                let a = old.pixels[ox]
                let b = new.pixels[nx]
                let aEdge = old.pixels[ox + old.width * 2 + 2]
                let bEdge = new.pixels[nx + old.width * 2 + 2]
                // Flat areas such as a white page margin cannot establish an offset.
                if near(a, aEdge) && near(b, bEdge) { continue }
                // Nor can a place that did not change between the views while the content moved:
                // a box or highlight that stays put over the page.
                if offset != .zero, (a == new.pixels[ox] && aEdge == new.pixels[ox + old.width * 2 + 2])
                    || (b == old.pixels[nx] && bEdge == old.pixels[nx + old.width * 2 + 2]) { continue }
                samples += 1
                if near(a, b) && near(aEdge, bEdge) { matches += 1 }
            }
        }
        // A page of sparse text on a plain ground leaves few places with detail on the sampling grid:
        // too few to judge a move by. Such a view is sampled four times as finely.
        if samples < 120, density < 128 {
            return score(offset, from: old, to: new, fixed: fixed, density: 128)
        }
        return Match(offset: offset, matches: matches, samples: samples)
    }

    private static func near(_ a: UInt32, _ b: UInt32) -> Bool {
        a == b || (
            abs(Int(a & 255) - Int(b & 255)) <= 8
                && abs(Int((a >> 8) & 255) - Int((b >> 8) & 255)) <= 8
                && abs(Int((a >> 16) & 255) - Int((b >> 16) & 255)) <= 8
        )
    }
}

private struct Raster {
    static let colorSpace = CGColorSpace(name: CGColorSpace.sRGB)!
    static let bitmapInfo = CGBitmapInfo.byteOrder32Little.rawValue | CGImageAlphaInfo.premultipliedFirst.rawValue
    let original: CGImage
    let width: Int
    let height: Int
    let pixels: [UInt32]
    /// The rows around the pointer when this view was taken, if it was over the view: left out of
    /// placing the view (`pointer`), and given to the picture only where no other view shows them (`lit`).
    var pointer: Range<Int>?
    var lit: Range<Int>?
    /// The rows given to the picture only where no other view shows them: `lit`, and by hand everything
    /// the page has already taken past the pointer.
    var kept: Range<Int>?

    init?(_ image: CGImage) {
        original = image
        width = image.width
        height = image.height
        let width = image.width
        let height = image.height
        var bytes = [UInt32](repeating: 0, count: width * height)
        let drew = bytes.withUnsafeMutableBytes { buffer -> Bool in
            guard let context = CGContext(data: buffer.baseAddress, width: width, height: height, bitsPerComponent: 8,
                                          bytesPerRow: width * 4, space: Self.colorSpace, bitmapInfo: Self.bitmapInfo) else { return false }
            context.setBlendMode(.copy)
            context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
            return true
        }
        guard drew else { return nil }
        pixels = bytes
    }

    /// An image of `pixels`, in the layout the frames are read in.
    static func image(_ pixels: Data, width: Int, height: Int) -> CGImage? {
        guard let provider = CGDataProvider(data: pixels as CFData) else { return nil }
        return CGImage(width: width, height: height, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: width * 4,
                       space: colorSpace, bitmapInfo: CGBitmapInfo(rawValue: bitmapInfo), provider: provider, decode: nil,
                       shouldInterpolate: false, intent: .defaultIntent)
    }
}
