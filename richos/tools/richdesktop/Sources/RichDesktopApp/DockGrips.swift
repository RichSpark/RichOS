import AppKit
import RichDesktopCore

/// Small ordinary-level input windows. Each one sits immediately above the
/// front member, so a newly covering document keeps its native clicks and scrolls.
@MainActor
final class DockGrips {
    struct Target: Equatable {
        let group: UUID
        let frame: CGRect
        let anchor: Int
        let seam: DockLayout.Seam?
        let count: Int
    }

    var action: ((Target, NSEvent) -> Void)?
    var cancel: (() -> Void)?
    private var panels: [Panel] = []
    private var targets: [Target] = []
    var windowNumbers: Set<CGWindowID> { Set(panels.compactMap { CGWindowID(exactly: $0.windowNumber) }) }

    private final class Panel: NSPanel {
        override var canBecomeKey: Bool { true }
        override var canBecomeMain: Bool { false }
    }

    private final class Grip: NSView {
        let target: Target
        weak var owner: DockGrips?
        private var tracking: NSTrackingArea?
        private var hot = false { didSet { needsDisplay = true } }

        init(_ target: Target, owner: DockGrips) {
            self.target = target
            self.owner = owner
            super.init(frame: CGRect(origin: .zero, size: target.frame.size))
            let name = target.seam.map { $0.horizontalMove ? "Adjust widths" : "Adjust heights" }
                ?? (target.count == 2 ? "Move both" : "Move all \(target.count)")
            toolTip = name
            setAccessibilityElement(true)
            setAccessibilityLabel(name)
            setAccessibilityRole(target.seam == nil ? .button : .splitter)
            setAccessibilityHelp(target.seam == nil ? "Drag to move the group. Click to bring it forward. Double-click to fill." :
                "Drag the shared edge to resize the windows.")
        }

        required init?(coder: NSCoder) { fatalError("Programmatic view") }
        override var acceptsFirstResponder: Bool { true }
        override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
        override func updateTrackingAreas() {
            super.updateTrackingAreas()
            if let tracking { removeTrackingArea(tracking) }
            let area = NSTrackingArea(rect: bounds, options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect],
                                      owner: self, userInfo: nil)
            addTrackingArea(area)
            tracking = area
        }
        override func mouseEntered(with event: NSEvent) { hot = true }
        override func mouseExited(with event: NSEvent) { hot = false }
        override func resetCursorRects() {
            let cursor = target.seam.map { $0.horizontalMove ? NSCursor.resizeLeftRight : .resizeUpDown } ?? .openHand
            addCursorRect(bounds, cursor: cursor)
        }
        override func mouseDown(with event: NSEvent) {
            window?.makeKey()
            window?.makeFirstResponder(self)
            owner?.action?(target, event)
        }
        override func mouseDragged(with event: NSEvent) { owner?.action?(target, event) }
        override func mouseUp(with event: NSEvent) { owner?.action?(target, event) }
        override func cancelOperation(_ sender: Any?) { owner?.cancel?() }
        override func keyDown(with event: NSEvent) {
            if event.keyCode == 53 { owner?.cancel?() } else { super.keyDown(with: event) }
        }

        override func draw(_ dirtyRect: NSRect) {
            let theme = DesktopDesign(effectiveAppearance)
            let accent = hot || window?.isKeyWindow == true ? theme.goldText : theme.ink
            if let seam = target.seam {
                let line = seam.horizontalMove
                    ? CGRect(x: bounds.midX - 1, y: 0, width: 2, height: bounds.height)
                    : CGRect(x: 0, y: bounds.midY - 1, width: bounds.width, height: 2)
                theme.ground.setFill()
                line.insetBy(dx: -1, dy: -1).fill()
                accent.setFill()
                line.fill()
                return
            }
            let shape = NSBezierPath(roundedRect: bounds.insetBy(dx: 1, dy: 1), xRadius: 10, yRadius: 10)
            theme.card.setFill()
            shape.fill()
            accent.setStroke()
            shape.stroke()
            accent.setFill()
            for row in [-1, 1] {
                NSBezierPath(roundedRect: CGRect(x: bounds.midX - 15, y: bounds.midY + CGFloat(row) * 2 - 1,
                                               width: 30, height: 2), xRadius: 1, yRadius: 1).fill()
            }
        }
    }

    func hide() {
        panels.forEach { $0.orderOut(nil) }
        panels.removeAll()
        targets.removeAll()
    }

    func show(_ next: [Target]) {
        guard next != targets else { return }
        hide()
        targets = next
        for target in next {
            let frame = CGRect(x: target.frame.minX, y: CGDisplayBounds(CGMainDisplayID()).height - target.frame.maxY,
                               width: target.frame.width, height: target.frame.height)
            let panel = Panel(contentRect: frame,
                              styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
            panel.isOpaque = false
            panel.backgroundColor = .clear
            panel.hasShadow = false
            panel.hidesOnDeactivate = false
            panel.becomesKeyOnlyIfNeeded = true
            panel.level = .normal
            panel.animationBehavior = .none
            panel.collectionBehavior = [.transient, .ignoresCycle]
            panel.contentView = Grip(target, owner: self)
            panel.order(.above, relativeTo: target.anchor)
            panels.append(panel)
        }
    }
}
