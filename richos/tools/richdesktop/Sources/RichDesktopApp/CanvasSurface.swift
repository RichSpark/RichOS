import AppKit
import Carbon
import QuartzCore
import RichDesktopCore

struct CanvasTile {
    enum Kind { case workspace, group, window, coveredLabel }

    let id: UUID
    let title: String
    var frame: CGRect
    let kind: Kind
    let icon: NSImage?
    var coveringApp: String?
    var map: CanvasMapTile?
    var memberCount: Int? = nil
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
    var progress: String? = nil

    var isPreview: Bool { label == "Preview" }
    var isOpening: Bool { progress != nil }
    var needsAttention: Bool { label == "Needs you" || label == "Original unavailable" || label == "Opened in App" }
}

final class CanvasPanel: NSPanel {
    var permitsKeyboardFocus = false
    override var canBecomeMain: Bool { false }
    override var canBecomeKey: Bool { permitsKeyboardFocus }

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        selectTextForKeyEquivalent(event) || super.performKeyEquivalent(with: event)
    }
}

/// A direct sweep has one destination. Approach it while the apps respond,
/// then use the last few frames to land on their verified bounds.
enum SweepMotion {
    static func progress(elapsed: TimeInterval) -> CGFloat {
        // Keep the quick opening. If placement is slow, spend the last
        // eighth of the motion more gradually, matching speed at the join.
        let t = max(0, elapsed) / 0.21
        if t <= 1 { return 1 - pow(1 + t, -3) }
        return 1 - 1 / (8 + 12 * (t - 1))
    }
}

final class CanvasSurface: NSView {
    override var isFlipped: Bool { true }
    override var acceptsFirstResponder: Bool { true }

    static func titleWidth(_ label: String) -> CGFloat {
        ceil((label as NSString).size(withAttributes: [.font: labelFont(size: 14)]).width)
    }

    private static func labelFont(size: CGFloat) -> NSFont {
        DesktopFonts.text(size, weight: .medium)
    }

    // AX asks for a hit, then reads its role, frame and actions in separate
    // calls. Keep the same elements alive for the displayed canvas.
    private struct TileKey: Hashable {
        let id: UUID
        let kind: CanvasTile.Kind
    }
    private var accessibleTiles: [TileKey: [CanvasAccessibilityButton]] = [:]
    private var accessibleBounds: CGRect?
    var tiles: [CanvasTile] = [] { didSet { accessibleTiles.removeAll(); needsDisplay = true } }
    var places: [UUID: CanvasPlace] = [:] { didSet { accessibleTiles.removeAll(); updateSpinner(); needsDisplay = true } }
    var pointerNotice: (CGPoint, String)? { didSet { updateSpinner(); needsDisplay = true } }
    var hovered: UUID? { didSet { needsDisplay = true } }
    var highlighted: Set<UUID> = [] { didSet { needsDisplay = true } }
    var title = "" { didSet { needsDisplay = true } }
    var hint = "" { didSet { needsDisplay = true } }
    var allowsSweep = false
    var editing = false
    var arrangeGroups: [UUID: [UUID]] = [:]
    var showsChrome = true { didSet { needsDisplay = true } }
    var controlsInset: CGFloat = 0 { didSet { if oldValue != controlsInset { needsDisplay = true } } }
    var wheelHintFrame: CGRect? { didSet { if oldValue != wheelHintFrame { needsDisplay = true } } }
    var isMap = false { didSet { needsDisplay = true } }
    var mapReturns = false { didSet { needsDisplay = true } }
    var onToggle: ((UUID) -> Bool)?
    // Keep native member geometry for navigation, without painting a second
    // window behind a document that can move, resize or become translucent.
    var liveIDs = Set<UUID>() { didSet { if oldValue != liveIDs { needsDisplay = true } } }
    var linkedBounds: [CGRect] = [] { didSet { needsDisplay = true } }
    var sweepCaption = "" { didSet { if oldValue != sweepCaption { needsDisplay = true } } }
    var onPress: (() -> Bool)?
    var onHover: ((CGPoint?) -> Void)?
    var onScroll: ((NSEvent, CGPoint) -> Void)?
    var onClick: ((CGPoint) -> Void)?
    var onFrame: ((CGRect, Bool) -> Void)?
    var onEscape: (() -> Void)?
    var isStepOutKey: ((NSEvent) -> Bool)?
    var isChoosingWindows: (() -> Bool)?
    var onUndo: (() -> Void)?
    var onKeyboardSelection: (([UUID]) -> Void)?
    var onPrimaryKey: (() -> Bool)?
    var onPlaceAction: ((UUID, String) -> Void)?
    var afterPaint: (() -> Void)?
    var onEditDrag: ((CanvasTile, CGPoint, CGPoint, Bool) -> Void)?

