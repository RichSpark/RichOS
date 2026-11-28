import AppKit

struct CanvasTile {
    enum Kind { case workspace, group, window, coveredLabel }

    let id: UUID
    let title: String
    var frame: CGRect
    let kind: Kind
    let icon: NSImage?
}

final class CanvasPanel: NSPanel {
    var permitsKeyboardFocus = false
    override var canBecomeMain: Bool { false }
    override var canBecomeKey: Bool { permitsKeyboardFocus }
}

final class CanvasSurface: NSView {
    override var isFlipped: Bool { true }
    override var acceptsFirstResponder: Bool { true }

    var tiles: [CanvasTile] = [] { didSet { needsDisplay = true } }
    var previews: [UUID: NSImage] = [:] { didSet { needsDisplay = true } }
    var hovered: UUID? { didSet { needsDisplay = true } }
    var highlighted: Set<UUID> = [] { didSet { needsDisplay = true } }
    var title = "" { didSet { needsDisplay = true } }
    var hint = "" { didSet { needsDisplay = true } }
    var allowsSweep = false
    var editing = false
    var onPress: (() -> Void)?
    var onHover: ((CGPoint?) -> Void)?
    var onScroll: ((NSEvent, CGPoint) -> Void)?
    var onClick: ((CGPoint) -> Void)?
    var onFrame: ((CGRect, Bool) -> Void)?
    var onEscape: (() -> Void)?
    var onUndo: (() -> Void)?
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
        tiles.first { $0.kind != .group && $0.frame.contains(point) }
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

    private func resetDrag() {
        marquee = nil
        anchor = nil
        dragged = nil
        dragOffset = .zero
        if !editing { highlighted = [] }
        needsDisplay = true
    }

    override func draw(_ dirtyRect: NSRect) {
        let light = effectiveAppearance.bestMatch(from: [.aqua, .darkAqua]) == .aqua
        let background = light ? NSColor(srgbRed: 0.95, green: 0.94, blue: 0.91, alpha: 1) : NSColor(srgbRed: 0.047, green: 0.075, blue: 0.133, alpha: 1)
        let tileFill = light ? NSColor(srgbRed: 0.99, green: 0.98, blue: 0.96, alpha: 1) : NSColor(srgbRed: 0.08, green: 0.12, blue: 0.20, alpha: 1)
        let gold = light ? NSColor(srgbRed: 0.44, green: 0.34, blue: 0.08, alpha: 1) : NSColor(srgbRed: 0.85, green: 0.70, blue: 0.36, alpha: 1)
        background.setFill()
        dirtyRect.fill()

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
            if tile.kind != .group {
                tileFill.setFill()
                outline.fill()
            } else {
                let dash: [CGFloat] = [5, 4]
                outline.setLineDash(dash, count: dash.count, phase: 0)
            }
            (active ? gold : NSColor.separatorColor).setStroke()
            outline.lineWidth = active ? 2 : 1
            outline.stroke()
            if let preview = previews[tile.id], tile.kind == .window, tile.frame.width >= 160, tile.frame.height >= 100 {
                let available = tile.frame.insetBy(dx: 7, dy: 7)
                let scale = min(available.width / preview.size.width, (available.height - 23) / preview.size.height)
                let size = CGSize(width: preview.size.width * scale, height: preview.size.height * scale)
                let rect = CGRect(x: available.midX - size.width / 2, y: available.midY - size.height / 2 + 10,
                                  width: size.width, height: size.height)
                NSGraphicsContext.saveGraphicsState()
                outline.addClip()
                preview.draw(in: rect, from: .zero, operation: .sourceOver, fraction: 1, respectFlipped: true, hints: nil)
                NSGraphicsContext.restoreGraphicsState()
            } else if let icon = tile.icon, tile.frame.width >= 12, tile.frame.height >= 12 {
                let side = min(46, min(tile.frame.width - 4, tile.frame.height - 4))
                icon.draw(in: CGRect(x: tile.frame.midX - side / 2, y: tile.frame.midY - side / 2, width: side, height: side),
                          from: .zero, operation: .sourceOver, fraction: 1, respectFlipped: true, hints: nil)
            }
            if tile.frame.width >= 60, tile.frame.height >= 22 {
                drawLabel(tile.title, in: CGRect(x: tile.frame.minX + 8, y: tile.frame.minY + 3,
                                                  width: tile.frame.width - 16, height: 19), size: 14, color: .labelColor)
            }
            if editing, active, tile.kind != .coveredLabel {
                gold.setFill()
                NSBezierPath(roundedRect: CGRect(x: tile.frame.maxX - 8, y: tile.frame.maxY - 8,
                                                width: 8, height: 8), xRadius: 2, yRadius: 2).fill()
            }
        }

        if let marquee {
            let outline = NSBezierPath(rect: marquee)
            gold.withAlphaComponent(0.15).setFill()
            outline.fill()
            gold.setStroke()
            outline.lineWidth = 2
            outline.stroke()
        }
        if let dragged, dragOffset != .zero {
            let outline = NSBezierPath(roundedRect: dragged.frame.offsetBy(dx: dragOffset.dx, dy: dragOffset.dy), xRadius: 8, yRadius: 8)
            gold.withAlphaComponent(0.19).setFill()
            outline.fill()
            gold.setStroke()
            outline.lineWidth = 2
            outline.stroke()
        }
        drawLabel(title, in: CGRect(x: 20, y: 14, width: max(0, bounds.width - 40), height: 26), size: 19, color: .labelColor)
        drawLabel(hint, in: CGRect(x: 20, y: 42, width: max(0, bounds.width - 40), height: 22), size: 14, color: .secondaryLabelColor)
    }

    private func drawLabel(_ label: String, in frame: CGRect, size: CGFloat, color: NSColor) {
        let paragraph = NSMutableParagraphStyle()
        paragraph.lineBreakMode = .byTruncatingTail
        (label as NSString).draw(with: frame, options: [.truncatesLastVisibleLine], attributes: [
            .font: NSFont.systemFont(ofSize: size, weight: .medium), .foregroundColor: color, .paragraphStyle: paragraph,
        ])
    }

    private func point(_ event: NSEvent) -> CGPoint { convert(event.locationInWindow, from: nil) }
}
