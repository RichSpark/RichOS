import AppKit
import ApplicationServices
import RichDesktopCore

struct DesktopResizeDrag {
    private static let edgeBand: CGFloat = 12
    private static let outsideMargin: CGFloat = 6

    static func window(at point: CGPoint, in stack: [WindowOrderEntry]) -> WindowOrderEntry? {
        if let visible = stack.first(where: { $0.frame.contains(point) }),
           !visible.frame.insetBy(dx: edgeBand, dy: edgeBand).contains(point) {
            return visible
        }
        // Only borrow pixels over another window's interior for the
        // front window's outside border.
        return stack.first { $0.frame.insetBy(dx: -outsideMargin, dy: -outsideMargin).contains(point) }
    }

    private let leading: Bool
    private let top: Bool
    private var horizontal: Bool
    private var vertical: Bool

    init(frame: CGRect, at point: CGPoint) {
        leading = point.x < frame.midX
        top = point.y < frame.midY
        horizontal = abs(point.x - (leading ? frame.minX : frame.maxX)) <= Self.edgeBand
        vertical = abs(point.y - (top ? frame.minY : frame.maxY)) <= Self.edgeBand
    }

    mutating func frame(from original: CGRect, by delta: CGPoint, inside safe: CGRect) -> CGRect {
        // At a side or a corner the grab point sets the axes. Inside the
        // window the first movement picks an axis for the rest of the drag.
        if !horizontal && !vertical {
            horizontal = abs(delta.x) >= abs(delta.y)
            vertical = !horizontal
        }
        var result = original
        if horizontal {
            if leading {
                result.origin.x = min(original.maxX - 1, max(min(safe.minX, original.minX), original.minX + delta.x.rounded()))
                result.size.width = original.maxX - result.minX
            } else {
                result.size.width = max(1, min(max(safe.maxX, original.maxX) - original.minX, original.width + delta.x.rounded()))
            }
        }
        if vertical {
            if top {
                result.origin.y = min(original.maxY - 1, max(min(safe.minY, original.minY), original.minY + delta.y.rounded()))
                result.size.height = original.maxY - result.minY
            } else {
                result.size.height = max(1, min(max(safe.maxY, original.maxY) - original.minY, original.height + delta.y.rounded()))
            }
        }
        return result
    }

    func aligned(_ frame: CGRect, of source: WindowOrderEntry, beside stack: [WindowOrderEntry],
                 inside safe: CGRect, isCurrent: (WindowOrderEntry) -> Bool) -> CGRect {
        var result = frame
        if horizontal {
            let allowed = leading ? min(safe.minX, source.frame.minX)...(frame.maxX - 1)
                                  : (frame.minX + 1)...max(safe.maxX, source.frame.maxX)
            let edge = neighborEdge(leading ? frame.minX : frame.maxX, in: allowed, beside: stack,
                                    excluding: source.number, isCurrent: isCurrent) { neighbor in
                guard neighbor.minY < frame.maxY, neighbor.maxY > frame.minY else { return nil }
                return leading ? neighbor.maxX : neighbor.minX
            }
            if leading { result.origin.x = edge }
            result.size.width = leading ? frame.maxX - edge : edge - frame.minX
        }
        if vertical {
            let allowed = top ? min(safe.minY, source.frame.minY)...(frame.maxY - 1)
                              : (frame.minY + 1)...max(safe.maxY, source.frame.maxY)
            let edge = neighborEdge(top ? frame.minY : frame.maxY, in: allowed, beside: stack,
                                    excluding: source.number, isCurrent: isCurrent) { neighbor in
                guard neighbor.minX < frame.maxX, neighbor.maxX > frame.minX else { return nil }
                return top ? neighbor.maxY : neighbor.minY
            }
            if top { result.origin.y = edge }
            result.size.height = top ? frame.maxY - edge : edge - frame.minY
        }
        return result
    }

    private func neighborEdge(_ edge: CGFloat, in allowed: ClosedRange<CGFloat>,
                              beside stack: [WindowOrderEntry], excluding source: CGWindowID,
                              isCurrent: (WindowOrderEntry) -> Bool, candidate: (CGRect) -> CGFloat?) -> CGFloat {
        var nearest: (row: WindowOrderEntry, edge: CGFloat)?
        var distance = Self.edgeBand
        for row in stack where row.number != source {
            guard let target = candidate(row.frame), allowed.contains(target), abs(target - edge) < distance else { continue }
            nearest = (row, target)
            distance = abs(target - edge)
        }
        // If the previewed edge moved or disappeared, release at the user's
        // own position instead of jumping to another candidate.
        guard let nearest, isCurrent(nearest.row) else { return edge }
        return nearest.edge
    }
}

