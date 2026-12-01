import AppKit
import Carbon
import RichDesktopCore

struct CanvasTile {
    enum Kind { case workspace, group, window, coveredLabel }

    let id: UUID
    let title: String
    var frame: CGRect
    let kind: Kind
    let icon: NSImage?
    var schematic: [CGRect] = []
    var coveringApp: String?
    var map: CanvasMapTile?
}

struct CanvasMapPreview {
    let frame: CGRect
    let name: String
    let icon: NSImage?
}

struct CanvasMapTile {
    let previews: [CanvasMapPreview]
    let subtitle: String
    let context: String
    let open: Bool
    let wallpaper: NSImage?
    let display: CGRect?
}

struct CanvasPlace {
    let label: String
    let detail: String
    let actions: [String]

    var needsAttention: Bool { label == "Needs you" || label == "Original unavailable" || label == "Opened in App" }
}

final class CanvasPanel: NSPanel {
    var permitsKeyboardFocus = false
    override var canBecomeMain: Bool { false }
    override var canBecomeKey: Bool { permitsKeyboardFocus }
}

final class CanvasSurface: NSView {
    override var isFlipped: Bool { true }
    override var acceptsFirstResponder: Bool { true }

    static func titleWidth(_ label: String) -> CGFloat {
        ceil((label as NSString).size(withAttributes: [.font: labelFont(size: 14)]).width)
    }

    private static func labelFont(size: CGFloat) -> NSFont {
        NSFont.systemFont(ofSize: size, weight: .medium)
    }

    var tiles: [CanvasTile] = [] { didSet { needsDisplay = true } }
    var previews: [UUID: NSImage] = [:] { didSet { needsDisplay = true } }
    var places: [UUID: CanvasPlace] = [:] { didSet { needsDisplay = true } }
    var pointerNotice: (CGPoint, String)? { didSet { needsDisplay = true } }
    var hovered: UUID? { didSet { needsDisplay = true } }
    var highlighted: Set<UUID> = [] { didSet { needsDisplay = true } }
    var title = "" { didSet { needsDisplay = true } }
    var hint = "" { didSet { needsDisplay = true } }
    var allowsSweep = false
    var editing = false
    var showsChrome = true { didSet { needsDisplay = true } }
    var isMap = false { didSet { needsDisplay = true } }
    var mapReturns = false { didSet { needsDisplay = true } }
    var sweepCount = 0 { didSet { needsDisplay = true } }
    var onPress: (() -> Void)?
    var onHover: ((CGPoint?) -> Void)?
    var onScroll: ((NSEvent, CGPoint) -> Void)?
    var onClick: ((CGPoint) -> Void)?
    var onFrame: ((CGRect, Bool) -> Void)?
    var onEscape: (() -> Void)?
    var onUndo: (() -> Void)?
    var onKeyboardSelection: (([UUID]) -> Void)?
    var onPrimaryKey: (() -> Bool)?
    var onPlaceAction: ((UUID, String) -> Void)?
    var afterPaint: (() -> Void)?
    var onEditDrag: ((CanvasTile, CGPoint, CGPoint) -> Void)?

    private var hoverArea: NSTrackingArea?
    private var anchor: CGPoint?
    private var marquee: CGRect?
    private var dragged: CanvasTile?
    private var dragOffset: CGVector = .zero
    private var transitionStart: TimeInterval = 0
    private var transitionFrom: [UUID: CGRect] = [:]
    private var transitionTo: [UUID: CGRect] = [:]
    private var transitionTimer: Timer?
    private var transitionDuration: TimeInterval = 0
    private var retainOutlineUntil: TimeInterval = 0
    private var landed: Set<UUID> = []
    private var keyboardIndex = -1
    private var keyboardSelected: Set<UUID> = []
    private var keyboardTarget: UUID?

    func resetKeyboardSelection() {
        keyboardSelected = []
        keyboardIndex = -1
        keyboardTarget = nil
    }

