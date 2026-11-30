import AppKit

enum CaptureMode: String, CaseIterable {
    case region, window, display
    var title: String { rawValue.capitalized }
    var next: CaptureMode {
        let modes = Self.allCases
        return modes[((modes.firstIndex(of: self) ?? 0) + 1) % modes.count]
    }
}

/// Round 94's capture bar (`design/mockups/rounds/round-94`, `#capbar` in `index.html` and `style.css`):
/// the three targets with the space badge, the delay with the T badge, Pointer with the P badge and
/// Cancel with the esc badge, at the mockup's sizes, weights and colors in light and dark.
@MainActor
final class CaptureControls: NSView {
    static let height: CGFloat = 52
    static let seconds = [0, 3, 5, 10]

    private let modeButtons = CaptureMode.allCases.map {
        CaptureBarButton(style: .segment, icon: CaptureBarIcon(mode: $0), title: $0.title)
    }
    private let delayButtons = CaptureControls.seconds.map {
        CaptureBarButton(style: .segment, icon: nil, title: $0 == 0 ? "None" : "\($0) s")
    }
    private lazy var modeGroup = CaptureBarGroup(label: nil, buttons: modeButtons)
    private lazy var delayGroup = CaptureBarGroup(label: "Delay", buttons: delayButtons)
    private let spaceBadge = CaptureKeyBadge("space")
    private let delayBadge = CaptureKeyBadge("T")
    private let pointerBadge = CaptureKeyBadge("P")
    private let pointer = CaptureBarButton(style: .framed, icon: .pointer, title: "Pointer")
    private let cancel = CaptureBarButton(style: .framed, icon: nil, title: "Cancel", badge: "esc")
    private let firstRule = CaptureBarRule()
    private let secondRule = CaptureBarRule()
    private var pieces: [CaptureBarPiece] {
        [modeGroup, spaceBadge, firstRule, delayGroup, delayBadge, pointer, pointerBadge, secondRule, cancel]
    }
    private(set) var mode = CaptureMode.region
    private(set) var delay = 0
    private(set) var includesPointer = false
    /// With a target ready, Esc steps back to aiming and P pins it (round 102), so Cancel's esc badge
    /// and the P badge leave the bar, as round 94 hides `#capEsc` once the target is locked.
    var targetReady = false {
        didSet {
            guard targetReady != oldValue else { return }
            cancel.badge = targetReady ? nil : "esc"
            pointerBadge.isHidden = targetReady
            needsLayout = true
        }
    }

    var modeChanged: ((CaptureMode) -> Void)?
    var delayChanged: ((Int) -> Void)?
    var pointerChanged: ((Bool) -> Void)?
    var canceled: (() -> Void)?

    override var isFlipped: Bool { true }

    init() {
        super.init(frame: .zero)
        wantsLayer = true
        layer?.cornerRadius = 14
        layer?.borderWidth = 1
        layer?.masksToBounds = false
        layer?.shadowColor = NSColor.black.cgColor
        layer?.shadowOpacity = 0.4
        layer?.shadowRadius = 13
        layer?.shadowOffset = CGSize(width: 0, height: -8)
        setAccessibilityElement(true)
        setAccessibilityRole(.toolbar)
        setAccessibilityLabel("Capture")
        modeGroup.setAccessibilityLabel("Target")
        modeGroup.setAccessibilityHelp("Space switches the target")
        delayGroup.setAccessibilityLabel("Delay")
        delayGroup.setAccessibilityHelp("T changes the delay")
        pointer.setAccessibilityRole(.checkBox)
        pointer.setAccessibilityHelp("P includes or leaves out the pointer")
        for (index, button) in modeButtons.enumerated() {
            button.pressed = { [weak self] in self?.modeChanged?(CaptureMode.allCases[index]) }
        }
        for (index, button) in delayButtons.enumerated() {
            button.pressed = { [weak self] in self?.delayChanged?(Self.seconds[index]) }
        }
        pointer.pressed = { [weak self] in
            guard let self else { return }
            pointerChanged?(!includesPointer)
        }
        cancel.pressed = { [weak self] in self?.canceled?() }
        for piece in pieces { addSubview(piece) }
        update(mode: .region, delay: 0, includesPointer: false)
        updateColors()
    }

