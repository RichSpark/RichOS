import Foundation

/// One framing, in front-to-back order. The same geometry drives the save
/// preview, recall and a sweep. Only the returned copy can change on a visit.
public struct WorkingLayout: Equatable, Sendable {
    public var placements: [WindowPlacement]
    public var layout: SavedLayout
    public private(set) var previewOnly: Set<UUID> = []
    public private(set) var overlaps = false
    public private(set) var scaledDown = false
    private var desktopTree: DockTree?
    public var placesSweepTogether: Bool { desktopTree != nil }

    public init(placements: [WindowPlacement], layout: SavedLayout) {
        self.placements = placements
        self.layout = layout
    }

    /// A rename or copy of an incomplete visit must keep the original
    /// split, including the absent neighbor. A reduced working layout is
    /// only the temporary fit for the documents available today.
    public static func retained(_ saved: SavedView?, selection: Set<UUID>?, available: Set<UUID>,
                                edited: Bool) -> Self? {
        guard !edited, let saved, let layout = saved.layout, let selection,
              selection == Set(saved.placements.map(\.windowID)),
              !selection.isSubset(of: available) else { return nil }
        return Self(placements: saved.placements, layout: layout)
    }

    /// Use the local footprint even if a member is currently filling the
    /// screen. Keep the stack separate from the document receiving typing.
    public static func capture(_ stack: [WindowPlacement], primary: UUID?, links: DockArrangement,
                               area: CGRect, scale: CGFloat) -> Self? {
        guard let first = stack.first, CanvasGeometry.usable(area), scale.isFinite, scale > 0 else { return nil }
        let ids = Set(stack.map(\.windowID))
        guard ids.count == stack.count, stack.allSatisfy({ CanvasGeometry.usable($0.frame) }) else { return nil }
        let normal = links.resting()
        let local = normal.frames(scale: scale)
        var frames: [UUID: CGRect] = [:]
        for item in stack { frames[item.windowID] = local[item.windowID] ?? item.frame }
        let subset = normal.subset(ids, frames: frames)
        let split = subset.frames(scale: scale)
        let selected = stack.map { item in
            var next = item
            next.frame = split[item.windowID] ?? frames[item.windowID] ?? item.frame
            return next
        }
        let key = primary.flatMap { ids.contains($0) ? $0 : nil } ?? first.windowID
        return Self(placements: selected, layout: SavedLayout(area: area, scale: scale, primary: key, arrangement: subset))
    }

    /// An in-memory parent keeps even its active Fill. A saved copy always
    /// uses capture instead, which normalizes Fill to the local footprint.
    public static func suspended(_ stack: [WindowPlacement], links: DockArrangement,
                                 area: CGRect, scale: CGFloat) -> Self? {
        guard let first = stack.first, Set(stack.map(\.windowID)).count == stack.count,
              stack.allSatisfy({ CanvasGeometry.usable($0.frame) && area.contains($0.frame) }) else { return nil }
        let frames = Dictionary(uniqueKeysWithValues: stack.map { ($0.windowID, $0.frame) })
        guard links.groups.values.allSatisfy({ $0.matches(frames, scale: scale) }) else { return nil }
        var result = Self(placements: stack, layout: SavedLayout(area: area, scale: scale,
                                                                 primary: first.windowID, arrangement: links))
        result.layout.arrangement = links
        return result
    }

    /// An explicit addition keeps every existing native frame and split.
    /// Put the added window in free space if it fits, or in front of the
    /// current framing so it stays reachable on a full display.
    public static func addingLooseWindow(_ window: WindowPlacement, to stack: [WindowPlacement],
                                         links: DockArrangement, area: CGRect, scale: CGFloat,
                                         avoiding otherFrames: [CGRect] = []) -> Self? {
        guard CanvasGeometry.usable(window.frame), CanvasGeometry.usable(area) else { return nil }
        var fitted = window
        fitted.frame.size = CGSize(width: min(fitted.frame.width, area.width),
                                   height: min(fitted.frame.height, area.height))
        guard var added = FocusLayout.place([fitted], in: area).live.first else { return nil }
        let occupied = stack.map(\.frame) + otherFrames
        if let free = CanvasGeometry.nearestFreeFrame(to: added.frame, within: area, avoiding: occupied) {
            added.frame = free
        }
        return suspended([added] + stack, links: links, area: area, scale: scale)
    }