    func transition(from: [UUID: CGRect], to: [UUID: CGRect], duration: TimeInterval) {
        stopTransition()
        guard !from.isEmpty else { return }
        let reduced = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        transitionFrom = from
        transitionTo = to
        transitionStart = ProcessInfo.processInfo.systemUptime
        transitionDuration = reduced ? 0 : duration
        landed = Set(to.keys)
        retainOutlineUntil = transitionStart + (reduced ? 2.5 : duration)
        needsDisplay = true
        transitionTimer = Timer.scheduledTimer(withTimeInterval: reduced ? 2.5 : 1.0 / 60, repeats: !reduced) { [weak self] _ in
            Task { @MainActor in
                guard let self else { return }
                if ProcessInfo.processInfo.systemUptime >= self.retainOutlineUntil { self.stopTransition() }
                self.needsDisplay = true
            }
        }
    }

    func stopTransition() {
        transitionTimer?.invalidate()
        transitionTimer = nil
        transitionFrom = [:]
        transitionTo = [:]
        landed = []
    }

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override func shouldDelayWindowOrdering(for event: NSEvent) -> Bool { true }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let hoverArea { removeTrackingArea(hoverArea) }
        let area = NSTrackingArea(rect: .zero, options: [.mouseMoved, .mouseEnteredAndExited, .activeAlways, .inVisibleRect], owner: self)
        hoverArea = area
        addTrackingArea(area)
    }

    func tile(at point: CGPoint) -> CanvasTile? {
        tiles.first {
            if $0.kind == .workspace {
                return CGRect(x: $0.frame.minX, y: $0.frame.minY,
                              width: $0.frame.width, height: $0.frame.height + 70).contains(point)
            }
            return $0.kind != .group && $0.frame.contains(point)
        }
            ?? tiles.first { $0.kind == .group && groupBorder($0, contains: point) }
    }

    func group(at point: CGPoint) -> CanvasTile? {
        tiles.reversed().first { $0.kind == .group && $0.frame.contains(point) }
    }

    private func groupBorder(_ tile: CanvasTile, contains point: CGPoint) -> Bool {
        tile.frame.insetBy(dx: -4, dy: -4).contains(point)
            && !tile.frame.insetBy(dx: 8, dy: 22).contains(point)
    }

    override func mouseMoved(with event: NSEvent) { onHover?(point(event)) }
    override func mouseEntered(with event: NSEvent) { onHover?(point(event)) }
    override func mouseExited(with event: NSEvent) { onHover?(nil) }

    override func mouseDown(with event: NSEvent) {
        NSApp.preventWindowOrdering()
        anchor = point(event)
        if editing, let anchor { dragged = tile(at: anchor) }
        onPress?()
    }

    override func mouseDragged(with event: NSEvent) {
        guard let anchor else { return }
        let current = point(event)
        if let dragged {
            if hypot(current.x - anchor.x, current.y - anchor.y) >= 4 {
                dragOffset = CGVector(dx: current.x - anchor.x, dy: current.y - anchor.y)
                highlighted = [dragged.id]
                needsDisplay = true
            }
            return
        }
        guard allowsSweep else { return }
        guard marquee != nil || hypot(current.x - anchor.x, current.y - anchor.y) >= 4 else { return }
        let area = CGRect(x: min(anchor.x, current.x), y: min(anchor.y, current.y),
                          width: abs(anchor.x - current.x), height: abs(anchor.y - current.y))
        marquee = area
        onFrame?(area, false)
        needsDisplay = true
    }

    override func mouseUp(with event: NSEvent) {
        guard let anchor else { return }
        let end = point(event)
        let area = marquee.map { _ in
            CGRect(x: min(anchor.x, end.x), y: min(anchor.y, end.y),
                   width: abs(end.x - anchor.x), height: abs(end.y - anchor.y))
        }
        let edit = dragged
        let didDrag = dragOffset != .zero
        resetDrag()
        if let edit, didDrag { onEditDrag?(edit, anchor, end) }
        else if let area { onFrame?(area, true) }
        else if let (id, action) = placeAction(at: end) { onPlaceAction?(id, action) }
        else { onClick?(end) }
    }

    override func scrollWheel(with event: NSEvent) { onScroll?(event, point(event)) }

    override func cancelOperation(_ sender: Any?) {
        if anchor != nil {
            resetDrag()
            if editing { onEscape?() }
            else { onFrame?(.zero, true) }
        } else {
            onEscape?()
        }
    }

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        let held = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
        if editing, held == [.command], event.charactersIgnoringModifiers?.lowercased() == "z" {
            onUndo?()
            return true
        }
        return super.performKeyEquivalent(with: event)
    }

    override func keyDown(with event: NSEvent) {
        if Int(event.keyCode) == kVK_Return, onPrimaryKey?() == true { return }
        var seen: Set<UUID> = []
        let candidates = tiles.filter { $0.kind != .coveredLabel && seen.insert($0.id).inserted }
        guard !candidates.isEmpty, !editing else { super.keyDown(with: event); return }
        switch Int(event.keyCode) {
        case kVK_Tab, kVK_LeftArrow, kVK_RightArrow:
            let backwards = event.modifierFlags.contains(.shift) || Int(event.keyCode) == kVK_LeftArrow
            keyboardIndex = (keyboardIndex + candidates.count + (backwards ? -1 : 1)) % candidates.count
            keyboardTarget = candidates[keyboardIndex].id
            needsDisplay = true
        case kVK_Space where keyboardIndex >= 0:
            let id = candidates[keyboardIndex].id
            if !keyboardSelected.insert(id).inserted { keyboardSelected.remove(id) }
            needsDisplay = true
        case kVK_Return where keyboardIndex >= 0:
            let chosen = candidates.filter { keyboardSelected.contains($0.id) }.map(\.id)
            onKeyboardSelection?(chosen.isEmpty ? [candidates[keyboardIndex].id] : chosen)
        default:
            super.keyDown(with: event)
        }
    }

    private func placeAction(at point: CGPoint) -> (UUID, String)? {
        guard let tile = tile(at: point), let place = places[tile.id] else { return nil }
        for (action, frame) in placeButtons(in: tile.frame, actions: place.actions) where frame.contains(point) {
            return (tile.id, action)
        }
        return nil
    }

    private func placeButtons(in frame: CGRect, actions: [String]) -> [(String, CGRect)] {
        guard frame.width >= 152, frame.height >= 124 else { return [] }
        var x = frame.minX + 10
        return actions.compactMap { action in
            let available = frame.maxX - 8 - x
            let width = min(CGFloat(action.count) * 8 + 18, available)
            guard width >= 90 else { return nil }
            let button = CGRect(x: x, y: frame.maxY - 36, width: width, height: 25)
            x += width + 5
            return (action, button)
        }
    }

    private func resetDrag() {
        marquee = nil
        sweepCount = 0
        anchor = nil
        dragged = nil
        dragOffset = .zero
        if !editing { highlighted = [] }
        needsDisplay = true
    }

    override func draw(_ dirtyRect: NSRect) {
        let palette = DesktopDesign(effectiveAppearance)
        let tileFill = palette.card
        let gold = palette.goldText
        drawGround(in: dirtyRect, palette: palette)
        if isMap {
            for tile in tiles { drawMapTile(tile, palette: palette) }
            return
        }

        let covered = Set(tiles.lazy.filter { $0.kind == .coveredLabel }.map(\.id))
        for original in tiles.reversed() {
            var tile = original
            if tile.kind == .window, let start = transitionFrom[tile.id], let end = transitionTo[tile.id] {
                let elapsed = ProcessInfo.processInfo.systemUptime - transitionStart
                let fraction = transitionDuration <= 0 ? 1 : CGFloat(min(1, elapsed / transitionDuration))
                let ease = 1 - pow(1 - fraction, 3)
                tile.frame = CGRect(x: start.minX + (end.minX - start.minX) * ease,
                                    y: start.minY + (end.minY - start.minY) * ease,
                                    width: start.width + (end.width - start.width) * ease,
                                    height: start.height + (end.height - start.height) * ease)
            }
            let outline = NSBezierPath(roundedRect: tile.frame, xRadius: 8, yRadius: 8)
            let active = tile.id == hovered || highlighted.contains(tile.id) || landed.contains(tile.id)
                || keyboardTarget == tile.id || keyboardSelected.contains(tile.id)
            if tile.kind != .group {
                tileFill.setFill()
                outline.fill()
                if places[tile.id] != nil {
                    let dash: [CGFloat] = [5, 4]
                    outline.setLineDash(dash, count: dash.count, phase: 0)
                }
            } else {
                let dash: [CGFloat] = [5, 4]
                outline.setLineDash(dash, count: dash.count, phase: 0)
            }
            (active ? gold : palette.control).setStroke()
            outline.lineWidth = active ? 2 : 1
            outline.stroke()
            if !tile.schematic.isEmpty {
                paintSchematic(tile.schematic, in: tile.frame.insetBy(dx: 16, dy: 29))
            }
            if let preview = previews[tile.id], places[tile.id] == nil, tile.kind == .window, tile.frame.width >= 160, tile.frame.height >= 100 {
                drawPreview(preview, in: tile.frame, clip: outline)
                if !covered.contains(tile.id) { drawWindowTag(tile, palette: palette) }
            } else if tile.kind == .coveredLabel, let icon = tile.icon {
                icon.draw(in: CGRect(x: tile.frame.minX + 6, y: tile.frame.midY - 7, width: 14, height: 14),
                          from: .zero, operation: .sourceOver, fraction: 1, respectFlipped: true, hints: nil)
            } else if let icon = tile.icon, tile.frame.width >= 12, tile.frame.height >= 12 {
                let side = min(46, tile.frame.width - 6, tile.frame.height - 6)
                let center = tile.frame.height > 62 && tile.frame.width > 60 ? tile.frame.midY - 9 : tile.frame.midY
                icon.draw(in: CGRect(x: tile.frame.midX - side / 2, y: center - side / 2, width: side, height: side),
                          from: .zero, operation: .sourceOver, fraction: 1, respectFlipped: true, hints: nil)
            }
            if tile.frame.width >= 60, tile.frame.height >= 22,
               tile.kind != .window || (!covered.contains(tile.id) &&
                 (places[tile.id] != nil || previews[tile.id] == nil || tile.frame.width < 160 || tile.frame.height < 100)) {
                var frame = CanvasGeometry.titleFrame(in: tile.frame)
                var label = tile.title
                if tile.kind == .coveredLabel {
                    if let app = tile.coveringApp { label += " behind \(app)" }
                    if tile.icon != nil {
                        frame.origin.x += 18
                        frame.size.width -= 18
                    }
                } else if let place = places[tile.id] {
                    label += " · " + place.label
                }
                let centered = tile.kind == .window && places[tile.id] == nil
                if centered {
                    frame = CGRect(x: tile.frame.minX + 4, y: tile.frame.midY + 21,
                                   width: tile.frame.width - 8, height: 18)
                }
                drawLabel(label, in: frame, size: 14, color: palette.ink, alignment: centered ? .center : .left)
            }
            if let place = places[tile.id], tile.kind == .window, tile.frame.width >= 152, tile.frame.height >= 124 {
                let detail = covered.contains(tile.id) ? place.label + " · " + place.detail : place.detail
                drawLabel(detail, in: CGRect(x: tile.frame.minX + 10, y: tile.frame.maxY - 61,
                                                   width: tile.frame.width - 20, height: 20), size: 14, color: .secondaryLabelColor)
                for (action, frame) in placeButtons(in: tile.frame, actions: place.actions) {
                    gold.withAlphaComponent(0.18).setFill()
                    NSBezierPath(roundedRect: frame, xRadius: 5, yRadius: 5).fill()
                    drawLabel(action, in: frame.insetBy(dx: 5, dy: 3), size: 14, color: .labelColor)
                }
            }
            if editing, active, tile.kind != .coveredLabel {
                palette.gold.setFill()
                NSBezierPath(roundedRect: CGRect(x: tile.frame.maxX - 8, y: tile.frame.maxY - 8,
                                                width: 16, height: 16), xRadius: 4, yRadius: 4).fill()
            }
        }

        if let marquee {
            let outline = NSBezierPath(rect: marquee)
            gold.withAlphaComponent(0.15).setFill()
            outline.fill()
            gold.setStroke()
            outline.lineWidth = 2
            let dash: [CGFloat] = [5, 4]
            outline.setLineDash(dash, count: dash.count, phase: 0)
            outline.stroke()
            let count = "\(sweepCount) window\(sweepCount == 1 ? "" : "s")"
            let width = CanvasSurface.titleWidth(count) + 22
            let badge = CGRect(x: max(6, min(bounds.maxX - width - 8, marquee.minX)),
                               y: max(49, marquee.minY - 32), width: width, height: 27)
            palette.gold.setFill()
            NSBezierPath(roundedRect: badge, xRadius: 7, yRadius: 7).fill()
            drawLabel(count, in: badge.insetBy(dx: 10, dy: 5), size: 14, color: palette.onGold)
        }
        if let dragged, dragOffset != .zero {
            let outline = NSBezierPath(roundedRect: dragged.frame.offsetBy(dx: dragOffset.dx, dy: dragOffset.dy), xRadius: 8, yRadius: 8)
            gold.withAlphaComponent(0.19).setFill()
            outline.fill()
            gold.setStroke()
            outline.lineWidth = 2
            outline.stroke()
        }
        if let (point, notice) = pointerNotice {
            let frame = CGRect(x: min(max(8, point.x + 10), bounds.width - 166),
                               y: min(max(8, point.y - 34), bounds.height - 30), width: 154, height: 28)
            tileFill.setFill()
            NSBezierPath(roundedRect: frame, xRadius: 6, yRadius: 6).fill()
            drawLabel(notice, in: frame.insetBy(dx: 7, dy: 4), size: 14, color: .labelColor)
        }
        let defaults = ["Drag across windows to focus", "In This View"]
        if showsChrome, !hint.isEmpty, !defaults.contains(hint), marquee == nil {
            let message = editing ? "Click windows to select them. Drag one to move it, or its corner to resize it. A group is selected by its name." : hint
            let width = min(bounds.width - 20, ceil((message as NSString).size(withAttributes: [.font: NSFont.systemFont(ofSize: 16)]).width) + 32)
            let rect = CGRect(x: bounds.midX - width / 2, y: bounds.maxY - 65, width: width, height: 41)
            let toast = NSBezierPath(roundedRect: rect, xRadius: 10, yRadius: 10)
            palette.card.setFill()
            toast.fill()
            palette.control.setStroke()
            toast.stroke()
            drawLabel(message, in: rect.insetBy(dx: 15, dy: 11), size: 16, color: palette.ink)
        }
        let finish = afterPaint
        afterPaint = nil
        finish?()
    }

    private func drawPreview(_ preview: NSImage, in frame: CGRect, clip: NSBezierPath) {
        guard preview.size.width > 0, preview.size.height > 0 else { return }
        let scale = min(frame.width / preview.size.width, frame.height / preview.size.height)
        let size = CGSize(width: preview.size.width * scale, height: preview.size.height * scale)
        let rect = CGRect(x: frame.midX - size.width / 2, y: frame.midY - size.height / 2,
                          width: size.width, height: size.height)
        NSGraphicsContext.saveGraphicsState()
        clip.addClip()
        preview.draw(in: rect, from: .zero, operation: .sourceOver, fraction: 1, respectFlipped: true, hints: nil)
        NSGraphicsContext.restoreGraphicsState()
    }

    private func drawWindowTag(_ tile: CanvasTile, palette: DesktopDesign, badge: String? = nil) {
        let titleWidth = Self.titleWidth(tile.title)
        let badgeWidth = badge.map { Self.titleWidth($0) + 19 } ?? 0
        let width = min(tile.frame.width, titleWidth + 37 + badgeWidth)
        guard width >= 62 else { return }
        let frame = CGRect(x: tile.frame.minX, y: tile.frame.minY, width: width, height: 31)
        let tag = NSBezierPath(roundedRect: frame, xRadius: 8, yRadius: 8)
        palette.card.setFill()
        tag.fill()
        palette.line.setStroke()
        tag.stroke()
        tile.icon?.draw(in: CGRect(x: frame.minX + 6, y: frame.minY + 6, width: 19, height: 19),
                        from: .zero, operation: .sourceOver, fraction: 1, respectFlipped: true, hints: nil)
        drawLabel(tile.title, in: CGRect(x: frame.minX + 32, y: frame.minY + 6,
                                         width: max(0, frame.width - 38 - badgeWidth), height: 18),
                  size: 14, color: palette.ink)
        if let badge, width >= badgeWidth + 45 {
            palette.control.setFill()
            CGRect(x: frame.maxX - badgeWidth, y: frame.minY + 6, width: 1, height: 19).fill()
            drawLabel(badge, in: CGRect(x: frame.maxX - badgeWidth + 8, y: frame.minY + 6,
                                         width: badgeWidth - 12, height: 18), size: 14, color: palette.ink)
        }
    }

    private func drawGround(in dirty: CGRect, palette: DesktopDesign) {
        (isMap ? palette.world : palette.ground).setFill()
        dirty.fill()
        if isMap {
            palette.goldText.withAlphaComponent(0.10).setStroke()
            let center = CGPoint(x: bounds.midX, y: bounds.maxY * 1.20)
            for radius in stride(from: 80.0, through: hypot(bounds.width, bounds.height), by: 80) {
                let ring = NSBezierPath(ovalIn: CGRect(x: center.x - radius, y: center.y - radius,
                                                       width: radius * 2, height: radius * 2))
                ring.lineWidth = 0.65
                ring.stroke()
            }
        } else {
            palette.control.withAlphaComponent(0.32).setFill()
            let dots = NSBezierPath()
            var y = floor(dirty.minY / 28) * 28
            while y < dirty.maxY {
                var x = floor(dirty.minX / 28) * 28
                while x < dirty.maxX {
                    dots.appendOval(in: CGRect(x: x - 1, y: y + 10, width: 2, height: 2))
                    x += 28
                }
                y += 28
            }
            dots.fill()
        }
    }

    private func drawMapTile(_ tile: CanvasTile, palette: DesktopDesign) {
        guard let map = tile.map else { return }
        let frame = tile.frame
        let active = tile.id == hovered || tile.id == keyboardTarget
        let card = NSBezierPath(roundedRect: frame, xRadius: 9, yRadius: 9)
        palette.ground.setFill()
        card.fill()
        NSGraphicsContext.saveGraphicsState()
        card.addClip()
        if let wallpaper = map.wallpaper {
            wallpaper.draw(in: frame, from: .zero, operation: .sourceOver, fraction: 0.65, respectFlipped: true, hints: nil)
        }
        let source = map.display ?? CanvasGeometry.enclosingFrame(map.previews.map(\.frame))
        let inner = CanvasGeometry.fitted(source, within: frame.insetBy(dx: 10, dy: 10), maximumScale: 1)
        if !inner.isNull, source.width > 0 {
            let scale = inner.width / source.width
            for preview in map.previews.reversed() {
                let rect = CGRect(x: inner.minX + (preview.frame.minX - source.minX) * scale,
                                  y: inner.minY + (preview.frame.minY - source.minY) * scale,
                                  width: preview.frame.width * scale, height: preview.frame.height * scale)
                let outline = NSBezierPath(roundedRect: rect, xRadius: 8, yRadius: 8)
                palette.card.setFill()
                outline.fill()
                palette.control.setStroke()
                outline.stroke()
                let side = min(40, rect.width - 6, rect.height - 6)
                if let icon = preview.icon, side > 4 {
                    let roomForTitle = rect.height > 58 && rect.width >= 66
                    let centerY = roomForTitle ? rect.midY - 8 : rect.midY
                    icon.draw(in: CGRect(x: rect.midX - side / 2, y: centerY - side / 2, width: side, height: side),
                              from: .zero, operation: .sourceOver, fraction: map.open ? 1 : 0.58,
                              respectFlipped: true, hints: nil)
                    if roomForTitle {
                        drawLabel(preview.name, in: CGRect(x: rect.minX + 6, y: centerY + side / 2 + 4,
                                                           width: rect.width - 12, height: 18),
                                  size: 14, color: palette.ink, alignment: .center)
                    }
                }
            }
        }
        NSGraphicsContext.restoreGraphicsState()
        (active ? palette.goldText : palette.control).setStroke()
        if !map.open && !active {
            let dash: [CGFloat] = [4, 4]
            card.setLineDash(dash, count: dash.count, phase: 0)
        }
        card.lineWidth = active ? 1.5 : 1
        card.stroke()
        let title = tile.title as NSString
        let font = NSFont.serifWorkspaceFont(size: 21)
        let style = NSMutableParagraphStyle()
        style.lineBreakMode = .byTruncatingTail
        title.draw(in: CGRect(x: frame.minX + 7, y: frame.maxY + 6, width: frame.width - 14, height: 28),
                   withAttributes: [.font: font, .foregroundColor: palette.ink, .paragraphStyle: style,
                                    .underlineStyle: active ? NSUnderlineStyle.single.rawValue : 0])
        let dot = map.display == nil
        if dot {
            (map.open ? NSColor.systemGreen : palette.control).setFill()
            NSBezierPath(ovalIn: CGRect(x: frame.minX + 7, y: frame.maxY + 39, width: 8, height: 8)).fill()
        }
        drawLabel(map.subtitle, in: CGRect(x: frame.minX + (dot ? 23 : 7), y: frame.maxY + 34,
                                          width: frame.width - (dot ? 30 : 14), height: 21),
                  size: 16, color: palette.soft)
        drawLabel(map.context, in: CGRect(x: frame.minX + 7, y: frame.maxY + 57, width: frame.width - 14, height: 21),
                  size: 16, color: palette.soft)
        if tile.id == hovered {
            let cue = mapReturns ? "Roll in returns here" : "Roll in to enter"
            let width = CanvasSurface.titleWidth(cue) + 26
            let badge = CGRect(x: frame.maxX - width - 10, y: frame.maxY - 38, width: width, height: 28)
            palette.gold.setFill()
            NSBezierPath(roundedRect: badge, xRadius: 8, yRadius: 8).fill()
            drawLabel(cue, in: badge.insetBy(dx: 11, dy: 5), size: 14, color: palette.onGold, alignment: .center)
        }
    }

    private func drawLabel(_ label: String, in frame: CGRect, size: CGFloat, color: NSColor, alignment: NSTextAlignment = .left) {
        let paragraph = NSMutableParagraphStyle()
        paragraph.lineBreakMode = .byTruncatingTail
        paragraph.alignment = alignment
        (label as NSString).draw(with: frame, options: [.usesLineFragmentOrigin, .truncatesLastVisibleLine], attributes: [
            .font: Self.labelFont(size: size), .foregroundColor: color, .paragraphStyle: paragraph,
        ])
    }

    private func point(_ event: NSEvent) -> CGPoint { convert(event.locationInWindow, from: nil) }
}

func paintSchematic(_ frames: [CGRect], in area: CGRect) {
    guard area.width > 2, area.height > 2 else { return }
    let bounds = frames.reduce(CGRect.null) { $0.union($1) }
    guard !bounds.isNull, bounds.width > 0, bounds.height > 0 else { return }
    let scale = min(area.width / bounds.width, area.height / bounds.height)
    let origin = CGPoint(x: area.midX - bounds.width * scale / 2, y: area.midY - bounds.height * scale / 2)
    for frame in frames.reversed() {
        let rect = CGRect(x: origin.x + (frame.minX - bounds.minX) * scale, y: origin.y + (frame.minY - bounds.minY) * scale,
                          width: frame.width * scale, height: frame.height * scale)
        let shape = NSBezierPath(roundedRect: rect, xRadius: 3, yRadius: 3)
        NSColor.windowBackgroundColor.setFill()
        shape.fill()
        NSColor.secondaryLabelColor.withAlphaComponent(0.72).setStroke()
        shape.lineWidth = 0.8
        shape.stroke()
    }
}