    required init?(coder: NSCoder) { nil }

    func update(mode: CaptureMode, delay: Int, includesPointer: Bool) {
        self.mode = mode
        self.delay = delay
        self.includesPointer = includesPointer
        for (index, button) in modeButtons.enumerated() { button.selected = CaptureMode.allCases[index] == mode }
        for (index, button) in delayButtons.enumerated() { button.selected = Self.seconds[index] == delay }
        pointer.selected = includesPointer
        pointer.state = includesPointer ? "On" : "Off"
        needsLayout = true
    }

    /// The pieces in order, 8 pt apart, inside 8 pt of padding and the 1 pt border (`#capbar`).
    override var fittingSize: NSSize {
        let shown = pieces.filter { !$0.isHidden }
        let content = shown.reduce(0) { $0 + $1.size.width } + CGFloat(max(0, shown.count - 1)) * 8
        return NSSize(width: (content + 18).rounded(.up), height: Self.height)
    }

    override var intrinsicContentSize: NSSize { fittingSize }

    override func layout() {
        super.layout()
        var x: CGFloat = 9
        for piece in pieces where !piece.isHidden {
            let size = piece.size
            piece.frame = backingAlignedRect(CGRect(x: x, y: (Self.height - size.height) / 2, width: size.width,
                                                    height: size.height), options: .alignAllEdgesNearest)
            x += size.width + 8
        }
        layer?.shadowPath = CGPath(roundedRect: bounds, cornerWidth: 14, cornerHeight: 14, transform: nil)
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        updateColors()
    }

    private func updateColors() {
        let palette = CaptureBarPalette(for: self)
        layer?.backgroundColor = palette.floating.cgColor
        layer?.borderColor = palette.border.cgColor
        for piece in pieces { piece.needsDisplay = true }
        for button in modeButtons + delayButtons { button.needsDisplay = true }
    }
}

/// `style.css` of round 94, light and dark (`body[data-theme]`).
struct CaptureBarPalette {
    let floating, border, control, signal, onSignal, ink, muted, line, hover: NSColor

    @MainActor init(for view: NSView) {
        self.init(dark: view.effectiveAppearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua)
    }

    init(dark: Bool) {
        func hex(_ value: UInt32) -> NSColor {
            NSColor(srgbRed: CGFloat(value >> 16 & 0xff) / 255, green: CGFloat(value >> 8 & 0xff) / 255,
                    blue: CGFloat(value & 0xff) / 255, alpha: 1)
        }
        floating = hex(dark ? 0x182440 : 0xfdfcf8)
        border = hex(dark ? 0x9399a5 : 0x53575e)
        control = hex(dark ? 0x6b7ea8 : 0x767c8d)
        signal = hex(dark ? 0xc2a35c : 0x715715)
        onSignal = hex(dark ? 0x0c1322 : 0xffffff)
        ink = hex(dark ? 0xdfe4ee : 0x0c1322)
        muted = hex(dark ? 0xa8aeba : 0x4d5158)
        line = hex(dark ? 0x2a3654 : 0xc4c0b6)
        hover = hex(dark ? 0x2a3a60 : 0xe4dbc5)
    }
}

/// The system font at the mockup's CSS weights (500 and 650) on the variable font's weight axis.
@MainActor
enum CaptureBarType {
    static let regular = font(500)
    static let strong = font(650)
    /// Chromium, which drew round 94, puts a 16 px line's baseline 5.8 pt below the middle of the
    /// 22.4 pt line box it centers in a control, and 6 pt below the middle of a key badge.
    static let baselineBelowCenter: CGFloat = 5.8
    static let badgeBaselineBelowCenter: CGFloat = 6