    private var hoverArea: NSTrackingArea?
    private var spinnerTimer: Timer?
    private var noticeTimer: Timer?
    private var notice: String?
    private var anchor: CGPoint?
    private var marquee: CGRect?
    private var dragged: CanvasTile?
    private var dragOffset: CGVector = .zero
    private var dragMembers: Set<UUID> = []
    private var resizing = false
    private var frameInterval: TimeInterval = 1.0 / 60
    private var transitionStart: TimeInterval = 0
    private var transitionFrom: [UUID: CGRect] = [:]
    private var transitionTo: [UUID: CGRect] = [:]
    private var transitionTimer: Timer?
    private var transitionDuration: TimeInterval = 0
    private var awaitingSweep = false
    private var sweepReveal: SweepReveal?
    private var retainOutlineUntil: TimeInterval = 0
    private var landed: Set<UUID> = []
    private var keyboardIndex = -1
    private var keyboardSelected: Set<UUID> = []
    private var keyboardTarget: UUID?

    func showNotice(_ message: String, for duration: TimeInterval = 4) {
        clearNotice()
        notice = message
        needsDisplay = true
        noticeTimer = Timer.scheduledTimer(withTimeInterval: duration, repeats: false) { [weak self] _ in
            Task { @MainActor in self?.clearNotice() }
        }
    }

    func clearNotice() {
        noticeTimer?.invalidate()
        noticeTimer = nil
        if notice != nil { needsDisplay = true }
        notice = nil
    }

    func resetKeyboardSelection() {
        keyboardSelected = []
        keyboardIndex = -1
        keyboardTarget = nil
    }

    @discardableResult
    func project(from: [UUID: CGRect], to destinations: [UUID: CGRect],
                 waitingForSweep: Bool = false, duration: TimeInterval = 0.44) -> TimeInterval {
        let moving = from.filter { id, frame in destinations[id].map { $0 != frame } == true }
        guard !moving.isEmpty else { return 0 }
        tiles = tiles.map { tile in
            guard tile.kind == .window, let frame = destinations[tile.id] else { return tile }
            var placed = tile
            placed.frame = frame
            return placed
        }
        transition(from: moving, to: destinations, duration: duration)
        if waitingForSweep && transitionDuration > 0 {
            awaitingSweep = true
            // Bound redraws even if an app stops answering.
            retainOutlineUntil = transitionStart + 2.5
        }
        return transitionStart + transitionDuration
    }

    /// Keep drawing during keyboard transfer. Nothing here gates the reveal.
    func finishSweep(to frames: [UUID: CGRect], reveal: SweepReveal?) -> Bool {
        guard awaitingSweep else { return false }
        let elapsed = ProcessInfo.processInfo.systemUptime - transitionStart
        var starts: [UUID: CGRect] = [:]
        for id in transitionFrom.keys { starts[id] = transitionFrame(id, elapsed: elapsed) }
        if let reveal, reveal.frame == window?.frame, !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion,
           !NSWorkspace.shared.accessibilityDisplayShouldReduceTransparency,
           let openings = SweepOpening.plan(from: starts, to: frames, in: bounds) {
            // The canvas and the click-through edges run together. The native
            // windows become visible through the moving edges at handoff.
            project(from: starts, to: frames, duration: SweepReveal.duration)
            sweepReveal = reveal
            reveal.play(openings, palette: DesktopDesign(effectiveAppearance))
            return reveal.isVisible
        } else {
            project(from: starts, to: transitionTo.merging(frames) { _, actual in actual },
                    duration: 2 * frameInterval)
            return false
        }
    }

    private func transitionFrame(_ id: UUID, elapsed: TimeInterval) -> CGRect? {
        guard let start = transitionFrom[id], let end = transitionTo[id] else { return nil }
        let fraction = transitionDuration <= 0 ? 1 : CGFloat(min(1, elapsed / transitionDuration))
        let ease = awaitingSweep ? SweepMotion.progress(elapsed: elapsed) : 1 - pow(1 - fraction, 3)
        return CGRect(x: start.minX + (end.minX - start.minX) * ease,
                      y: start.minY + (end.minY - start.minY) * ease,
                      width: start.width + (end.width - start.width) * ease,
                      height: start.height + (end.height - start.height) * ease)
    }

