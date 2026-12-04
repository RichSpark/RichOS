import AppKit
import OSLog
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
        var expanded: CGRect? = nil
        var filled = false
    }

    var action: ((Target, NSEvent) -> Void)?
    var cancel: (() -> Void)?
    var fill: ((UUID) -> Void)?
    var members: (Target) -> String = { _ in "" }
    var keyboard: ((Target, NSEvent?) -> Void)?
    private var panels: [Panel] = []
    private var targets: [Target] = []
    var windowNumbers: Set<CGWindowID> { Set(panels.compactMap { CGWindowID(exactly: $0.windowNumber) }) }

    private final class Panel: NSPanel {
        // Merely showing a grip must never take typing from the document.
        // AppKit can otherwise pick one when the command panel closes.
        private var requestingKey = false
        override var canBecomeKey: Bool { requestingKey || isKeyWindow }

        func takeKey(raise: Bool = false) {
            requestingKey = true
            defer { requestingKey = false }
            if raise { makeKeyAndOrderFront(nil) }
            else { makeKey() }
        }

        override var canBecomeMain: Bool { false }
        weak var owner: DockGrips?
        private static let trace = Logger(subsystem: "app.richos.richdesktop", category: "placement")

        override func becomeKey() {
            super.becomeKey()
            Self.trace.info("Window controls received keyboard focus")
            (contentView as? Grip)?.updateAppearance()
        }

        override func resignKey() {
            super.resignKey()
            Self.trace.info("Window controls relinquished keyboard focus")
            (contentView as? Grip)?.updateAppearance()
        }

        override func sendEvent(_ event: NSEvent) {
            if event.type == .keyDown, event.modifierFlags.intersection([.command, .control, .option]).isEmpty {
                switch event.keyCode {
                case 48:
                    owner?.advance(from: self, backwards: event.modifierFlags.contains(.shift))
                    return
                case 53:
                    if let back = contentView as? Button {
                        back.performClick(nil)
                        return
                    }
                    owner?.cancel?()
                    resignKey()
                    return
                case 36, 76, 49:
                    if let button = (firstResponder as? NSButton) ?? (contentView as? NSButton) {
                        button.performClick(nil)
                        return
                    }
                default: break
                }
            }
            super.sendEvent(event)
        }
    }

    // These small panels have no standard key-view loop. Their buttons
    // must accept explicit keyboard focus even with Full Keyboard Access off.
    private final class Button: NSButton {
        override var acceptsFirstResponder: Bool { true }
    }

    /// Keep each control at its document's level. Making it key doesn't
    /// bring the group forward or change the user's document order.
    func focus() -> Bool {
        // Start with the front exposed group, even if another group's
        // controls happened to be created first.
        let anchors = Set(targets.map(\.anchor))
        guard let front = WindowAccessibility.order().first(where: { anchors.contains(Int($0.number)) }) else { return false }
        let candidates = targets.indices.filter { targets[$0].anchor == Int(front.number) }
        guard let index = candidates.first(where: { targets[$0].seam == nil }) ?? candidates.first else { return false }
        let panel = panels[index]
        // AppKit can immediately give the keyboard back to the previous
        // app if an already ordered nonactivating panel only calls makeKey.
        // Use the same explicit handoff as the command panel. Keep its
        // document-relative stacking position after the handoff.
        panel.takeKey(raise: true)
        panel.order(.above, relativeTo: targets[index].anchor)
        return panel.makeFirstResponder(panel.contentView) && panel.isKeyWindow
    }

    private func advance(from panel: Panel, backwards: Bool) {
        guard let i = panels.firstIndex(of: panel) else { return }
        if let grip = panel.contentView as? Grip {
            if backwards && panel.firstResponder === grip.fill {
                panel.makeFirstResponder(grip)
                return
            }
            if !backwards && panel.firstResponder === grip && !grip.fill.isHidden {
                panel.makeFirstResponder(grip.fill)
                return
            }
        }
        let next = panels[(i + (backwards ? -1 : 1) + panels.count) % panels.count]
        next.takeKey()
        if backwards, let grip = next.contentView as? Grip, !grip.fill.isHidden {
            next.makeFirstResponder(grip.fill)
        } else {
            next.makeFirstResponder(next.contentView)
        }
    }

    private final class Grip: NSView {
        let target: Target
        weak var owner: DockGrips?
        private var tracking: NSTrackingArea?
        let fill = Button(title: "Fill", target: nil, action: nil)
        var indicated = false { didSet { if oldValue != indicated { needsDisplay = true } } }
        private var hot = false { didSet { updateAppearance() } }
        private var expanded = false
        private var moveName: String { target.count == 2 ? "Move both" : "Move all \(target.count)" }

        init(_ target: Target, owner: DockGrips) {
            self.target = target
            self.owner = owner
            super.init(frame: CGRect(origin: .zero, size: target.frame.size))
            let name = target.seam.map { $0.horizontalMove ? "Adjust widths" : "Adjust heights" }
                ?? (target.count == 2 ? "Move both" : "Move all \(target.count)")
            fill.target = self
            fill.action = #selector(toggleFill)
            fill.isBordered = false
            fill.font = DesktopFonts.text(14, weight: .medium)
            fill.isHidden = true
            if target.seam == nil { addSubview(fill) }
            let members = owner.members(target)
            toolTip = name + " · " + members
            fill.setAccessibilityHelp("Fill the display with " + members + ".")
            setAccessibilityElement(true)
            setAccessibilityLabel(name)
            setAccessibilityRole(target.seam == nil ? .button : .splitter)
            let action = target.seam == nil
                ? "Drag to move the group. Click to bring it forward. Double-click to fill."
                : "Drag the shared edge to resize the windows."
            setAccessibilityHelp(members + ". " + action + " Use the arrow keys to preview a change, Return to apply or Escape to cancel.")
        }

        required init?(coder: NSCoder) { fatalError("Programmatic view") }
        override var acceptsFirstResponder: Bool { true }
        @objc private func toggleFill() { owner?.fill?(target.group) }

        override func accessibilityPerformPress() -> Bool {
            owner?.keyboard?(target, nil)
            return owner != nil
        }

        func updateAppearance() {
            needsDisplay = true
            guard let window, let wide = target.expanded else { return }
            let open = hot || window.isKeyWindow
            guard expanded != open else { return }
            expanded = open
            let frame = open ? wide : target.frame
            let rect = CGRect(x: frame.minX, y: CGDisplayBounds(CGMainDisplayID()).height - frame.maxY,
                              width: frame.width, height: frame.height)
            window.setFrame(rect, display: true)
            fill.frame = CGRect(x: bounds.maxX - 56, y: 1, width: 52, height: bounds.height - 2)
            fill.isHidden = !open
        }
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
            (window as? Panel)?.takeKey()
            window?.makeFirstResponder(self)
            owner?.action?(target, event)
        }
        override func mouseDragged(with event: NSEvent) { owner?.action?(target, event) }
        override func mouseUp(with event: NSEvent) { owner?.action?(target, event) }
        override func cancelOperation(_ sender: Any?) { owner?.cancel?() }
        override func keyDown(with event: NSEvent) {
            switch event.keyCode {
            case 53: owner?.cancel?()
            case 36, 49, 76, 123...126: owner?.keyboard?(target, event)
            default: super.keyDown(with: event)
            }
        }

        override func draw(_ dirtyRect: NSRect) {
            let theme = DesktopDesign(effectiveAppearance)
            let accent = hot || indicated || window?.isKeyWindow == true ? theme.goldText : theme.ink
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
            shape.lineWidth = indicated || window?.isKeyWindow == true ? 2 : 1
            shape.stroke()
            accent.setFill()
            if expanded {
                let font = DesktopFonts.text(14, weight: .medium)
                (moveName as NSString).draw(at: CGPoint(x: 17, y: 4), withAttributes: [.font: font, .foregroundColor: theme.ink])
                fill.contentTintColor = theme.goldText
                return
            }
            for row in [-1, 1] {
                NSBezierPath(roundedRect: CGRect(x: bounds.midX - 15, y: bounds.midY + CGFloat(row) * 2 - 1,
                                               width: 30, height: 2), xRadius: 1, yRadius: 1).fill()
            }
        }
    }

    @objc private func restore(_ sender: NSButton) {
        guard let index = panels.firstIndex(where: { $0 === sender.window }), targets.indices.contains(index) else { return }
        fill?(targets[index].group)
    }

    private var pointed: UUID?
    private var hint: UUID?
    private var expiry: Task<Void, Never>?

    func point(at group: UUID?) {
        pointed = group
        for panel in panels {
            guard let grip = panel.contentView as? Grip else { continue }
            grip.indicated = grip.target.group == (hint ?? pointed)
        }
    }

    func indicate(_ group: UUID) {
        hint = group
        point(at: pointed)
        expiry?.cancel()
        expiry = Task { [weak self] in
            try? await Task.sleep(for: .seconds(2))
            guard !Task.isCancelled, let self else { return }
            hint = nil
            point(at: pointed)
        }
    }

    func hide() {
        panels.forEach { $0.orderOut(nil) }
        panels.removeAll()
        targets.removeAll()
    }

    func show(_ next: [Target], order: [WindowOrderEntry]) {
        if next == targets {
            // A native title drag or click can raise the same front member
            // over its divider without changing any target. Repair only
            // controls which actually fell behind that member.
            for (panel, target) in zip(panels, targets) {
                guard let anchor = order.firstIndex(where: { Int($0.number) == target.anchor }),
                      !order[..<anchor].contains(where: { Int($0.number) == panel.windowNumber }) else { continue }
                panel.order(.above, relativeTo: target.anchor)
            }
            return
        }
        // Raising one member changes the ordering anchor. Preserve keyboard
        // focus only if the same exposed control survives that refresh.
        let focused = panels.firstIndex(where: \.isKeyWindow).map { targets[$0] }
        let onFill = panels.contains { $0.isKeyWindow && $0.firstResponder is NSButton && $0.contentView is Grip }
        hide()
        targets = next
        for target in next {
            let frame = CGRect(x: target.frame.minX, y: CGDisplayBounds(CGMainDisplayID()).height - target.frame.maxY,
                               width: target.frame.width, height: target.frame.height)
            let panel = Panel(contentRect: frame,
                              styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
            panel.owner = self
            panel.isOpaque = false
            panel.backgroundColor = .clear
            panel.hasShadow = false
            panel.hidesOnDeactivate = false
            panel.becomesKeyOnlyIfNeeded = true
            panel.level = .normal
            panel.animationBehavior = .none
            panel.collectionBehavior = [.transient, .ignoresCycle]
            if target.filled {
                let button = Button(title: "Back to Size", target: self, action: #selector(restore(_:)))
                button.font = DesktopFonts.text(14, weight: .medium)
                button.bezelStyle = .rounded
                button.toolTip = "Return to the local size. Keep divider proportions and retire this Fill and its adjustments from Undo."
                button.setAccessibilityHelp(members(target) + ". " + (button.toolTip ?? "") + " Press Return or Escape to restore.")
                panel.contentView = button
            } else {
                panel.contentView = Grip(target, owner: self)
            }
            panel.order(.above, relativeTo: target.anchor)
            panels.append(panel)
            if let focused, focused.group == target.group, focused.filled == target.filled,
               focused.seam?.path == target.seam?.path {
                panel.takeKey()
                if onFill, let grip = panel.contentView as? Grip, !grip.fill.isHidden {
                    panel.makeFirstResponder(grip.fill)
                } else {
                    panel.makeFirstResponder(panel.contentView)
                }
            }
        }
    }
}
