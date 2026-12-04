import AppKit
import RichDesktopCore

/// A local keyboard owner for explicit layout commands. Ordinary shortcuts
/// and Escape in documents never pass through this window.
@MainActor
final class DockCommandPanel: NSPanel {
    enum Action: String, CaseIterable {
        case dock = "Dock", undock = "Undock", move = "Move All", divide = "Adjust Divider"
        case fill = "Fill", forward = "Bring Group Forward"
    }

    let action = NSPopUpButton(), source = NSPopUpButton(), target = NSPopUpButton()
    let side = NSPopUpButton(), span = NSPopUpButton()
    private let hint = NSTextField(labelWithString: "")
    private let retry = NSButton(title: "Recheck Sizes", target: nil, action: nil)
    var recheck: (() -> Void)? { didSet { retry.isHidden = recheck == nil } }
    private let accept = NSButton(title: "Dock", target: nil, action: nil)
    private let cancelButton = NSButton(title: "Cancel", target: nil, action: nil)
    private let revealSource = NSButton(), revealTarget = NSButton()
    private let row = NSStackView(), body = NSStackView()
    var choose: (NSPopUpButton) -> Void = { _ in }
    var arrow: (DockSide, CGFloat) -> Void = { _, _ in }
    var reveal: (Bool) -> Void = { _ in }
    var apply: () -> Void = {}
    var dismiss: () -> Void = {}

    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }

    init() {
        super.init(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        title = "Arrange Windows"
        setAccessibilityTitle(title)
        isReleasedWhenClosed = false
        isOpaque = false
        backgroundColor = .clear
        hasShadow = true
        hidesOnDeactivate = false
        level = .popUpMenu
        collectionBehavior = [.moveToActiveSpace, .fullScreenNone]
        let container = NSView()
        container.wantsLayer = true
        container.layer?.cornerRadius = 13
        container.layer?.borderWidth = 1
        contentView = container
        body.orientation = .vertical
        body.alignment = .leading
        body.spacing = 6
        body.translatesAutoresizingMaskIntoConstraints = false
        container.addSubview(body)
        NSLayoutConstraint.activate([body.leadingAnchor.constraint(equalTo: container.leadingAnchor, constant: 14),
                                     body.trailingAnchor.constraint(equalTo: container.trailingAnchor, constant: -14),
                                     body.topAnchor.constraint(equalTo: container.topAnchor, constant: 10),
                                     body.bottomAnchor.constraint(equalTo: container.bottomAnchor, constant: -10)])
        row.spacing = 5
        body.addArrangedSubview(row)
        retry.target = self
        retry.action = #selector(retrySizes)
        retry.font = DesktopFonts.text(14)
        retry.toolTip = "Forget earlier size limits for these windows and show a fresh preview. Nothing moves until you confirm."
        retry.setAccessibilityHelp(retry.toolTip)
        retry.isHidden = true
        body.addArrangedSubview(NSStackView(views: [hint, retry]))
        hint.font = DesktopFonts.text(14)
        hint.lineBreakMode = .byTruncatingTail
        for (control, name) in [(action, "Action"), (source, "Window"), (target, "Next to"), (side, "Side"), (span, "Include")] {
            control.font = DesktopFonts.text(16)
            control.setAccessibilityLabel(name)
            control.target = self
            control.action = #selector(selected(_:))
            control.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
            control.widthAnchor.constraint(lessThanOrEqualToConstant: control === span ? 210 : 184).isActive = true
        }
        for (button, label) in [(revealSource, "Show source window"), (revealTarget, "Show destination window")] {
            button.image = NSImage(systemSymbolName: "eye", accessibilityDescription: label)
            button.bezelStyle = .rounded
            button.setAccessibilityLabel(label)
            button.toolTip = label
            button.target = self
            button.action = #selector(showDocument(_:))
        }
        for control in [action, source, revealSource, target, revealTarget, side, span, cancelButton, accept] as [NSControl] {
            row.addArrangedSubview(control)
            row.setVisibilityPriority(.mustHold, for: control)
        }
        accept.target = self
        accept.action = #selector(confirm)
        accept.keyEquivalent = "\r"
        cancelButton.target = self
        cancelButton.action = #selector(cancelOperation(_:))
    }

    func options(_ popup: NSPopUpButton, _ titles: [String], index: Int) {
        if popup.itemTitles != titles {
            popup.removeAllItems()
            popup.addItems(withTitles: titles)
        }
        popup.selectItem(at: titles.indices.contains(index) ? index : -1)
        popup.toolTip = popup.titleOfSelectedItem
        popup.isHidden = titles.isEmpty
        if popup === target { revealTarget.isHidden = popup.isHidden }
    }

    func present(_ message: String, commit: String, available: Bool, on screen: NSScreen) {
        let theme = DesktopDesign(effectiveAppearance)
        contentView?.layer?.backgroundColor = theme.ground.cgColor
        contentView?.layer?.borderColor = theme.goldText.cgColor
        hint.textColor = theme.ink
        hint.stringValue = message
        accept.title = commit
        accept.isEnabled = available
        let safe = screen.visibleFrame
        let width = min(safe.width - 16, max(row.fittingSize.width, min(800, hint.intrinsicContentSize.width)) + 28)
        let rect = NSRect(x: safe.midX - width / 2, y: safe.minY + 10, width: width, height: body.fittingSize.height + 20)
        setFrame(rect.integral, display: true)
        makeKeyAndOrderFront(nil)
        NSAccessibility.post(element: self, notification: .announcementRequested, userInfo: [
            .announcement: message, .priority: NSAccessibilityPriorityLevel.medium.rawValue
        ])
    }

    @objc private func retrySizes() { recheck?() }
    @objc private func selected(_ sender: NSPopUpButton) { choose(sender) }
    @objc private func showDocument(_ sender: NSButton) { reveal(sender === revealTarget) }
    @objc private func confirm() { if accept.isEnabled { apply() } }
    override func cancelOperation(_ sender: Any?) { dismiss() }

    static func adjustment(_ event: NSEvent) -> (DockSide, CGFloat)? {
        guard (123...126).contains(event.keyCode),
              event.modifierFlags.intersection([.command, .control, .option]).isEmpty else { return nil }
        let directions: [DockSide] = [.left, .right, .below, .above]
        return (directions[Int(event.keyCode - 123)], event.modifierFlags.contains(.shift) ? 1 : 16)
    }

    override func sendEvent(_ event: NSEvent) {
        if event.type == .keyDown, event.modifierFlags.intersection([.command, .control, .option]).isEmpty {
            switch event.keyCode {
            case 48:
                let reachable = row.arrangedSubviews.compactMap { $0 as? NSControl }.filter { !$0.isHidden && $0.isEnabled }
                guard !reachable.isEmpty else { return }
                let backwards = event.modifierFlags.contains(.shift)
                let index = reachable.firstIndex(where: { $0 === firstResponder }) ?? (backwards ? 0 : -1)
                let next = reachable[(index + (backwards ? -1 : 1) + reachable.count) % reachable.count]
                makeFirstResponder(next)
                return
            case 53: dismiss(); return
            case 36, 76:
                if let button = firstResponder as? NSButton, !(button is NSPopUpButton) { button.performClick(nil) }
                else { confirm() }
                return
            case 123...126:
                if let (side, amount) = Self.adjustment(event) { arrow(side, amount) }
                return
            default: break
            }
        }
        super.sendEvent(event)
    }
}