    /// Only the currently confirmed selection may enter a visit. A draft can
    /// predate an explicit addition or a recovered document. Include each new
    /// member once, without attaching it to a split the user has since edited.
    public func including(_ available: [WindowPlacement]) -> Self {
        var result = self
        var known = Set(placements.map(\.windowID))
        for item in available where known.insert(item.windowID).inserted {
            result.placements.append(item)
        }
        return result
    }

    /// Named canvas coordinates start at zero. Desktop and saved frames
    /// already use native display coordinates, including negative origins.
    public mutating func translateCanvas(by origin: CGPoint) {
        for index in placements.indices {
            placements[index].frame = placements[index].frame.offsetBy(dx: origin.x, dy: origin.y)
        }
        for (id, group) in layout.arrangement.groups {
            let frame = group.frame.offsetBy(dx: origin.x, dy: origin.y)
            layout.arrangement.groups[id] = DockLayout(frame: frame, tree: group.tree)
        }
    }

    /// A saved window may occupy the toolbar strip. Give the documents
    /// priority when the pictured selection already fits the display.
    public func fitForVisit(_ members: Set<UUID>, safe: CGRect, reserved: CGRect,
                            scale: CGFloat, zoom: Bool, preserveSavedFrames: Bool = false) -> (plan: Self?, yieldsControls: Bool) {
        if !zoom {
            let selected = placements.filter { members.contains($0.windowID) }
            let bounds = selected.reduce(CGRect.null) { $0.union($1.frame) }
            if preserveSavedFrames, safe == layout.area, scale == layout.scale,
               safe.contains(bounds), selected.count == placements.count,
               let exact = Self.capture(selected, primary: layout.primary, links: layout.arrangement, area: safe, scale: scale),
               exact.placements == selected {
                return (exact, !reserved.contains(bounds))
            }
            // Only give up the toolbar for an exact return. If the windows
            // need rearranging, let the usual fit try the inset first.
            if safe.contains(bounds), !reserved.contains(bounds),
               let exact = fit(members, in: safe, scale: scale, limits: [:], zoom: false),
               exact.placements == selected, !exact.overlaps, exact.previewOnly.isEmpty {
                return (exact, true)
            }
        }
        let inset = fit(members, in: reserved, scale: scale, limits: [:], zoom: zoom)
        if let inset, !inset.overlaps, inset.previewOnly.isEmpty { return (inset, false) }
        if let full = fit(members, in: safe, scale: scale, limits: [:], zoom: zoom),
           inset == nil || full.previewOnly.count < (inset?.previewOnly.count ?? 0) || !full.overlaps {
            return (full, true)
        }
        return (inset, false)
    }

    private struct Piece {
        let id: UUID
        let tree: DockTree
        let frame: CGRect
        let minimum: CGSize
        func fits(_ area: CGRect) -> Bool { minimum.width <= area.width && minimum.height <= area.height }
    }

