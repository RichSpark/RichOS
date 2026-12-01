import AppKit

final class WorkspaceBar: NSView {
    let controls = NSStackView()
    var overview = false { didSet { needsDisplay = true } }
    var arranging = false { didSet { needsDisplay = true } }
    private var addWindowsButton: NSButton?

    var addWindowsAnchor: CGRect? {
        guard let button = addWindowsButton, let window else { return nil }
        return window.convertToScreen(button.convert(button.bounds, to: nil))
    }

    init() {
        super.init(frame: .zero)
        controls.spacing = 8
        controls.translatesAutoresizingMaskIntoConstraints = false
        addSubview(controls)
        NSLayoutConstraint.activate([
            controls.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 10),
            controls.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -10),
            controls.centerYAnchor.constraint(equalTo: centerYAnchor),
        ])
    }

    required init?(coder: NSCoder) { nil }

    override var isFlipped: Bool { true }
    override func draw(_ dirtyRect: NSRect) {
        guard !overview else { return }
        let palette = DesktopDesign(effectiveAppearance)
        palette.ground.setFill()
        bounds.fill()
        (arranging ? palette.goldText : palette.line).setFill()
        CGRect(x: 0, y: bounds.maxY - 1, width: bounds.width, height: 1).fill()
    }

    func clear() {
        addWindowsButton = nil
        for view in controls.arrangedSubviews {
            controls.removeArrangedSubview(view)
            view.removeFromSuperview()
        }
    }

    func spacer() {
        let space = NSView()
        space.setContentHuggingPriority(.defaultLow, for: .horizontal)
        controls.addArrangedSubview(space)
    }

    func label(_ text: String, style: WorkspaceBarLabel.Style = .secondary) {
        let label = WorkspaceBarLabel(text, style: style)
        controls.addArrangedSubview(label)
    }

    @discardableResult
    func button(_ title: String, _ target: AnyObject, _ action: Selector, enabled: Bool = true,
                primary: Bool = false, tip: String? = nil) -> NSButton {
        let control = WorkspaceBarButton(title, target: target, action: action, primary: primary)
        control.isEnabled = enabled
        control.toolTip = tip
        if let tip { control.setAccessibilityHelp(tip) }
        controls.addArrangedSubview(control)
        if title == "Add Windows…" { addWindowsButton = control }
        return control
    }
}

final class WorkspaceBarLabel: NSTextField {
    enum Style { case title, secondary, ink, badge, attention }
    private let style: Style

    init(_ text: String, style: Style) {
        self.style = style
        super.init(frame: .zero)
        stringValue = text
        isEditable = false
        isSelectable = false
        isBordered = false
        drawsBackground = false
        maximumNumberOfLines = 1
        lineBreakMode = .byTruncatingTail
        font = style == .title ? NSFont(name: "NewYork-Regular", size: 21) ?? .serifWorkspaceFont(size: 21)
            : .systemFont(ofSize: 16, weight: style == .badge ? .semibold : .regular)
        setContentCompressionResistancePriority(style == .badge ? .required : .defaultLow, for: .horizontal)
        setContentHuggingPriority(.defaultHigh, for: .horizontal)
        if style == .badge {
            wantsLayer = true
            layer?.cornerRadius = 8
            alignment = .center
            heightAnchor.constraint(equalToConstant: 26).isActive = true
            widthAnchor.constraint(equalToConstant: ceil(intrinsicContentSize.width) + 16).isActive = true
        }
        applyPalette()
    }

    required init?(coder: NSCoder) { nil }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        applyPalette()
    }

    private func applyPalette() {
        let palette = DesktopDesign(effectiveAppearance)
        switch style {
        case .title, .ink: textColor = palette.ink
        case .secondary: textColor = palette.soft
        case .attention: textColor = palette.attention
        case .badge:
            textColor = palette.onGold
            layer?.backgroundColor = palette.gold.cgColor
        }
    }
}

extension NSFont {
    static func serifWorkspaceFont(size: CGFloat) -> NSFont {
        let descriptor = NSFont.systemFont(ofSize: size).fontDescriptor.withDesign(.serif)
        return descriptor.flatMap { NSFont(descriptor: $0, size: size) } ?? .systemFont(ofSize: size)
    }
}

final class WorkspaceBarButton: NSButton {
    private let primary: Bool
    private var hovering = false
    private var tracking: NSTrackingArea?

    init(_ title: String, target: AnyObject, action: Selector, primary: Bool) {
        self.primary = primary
        super.init(frame: .zero)
        self.title = title
        self.target = target
        self.action = action
        isBordered = false
        font = .systemFont(ofSize: 16, weight: primary ? .semibold : .regular)
        setContentCompressionResistancePriority(.required, for: .horizontal)
        setContentHuggingPriority(.defaultHigh, for: .horizontal)
    }

    required init?(coder: NSCoder) { nil }
    override var intrinsicContentSize: NSSize {
        let textWidth = (title as NSString).size(withAttributes: [.font: font ?? NSFont.systemFont(ofSize: 16)]).width
        return NSSize(width: ceil(textWidth) + 22, height: 30)
    }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let tracking { removeTrackingArea(tracking) }
        let area = NSTrackingArea(rect: .zero, options: [.activeAlways, .mouseEnteredAndExited, .inVisibleRect], owner: self)
        tracking = area
        addTrackingArea(area)
    }

    override func mouseEntered(with event: NSEvent) { hovering = true; needsDisplay = true }
    override func mouseExited(with event: NSEvent) { hovering = false; needsDisplay = true }

    override func draw(_ dirtyRect: NSRect) {
        let palette = DesktopDesign(effectiveAppearance)
        let path = NSBezierPath(roundedRect: bounds.insetBy(dx: 0.5, dy: 0.5), xRadius: 8, yRadius: 8)
        (primary ? palette.gold : palette.card).setFill()
        path.fill()
        if isEnabled && (hovering || isHighlighted) { palette.hover.setFill(); path.fill() }
        let focused = window?.isKeyWindow == true && window?.firstResponder === self
        if focused || !primary {
            (focused ? palette.goldText : palette.control.withAlphaComponent(isEnabled ? 1 : 0.45)).setStroke()
            path.lineWidth = focused ? 2 : 1
            path.stroke()
        }
        let ink = (primary ? palette.onGold : palette.ink).withAlphaComponent(isEnabled ? 1 : 0.45)
        let attributes: [NSAttributedString.Key: Any] = [.font: font ?? NSFont.systemFont(ofSize: 16), .foregroundColor: ink]
        let label = title as NSString
        let size = label.size(withAttributes: attributes)
        label.draw(at: CGPoint(x: (bounds.width - size.width) / 2, y: (bounds.height - size.height) / 2),
                   withAttributes: attributes)
    }
}