    private static func font(_ weight: Double) -> NSFont {
        let base = NSFont.systemFont(ofSize: 16)
        let axis = NSNumber(value: 0x7767_6874) // 'wght'
        let descriptor = base.fontDescriptor.addingAttributes([.variation: [axis: NSNumber(value: weight)]])
        return NSFont(descriptor: descriptor, size: 16) ?? base
    }

    static func width(_ text: String, _ font: NSFont) -> CGFloat {
        (text as NSString).size(withAttributes: [.font: font]).width
    }

    static func draw(_ text: String, font: NSFont, color: NSColor, x: CGFloat, baseline: CGFloat) {
        NSAttributedString(string: text, attributes: [.font: font, .foregroundColor: color])
            .draw(with: CGRect(x: x, y: baseline, width: 1000, height: 30), options: [])
    }
}

@MainActor
class CaptureBarPiece: NSView {
    override var isFlipped: Bool { true }
    var size: CGSize { .zero }
    var palette: CaptureBarPalette { CaptureBarPalette(for: self) }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        needsDisplay = true
    }
}

/// `kbd`: 24 pt high, at least 26 wide, 6 pt of padding, a 1 pt ink border with a 6 pt radius.
@MainActor
final class CaptureKeyBadge: CaptureBarPiece {
    let key: String

    init(_ key: String) {
        self.key = key
        super.init(frame: .zero)
        setAccessibilityElement(false)
    }

    required init?(coder: NSCoder) { nil }

    static func size(_ key: String) -> CGSize {
        CGSize(width: max(26, CaptureBarType.width(key, CaptureBarType.regular) + 14), height: 24)
    }

    override var size: CGSize { Self.size(key) }

    override func draw(_ dirtyRect: NSRect) {
        Self.draw(key, in: bounds, color: palette.ink)
    }

    static func draw(_ key: String, in box: CGRect, color: NSColor) {
        color.setStroke()
        let edge = NSBezierPath(roundedRect: box.insetBy(dx: 0.5, dy: 0.5), xRadius: 5.5, yRadius: 5.5)
        edge.lineWidth = 1
        edge.stroke()
        let width = CaptureBarType.width(key, CaptureBarType.regular)
        CaptureBarType.draw(key, font: CaptureBarType.regular, color: color, x: box.midX - width / 2,
                            baseline: box.midY + CaptureBarType.badgeBaselineBelowCenter)
    }
}

/// `#capbar .sep`: 1 × 28 pt in the line color.
@MainActor
final class CaptureBarRule: CaptureBarPiece {
    override var size: CGSize { CGSize(width: 1, height: 28) }

    override func draw(_ dirtyRect: NSRect) {
        palette.line.setFill()
        bounds.fill()
    }
}

/// `.seg`: a 1 pt control-colored border with a 9 pt radius, 2 pt of padding and 2 pt between
/// buttons, with the muted "Delay" label (8 pt right and 10 pt left of it) in front.
@MainActor
final class CaptureBarGroup: CaptureBarPiece {
    private let label: String?
    private let buttons: [CaptureBarButton]
    private var labelWidth: CGFloat { label.map { CaptureBarType.width($0, CaptureBarType.regular) + 18 } ?? 0 }

    init(label: String?, buttons: [CaptureBarButton]) {
        self.label = label
        self.buttons = buttons
        super.init(frame: .zero)
        setAccessibilityElement(true)
        setAccessibilityRole(.radioGroup)
        for button in buttons { addSubview(button) }
    }

    required init?(coder: NSCoder) { nil }

    override var size: CGSize {
        let parts = [labelWidth].filter { $0 > 0 } + buttons.map(\.size.width)
        return CGSize(width: parts.reduce(0, +) + CGFloat(parts.count - 1) * 2 + 6, height: 38)
    }

    override func layout() {
        super.layout()
        var x = 3 + (labelWidth > 0 ? labelWidth + 2 : 0)
        for button in buttons {
            button.frame = backingAlignedRect(CGRect(x: x, y: 3, width: button.size.width, height: 32),
                                              options: .alignAllEdgesNearest)
            x += button.size.width + 2
        }
    }