    /// Expand a direct desktop sweep to the working area. Infer the divides
    /// from the pictured windows, including icon tiles. Keep the real desk
    /// and its docking links intact for the return.
    public func expandingDesktopSelection(_ members: Set<UUID>, in area: CGRect,
                                          scale: CGFloat) -> Self? {
        let selected = placements.filter { members.contains($0.windowID) }
        guard let first = selected.first, CanvasGeometry.usable(area) else { return nil }
        let pieces = selected.sorted { a, b in
            a.frame.midX == b.frame.midX ? a.frame.minY < b.frame.minY : a.frame.midX < b.frame.midX
        }.map {
            Piece(id: $0.windowID, tree: .window($0.windowID), frame: $0.frame,
                  minimum: CGSize(width: 1, height: 1))
        }
        guard let tree = Self.desktopSplit(pieces),
              let frames = Self.desktopFrames(tree, in: area, scale: scale, limits: [:]) else { return nil }
        let result = selected.map { placement in
            var placement = placement
            placement.frame = frames[placement.windowID] ?? placement.frame
            return placement
        }
        var expanded = Self(placements: result, layout: SavedLayout(area: area, scale: scale,
                                                                    primary: first.windowID, arrangement: .init()))
        expanded.desktopTree = tree
        return expanded
    }

    private static func desktopSplit(_ pieces: [Piece]) -> DockTree? {
        guard let first = pieces.first else { return nil }
        if pieces.count == 1 { return first.tree }
        let bounds = pieces.reduce(CGRect.null) { $0.union($1.frame) }
        var best: (gap: CGFloat, horizontal: Bool, position: CGFloat, first: [Piece], second: [Piece])?
        for byCenter in [false, true] {
            for horizontal in [true, false] {
                func low(_ r: CGRect) -> CGFloat { horizontal ? r.minX : r.minY }
                func high(_ r: CGRect) -> CGFloat { horizontal ? r.maxX : r.maxY }
                func start(_ r: CGRect) -> CGFloat { byCenter ? (low(r) + high(r)) / 2 : low(r) }
                let ordered = pieces.sorted { start($0.frame) < start($1.frame) }
                var reach = byCenter ? start(ordered[0].frame) : high(ordered[0].frame)
                for i in 1..<ordered.count {
                    let next = start(ordered[i].frame)
                    let gap = next - reach
                    if gap >= 0, best.map({ gap > $0.gap }) ?? true {
                        let sharedStart = low(ordered[i].frame)
                        let sharedEnd = min(high(ordered[i - 1].frame), high(ordered[i].frame))
                        let divide = byCenter && sharedEnd > sharedStart ? (sharedStart + sharedEnd) / 2 : reach + gap / 2
                        best = (gap, horizontal, divide, Array(ordered[..<i]), Array(ordered[i...]))
                    }
                    reach = byCenter ? next : max(reach, high(ordered[i].frame))
                }
            }
            if best != nil { break }
        }
        guard let best, let a = desktopSplit(best.first), let b = desktopSplit(best.second) else { return nil }
        let start = best.horizontal ? bounds.minX : bounds.minY
        let length = best.horizontal ? bounds.width : bounds.height
        let share = min(0.98, max(0.02, (best.position - start) / length))
        return .split(horizontal: best.horizontal, share: share, first: a, second: b)
    }