/// The native Desktop stays visible while a deliberate modifier drag draws
/// a selection over it. Compact tiles retain the original AX element.
@MainActor
final class DesktopGestures: NSObject {
    struct Tile {
        let window: NativeWindow
        let minimum: CGSize
        var frame: CGRect
        let display: DisplayCoordinates
        let panel: NSPanel
    }

    struct Gesture {
        let start: CGPoint
        let display: DisplayCoordinates
        let press: UInt64
        let kind: DockInput.DirectGesture
        let stack: [WindowOrderEntry]
        let numbers: [UUID: CGWindowID]
        let targets: CanvasGeometry.SweepTargets
        let resize: WindowOrderEntry?
        var resizeDrag: DesktopResizeDrag?
    }

    let input = DockInput(direct: true)
    private var displays: [DisplayCoordinates] = []
    private var gesture: Gesture?
    private var overlay: NSPanel?
    private let picture = DesktopGesturePicture()
    private var armed = false
    var ownsPointer: Bool { armed || gesture != nil }
    private(set) var tiles: [WindowIdentity: Tile] = [:]
    private var visible = false
    var onSweep: (([WindowOrderEntry], DisplayCoordinates) -> Void)?
    var onResize: ((WindowOrderEntry, CGRect, DisplayCoordinates, Bool) -> Void)?
    var onOpen: ((WindowIdentity) -> Void)?
    var onDisarm: (() -> Void)?

    override init() {
        super.init()
        input.pointer = { [weak self] in self?.receive($0) }
        input.cancel = { [weak self] _ in self?.cancel() }
        input.lost = { [weak self] in self?.cancel() }
    }

    func enable(_ enabled: Bool, showTiles: Bool) {
        let next = enabled ? NSScreen.screens.compactMap(DisplayCoordinates.init(screen:)) : []
        if displays != next {
            displays = next
            input.setDirectAreas(next.map(\.nativeSafeFrame))
            cancel()
        }
        if enabled { input.start() }
        if visible != showTiles {
            visible = showTiles
            for tile in tiles.values {
                if visible { tile.panel.orderFrontRegardless() }
                else { tile.panel.orderOut(nil) }
            }
        }
    }

    func forgetReopenedTiles() {
        guard visible, !tiles.isEmpty else { return }
        let stack = WindowAccessibility.order()
        let gone = tiles.values.filter {
            $0.window.application.isTerminated || $0.window.isCurrent(in: stack)
        }
        for tile in gone { remove(tile.window.identity) }
    }