    /// Submit the first changed picture before unrelated menu and source
    /// work. Later samples coalesce normally with the display refresh.
    func presentFirstFrame(_ completion: @escaping () -> Void) {
        afterPaint = completion
        needsDisplay = true
        displayIfNeeded()
        window?.displayIfNeeded()
        CATransaction.flush()
    }

    func transition(from: [UUID: CGRect], to: [UUID: CGRect], duration: TimeInterval) {
        stopTransition()
        guard !from.isEmpty else { return }
        let reduced = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        transitionFrom = from
        transitionTo = to
        frameInterval = 1 / Double(max(1, window?.screen?.maximumFramesPerSecond ?? 60))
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
        sweepReveal?.orderOut(nil)
        sweepReveal = nil
        awaitingSweep = false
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
        if let group = tiles.first(where: { $0.kind == .group && groupLabelFrame(for: $0).contains(point) }) {
            return group
        }
        return tiles.first {
            if $0.kind == .window && liveIDs.contains($0.id) { return false }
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

    private func groupLabelFrame(for tile: CanvasTile) -> CGRect {
        let count = tile.memberCount.map { "\($0) windows" } ?? ""
        let width = min(310, Self.titleWidth(tile.title) + Self.titleWidth(count) + 32)
        return CGRect(x: tile.frame.minX, y: max(46, tile.frame.minY - 28), width: width, height: 27)
    }

    override func mouseMoved(with event: NSEvent) { onHover?(point(event)) }
    override func mouseEntered(with event: NSEvent) { onHover?(point(event)) }
    override func mouseExited(with event: NSEvent) { onHover?(nil) }

    override func mouseDown(with event: NSEvent) {
        NSApp.preventWindowOrdering()
        guard onPress?() == true else { resetDrag(); return }
        anchor = point(event)
        if editing, let anchor, let tile = tile(at: anchor) {
            dragged = tile
            resizing = isResizeHandle(tile, at: anchor)
        }
    }

    override func mouseDragged(with event: NSEvent) {
        guard let anchor else { return }
        let current = point(event)
        if let dragged {
            if hypot(current.x - anchor.x, current.y - anchor.y) >= 4 {
                if dragMembers.isEmpty {
                    if resizing || !highlighted.contains(dragged.id) {
                        highlighted = unitMembers(dragged)
                    }
                    dragMembers = highlighted.union(highlighted.flatMap { arrangeGroups[$0] ?? [] })
                }
                dragOffset = CGVector(dx: current.x - anchor.x, dy: current.y - anchor.y)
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

    private func unitMembers(_ tile: CanvasTile) -> Set<UUID> {
        guard let members = arrangeGroups[tile.id], members.contains(tile.id) else { return [tile.id] }
        return Set(members)
    }

    private func unitFrame(_ tile: CanvasTile) -> CGRect {
        let members = unitMembers(tile)
        guard members.count > 1 else { return tile.frame }
        return CanvasGeometry.enclosingFrame(tiles.filter { members.contains($0.id) }.map(\.frame))
    }

    private func showsHandle(_ tile: CanvasTile) -> Bool {
        guard editing, tile.kind != .coveredLabel, highlighted.contains(tile.id) || hovered == tile.id else { return false }
        let unit = unitFrame(tile)
        return tile.frame.maxX == unit.maxX && tile.frame.maxY == unit.maxY
    }

    func isResizeHandle(_ tile: CanvasTile, at point: CGPoint) -> Bool {
        showsHandle(tile) &&
        CGRect(x: tile.frame.maxX - 10, y: tile.frame.maxY - 10, width: 20, height: 20).contains(point)
    }

    func arrangedSize(of tile: CanvasTile, from start: CGPoint, to end: CGPoint) -> CGSize {
        scaled(tile.frame, dragging: tile, by: CGVector(dx: end.x - start.x, dy: end.y - start.y)).size
    }

    private func scaled(_ frame: CGRect, dragging tile: CanvasTile, by delta: CGVector) -> CGRect {
        CanvasGeometry.scaled(frame, in: unitFrame(tile), by: delta,
                              minimumScale: 24 / min(tile.frame.width, tile.frame.height))
    }

    private func drawnTile(_ original: CanvasTile) -> CanvasTile {
        guard dragOffset != .zero, dragMembers.contains(original.id) else { return original }
        var tile = original
        if resizing, let dragged {
            tile.frame = scaled(original.frame, dragging: dragged, by: dragOffset)
        } else {
            tile.frame = tile.frame.offsetBy(dx: dragOffset.dx, dy: dragOffset.dy)
        }
        return tile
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
        let didResize = resizing
        resetDrag()
        if let edit, didDrag { onEditDrag?(edit, anchor, end, didResize) }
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
        } else if editing || isChoosingWindows?() == true ||
                    NSApp.currentEvent.map({ $0.type != .keyDown || isStepOutKey?($0) == true }) != false {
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
        let key = Int(event.keyCode)
        let choosingWindows = isChoosingWindows?() == true
        if choosingWindows && key == kVK_Return, onPrimaryKey?() == true { return }
        if (key == kVK_Escape && (anchor != nil || editing || choosingWindows)) || isStepOutKey?(event) == true {
            cancelOperation(nil)
            return
        }
        if key == kVK_Return, onPrimaryKey?() == true { return }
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
            if onToggle?(id) == true { return }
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
        for (action, frame) in placeButtons(in: tile.frame, place: place) where frame.contains(point) {
            return (tile.id, action)
        }
        return nil
    }

    private func placeButtons(in frame: CGRect, place: CanvasPlace) -> [(String, CGRect)] {
        guard frame.width >= 152, frame.height >= 124, !place.actions.isEmpty else { return [] }
        let height: CGFloat = place.isPreview ? 40 : 34
        let gap: CGFloat = 8
        let available = frame.width - 20
        let widths = place.actions.map { min(available, Self.titleWidth($0) + 28) }
        var rows: [Range<Int>] = []
        var start = 0
        var rowWidth: CGFloat = 0
        for (index, width) in widths.enumerated() {
            if rowWidth > 0, rowWidth + gap + width > available {
                rows.append(start..<index)
                start = index
                rowWidth = 0
            }
            rowWidth += rowWidth == 0 ? width : gap + width
        }
        rows.append(start..<widths.count)
        let totalHeight = CGFloat(rows.count) * height + CGFloat(rows.count - 1) * gap
        let y = place.isPreview ? frame.midY - height / 2
            : min(frame.maxY - totalHeight - 10, frame.midY + (frame.height >= 180 ? 30 : 20))
        return rows.enumerated().flatMap { index, row in
            let width = widths[row].reduce(0, +) + CGFloat(row.count - 1) * gap
            var x = frame.midX - width / 2
            return row.map { button in
                let rect = CGRect(x: x, y: y + CGFloat(index) * (height + gap), width: widths[button], height: height)
                x += widths[button] + gap
                return (place.actions[button], rect)
            }
        }
    }

    override func accessibilityChildren() -> [Any]? {
        var children = super.accessibilityChildren() ?? []
        let covered = Set(tiles.filter { $0.kind == .coveredLabel }.map(\.id))
        for tile in tiles {
            if tile.kind == .window && covered.contains(tile.id) && places[tile.id] == nil { continue }
            children.append(contentsOf: accessibleControls(for: tile))
        }
        return children
    }

    // The canvas draws its own tiles. Expose the same frontmost tile
    // under the pointer to accessibility clients, including its actions.
    // Real controls in the toolbar and chooser retain their native hit test.
    override func accessibilityHitTest(_ point: NSPoint) -> Any? {
        guard let window else { return super.accessibilityHitTest(point) }
        let local = convert(window.convertPoint(fromScreen: point), from: nil)
        guard bounds.contains(local), !subviews.contains(where: { !$0.isHidden && $0.frame.contains(local) }),
              let tile = tile(at: local) else { return super.accessibilityHitTest(point) }
        let controls = accessibleControls(for: tile)
        return controls.reversed().first { $0.accessibilityFrame().contains(point) } ?? controls.first
    }

    private func accessibleControls(for tile: CanvasTile) -> [CanvasAccessibilityButton] {
        let screen = window?.convertToScreen(convert(bounds, to: nil))
        if screen != accessibleBounds {
            accessibleTiles.removeAll()
            accessibleBounds = screen
        }
        let key = TileKey(id: tile.id, kind: tile.kind)
        if let existing = accessibleTiles[key] { return existing }
        let place = places[tile.id]
        let name = [tile.title, place?.label ?? tile.map?.subtitle, place?.progress]
            .compactMap { $0 }.joined(separator: ", ")
        let frame = tile.kind == .group ? groupLabelFrame(for: tile) : tile.frame
        var items = [accessibleButton(name, frame: frame) { [weak self] in
            self?.onKeyboardSelection?([tile.id])
        }]
        if tile.kind == .window, let place {
            for (action, frame) in placeButtons(in: tile.frame, place: place) {
                items.append(accessibleButton(action + " · " + tile.title, frame: frame) { [weak self] in
                    self?.onPlaceAction?(tile.id, action)
                })
            }
        }
        accessibleTiles[key] = items
        return items
    }

    private func accessibleButton(_ name: String, frame: CGRect, press: @escaping () -> Void) -> CanvasAccessibilityButton {
        let item = CanvasAccessibilityButton()
        item.setAccessibilityRole(.button)
        item.setAccessibilityLabel(name)
        item.setAccessibilityParent(self)
        item.setAccessibilityFrame(window?.convertToScreen(convert(frame, to: nil)) ?? .zero)
        item.press = press
        return item
    }

    private func resetDrag() {
        marquee = nil
        sweepCaption = ""
        anchor = nil
        dragged = nil
        dragOffset = .zero
        dragMembers = []
        resizing = false
        if !editing { highlighted = [] }
        needsDisplay = true
    }

    override func draw(_ dirtyRect: NSRect) {
        defer {
            let finish = afterPaint
            afterPaint = nil
            finish?()
        }
        let palette = DesktopDesign(effectiveAppearance)
        let tileFill = palette.card
        let gold = palette.goldText
        drawGround(in: dirtyRect, palette: palette)
        if isMap {
            for tile in tiles { drawMapTile(tile, palette: palette) }
            if let notice { drawNotice(notice, palette: palette) }
            return
        }

        let covered = Set(tiles.lazy.filter { $0.kind == .coveredLabel }.map(\.id))
        for bounds in linkedBounds {
            let path = NSBezierPath(roundedRect: bounds.insetBy(dx: -4, dy: -4), xRadius: 11, yRadius: 11)
            NSColor.controlAccentColor.withAlphaComponent(0.16).setFill()
            path.fill()
            NSColor.controlAccentColor.setStroke()
            path.lineWidth = 2
            path.stroke()
        }
        for original in tiles.reversed() where !liveIDs.contains(original.id) {
            var tile = drawnTile(original)
            if tile.kind == .window, !transitionFrom.isEmpty {
                // Draw the next refresh even for a synchronous mouse-up paint.
                let elapsed = max(frameInterval, ProcessInfo.processInfo.systemUptime - transitionStart)
                tile.frame = transitionFrame(tile.id, elapsed: elapsed) ?? tile.frame
            }
            let outline = NSBezierPath(roundedRect: tile.frame, xRadius: 8, yRadius: 8)
            let active = tile.id == hovered || highlighted.contains(tile.id) || landed.contains(tile.id)
                || keyboardTarget == tile.id || keyboardSelected.contains(tile.id)
            if let place = places[tile.id], tile.kind == .window {
                drawPlace(place, tile: tile, palette: palette, selected: active)
                continue
            }
            if tile.kind != .group {
                tileFill.setFill()
                outline.fill()
            } else if !active {
                let dash: [CGFloat] = [5, 4]
                outline.setLineDash(dash, count: dash.count, phase: 0)
            }
            (active ? gold : palette.control).setStroke()
            outline.lineWidth = active ? 2 : 1
            outline.stroke()
            if tile.kind == .coveredLabel, let icon = tile.icon {
                icon.draw(in: CGRect(x: tile.frame.minX + 6, y: tile.frame.midY - 7, width: 14, height: 14),
                          from: .zero, operation: .sourceOver, fraction: 1, respectFlipped: true, hints: nil)
            } else if let icon = tile.icon, tile.frame.width >= 12, tile.frame.height >= 12 {
                let side = min(46, tile.frame.width - 6, tile.frame.height - 6)
                let center = tile.frame.height > 62 && tile.frame.width > 60 ? tile.frame.midY - 9 : tile.frame.midY
                icon.draw(in: CGRect(x: tile.frame.midX - side / 2, y: center - side / 2, width: side, height: side),
                          from: .zero, operation: .sourceOver, fraction: 1, respectFlipped: true, hints: nil)
            }
            if tile.kind != .group, tile.frame.width >= 60, tile.frame.height >= 22,
               tile.kind != .window || !covered.contains(tile.id) {
                var frame = CanvasGeometry.titleFrame(in: tile.frame)
                var label = tile.title
                if tile.kind == .coveredLabel {
                    if let app = tile.coveringApp { label += " behind \(app)" }
                    if let place = places[tile.id] { label += " · " + place.label }
                    if tile.icon != nil {
                        frame.origin.x += 18
                        frame.size.width -= 18
                    }
                } else if let place = places[tile.id] {
                    label += " · " + place.label
                }
                let centered = tile.kind == .window && places[tile.id] == nil
                if centered { frame = Self.iconTitleFrame(in: tile.frame) }
                drawLabel(label, in: frame, size: 14, color: palette.ink, alignment: centered ? .center : .left)
            }
            if showsHandle(original) {
                palette.gold.setFill()
                NSBezierPath(roundedRect: CGRect(x: tile.frame.maxX - 8, y: tile.frame.maxY - 8,
                                                width: 16, height: 16), xRadius: 4, yRadius: 4).fill()
            }
        }

        for original in tiles.reversed() where original.kind == .group {
            let tile = drawnTile(original)
            let frame = groupLabelFrame(for: tile)
            let outline = NSBezierPath(roundedRect: frame, xRadius: 7, yRadius: 7)
            let active = highlighted.contains(tile.id) || hovered == tile.id
            palette.ground.setFill()
            outline.fill()
            (active ? gold : palette.control).setStroke()
            outline.stroke()
            var title = tile.title
            if let count = tile.memberCount { title += "  \(count) windows" }
            drawLabel(title, in: frame.insetBy(dx: 8, dy: 5), size: 14, color: palette.ink)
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
            let caption = sweepCaption.isEmpty ? "No windows selected" : sweepCaption
            let width = min(bounds.width - 16, ceil((caption as NSString).size(withAttributes: [
                .font: Self.labelFont(size: 16)
            ]).width) + 22)
            let badge = CGRect(x: max(6, min(bounds.maxX - width - 8, marquee.minX)),
                               y: max(49, marquee.minY - 36), width: width, height: 31)
            palette.gold.setFill()
            NSBezierPath(roundedRect: badge, xRadius: 7, yRadius: 7).fill()
            drawLabel(caption, in: badge.insetBy(dx: 10, dy: 5), size: 16, color: palette.onGold)
        }
        if let (point, notice) = pointerNotice {
            let width = Self.titleWidth(notice) + 48
            let frame = CGRect(x: min(max(8, point.x + 14), bounds.width - width - 8),
                               y: min(max(50, point.y + 16), bounds.height - 44), width: width, height: 36)
            drawPill(notice, frame: frame, palette: palette, highlighted: true, spinner: true)
        }
        let defaults = ["Drag across windows to focus", "In This View"]
        if showsChrome, marquee == nil {
            if let notice { drawNotice(notice, palette: palette) }
            else if !hint.isEmpty, !defaults.contains(hint) { drawNotice(hint, palette: palette) }
        }
    }

    private func drawNotice(_ message: String, palette: DesktopDesign) {
        let width = min(bounds.width - 20,
                        ceil((message as NSString).size(withAttributes: [.font: DesktopFonts.text(16)]).width) + 32)
        var rect = CGRect(x: bounds.midX - width / 2,
                          y: max(48, bounds.maxY - 65 - controlsInset), width: width, height: 41)
        if let wheelHintFrame, rect.intersects(wheelHintFrame.insetBy(dx: -8, dy: -8)) {
            rect.origin.y = max(48, wheelHintFrame.minY - rect.height - 8)
        }
        let path = NSBezierPath(roundedRect: rect, xRadius: 10, yRadius: 10)
        palette.card.setFill()
        path.fill()
        palette.control.setStroke()
        path.stroke()
        drawLabel(message, in: rect.insetBy(dx: 15, dy: 11), size: 16, color: palette.ink)
    }

    private func drawPlace(_ place: CanvasPlace, tile: CanvasTile, palette: DesktopDesign, selected: Bool) {
        let frame = tile.frame
        let border = NSBezierPath(roundedRect: frame.insetBy(dx: 0.8, dy: 0.8), xRadius: 9, yRadius: 9)
        let actions = placeButtons(in: frame, place: place)
        palette.card.setFill()
        border.fill()
        if place.isPreview {
            drawPlaceIcon(tile.icon, at: CGPoint(x: frame.midX, y: frame.midY - 40), width: min(42, frame.width - 8))
            palette.veil.setFill()
            border.fill()
            if frame.height >= 34 {
                drawWindowTag(tile, palette: palette, badge: "Preview")
            }
            if frame.height >= 112 {
                if place.actions.isEmpty {
                    let width = min(frame.width - 12, Self.titleWidth(place.detail) + 44)
                    let pill = CGRect(x: frame.midX - width / 2, y: frame.midY - 20, width: width, height: 40)
                    drawPill(place.detail, frame: pill, palette: palette, highlighted: false, spinner: false)
                }
            }
        } else {
            let bottom = actions.first?.1.minY ?? min(frame.maxY - 6, frame.midY + 53)
            let expanded = frame.width >= 152 && frame.height >= 124
            let roomForDetail = expanded && bottom - frame.minY >= 107 && (!place.isOpening || frame.height >= 174)
            let size = min(roomForDetail ? 44 : 32, frame.width - 8, frame.height - 38)
            let titleY = roomForDetail ? max(frame.minY + size + 10, bottom - 73)
                : max(frame.minY + size + 4, bottom - 44)
            if size >= 10 {
                drawPlaceIcon(tile.icon, at: CGPoint(x: frame.midX, y: titleY - size / 2 - 5), width: size)
            }
            if frame.width >= 56 && frame.height >= 46 {
                let titleRect = CGRect(x: frame.minX + 6, y: titleY, width: frame.width - 12, height: 26)
                let stateRect = CGRect(x: titleRect.minX, y: titleY + (roomForDetail ? 27 : 18),
                                       width: titleRect.width, height: 19)
                drawLabel(tile.title, in: titleRect, size: roomForDetail ? 20 : 14, color: palette.ink,
                          alignment: .center, serif: roomForDetail)
                let state = place.isOpening && !roomForDetail ? "Opening" : place.label
                drawLabel(state, in: stateRect, size: roomForDetail ? 15 : 13,
                          color: place.needsAttention && place.label != "Opened in App" ? palette.attention : palette.ink,
                          alignment: .center)
                if roomForDetail {
                    let detailRect = CGRect(x: frame.minX + 10, y: titleY + 47, width: frame.width - 20, height: 38)
                    drawLabel(place.detail, in: detailRect, size: 14, color: palette.soft, alignment: .center)
                }
                if let progress = place.progress, roomForDetail {
                    let width = min(frame.width - 20, Self.titleWidth(progress) + 23)
                    let y = min(frame.maxY - 22, titleY + 84)
                    let x = frame.midX - width / 2
                    drawSpinner(at: CGPoint(x: x + 6, y: y + 9), palette: palette)
                    let line = CGRect(x: x + 19, y: y, width: width - 19, height: 19)
                    drawLabel(progress, in: line, size: 14, color: palette.ink)
                }
            }
        }
        let color = place.needsAttention && place.label != "Opened in App" ? palette.attention : palette.place
        (selected ? palette.goldText : color).setStroke()
        let dash: [CGFloat] = [5, 4]
        if !selected { border.setLineDash(dash, count: dash.count, phase: 0) }
        border.lineWidth = selected ? 2.5 : 1.5
        border.stroke()
        for (index, button) in actions.enumerated() {
            let path = NSBezierPath(roundedRect: button.1, xRadius: 8, yRadius: 8)
            (index == 0 ? palette.gold : palette.ground).setFill()
            path.fill()
            (index == 0 ? palette.gold : palette.control).setStroke()
            path.stroke()
            drawLabel(button.0, in: button.1.insetBy(dx: 6, dy: (button.1.height - 18) / 2),
                      size: 14, color: index == 0 ? palette.onGold : palette.ink, alignment: .center)
        }
    }

    private func drawPlaceIcon(_ icon: NSImage?, at center: CGPoint, width: CGFloat) {
        guard width > 0 else { return }
        icon?.draw(in: CGRect(x: center.x - width / 2, y: center.y - width / 2, width: width, height: width),
                   from: .zero, operation: .sourceOver, fraction: 1, respectFlipped: true, hints: nil)
    }

    private func drawPill(_ text: String, frame: CGRect, palette: DesktopDesign, highlighted: Bool, spinner: Bool) {
        guard frame.width >= 20 else { return }
        let path = NSBezierPath(roundedRect: frame, xRadius: frame.height / 2, yRadius: frame.height / 2)
        palette.card.setFill()
        path.fill()
        (highlighted ? palette.goldText : palette.control).setStroke()
        path.lineWidth = highlighted ? 1.5 : 1
        path.stroke()
        if spinner { drawSpinner(at: CGPoint(x: frame.minX + 18, y: frame.midY), palette: palette) }
        let inset: CGFloat = spinner ? 33 : 9
        drawLabel(text, in: CGRect(x: frame.minX + inset, y: frame.midY - 9, width: frame.width - inset - 8, height: 19),
                  size: 14, color: palette.ink, alignment: spinner ? .left : .center)
    }

    private func drawSpinner(at point: CGPoint, palette: DesktopDesign) {
        let reduced = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        let spin = reduced ? 0 : ProcessInfo.processInfo.systemUptime.truncatingRemainder(dividingBy: 0.8) * 450
        let arc = NSBezierPath()
        arc.appendArc(withCenter: point, radius: 5.5, startAngle: spin, endAngle: spin + (reduced ? 360 : 270))
        arc.lineWidth = 2
        palette.goldText.setStroke()
        arc.stroke()
    }

    private func updateSpinner() {
        let animates = !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion &&
            (pointerNotice != nil || places.values.contains { $0.isOpening })
        if !animates {
            spinnerTimer?.invalidate()
            spinnerTimer = nil
        } else if spinnerTimer == nil {
            spinnerTimer = Timer.scheduledTimer(withTimeInterval: 1.0 / 30, repeats: true) { [weak self] _ in
                Task { @MainActor in self?.needsDisplay = true }
            }
        }
    }

    static func iconTitleFrame(in frame: CGRect) -> CGRect {
        CGRect(x: frame.minX + 4, y: min(frame.midY + 21, frame.maxY - 19),
               width: frame.width - 8, height: 18)
    }

    static func iconTitleFootprint(for tile: CanvasTile, titleWidth: CGFloat) -> CGRect {
        let line = iconTitleFrame(in: tile.frame)
        let width = min(line.width, titleWidth)
        return CGRect(x: line.midX - width / 2, y: line.minY, width: width, height: line.height)
    }

    static func windowTagFrame(for tile: CanvasTile, badgeWidth: CGFloat = 0) -> CGRect {
        let width = min(tile.frame.width, titleWidth(tile.title) + 38 + badgeWidth)
        return CGRect(x: tile.frame.minX, y: tile.frame.minY, width: width, height: 31)
    }

    private func drawWindowTag(_ tile: CanvasTile, palette: DesktopDesign, badge: String? = nil) {
        let badgeWidth = badge.map { Self.titleWidth($0) + 19 } ?? 0
        let frame = Self.windowTagFrame(for: tile, badgeWidth: badgeWidth)
        guard frame.width >= 62 else { return }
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
        if let badge, frame.width >= badgeWidth + 45 {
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
        let font = DesktopFonts.title(21)
        let style = NSMutableParagraphStyle()
        style.lineBreakMode = .byTruncatingTail
        title.draw(in: CGRect(x: frame.minX + 7, y: frame.maxY + 6, width: frame.width - 14, height: 28),
                   withAttributes: [.font: font, .foregroundColor: palette.ink, .paragraphStyle: style,
                                    .underlineStyle: active ? NSUnderlineStyle.single.rawValue : 0])
        let dot = map.display == nil
        if dot {
            (map.open ? palette.good : palette.control).setFill()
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

    private func drawLabel(_ label: String, in frame: CGRect, size: CGFloat, color: NSColor, alignment: NSTextAlignment = .left, serif: Bool = false) {
        let paragraph = NSMutableParagraphStyle()
        paragraph.lineBreakMode = .byTruncatingTail
        paragraph.alignment = alignment
        (label as NSString).draw(with: frame, options: [.usesLineFragmentOrigin, .truncatesLastVisibleLine], attributes: [
            .font: serif ? DesktopFonts.title(size) : Self.labelFont(size: size),
            .foregroundColor: color, .paragraphStyle: paragraph,
        ])
    }

    private func point(_ event: NSEvent) -> CGPoint { convert(event.locationInWindow, from: nil) }
}

private final class CanvasAccessibilityButton: NSAccessibilityElement {
    var press: (() -> Void)?

    override func accessibilityPerformPress() -> Bool {
        guard let press else { return false }
        press()
        return true
    }
}