    private static func desktopFrames(_ tree: DockTree, in area: CGRect, scale: CGFloat,
                                      limits: [UUID: CGSize]) -> [UUID: CGRect]? {
        let gap: CGFloat = 8
        let box = area.insetBy(dx: gap, dy: gap)
        guard CanvasGeometry.usable(box), scale.isFinite, scale > 0 else { return nil }
        var frames: [UUID: CGRect] = [:]
        func minimum(_ tree: DockTree) -> CGSize {
            switch tree {
            case let .window(id): return limits[id] ?? CGSize(width: 1, height: 1)
            case let .split(horizontal, _, a, b):
                let x = minimum(a), y = minimum(b)
                return CGSize(width: horizontal ? x.width + y.width + gap : max(x.width, y.width),
                              height: horizontal ? max(x.height, y.height) : x.height + y.height + gap)
            }
        }
        func place(_ tree: DockTree, in cell: CGRect) {
            switch tree {
            case let .window(id):
                let m = minimum(tree)
                let width = min(box.width, max(cell.width, m.width))
                let height = min(box.height, max(cell.height, m.height))
                frames[id] = CGRect(x: max(box.minX, min(cell.minX, box.maxX - width)),
                                    y: max(box.minY, min(cell.minY, box.maxY - height)),
                                    width: width, height: height)
            case let .split(horizontal, share, a, b):
                let length = horizontal ? cell.width : cell.height
                let seam = min(gap, length)
                let room = length - seam
                let aSize = minimum(a), bSize = minimum(b)
                let firstMin = horizontal ? aSize.width : aSize.height
                let secondMin = horizontal ? bSize.width : bSize.height
                let requested = firstMin + secondMin <= room
                    ? min(room - secondMin, max(firstMin, share * length - seam / 2))
                    : room * firstMin / (firstMin + secondMin)
                let first = min(room, max(0, (requested * scale).rounded() / scale))
                if horizontal {
                    place(a, in: CGRect(x: cell.minX, y: cell.minY, width: first, height: cell.height))
                    place(b, in: CGRect(x: cell.minX + first + seam, y: cell.minY, width: room - first, height: cell.height))
                } else {
                    place(a, in: CGRect(x: cell.minX, y: cell.minY, width: cell.width, height: first))
                    place(b, in: CGRect(x: cell.minX, y: cell.minY + first + seam, width: cell.width, height: room - first))
                }
            }
        }
        place(tree, in: box)
        return frames
    }