    func add(_ window: NativeWindow, at frame: CGRect, on display: DisplayCoordinates, minimum: CGSize) {
        let frame = tileFrame(frame, in: display.nativeSafeFrame)
        let panel = NSPanel(contentRect: display.appKitRect(fromNative: frame),
                            styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        panel.isReleasedWhenClosed = false
        panel.hidesOnDeactivate = false
        panel.isMovable = false
        panel.hasShadow = true
        panel.animationBehavior = .none
        panel.collectionBehavior = [.managed, .ignoresCycle, .fullScreenNone]
        let button = NSButton(image: window.application.icon ?? NSImage(),
                              target: self, action: #selector(openTile(_:)))
        button.imageScaling = .scaleProportionallyUpOrDown
        button.isBordered = false
        button.setAccessibilityLabel("Restore " + window.displayName)
        button.toolTip = window.displayName + " · Click to restore"
        panel.title = window.displayName
        panel.contentView = button
        panel.backgroundColor = .windowBackgroundColor
        tiles[window.identity] = Tile(window: window, minimum: minimum, frame: frame, display: display, panel: panel)
        if visible { panel.orderFrontRegardless() }
    }

    func update(_ tile: Tile, to frame: CGRect) {
        var tile = tile
        let frame = tileFrame(frame, in: tile.display.nativeSafeFrame)
        tile.frame = frame
        tile.panel.setFrame(tile.display.appKitRect(fromNative: frame), display: true)
        tiles[tile.window.identity] = tile
    }

    private func tileFrame(_ frame: CGRect, in safe: CGRect) -> CGRect {
        // Keep a small target for both a pointer and a recognizable icon.
        let width = min(safe.width, max(96, frame.width))
        let height = min(safe.height, max(96, frame.height))
        return CGRect(x: max(safe.minX, min(frame.minX, safe.maxX - width)),
                      y: max(safe.minY, min(frame.minY, safe.maxY - height)), width: width, height: height)
    }

    func remove(_ identity: WindowIdentity) {
        tiles.removeValue(forKey: identity)?.panel.close()
    }

    func tile(number: CGWindowID) -> Tile? {
        tiles.values.first { $0.panel.windowNumber == Int(number) }
    }

    @objc private func openTile(_ sender: NSButton) {
        guard let tile = tiles.values.first(where: { $0.panel.contentView === sender }) else { return }
        onOpen?(tile.window.identity)
    }

    func stack(on display: DisplayCoordinates) -> [WindowOrderEntry] {
        WindowAccessibility.order().filter { row in
            row.frame.intersects(display.nativeSafeFrame) &&
                (row.process != ProcessInfo.processInfo.processIdentifier || tile(number: row.number) != nil)
        }
    }

    func cancel() {
        if armed {
            armed = false
            onDisarm?()
        }
        gesture = nil
        input.finish()
        overlay?.orderOut(nil)
        overlay = nil
    }

    func cancelIfArmed() {
        if armed { cancel() }
    }

    func arm(_ kind: DockInput.DirectGesture) -> Bool {
        cancel()
        guard input.arm(kind) else { return false }
        armed = true
        return true
    }

    private func receive(_ event: DockInput.Pointer) {
        if event.type == .leftMouseDown {
            armed = false
            onDisarm?()
            guard let kind = event.gesture, input.ready,
                  let display = displays.first(where: { $0.nativeSafeFrame.contains(event.point) }) else { return }
            let stack = stack(on: display)
            let hit = kind == .resize ? DesktopResizeDrag.window(at: event.point, in: stack) : nil
            if kind == .resize && hit == nil { cancel(); return }
            let members = stack.map { CanvasGeometry.Member(id: UUID(), frame: $0.frame, groups: []) }
            gesture = Gesture(start: event.point, display: display, press: event.press, kind: kind, stack: stack,
                              numbers: Dictionary(uniqueKeysWithValues: zip(members.map(\.id), stack.map(\.number))),
                              targets: CanvasGeometry.SweepTargets(members: members), resize: hit,
                              resizeDrag: hit.map { DesktopResizeDrag(frame: $0.frame, at: event.point) })
            return
        }
        guard let gesture, gesture.press == event.press else { return }
        let delta = CGPoint(x: event.point.x - gesture.start.x, y: event.point.y - gesture.start.y)
        let released = event.type == .leftMouseUp
        if released { cancel() }
        guard hypot(delta.x, delta.y) >= 4, input.ready else { return }
        if gesture.kind == .resize, let hit = gesture.resize, var drag = gesture.resizeDrag {
            if released, WindowAccessibility.row(hit.number) != hit { return }
            let safe = gesture.display.nativeSafeFrame
            let proposed = drag.frame(from: hit.frame, by: delta, inside: safe)
            let frame = drag.aligned(proposed, of: hit, beside: gesture.stack, inside: safe) { neighbor in
                !released || WindowAccessibility.row(neighbor.number) == neighbor
            }
            if released {
                guard frame != hit.frame else { return }
                onResize?(hit, frame, gesture.display, frame != proposed)
            } else {
                self.gesture?.resizeDrag = drag
                draw(rectangle: frame, frames: [], display: gesture.display)
            }
        } else {
            let rectangle = CGRect(origin: gesture.start, size: CGSize(width: delta.x, height: delta.y))
                .standardized.intersection(gesture.display.nativeSafeFrame)
            let selected = Set(gesture.targets.touched(by: rectangle).compactMap { gesture.numbers[$0] })
            let rows = gesture.stack.filter { selected.contains($0.number) }
            if released {
                onSweep?(rows, gesture.display)
            } else {
                draw(rectangle: rectangle, frames: rows.map(\.frame), display: gesture.display)
            }
        }
    }

    private func draw(rectangle: CGRect, frames: [CGRect], display: DisplayCoordinates) {
        let safe = display.nativeSafeFrame
        picture.rectangle = rectangle.offsetBy(dx: -safe.minX, dy: -safe.minY)
        picture.frames = frames.map { $0.offsetBy(dx: -safe.minX, dy: -safe.minY) }
        picture.needsDisplay = true
        if overlay == nil {
            let panel = NSPanel(contentRect: display.appKitSafeFrame, styleMask: [.borderless, .nonactivatingPanel],
                                backing: .buffered, defer: false)
            panel.level = .floating
            panel.isOpaque = false
            panel.backgroundColor = .clear
            panel.hasShadow = false
            panel.ignoresMouseEvents = true
            panel.animationBehavior = .none
            panel.contentView = picture
            overlay = panel
            panel.orderFrontRegardless()
        }
    }
}

private final class DesktopGesturePicture: NSView {
    var rectangle = CGRect.zero
    var frames: [CGRect] = []
    override var isFlipped: Bool { true }

    override func draw(_ dirtyRect: NSRect) {
        NSColor.clear.setFill()
        dirtyRect.fill(using: .copy)
        let color = NSColor.controlAccentColor
        for frame in frames {
            color.setStroke()
            let line = NSBezierPath(roundedRect: frame.insetBy(dx: 1, dy: 1), xRadius: 6, yRadius: 6)
            line.lineWidth = 2
            line.stroke()
        }
        color.withAlphaComponent(0.16).setFill()
        rectangle.fill()
        color.setStroke()
        NSBezierPath(rect: rectangle.insetBy(dx: 0.5, dy: 0.5)).stroke()
    }
}