    override func draw(_ dirtyRect: NSRect) {
        let colors = palette
        colors.control.setStroke()
        let edge = NSBezierPath(roundedRect: bounds.insetBy(dx: 0.5, dy: 0.5), xRadius: 8.5, yRadius: 8.5)
        edge.lineWidth = 1
        edge.stroke()
        if let label {
            CaptureBarType.draw(label, font: CaptureBarType.regular, color: colors.muted, x: 13,
                                baseline: bounds.midY + CaptureBarType.baselineBelowCenter)
        }
    }
}

enum CaptureBarIcon {
    case region, window, display, pointer

    init(mode: CaptureMode) {
        switch mode {
        case .region: self = .region
        case .window: self = .window
        case .display: self = .display
        }
    }

    /// The mockup's 18 × 18 SVG symbols, drawn in the current color with a 1.8 pt stroke.
    func draw(at origin: CGPoint, color: NSColor) {
        func point(_ x: CGFloat, _ y: CGFloat) -> CGPoint { CGPoint(x: origin.x + x, y: origin.y + y) }
        func lines(_ runs: [[(CGFloat, CGFloat)]]) -> NSBezierPath {
            let path = NSBezierPath()
            for run in runs {
                path.move(to: point(run[0].0, run[0].1))
                for next in run.dropFirst() { path.line(to: point(next.0, next.1)) }
            }
            return path
        }
        let path: NSBezierPath
        switch self {
        case .region:
            path = lines([[(2, 6), (2, 2), (6, 2)], [(12, 2), (16, 2), (16, 6)],
                          [(16, 12), (16, 16), (12, 16)], [(6, 16), (2, 16), (2, 12)]])
        case .window:
            path = NSBezierPath(roundedRect: CGRect(origin: point(2, 3), size: CGSize(width: 14, height: 12)),
                                xRadius: 2, yRadius: 2)
            path.append(lines([[(2, 7), (16, 7)]]))
        case .display:
            path = NSBezierPath(roundedRect: CGRect(origin: point(1.5, 2.5), size: CGSize(width: 15, height: 10)),
                                xRadius: 1.5, yRadius: 1.5)
            path.append(lines([[(6, 16), (12, 16)], [(9, 12.5), (9, 16)]]))
        case .pointer:
            let arrow = lines([[(4, 2), (4, 15), (7.4, 12), (9.6, 16.6), (11.6, 15.7), (9.4, 11.2), (14, 11.2)]])
            arrow.close()
            color.setFill()
            arrow.fill()
            return
        }
        path.lineWidth = 1.8
        path.lineCapStyle = .butt
        path.lineJoinStyle = .miter
        color.setStroke()
        path.stroke()
    }
}

/// `.seg button` (32 pt, 12 pt padding, 7 pt radius, gold when selected) and `.cbtn` (38 pt, a 1 pt
/// control border with a 9 pt radius; hover fill with an ink border; gold double border when switched
/// on; pressed 1 pt lower).
@MainActor
final class CaptureBarButton: CaptureBarPiece {
    enum Style { case segment, framed }

    let style: Style
    let icon: CaptureBarIcon?
    let title: String
    var state: String? { didSet { if state != oldValue { refresh() } } }
    var badge: String? { didSet { if badge != oldValue { refresh() } } }
    var selected = false { didSet { if selected != oldValue { refresh() } } }
    var pressed: (() -> Void)?
    private var hovering = false { didSet { if hovering != oldValue { needsDisplay = true } } }
    private var pushing = false { didSet { if pushing != oldValue { needsDisplay = true } } }
    private var tracking: NSTrackingArea?

    init(style: Style, icon: CaptureBarIcon?, title: String, badge: String? = nil) {
        self.style = style
        self.icon = icon
        self.title = title
        self.badge = badge
        super.init(frame: .zero)
        setAccessibilityElement(true)
        setAccessibilityRole(style == .segment ? .radioButton : .button)
        setAccessibilityLabel(title)
        refresh()
    }