    /// Recall uses the saved display as the reference. A fresh sweep zooms
    /// the selected bounds. Drop missing leaves only from the working copy.
    public func fit(_ members: Set<UUID>, in area: CGRect, scale: CGFloat,
                    limits: [UUID: CGSize], zoom: Bool) -> Self? {
        guard CanvasGeometry.usable(area), scale.isFinite, scale > 0,
              var visit = Self.capture(placements.filter { members.contains($0.windowID) }, primary: layout.primary,
                                       links: layout.arrangement, area: layout.area, scale: layout.scale) else { return nil }
        var links = visit.layout.arrangement
        var pieces: [Piece] = []
        var seen = Set<UUID>()
        for item in visit.placements {
            let id = links.group(of: item.windowID) ?? item.windowID
            guard seen.insert(id).inserted else { continue }
            let group = links.groups[id]
            let tree = group?.tree ?? .window(id)
            pieces.append(Piece(id: id, tree: tree, frame: group?.frame ?? item.frame, minimum: tree.minimum(limits)))
        }

        // If a linked unit cannot fit even by itself, keep its members
        // independently reachable for this visit. Preserve the saved tree.
        let broken = pieces.filter { links.groups[$0.id] != nil && !$0.fits(area) }
        if !broken.isEmpty {
            for piece in broken {
                links.groups[piece.id] = nil
                for id in piece.tree.members { links.looseSizes[id] = nil }
            }
            visit.layout.arrangement = links
            return visit.fit(members, in: area, scale: scale, limits: limits, zoom: zoom)
        }
        for piece in pieces where !piece.fits(area) { visit.previewOnly.insert(piece.id) }
        pieces.removeAll { visit.previewOnly.contains($0.id) }
        guard !pieces.isEmpty else { return visit }
        let bounds = pieces.reduce(CGRect.null) { $0.union($1.frame) }
        // A control inset changes the available rectangle. Keep an already
        // clear framing exactly where it was, including on repeated visits.
        let clear = area.contains(bounds)
        let origin = zoom ? bounds : clear ? area : layout.area
        guard CanvasGeometry.usable(origin) else { return nil }
        let factor = min(area.width / origin.width, area.height / origin.height)
        // Moving intact documents avoids reflowing editors and browser
        // pages for a sliver of extra space. Enlarge a sweep when at least
        // one piece gains a title strip's worth of usable width or height.
        // Use the same scale for the whole set so gaps and splits agree.
        let enlarge = zoom && pieces.contains {
            max($0.frame.width, $0.frame.height) * (factor - 1) >= FocusLayout.titleStripHeight
        }
        let unit = enlarge ? factor : min(1, factor)
        visit.scaledDown = !zoom && unit < 1
        func pixel(_ n: CGFloat) -> CGFloat { (n * scale).rounded() / scale }
        var targets: [UUID: CGRect] = [:]
        for piece in pieces {
            let r = piece.frame
            let w = min(area.width, max(piece.minimum.width, pixel(r.width * unit)))
            let h = min(area.height, max(piece.minimum.height, pixel(r.height * unit)))
            let x = area.midX + (r.midX - origin.midX) * unit - w / 2
            let y = area.midY + (r.midY - origin.midY) * unit - h / 2
            targets[piece.id] = CGRect(x: max(area.minX, min(area.maxX - w, pixel(x))),
                                       y: max(area.minY, min(area.maxY - h, pixel(y))), width: w, height: h)
        }
        func crowded() -> Bool {
            pieces.indices.contains { i in
                pieces[..<i].contains { !targets[pieces[i].id]!.intersection(targets[$0.id]!).isEmpty }
            }
        }
        if crowded() {
            // Try the newest loose reference first. Moving it to empty
            // space can leave the entire working arrangement untouched.
            for piece in pieces.reversed() where links.groups[piece.id] == nil {
                guard let frame = targets[piece.id] else { continue }
                let others = targets.compactMap { $0.key == piece.id ? nil : $0.value }
                if let free = CanvasGeometry.nearestFreeFrame(to: frame, within: area, avoiding: others) {
                    targets[piece.id] = free
                }
            }
            if crowded() {
                targets = Self.arrange(pieces, area: area, scale: scale) ?? targets
                visit.overlaps = crowded()
            }
        }
        for piece in pieces {
            guard let frame = targets[piece.id], links.groups[piece.id] != nil else { continue }
            let group = DockLayout(frame: frame, tree: piece.tree)
            guard let plan = group.plan(limits: limits, scale: scale) else { return nil }
            // A smaller display can clamp a split. Record the *actual*
            // divider in the visit so the next gesture starts exactly there.
            func fitted(_ tree: DockTree, _ path: [Bool]) -> DockTree {
                guard case let .split(axis, share, left, right) = tree,
                      let whole = plan.nodes[path]?.frame, let first = plan.nodes[path + [false]]?.frame else { return tree }
                let actual = axis ? first.width / whole.width : first.height / whole.height
                let length = axis ? whole.width : whole.height
                return .split(horizontal: axis, share: abs(share - actual) * length * scale <= 0.5 ? share : actual,
                              first: fitted(left, path + [false]), second: fitted(right, path + [true]))
            }
            links.groups[piece.id] = DockLayout(frame: frame, tree: fitted(piece.tree, []))
            targets.merge(plan.frames) { _, new in new }
        }
        for i in visit.placements.indices {
            if let frame = targets[visit.placements[i].windowID] { visit.placements[i].frame = frame }
        }
        visit.layout = SavedLayout(area: area, scale: scale, primary: visit.layout.primary, arrangement: links)
        return visit
    }

    /// A narrower fit can reveal a width limit first and a height limit
    /// later. Keep both. Stop if a further refusal teaches no new axis.
    public static func measuredLimits(_ answers: [(UUID, CGSize, CGSize)]) -> [UUID: CGSize]? {
        var limits: [UUID: CGSize] = [:]
        for (id, requested, actual) in answers {
            let prior = limits[id] ?? CGSize(width: 1, height: 1)
            let width = actual.width > requested.width && prior.width == 1
            let height = actual.height > requested.height && prior.height == 1
            guard limits[id] == nil || width || height else { return nil }
            limits[id] = CGSize(width: width ? actual.width : prior.width,
                                height: height ? actual.height : prior.height)
        }
        return limits
    }

