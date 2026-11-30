import AppKit

/// The five actions of round 119's after-capture bar, in their fixed order.
enum CaptureAction: Int, CaseIterable {
    case copy, edit, save, pin, scroll

    var title: String {
        switch self {
        case .copy: "Copy Image"
        case .edit: "Open in Editor"
        case .save: "Save PNG…"
        case .pin: "Pin to Screen"
        case .scroll: "Scrolling Capture…"
        }
    }

    var key: String {
        switch self {
        case .copy: "C"
        case .edit: "E"
        case .save: "⌘S"
        case .pin: "P"
        case .scroll: "S"
        }
    }

    static func starting(on action: ScreenshotStore.Action) -> CaptureAction { action == .editor ? .edit : .copy }
}

/// Round 119's after-capture bar (`#actbar` in `design/mockups/rounds/round-119`): on the top line the
/// sentence that says what Return does, then Starts on, Delay and Pointer; below it Copy Image, Open in
/// Editor, Save PNG…, Pin to Screen and Scrolling Capture…, the space badge, a divider and Back. One
/// button is gold and wears the Return badge; Space walks it, Return runs it. Copy Text keeps its
/// short bar (Copy Text, Adjust Area) with no top-line settings.
@MainActor
final class CaptureActionBar: NSView {
    var run: ((CaptureAction) -> Void)?
    var back: (() -> Void)?
    var scroll: ((Int) -> Void)?
    var changeAction: ((ScreenshotStore.Action) -> Void)?
    var nextDelay: (() -> Void)?
    var changePointer: ((Bool) -> Void)?