    required init?(coder: NSCoder) { nil }

    private var titleFont: NSFont { style == .segment && selected ? CaptureBarType.strong : CaptureBarType.regular }
    private var gap: CGFloat { style == .segment ? 7 : 8 }

    override var size: CGSize {
        var width: CGFloat = 24 + (style == .framed ? 2 : 0)
        if icon != nil { width += 18 + gap }
        width += CaptureBarType.width(title, titleFont)
        if let state { width += 8 + CaptureBarType.width(state, CaptureBarType.strong) }
        if let badge { width += 8 + CaptureKeyBadge.size(badge).width }
        return CGSize(width: width, height: style == .segment ? 32 : 38)
    }

    private func refresh() {
        if style == .segment || state != nil { setAccessibilityValue(selected ? 1 : 0) }
        superview?.needsLayout = true
        superview?.superview?.needsLayout = true
        needsDisplay = true
    }

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let tracking { removeTrackingArea(tracking) }
        let area = NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect],
                                  owner: self, userInfo: nil)
        addTrackingArea(area)
        tracking = area
    }

    override func mouseEntered(with event: NSEvent) { hovering = true }
    override func mouseExited(with event: NSEvent) { hovering = false }

    override func mouseDown(with event: NSEvent) {
        pushing = true
        while let next = window?.nextEvent(matching: [.leftMouseDragged, .leftMouseUp]) {
            let inside = bounds.contains(convert(next.locationInWindow, from: nil))
            if next.type == .leftMouseUp {
                pushing = false
                if inside { pressed?() }
                return
            }
            pushing = inside
        }
        pushing = false
    }

    override func accessibilityPerformPress() -> Bool {
        pressed?()
        return true
    }

    override func draw(_ dirtyRect: NSRect) {
        let colors = palette
        var ink = colors.ink
        let shift: CGFloat = style == .framed && pushing ? 1 : 0
        switch style {
        case .segment:
            if selected {
                colors.signal.setFill()
                NSBezierPath(roundedRect: bounds, xRadius: 7, yRadius: 7).fill()
                ink = colors.onSignal
            } else if hovering {
                colors.hover.setFill()
                NSBezierPath(roundedRect: bounds, xRadius: 7, yRadius: 7).fill()
            }
        case .framed:
            let box = bounds.offsetBy(dx: 0, dy: shift)
            if hovering {
                colors.hover.setFill()
                NSBezierPath(roundedRect: box, xRadius: 9, yRadius: 9).fill()
            }
            let edge = NSBezierPath(roundedRect: box.insetBy(dx: 0.5, dy: 0.5), xRadius: 8.5, yRadius: 8.5)
            edge.lineWidth = 1
            (selected ? colors.signal : hovering ? colors.ink : colors.control).setStroke()
            edge.stroke()
            if selected {
                let inner = NSBezierPath(roundedRect: box.insetBy(dx: 1.5, dy: 1.5), xRadius: 7.5, yRadius: 7.5)
                inner.lineWidth = 1
                inner.stroke()
            }
        }
        let middle = bounds.midY + shift
        var x: CGFloat = 12 + (style == .framed ? 1 : 0)
        if let icon {
            icon.draw(at: CGPoint(x: x, y: middle - 9), color: ink)
            x += 18 + gap
        }
        let baseline = middle + CaptureBarType.baselineBelowCenter
        CaptureBarType.draw(title, font: titleFont, color: ink, x: x, baseline: baseline)
        x += CaptureBarType.width(title, titleFont)
        if let state {
            x += 8
            CaptureBarType.draw(state, font: CaptureBarType.strong, color: ink, x: x, baseline: baseline)
            x += CaptureBarType.width(state, CaptureBarType.strong)
        }
        if let badge {
            x += 8
            let size = CaptureKeyBadge.size(badge)
            CaptureKeyBadge.draw(badge, in: CGRect(x: x, y: middle - size.height / 2, width: size.width, height: size.height),
                                 color: ink)
        }
    }
}