    /// On a smaller display a real minimum can require moving a loose
    /// reference or separating a pair that no longer fits side by side.
    /// Reuse the ordinary fit for the entire borrowed set. The library
    /// keeps the original shares and membership for a larger display.
    public func refitting(_ original: [UUID: CGRect], limits: [UUID: CGSize]) -> DockChange? {
        if let tree = desktopTree?.retaining(Set(original.keys)) {
            guard let frames = Self.desktopFrames(tree, in: layout.area, scale: layout.scale, limits: limits),
                  frames.keys == original.keys else { return nil }
            return DockChange(name: "Fit View", before: layout.arrangement, after: layout.arrangement,
                              original: original, result: frames)
        }
        guard let fitted = fit(Set(original.keys), in: layout.area, scale: layout.scale,
                               limits: limits, zoom: false), fitted.previewOnly.isEmpty else { return nil }
        let frames = Dictionary(uniqueKeysWithValues: fitted.placements.map { ($0.windowID, $0.frame) })
        guard frames.keys == original.keys else { return nil }
        return DockChange(name: "Fit View", before: layout.arrangement, after: fitted.layout.arrangement,
                          original: original, result: frames)
    }

    public func correctingSizeRefusal(_ id: UUID, observed: CGSize, original: [UUID: CGRect],
                                      limits: [UUID: CGSize]) -> DockChange? {
        if desktopTree != nil { return refitting(original, limits: limits) }
        return accommodating(id, observed: observed, original: original, limits: limits)
    }

    /// A real app may reveal a minimum or cell size only during placement.
    /// Fit the affected piece around the answers seen on this visit. Never
    /// change another piece or write the adaptation back to the snapshot.
    public func accommodating(_ id: UUID, observed: CGSize, original: [UUID: CGRect],
                              limits: [UUID: CGSize] = [:]) -> DockChange? {
        guard let item = placements.first(where: { $0.windowID == id }),
              observed.width > 0, observed.height > 0 else { return nil }
        var next = layout.arrangement
        let area = layout.area
        var result: [UUID: CGRect]
        if let key = next.group(of: id), var group = next.groups[key] {
            var limits = limits
            limits[id] = observed
            let minimum = group.tree.minimum(limits)
            guard minimum.width <= area.width, minimum.height <= area.height else { return nil }
            group.frame.size.width = max(group.frame.width, minimum.width)
            group.frame.size.height = max(group.frame.height, minimum.height)
            group.frame.origin.x = min(group.frame.minX, area.maxX - group.frame.width)
            group.frame.origin.y = min(group.frame.minY, area.maxY - group.frame.height)
            guard var fitted = group.realized(limits: limits, scale: layout.scale) else { return nil }
            for axis in [true, false] {
                guard let frame = fitted.plan(scale: layout.scale)?.frames[id] else { return nil }
                let delta = axis ? observed.width - frame.width : observed.height - frame.height
                if delta == 0 { continue }
                let sides: [DockSide] = axis ? [.right, .left] : [.below, .above]
                guard let adjusted = sides.compactMap({ side -> DockLayout? in
                    let edge = axis ? (side.leading ? frame.minX - delta : frame.maxX + delta)
                                    : (side.leading ? frame.minY - delta : frame.maxY + delta)
                    return fitted.adjusting(id, side: side, to: edge, inside: area, limits: limits, scale: layout.scale)
                }).first else { return nil }
                fitted = adjusted
            }
            guard let frames = fitted.plan(scale: layout.scale)?.frames else { return nil }
            next.groups[key] = fitted
            result = frames
        } else {
            let x = min(item.frame.minX, area.maxX - observed.width)
            let y = min(item.frame.minY, area.maxY - observed.height)
            result = [id: CGRect(origin: CGPoint(x: x, y: y), size: observed)]
        }
        guard result.keys == original.keys, result[id]?.size == observed,
              result.values.allSatisfy({ area.contains($0) }) else { return nil }
        let others = placements.filter { result[$0.windowID] == nil && !previewOnly.contains($0.windowID) }
        for frame in result.values where others.contains(where: { !$0.frame.intersection(frame).isEmpty }) { return nil }
        return DockChange(name: "Fit View", before: layout.arrangement, after: next, original: original, result: result)
    }