    static let scrollModes = ["Scroll Manually", "Auto Scroll Down", "Auto Scroll Right", "Auto Scroll Down and Right"]
    private static let topHeight: CGFloat = 32
    private let buttons = CaptureAction.allCases.map { CaptureActionButton(title: $0.title, key: $0.key) }
    private let copyText = CaptureActionButton(title: "Copy Text", key: "↩")
    private let backButton = CaptureActionButton(title: "Back", key: "esc", fitsKey: true)
    private let spaceBadge = CaptureKeyBadge("space")
    private let rule = CaptureBarRule()
    private let startChip = CaptureBarChip(label: "Starts on", trailing: .menu)
    private let delayChip = CaptureBarChip(label: "Delay", key: "T")
    private let pointerChip = CaptureBarChip(label: "Pointer", leading: .pointer)
    private let ring = CaptureFocusRing()
    private(set) var gold = CaptureAction.copy
    private(set) var copiesText = false
    private var startsOn = ScreenshotStore.Action.copy
    private var includesPointer = false
    private var size = ""
    private var delay = 0
    private var origin = ""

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
        setAccessibilityLabel("Capture actions")
        for (action, button) in zip(CaptureAction.allCases, buttons) {
            button.pressed = { [weak self] in self?.run?(action) }
            addSubview(button)
        }
        copyText.pressed = { [weak self] in self?.run?(.copy) }
        backButton.pressed = { [weak self] in self?.back?() }
        startChip.pressed = { [weak self] in self?.showStartsOnMenu() }
        startChip.setAccessibilityLabel("Starts on")
        delayChip.pressed = { [weak self] in self?.nextDelay?() }
        delayChip.setAccessibilityLabel("Delay")
        delayChip.setAccessibilityHelp("T changes the delay")
        pointerChip.pressed = { [weak self] in
            guard let self else { return }
            changePointer?(!includesPointer)
        }
        pointerChip.setAccessibilityLabel("Pointer")
        pointerChip.setAccessibilityRole(.checkBox)
        spaceBadge.setAccessibilityElement(false)
        for view in [copyText, spaceBadge, rule, backButton, startChip, delayChip, pointerChip] as [NSView] { addSubview(view) }
        ring.target = { [weak self] in
            guard let self else { return nil }
            let shown = copiesText ? copyText : buttons[gold.rawValue]
            return shown.isHidden ? nil : shown.frame
        }
        addSubview(ring)
        configure(startsOn: .copy, copiesText: false, delay: 0, pointer: false)
        updateColors()
    }

    required init?(coder: NSCoder) { nil }

    /// The remembered settings. A change of Starts on puts the gold back on that button.
    func configure(startsOn: ScreenshotStore.Action, copiesText: Bool, delay: Int, pointer: Bool) {
        if startsOn != self.startsOn { gold = .starting(on: startsOn) }
        self.startsOn = startsOn
        self.copiesText = copiesText
        self.delay = delay
        includesPointer = pointer
        startChip.value = CaptureAction.starting(on: startsOn).title
        delayChip.value = delay == 0 ? "None" : "\(delay) s"
        pointerChip.value = pointer ? "On" : "Off"
        startChip.setAccessibilityValue(startChip.value)
        delayChip.setAccessibilityValue(delayChip.value)
        pointerChip.setAccessibilityValue(pointer ? 1 : 0)
        for button in buttons + [spaceBadge, rule, startChip, delayChip, pointerChip] as [NSView] { button.isHidden = copiesText }
        copyText.isHidden = !copiesText
        copyText.gold = true
        backButton.title = copiesText ? "Adjust Area" : "Back"
        refreshGold()
    }

    /// A new target: the gold starts on the remembered button.
    func startOver() {
        gold = .starting(on: startsOn)
        refreshGold()
    }

    /// The action a key or a click runs becomes the gold one.
    func choose(_ action: CaptureAction) {
        guard !copiesText else { return }
        gold = action
        refreshGold()
    }

    /// Space and Shift–Space: the gold moves one button along, around the five, and nothing else moves.
    func walk(by step: Int) {
        guard !copiesText else { return }
        let count = CaptureAction.allCases.count
        gold = CaptureAction(rawValue: (gold.rawValue + step + count) % count) ?? .copy
        refreshGold()
    }

    func describe(size: String, origin: String) {
        self.size = size
        self.origin = origin
        refreshSentence()
    }

    var sentence: String { sentence(for: gold) }

    private func sentence(for action: CaptureAction) -> String {
        if copiesText { return "Return copies text from this area." }
        let after = delay == 0 ? "" : " after \(delay) s"
        switch action {
        case .copy: return "Return copies \(size)\(after)" + (origin.isEmpty ? "." : " and takes you back to \(origin).")
        case .edit: return "Return opens \(size) in the editor\(after)."
        case .save: return "Return saves \(size) as a PNG file\(after)."
        case .pin: return "Return pins \(size) to the screen, right where it is\(after)."
        case .scroll: return "Return shows the four ways to scroll this area."
        }
    }

    var goldButton: NSView { copiesText ? copyText : buttons[gold.rawValue] }

    private func refreshGold() {
        for (action, button) in zip(CaptureAction.allCases, buttons) { button.gold = action == gold }
        refreshSentence()
        ring.needsDisplay = true
    }

    private func refreshSentence() {
        setAccessibilityValue(sentence)
        needsLayout = true
        needsDisplay = true
    }

    // MARK: - Layout (`#actbar`: 8 pt padding in a 1 pt border; the top line 6 pt in, 32 pt high, 8 pt above the buttons)

    private var row: [(NSView, CGFloat)] {
        // (view, the space before it): buttons 6 apart; the space badge 6 + 6 after the last action,
        // then 4 + 6 to the divider and 6 to Back (`.spacekey { margin: 0 4px 0 6px }`).
        if copiesText { return [(copyText, 0), (backButton, 6)] }
        var items: [(NSView, CGFloat)] = buttons.enumerated().map { ($0.element, $0.offset == 0 ? 0 : 6) }
        items += [(spaceBadge, 12), (rule, 10), (backButton, 6)]
        return items
    }

    private func width(of view: NSView) -> CGFloat {
        switch view {
        case let button as CaptureActionButton: button.size.width
        case let piece as CaptureBarPiece: piece.size.width
        default: 0
        }
    }

    private var rowWidth: CGFloat { row.reduce(0) { $0 + $1.1 + width(of: $1.0) } }
    private var chips: [CaptureBarChip] { copiesText ? [] : [startChip, delayChip, pointerChip] }
    private var chipsWidth: CGFloat {
        chips.reduce(0) { $0 + $1.size.width } + CGFloat(max(0, chips.count - 1)) * 8
    }
    /// `#actSay` reserves 22 pt after the sentence, then 8 pt to the first setting.
    private var topWidth: CGFloat {
        let widest = CaptureAction.allCases.map { CaptureBarType.width(sentence(for: $0), CaptureBarType.regular) }.max() ?? 0
        return widest + (chips.isEmpty ? 0 : 22 + 8 + chipsWidth)
    }

    private func aligned(_ value: CGFloat) -> CGFloat {
        let scale = window?.backingScaleFactor ?? 2
        return (value * scale).rounded() / scale
    }

    override var fittingSize: NSSize {
        let inner = max(rowWidth, 6 + topWidth)
        return NSSize(width: aligned(inner + 18), height: 9 + Self.topHeight + 8 + 38 + 9)
    }

    override var intrinsicContentSize: NSSize { fittingSize }

    override func layout() {
        super.layout()
        var x: CGFloat = 9
        for (view, before) in row {
            x += before
            let size = (view as? CaptureActionButton)?.size ?? (view as? CaptureBarPiece)?.size ?? .zero
            view.frame = backingAlignedRect(CGRect(x: x, y: 49 + (38 - size.height) / 2, width: size.width, height: size.height),
                                            options: .alignAllEdgesNearest)
            x += size.width
        }
        var right = bounds.width - 9
        for chip in chips.reversed() {
            let size = chip.size
            chip.frame = backingAlignedRect(CGRect(x: right - size.width, y: 9, width: size.width, height: size.height),
                                            options: .alignAllEdgesNearest)
            right -= size.width + 8
        }
        ring.frame = bounds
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
        needsDisplay = true
        for view in subviews { view.needsDisplay = true }
    }

    /// `#actSay`: weight 500 in the ink color, 6 pt in from the buttons, centered on the 32 pt top line.
    override func draw(_ dirtyRect: NSRect) {
        let palette = CaptureBarPalette(for: self)
        let style = NSMutableParagraphStyle()
        style.lineBreakMode = .byTruncatingTail
        let room = (chips.first.map { $0.frame.minX - 8 - 22 } ?? bounds.width - 9) - 15
        NSAttributedString(string: sentence, attributes: [.font: CaptureBarType.regular, .foregroundColor: palette.ink,
                                                          .paragraphStyle: style])
            .draw(with: CGRect(x: 15, y: 9 + Self.topHeight / 2 + CaptureBarType.baselineBelowCenter,
                               width: max(0, room), height: 22), options: [.truncatesLastVisibleLine])
    }

    // MARK: - The two menus (opened 6 pt under their control)

    func showScrollMenu() {
        guard !copiesText else { return }
        let menu = NSMenu()
        for (index, title) in Self.scrollModes.enumerated() {
            let item = NSMenuItem(title: title, action: #selector(pickScroll(_:)), keyEquivalent: "")
            item.target = self
            item.tag = index
            menu.addItem(item)
        }
        pop(menu, under: buttons[CaptureAction.scroll.rawValue])
    }

    private func showStartsOnMenu() {
        let menu = NSMenu()
        for (action, title) in [(ScreenshotStore.Action.copy, "Return starts on Copy Image"),
                                (.editor, "Return starts on Open in Editor")] {
            let item = NSMenuItem(title: title, action: #selector(pickStart(_:)), keyEquivalent: "")
            item.target = self
            item.tag = action == .copy ? 0 : 1
            item.state = action == startsOn ? .on : .off
            menu.addItem(item)
        }
        pop(menu, under: startChip)
    }

    private func pop(_ menu: NSMenu, under view: NSView) {
        menu.font = CaptureBarType.regular
        menu.appearance = effectiveAppearance
        // The menu's own loop runs after the click or key that opened it has been answered.
        DispatchQueue.main.async {
            menu.popUp(positioning: nil, at: CGPoint(x: 0, y: view.bounds.maxY + 6), in: view)
        }
    }

    @objc private func pickScroll(_ item: NSMenuItem) { scroll?(item.tag) }
    @objc private func pickStart(_ item: NSMenuItem) { changeAction?(item.tag == 0 ? .copy : .editor) }
}

/// `#acts .cbtn`: 38 pt, a 1 pt control border with a 9 pt radius, 12 pt of padding; its label keeps
/// the width of its bold form and its key badge a fixed width (30 pt, 46 for ⌘S), so the bar never
/// shifts while the gold walks. The gold one (`.hi`) is filled gold with white or ink words, wears
/// the Return badge and the focus ring; it is 10% brighter under the pointer.
@MainActor
final class CaptureActionButton: NSView {
    var title: String { didSet { if title != oldValue { setAccessibilityLabel(title); invalidate() } } }
    let key: String
    /// Back's esc badge is an ordinary `kbd` (its own width); the five actions' badges are fixed.
    let fitsKey: Bool
    var gold = false { didSet { if gold != oldValue { setAccessibilityValue(gold ? 1 : 0); needsDisplay = true } } }
    var pressed: (() -> Void)?
    private var hovering = false { didSet { if hovering != oldValue { needsDisplay = true } } }
    private var pushing = false { didSet { if pushing != oldValue { needsDisplay = true } } }
    private var tracking: NSTrackingArea?

    override var isFlipped: Bool { true }

    init(title: String, key: String, fitsKey: Bool = false) {
        self.title = title
        self.key = key
        self.fitsKey = fitsKey
        super.init(frame: .zero)
        setAccessibilityElement(true)
        setAccessibilityRole(.button)
        setAccessibilityLabel(title)
        setAccessibilityValue(0)
    }

    required init?(coder: NSCoder) { nil }

    private var labelWidth: CGFloat { CaptureBarType.width(title, fitsKey ? CaptureBarType.regular : CaptureBarType.strong) }
    private var keyWidth: CGFloat { fitsKey ? CaptureKeyBadge.size(key).width : key == "⌘S" ? 46 : 30 }

    var size: CGSize { CGSize(width: 2 + 12 + labelWidth + 8 + keyWidth + 12, height: 38) }

    private func invalidate() {
        superview?.needsLayout = true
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
        DispatchQueue.main.async { [weak self] in self?.pressed?() }
        return true
    }

    static func brighter(_ color: NSColor) -> NSColor {
        guard let rgb = color.usingColorSpace(.sRGB) else { return color }
        return NSColor(srgbRed: min(1, rgb.redComponent * 1.1), green: min(1, rgb.greenComponent * 1.1),
                       blue: min(1, rgb.blueComponent * 1.1), alpha: 1)
    }

    override func draw(_ dirtyRect: NSRect) {
        let colors = CaptureBarPalette(for: self)
        let box = bounds.offsetBy(dx: 0, dy: pushing ? 1 : 0)
        var ink = colors.ink
        if gold {
            (hovering ? Self.brighter(colors.signal) : colors.signal).setFill()
            NSBezierPath(roundedRect: box, xRadius: 9, yRadius: 9).fill()
            ink = hovering ? Self.brighter(colors.onSignal) : colors.onSignal
        } else {
            if hovering {
                colors.hover.setFill()
                NSBezierPath(roundedRect: box, xRadius: 9, yRadius: 9).fill()
            }
            let edge = NSBezierPath(roundedRect: box.insetBy(dx: 0.5, dy: 0.5), xRadius: 8.5, yRadius: 8.5)
            edge.lineWidth = 1
            (hovering ? colors.ink : colors.control).setStroke()
            edge.stroke()
        }
        let font = gold ? CaptureBarType.strong : CaptureBarType.regular
        let text = CaptureBarType.width(title, font)
        let baseline = box.midY + CaptureBarType.baselineBelowCenter
        CaptureBarType.draw(title, font: font, color: ink, x: 13 + (labelWidth - text) / 2, baseline: baseline)
        let badge = gold && !fitsKey ? "↩" : key
        CaptureKeyBadge.draw(badge, in: CGRect(x: 13 + labelWidth + 8, y: box.midY - 12, width: keyWidth, height: 24), color: ink)
    }
}

/// `.chip`: 32 pt, 9 pt of padding, a 1 pt control border with an 8 pt radius, 7 pt between parts: a
/// muted label, a bold value, and a 16 pt symbol or a 24 × 22 key badge.
@MainActor
final class CaptureBarChip: CaptureBarPiece {
    enum Symbol { case menu, pointer }

    let label: String
    let key: String?
    let leading: Symbol?
    let trailing: Symbol?
    var value = "" { didSet { if value != oldValue { superview?.needsLayout = true; needsDisplay = true } } }
    var pressed: (() -> Void)?
    private var hovering = false { didSet { if hovering != oldValue { needsDisplay = true } } }
    private var tracking: NSTrackingArea?

    init(label: String, key: String? = nil, leading: Symbol? = nil, trailing: Symbol? = nil) {
        self.label = label
        self.key = key
        self.leading = leading
        self.trailing = trailing
        super.init(frame: .zero)
        setAccessibilityElement(true)
        setAccessibilityRole(.button)
    }

    required init?(coder: NSCoder) { nil }

    private var parts: [CGFloat] {
        var widths: [CGFloat] = []
        if leading != nil { widths.append(16) }
        widths.append(CaptureBarType.width(label, CaptureBarType.regular))
        widths.append(CaptureBarType.width(value, CaptureBarType.strong))
        if key != nil { widths.append(24) }
        if trailing != nil { widths.append(16) }
        return widths
    }

    override var size: CGSize {
        CGSize(width: 2 + 18 + parts.reduce(0, +) + CGFloat(parts.count - 1) * 7, height: 32)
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
    override func mouseDown(with event: NSEvent) {}
    override func mouseUp(with event: NSEvent) {
        if bounds.contains(convert(event.locationInWindow, from: nil)) { pressed?() }
    }

    override func accessibilityPerformPress() -> Bool {
        DispatchQueue.main.async { [weak self] in self?.pressed?() }
        return true
    }

    private func drawSymbol(_ symbol: Symbol, at x: CGFloat, color: NSColor) {
        let top = bounds.midY - 8
        switch symbol {
        case .menu:
            let path = NSBezierPath()
            path.move(to: CGPoint(x: x + 4, y: top + 6))
            path.line(to: CGPoint(x: x + 12, y: top + 6))
            path.line(to: CGPoint(x: x + 8, y: top + 11))
            path.close()
            color.setFill()
            path.fill()
        case .pointer:
            // The 18 pt pointer symbol drawn at 16 pt.
            NSGraphicsContext.saveGraphicsState()
            let transform = NSAffineTransform()
            transform.translateX(by: x, yBy: top)
            transform.scale(by: 16.0 / 18.0)
            transform.concat()
            CaptureBarIcon.pointer.draw(at: .zero, color: color)
            NSGraphicsContext.restoreGraphicsState()
        }
    }

    override func draw(_ dirtyRect: NSRect) {
        let colors = palette
        if hovering {
            colors.hover.setFill()
            NSBezierPath(roundedRect: bounds, xRadius: 8, yRadius: 8).fill()
        }
        let edge = NSBezierPath(roundedRect: bounds.insetBy(dx: 0.5, dy: 0.5), xRadius: 7.5, yRadius: 7.5)
        edge.lineWidth = 1
        (hovering ? colors.ink : colors.control).setStroke()
        edge.stroke()
        let baseline = bounds.midY + CaptureBarType.baselineBelowCenter
        var x: CGFloat = 10
        if let leading {
            drawSymbol(leading, at: x, color: colors.ink)
            x += 16 + 7
        }
        CaptureBarType.draw(label, font: CaptureBarType.regular, color: colors.muted, x: x, baseline: baseline)
        x += CaptureBarType.width(label, CaptureBarType.regular) + 7
        CaptureBarType.draw(value, font: CaptureBarType.strong, color: colors.ink, x: x, baseline: baseline)
        x += CaptureBarType.width(value, CaptureBarType.strong) + 7
        if let key {
            CaptureKeyBadge.draw(key, in: CGRect(x: x, y: bounds.midY - 11, width: 24, height: 22), color: colors.ink)
            x += 24 + 7
        }
        if let trailing { drawSymbol(trailing, at: x, color: colors.ink) }
    }
}

/// `.cbtn.hi { outline: 3px solid var(--signal); outline-offset: 2px }` around the gold button, drawn
/// over the bar as the browser draws an outline.
@MainActor
final class CaptureFocusRing: NSView {
    var target: (() -> CGRect?)?
    override var isFlipped: Bool { true }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    override func draw(_ dirtyRect: NSRect) {
        guard let frame = target?() else { return }
        let path = NSBezierPath(roundedRect: frame.insetBy(dx: -3.5, dy: -3.5), xRadius: 12.5, yRadius: 12.5)
        path.lineWidth = 3
        CaptureBarPalette(for: self).signal.setStroke()
        path.stroke()
    }
}