    /// A wide reference may need a row to itself while three narrow
    /// documents fit below. For each prefix keep the shortest packing
    /// in spatial order. Reconstruct its row breaks without a search tree.
    private static func compactRows(_ pieces: [Piece], width: CGFloat, horizontal: Bool) -> [[Piece]] {
        var heights = Array(repeating: CGFloat.infinity, count: pieces.count + 1)
        var start = Array(repeating: 0, count: pieces.count + 1)
        heights[0] = 0
        for end in 1...pieces.count {
            var used: CGFloat = 0
            var height: CGFloat = 0
            for i in (0..<end).reversed() {
                let size = pieces[i].minimum
                used += horizontal ? size.width : size.height
                if used > width { break }
                height = max(height, horizontal ? size.height : size.width)
                if heights[i] + height < heights[end] {
                    heights[end] = heights[i] + height
                    start[end] = i
                }
            }
        }
        var result: [[Piece]] = []
        var end = pieces.count
        while end > 0 {
            result.append(Array(pieces[start[end]..<end]))
            end = start[end]
        }
        return result.reversed()
    }

    /// Try rows and columns in spatial order. Each row gets its own
    /// minimum height and each member its own minimum width. A temporary
    /// packing never creates a permanent link between independent pieces.
    private static func arrange(_ pieces: [Piece], area: CGRect, scale: CGFloat) -> [UUID: CGRect]? {
        let limits = Dictionary(uniqueKeysWithValues: pieces.map { ($0.id, $0.minimum) })
        var best: (overflow: CGFloat, cost: CGFloat, frames: [UUID: CGRect])?
        for horizontal in [true, false] {
            let sorted = pieces.sorted { horizontal ? $0.frame.midY < $1.frame.midY : $0.frame.midX < $1.frame.midX }
            // Keep the balanced candidates for their proportions. Also
            // try the most compact partition for unequal document minima.
            for count in 0...pieces.count {
                let rows: [[Piece]]
                if count == 0 {
                    rows = compactRows(sorted, width: horizontal ? area.width : area.height, horizontal: horizontal)
                } else {
                    rows = (0..<count).map { i in
                        Array(sorted[(i * sorted.count / count)..<((i + 1) * sorted.count / count)])
                    }
                }
                func chain(_ trees: [DockTree], axis: Bool) -> DockTree {
                    if trees.count == 1 { return trees[0] }
                    let mid = trees.count / 2
                    return .split(horizontal: axis, share: CGFloat(mid) / CGFloat(trees.count),
                                  first: chain(Array(trees[..<mid]), axis: axis),
                                  second: chain(Array(trees[mid...]), axis: axis))
                }
                let tree = chain(rows.map { row in
                    let ordered = row.sorted { horizontal ? $0.frame.midX < $1.frame.midX : $0.frame.midY < $1.frame.midY }
                    return chain(ordered.map { .window($0.id) }, axis: horizontal)
                }, axis: !horizontal)
                // A pair fourteen points too wide should overlap by only
                // fourteen points. Keep the closest packing even when none
                // fits exactly. Any complete fit still wins.
                let minimum = tree.minimum(limits)
                let overflow = max(0, minimum.width / area.width - 1) + max(0, minimum.height / area.height - 1)
                guard overflow <= (best?.overflow ?? .infinity),
                      let frames = DockLayout(frame: area, tree: tree).independentFrames(limits: limits, scale: scale)
                else { continue }
                let cost = pieces.reduce(CGFloat.zero) { sum, piece in
                    let frame = frames[piece.id]!
                    return sum + abs(log((frame.width / frame.height) / (piece.frame.width / piece.frame.height)))
                }
                if best == nil || (overflow, cost) < (best!.overflow, best!.cost) {
                    best = (overflow, cost, frames)
                }
            }
        }
        return best?.frames
    }
}
