import AppKit
import QuartzCore

/// Round 120's colors for the scrolling capture bar, the result and the marks on the area, light and dark.
enum ScrollStyle {
    private static func color(_ light: UInt32, _ dark: UInt32) -> NSColor {
        NSColor(name: nil) { appearance in
            let value = appearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua ? dark : light
            return NSColor(srgbRed: CGFloat((value >> 16) & 255) / 255, green: CGFloat((value >> 8) & 255) / 255,
                           blue: CGFloat(value & 255) / 255, alpha: 1)
        }
    }
    static let floating = color(0xfdfcf8, 0x182440)
    static let ink = color(0x0c1322, 0xdfe4ee)
    static let muted = color(0x4d5158, 0xa8aeba)
    static let control = color(0x767c8d, 0x6b7ea8)
    static let signal = color(0x715715, 0xc2a35c)
    static let onSignal = color(0xffffff, 0x0c1322)
    static let well = color(0xdedacf, 0x0b1226)
    static let edge = color(0x53575e, 0x9399a5)
    /// The ground of round 120.1's block at the maximum (`--hover`).
    static let hover = color(0xe4dbc5, 0x2a3a60)
    /// The ground of the list of the four ways (`--menu`).
    static let menu = color(0xf6f4ee, 0x182440)

    static func text(_ string: String, size: CGFloat = 16, weight: NSFont.Weight = .regular,
                     color: NSColor = ink, wraps: Bool = false) -> NSTextField {
        let field = wraps ? NSTextField(wrappingLabelWithString: string) : NSTextField(labelWithString: string)
        field.font = .systemFont(ofSize: size, weight: weight)
        field.textColor = color
        return field
    }
}

/// A button with its key shown beside its name, as round 119 and 120 draw them: gold when it is what
/// Return does.
final class ScrollKeyButton: NSButton {
    private let key: String
    var primary: Bool { didSet { needsDisplay = true } }
    /// Round 120.2: the gold button shows ↩ in place of its own letter (which still works).
    var showsReturn = false { didSet { needsDisplay = true } }
    private var shownKey: String { showsReturn ? "↩" : key }
    /// On round 120.1's block the plain button's edge is the darker `--border`, for 3:1 on its ground.
    var edged = false { didSet { needsDisplay = true } }

    init(_ title: String, key: String, primary: Bool = false, target: AnyObject?, action: Selector?) {
        self.key = key
        self.primary = primary
        super.init(frame: .zero)
        self.title = title
        self.target = target
        self.action = action
        isBordered = false
        setButtonType(.momentaryPushIn)
        setAccessibilityLabel(title)
        setAccessibilityHelp("Key \(key)")
    }

    required init?(coder: NSCoder) { fatalError() }

    private var titleFont: NSFont { .systemFont(ofSize: 16, weight: primary ? .semibold : .medium) }
    private let keyFont = NSFont.systemFont(ofSize: 15, weight: .medium)
    private var titleSize: CGSize { (title as NSString).size(withAttributes: [.font: titleFont]) }
    private var keySize: CGSize { (shownKey as NSString).size(withAttributes: [.font: keyFont]) }
    /// The badge keeps the width of the wider of its letter and ↩, and the title the width of its bold
    /// form, so nothing shifts while the gold moves.
    private var badgeWidth: CGFloat {
        max(22, max((key as NSString).size(withAttributes: [.font: keyFont]).width,
                    ("↩" as NSString).size(withAttributes: [.font: keyFont]).width) + 12)
    }

    override var intrinsicContentSize: NSSize {
        let bold = (title as NSString).size(withAttributes: [.font: NSFont.systemFont(ofSize: 16, weight: .semibold)]).width
        return NSSize(width: (14 + bold + 10 + badgeWidth + 10).rounded(.up), height: 40)
    }

    override func draw(_ dirtyRect: NSRect) {
        let body = bounds.insetBy(dx: 2, dy: 2)
        let shape = NSBezierPath(roundedRect: body, xRadius: 8, yRadius: 8)
        let foreground = primary ? ScrollStyle.onSignal : ScrollStyle.ink
        if primary {
            ScrollStyle.signal.setFill()
            shape.fill()
            // A ring outside the gold, as the bars draw the button Return presses.
            let ring = NSBezierPath(roundedRect: bounds.insetBy(dx: 0.75, dy: 0.75), xRadius: 9.5, yRadius: 9.5)
            ring.lineWidth = 1.5
            ScrollStyle.signal.setStroke()
            ring.stroke()
        } else {
            (isHighlighted ? ScrollStyle.well : ScrollStyle.floating).setFill()
            shape.fill()
            shape.lineWidth = 1
            (edged ? ScrollStyle.edge : ScrollStyle.control).setStroke()
            shape.stroke()
        }
        let title = self.title as NSString
        let size = titleSize
        title.draw(at: NSPoint(x: body.minX + 12, y: body.midY - size.height / 2),
                   withAttributes: [.font: titleFont, .foregroundColor: foreground])
        // A button with no letter (Continue with Auto Scroll) shows no badge until it is gold.
        guard !shownKey.isEmpty else { return }
        let keyWidth = badgeWidth
        let badge = NSRect(x: body.maxX - 10 - keyWidth, y: body.midY - 12, width: keyWidth, height: 24)
        let outline = NSBezierPath(roundedRect: badge, xRadius: 5, yRadius: 5)
        outline.lineWidth = 1.2
        foreground.setStroke()
        outline.stroke()
        (shownKey as NSString).draw(at: NSPoint(x: badge.midX - keySize.width / 2, y: badge.midY - keySize.height / 2),
                               withAttributes: [.font: keyFont, .foregroundColor: foreground])
    }
}

/// Round 120.2's line right above a row of buttons: "[←] [→] or [space] moves the gold to another button."
final class GoldKeysLine: NSStackView {
    init() {
        super.init(frame: .zero)
        func badge(_ key: String) -> NSView {
            let label = ScrollStyle.text(key, weight: .medium)
            label.alignment = .center
            label.wantsLayer = true
            label.layer?.borderWidth = 1
            label.layer?.cornerRadius = 6
            label.translatesAutoresizingMaskIntoConstraints = false
            label.widthAnchor.constraint(greaterThanOrEqualToConstant: 26).isActive = true
            return label
        }
        for view in [badge("←"), badge("→"), ScrollStyle.text("or"), badge("space"),
                     ScrollStyle.text("moves the gold to another button.")] { addArrangedSubview(view) }
        spacing = 6
        setAccessibilityElement(true)
        setAccessibilityRole(.staticText)
        setAccessibilityLabel("Left arrow, right arrow or space moves the gold to another button.")
    }

    required init?(coder: NSCoder) { fatalError() }

    override func updateLayer() {
        super.updateLayer()
        for case let label as NSTextField in arrangedSubviews { label.layer?.borderColor = ScrollStyle.ink.cgColor }
    }
    override var wantsUpdateLayer: Bool { true }
    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        effectiveAppearance.performAsCurrentDrawingAppearance {
            for case let label as NSTextField in arrangedSubviews { label.layer?.borderColor = ScrollStyle.ink.cgColor }
        }
    }
}

/// Round 120.2: at the maximum, the preview ends with a gold line under part 1's last row, "↑ Part 1 ends
/// here" and "Part 2 will start here ↓", and the next rows of the page dimmed under it. Drawn in the
/// preview only: never in the picture that is copied, saved or opened.
final class PartEndLine: NSView {
    private let part: Int
    /// The page goes on above the part (it was scrolled up by hand): the line is over its first row.
    private let above: Bool
    init(part: Int, width: CGFloat, above: Bool = false) {
        self.part = part
        self.above = above
        super.init(frame: CGRect(x: 0, y: 0, width: width, height: 34))
        setAccessibilityElement(true)
        setAccessibilityRole(.staticText)
        setAccessibilityLabel("Part \(part) ends here. Part \(part + 1) will start here.")
    }
    required init?(coder: NSCoder) { fatalError() }
    override func draw(_ dirtyRect: NSRect) {
        ScrollStyle.signal.setFill()
        NSBezierPath(roundedRect: bounds, xRadius: 4, yRadius: 4).fill()
        let font = NSFont.systemFont(ofSize: 16, weight: .semibold)
        let attributes: [NSAttributedString.Key: Any] = [.font: font, .foregroundColor: ScrollStyle.onSignal]
        let left = "\(above ? "↓" : "↑") Part \(part) ends here" as NSString
        let right = "Part \(part + 1) will start here \(above ? "↑" : "↓")" as NSString
        let height = left.size(withAttributes: attributes).height
        left.draw(at: CGPoint(x: 12, y: (bounds.height - height) / 2), withAttributes: attributes)
        right.draw(at: CGPoint(x: bounds.width - 12 - right.size(withAttributes: attributes).width, y: (bounds.height - height) / 2),
                   withAttributes: attributes)
    }
}

/// The rounded floating surface of the bar.
final class ScrollSurface: NSView {
    override func draw(_ dirtyRect: NSRect) {
        let shape = NSBezierPath(roundedRect: bounds.insetBy(dx: 0.5, dy: 0.5), xRadius: 14, yRadius: 14)
        ScrollStyle.floating.setFill()
        shape.fill()
        shape.lineWidth = 1
        ScrollStyle.edge.setStroke()
        shape.stroke()
    }
}

/// Round 120.1's block at the maximum, right under the message and above the picture: a down arrow,
/// "Not finished yet. Capture the rest as part 2.", "It starts exactly where part 1 ends." and the two
/// ways to continue. Gold-edged; the only gold in the panel but the button Return presses.
final class ContinueBlock: NSView {
    /// `arrow`: the way the page goes on ("arrow.down"; "arrow.up" after scrolling up by hand).
    init(part: Int, buttons: [NSView], arrow symbol: String = "arrow.down") {
        super.init(frame: .zero)
        let arrow = NSImageView(image: NSImage(systemSymbolName: symbol, accessibilityDescription: nil)?
            .withSymbolConfiguration(.init(pointSize: 30, weight: .semibold)) ?? NSImage())
        arrow.contentTintColor = ScrollStyle.ink
        arrow.setAccessibilityElement(false)
        let title = ScrollStyle.text("Not finished yet. Capture the rest as part \(part + 1).", size: 18, weight: .semibold, wraps: true)
        let line = ScrollStyle.text("It starts exactly where part \(part) ends.", wraps: true)
        title.preferredMaxLayoutWidth = 420
        line.preferredMaxLayoutWidth = 420
        let words = NSStackView(views: [title, line])
        words.orientation = .vertical
        words.alignment = .leading
        words.spacing = 2
        for case let button as ScrollKeyButton in buttons { button.edged = true }
        let row = NSStackView(views: [arrow, words, NSView()] + buttons)
        row.alignment = .centerY
        row.spacing = 12
        row.edgeInsets = NSEdgeInsets(top: 10, left: 14, bottom: 10, right: 12)
        row.translatesAutoresizingMaskIntoConstraints = false
        addSubview(row)
        NSLayoutConstraint.activate([row.leadingAnchor.constraint(equalTo: leadingAnchor),
                                     row.trailingAnchor.constraint(equalTo: trailingAnchor),
                                     row.topAnchor.constraint(equalTo: topAnchor),
                                     row.bottomAnchor.constraint(equalTo: bottomAnchor)])
        setAccessibilityElement(true)
        setAccessibilityRole(.group)
        setAccessibilityLabel("Not finished yet")
    }

    required init?(coder: NSCoder) { fatalError() }

    override func draw(_ dirtyRect: NSRect) {
        let shape = NSBezierPath(roundedRect: bounds.insetBy(dx: 1, dy: 1), xRadius: 10, yRadius: 10)
        ScrollStyle.hover.setFill()
        shape.fill()
        shape.lineWidth = 2
        ScrollStyle.signal.setStroke()
        shape.stroke()
    }
}

/// "Picture shows: The page only · Everything selected".
final class PictureShowsControl: NSView {
    private let segments = NSSegmentedControl(labels: ["The page only", "Everything selected"],
                                              trackingMode: .selectOne, target: nil, action: nil)
    var changed: ((Bool) -> Void)?
    var everything: Bool {
        get { segments.selectedSegment == 1 }
        set { segments.selectedSegment = newValue ? 1 : 0 }
    }

    override init(frame: NSRect) {
        super.init(frame: frame)
        let label = ScrollStyle.text("Picture shows", color: ScrollStyle.muted)
        segments.font = .systemFont(ofSize: 16, weight: .medium)
        segments.controlSize = .large
        segments.selectedSegmentBezelColor = ScrollStyle.signal
        segments.target = self
        segments.action = #selector(pick)
        segments.setAccessibilityLabel("Picture shows")
        let row = NSStackView(views: [label, segments])
        row.spacing = 8
        row.translatesAutoresizingMaskIntoConstraints = false
        addSubview(row)
        NSLayoutConstraint.activate([row.leadingAnchor.constraint(equalTo: leadingAnchor),
                                     row.trailingAnchor.constraint(equalTo: trailingAnchor),
                                     row.topAnchor.constraint(equalTo: topAnchor),
                                     row.bottomAnchor.constraint(equalTo: bottomAnchor)])
    }

    required init?(coder: NSCoder) { fatalError() }
    @objc private func pick() { changed?(everything) }
}

/// A mark on the selected area: the arrow of the way it scrolls by itself, moving while it scrolls, or
/// "Scroll the page now" with a mouse whose wheel turns, while the user has to act. A borderless window
/// that ignores the pointer and is left out of the picture.
@MainActor
final class ScrollAreaMark {
    enum Kind { case arrow(dx: CGFloat, dy: CGFloat), coach(String) }
    let window: NSWindow
    private let content: NSView
    private let preferredFrame: CGRect

    init(_ kind: Kind, in region: CGRect) {
        let size: CGSize
        switch kind {
        case .arrow: size = CGSize(width: 64, height: 64)
        case .coach(let words):
            let width = (words as NSString).size(withAttributes: [.font: NSFont.systemFont(ofSize: 18, weight: .semibold)]).width
            size = CGSize(width: width + 84, height: 56)
        }
        var origin = CGPoint(x: region.midX - size.width / 2, y: region.midY - size.height / 2)
        if case .arrow(let dx, let dy) = kind {
            // 40 pt in from the bottom edge, the right edge or the bottom right corner.
            origin.x = dx > 0 ? region.maxX - 40 - size.width / 2 : dx < 0 ? region.minX + 40 - size.width / 2 : region.midX - size.width / 2
            origin.y = dy < 0 ? region.minY + 40 - size.height / 2 : dy > 0 ? region.maxY - 40 - size.height / 2 : region.midY - size.height / 2
        }
        preferredFrame = CGRect(origin: origin, size: size)
        window = NSWindow(contentRect: preferredFrame, styleMask: .borderless, backing: .buffered, defer: false)
        CaptureFrame.excludeFromCapture(window)
        window.backgroundColor = .clear
        window.isOpaque = false
        window.hasShadow = false
        window.ignoresMouseEvents = true
        window.level = .floating
        window.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle]
        window.isReleasedWhenClosed = false
        switch kind {
        case .arrow(let dx, let dy): content = ArrowDisc(dx: dx, dy: dy)
        case .coach(let words): content = Coach(words: words)
        }
        content.frame = CGRect(origin: .zero, size: size)
        content.wantsLayer = true
        window.contentView = content
    }

    func stage() {
        window.alphaValue = 0
        window.orderFrontRegardless()
    }

    func reveal() {
        window.alphaValue = 1
        // Bounded to the capture: the motion stops when the mark closes.
        if let disc = content as? ArrowDisc { disc.startMoving() }
        if let coach = content as? Coach { coach.startMoving() }
    }

    func place(in region: CGRect, clearOf controls: CGRect) {
        let clearance = controls.insetBy(dx: -8, dy: -8)
        var frame = preferredFrame
        if frame.intersects(clearance) {
            let (x, y) = (frame.minX, frame.minY)
            let origins = [
                CGPoint(x: x, y: clearance.maxY),
                CGPoint(x: clearance.minX - frame.width, y: y),
                CGPoint(x: clearance.maxX, y: y),
                CGPoint(x: x, y: clearance.minY - frame.height)
            ]
            guard let clear = origins.map({ CGRect(origin: $0, size: frame.size) }).first(where: region.contains) else {
                window.orderOut(nil)
                return
            }
            frame = clear
        }
        window.setFrameOrigin(frame.origin)
        if !window.isVisible { window.orderFrontRegardless() }
    }

    func close() { window.orderOut(nil); window.close() }

    private final class ArrowDisc: NSView {
        let dx: CGFloat, dy: CGFloat
        private let arrow = CAShapeLayer()
        init(dx: CGFloat, dy: CGFloat) { self.dx = dx; self.dy = dy; super.init(frame: .zero) }
        required init?(coder: NSCoder) { fatalError() }
        override func draw(_ dirtyRect: NSRect) {
            let disc = NSBezierPath(ovalIn: bounds.insetBy(dx: 4, dy: 4))
            ScrollStyle.signal.setFill()
            disc.fill()
            // A two-tone ring, so the disc shows on any page.
            NSColor(srgbRed: 0.05, green: 0.07, blue: 0.13, alpha: 1).setStroke()
            disc.lineWidth = 3
            disc.stroke()
            let inner = NSBezierPath(ovalIn: bounds.insetBy(dx: 6, dy: 6))
            NSColor.white.setStroke()
            inner.lineWidth = 1.5
            inner.stroke()
        }
        func startMoving() {
            guard let layer else { return }
            let path = CGMutablePath()
            let c = CGPoint(x: bounds.midX, y: bounds.midY)
            let length: CGFloat = 13
            let unit = CGPoint(x: dx / hypot(dx, dy), y: dy / hypot(dx, dy))
            let tip = CGPoint(x: c.x + unit.x * length, y: c.y + unit.y * length)
            let tail = CGPoint(x: c.x - unit.x * length, y: c.y - unit.y * length)
            path.move(to: tail); path.addLine(to: tip)
            let side = CGPoint(x: -unit.y, y: unit.x)
            path.move(to: CGPoint(x: tip.x - unit.x * 8 + side.x * 8, y: tip.y - unit.y * 8 + side.y * 8))
            path.addLine(to: tip)
            path.addLine(to: CGPoint(x: tip.x - unit.x * 8 - side.x * 8, y: tip.y - unit.y * 8 - side.y * 8))
            arrow.path = path
            arrow.strokeColor = ScrollStyle.onSignal.usingColorSpace(.sRGB)?.cgColor
            arrow.fillColor = nil
            arrow.lineWidth = 3.5
            arrow.lineCap = .round
            arrow.lineJoin = .round
            arrow.frame = bounds
            layer.addSublayer(arrow)
            let move = CABasicAnimation(keyPath: "transform.translation")
            move.fromValue = NSValue(size: .zero)
            move.toValue = NSValue(size: NSSize(width: unit.x * 5, height: unit.y * 5))
            move.duration = 0.6
            move.autoreverses = true
            move.repeatCount = .infinity
            arrow.add(move, forKey: "move")
        }
    }

    private final class Coach: NSView {
        let words: String
        private let wheel = CALayer()
        init(words: String) { self.words = words; super.init(frame: .zero) }
        required init?(coder: NSCoder) { fatalError() }
        override func draw(_ dirtyRect: NSRect) {
            let pill = NSBezierPath(roundedRect: bounds.insetBy(dx: 1, dy: 1), xRadius: 28, yRadius: 28)
            ScrollStyle.floating.setFill()
            pill.fill()
            ScrollStyle.signal.setStroke()
            pill.lineWidth = 2
            pill.stroke()
            let mouse = NSBezierPath(roundedRect: NSRect(x: 22, y: bounds.midY - 15, width: 20, height: 30), xRadius: 10, yRadius: 10)
            ScrollStyle.ink.setStroke()
            mouse.lineWidth = 2
            mouse.stroke()
            let font = NSFont.systemFont(ofSize: 18, weight: .semibold)
            let size = (words as NSString).size(withAttributes: [.font: font])
            (words as NSString).draw(at: NSPoint(x: 58, y: bounds.midY - size.height / 2),
                                     withAttributes: [.font: font, .foregroundColor: ScrollStyle.ink])
        }
        func startMoving() {
            guard let layer else { return }
            wheel.frame = CGRect(x: 30, y: bounds.midY + 2, width: 4, height: 8)
            wheel.cornerRadius = 2
            wheel.backgroundColor = ScrollStyle.signal.usingColorSpace(.sRGB)?.cgColor
            layer.addSublayer(wheel)
            let turn = CABasicAnimation(keyPath: "position.y")
            turn.fromValue = bounds.midY + 6
            turn.toValue = bounds.midY - 4
            turn.duration = 0.7
            turn.repeatCount = .infinity
            wheel.add(turn, forKey: "turn")
        }
    }
}

/// Round 120's four ways to scroll, as a list under the Scrolling Capture… button (beside the area when
/// there is no room under it, above the button when neither fits) and as arrows on the area itself:
/// ↓ at the bottom, → on the right, ↘ in the corner, each 40 pt in from its edge. Auto Scroll Down is
/// first and gold and wears the Return badge, so S, Return captures a whole page. ↑ ↓ or the pointer move
/// the gold in the list and to the matching arrow; Return or a click starts that way; a click on an arrow
/// starts it at once; Esc or a click anywhere else closes the list. A selection under 170 × 130 pt
/// shows the list only. On a selection that small the discs lie partly over each other: a click or the
/// pointer is the arrow's whose middle is nearest, so each arrow is reached at its own middle, and the
/// gold one is drawn on top. It covers the capture canvas, in its flipped coordinates.
@MainActor
final class ScrollWays: NSView {
    var pick: ((Int) -> Void)?
    var closed: (() -> Void)?
    private let modes = ScrollingCapture.Mode.allCases
    private let list = ListSurface()
    private var rows: [WayRow] = []
    private var discs: [WayDisc] = []
    private(set) var highlighted = 0 { didSet { if highlighted != oldValue { mark() } } }
    override var isFlipped: Bool { true }

    init(frame: CGRect, area: CGRect, under anchor: CGRect) {
        super.init(frame: frame)
        // The list: each line says what it does; Scroll Manually below a divider.
        var y: CGFloat = 5
        var width: CGFloat = 0
        for (index, mode) in modes.enumerated() {
            if mode == .manual { y += 11 }
            let row = WayRow(mode: mode)
            row.pressed = { [weak self] in self?.choose(index) }
            row.hovered = { [weak self] in self?.highlighted = index }
            row.frame.origin = CGPoint(x: 5, y: y)
            y += row.frame.height
            width = max(width, row.frame.width)
            rows.append(row)
        }
        for row in rows { row.frame.size.width = width; list.addSubview(row) }
        list.frame.size = CGSize(width: width + 10, height: y + 5)
        list.wantsLayer = true
        list.layer?.cornerRadius = 9
        list.layer?.borderWidth = 1
        list.shadow = {
            let shadow = NSShadow()
            shadow.shadowBlurRadius = 17
            shadow.shadowOffset = CGSize(width: 0, height: -14)
            shadow.shadowColor = NSColor.black.withAlphaComponent(0.35)
            return shadow
        }()
        list.setAccessibilityElement(true)
        list.setAccessibilityRole(.menu)
        list.setAccessibilityLabel("Ways to scroll")
        let divider = NSBox(frame: CGRect(x: 13, y: rows[3].frame.minY - 6, width: width - 16, height: 1))
        divider.boxType = .custom
        divider.borderWidth = 0
        divider.fillColor = ScrollStyle.control
        list.addSubview(divider)
        addSubview(list)
        list.frame.origin = Self.place(list.frame.size, under: anchor, beside: area, in: frame)
        // The arrows on the area, when it is large enough to hold them (round 120: 170 × 130 pt).
        if area.width >= 170, area.height >= 130 {
            let right = area.maxX - 34
            let bottom = area.maxY - 34
            // A gold disc and a plain disc need 58 points between their centers.
            let gap: CGFloat = 60
            for (index, mode) in modes.enumerated() {
                let at: CGPoint
                switch mode {
                case .down: at = CGPoint(x: min(area.midX, right - gap), y: bottom)
                case .right: at = CGPoint(x: right, y: min(area.midY, bottom - gap))
                case .both: at = CGPoint(x: right, y: bottom)
                case .manual: continue
                }
                let disc = WayDisc(mode: mode, center: at)
                disc.pressed = { [weak self] in self?.choose(index) }
                discs.append(disc)
                addSubview(disc)
            }
        }
        addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseMoved, .activeAlways, .inVisibleRect], owner: self, userInfo: nil))
        mark()
        applyAppearance()
    }

    required init?(coder: NSCoder) { fatalError() }

    /// The arrow at a place on the canvas: of the discs the place is on, the one whose middle is nearest.
    private func disc(at place: CGPoint) -> WayDisc? {
        discs.filter { hypot(place.x - $0.center.x, place.y - $0.center.y) <= $0.frame.width / 2 }
            .min { hypot(place.x - $0.center.x, place.y - $0.center.y) < hypot(place.x - $1.center.x, place.y - $1.center.y) }
    }

    override func hitTest(_ point: NSPoint) -> NSView? {
        guard let hit = super.hitTest(point) else { return nil }
        // A disc's corner outside its circle is the canvas; where two discs overlap, the nearer one.
        guard hit is WayDisc else { return hit }
        return disc(at: convert(point, from: superview)) ?? self
    }

    override func mouseMoved(with event: NSEvent) {
        let place = convert(event.locationInWindow, from: nil)
        guard hitTest(superview?.convert(place, from: self) ?? place) is WayDisc, let disc = disc(at: place),
              let index = modes.firstIndex(of: disc.mode) else { return }
        highlighted = index
    }

    /// Under the button; beside the area when there is no room under it; above the button, on the area,
    /// only when neither fits.
    private static func place(_ size: CGSize, under anchor: CGRect, beside area: CGRect, in bounds: CGRect) -> CGPoint {
        let room = bounds.insetBy(dx: 8, dy: 8)
        let x = min(max(room.minX, anchor.minX), room.maxX - size.width)
        let below = CGRect(origin: CGPoint(x: x, y: anchor.maxY + 6), size: size)
        if room.contains(below) { return below.origin }
        let y = min(max(room.minY, area.maxY - size.height), room.maxY - size.height)
        for side in [CGPoint(x: area.maxX + 12, y: y), CGPoint(x: area.minX - 12 - size.width, y: y)]
            where room.contains(CGRect(origin: side, size: size)) {
            return side
        }
        return CGPoint(x: x, y: max(room.minY, anchor.minY - 6 - size.height))
    }

    private func mark() {
        for (index, row) in rows.enumerated() { row.gold = index == highlighted }
        for disc in discs {
            disc.gold = modes[highlighted] == disc.mode
            // The gold arrow on top, where discs overlap on a small selection.
            if disc.gold, subviews.last !== disc { addSubview(disc, positioned: .above, relativeTo: nil) }
        }
    }

    private func choose(_ index: Int) {
        let pick = self.pick
        close()
        pick?(index)
    }

    func close() {
        removeFromSuperview()
        closed?()
        closed = nil
    }

    /// ↑ ↓ move the gold, Return starts it, Esc closes the list. Every other key is the list's too.
    func handleKey(_ event: NSEvent) -> Bool {
        guard !event.modifierFlags.contains(.command) else { return false }
        switch event.keyCode {
        case 125: highlighted = (highlighted + 1) % modes.count
        case 126: highlighted = (highlighted + modes.count - 1) % modes.count
        case 36, 76: if !event.isARepeat { choose(highlighted) }
        case 53: if !event.isARepeat { close() }
        default: break
        }
        return true
    }

    /// A click anywhere but on the list or an arrow closes the list, as a menu does.
    override func mouseDown(with event: NSEvent) { close() }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        applyAppearance()
    }

    private func applyAppearance() {
        effectiveAppearance.performAsCurrentDrawingAppearance {
            list.layer?.backgroundColor = ScrollStyle.menu.cgColor
            list.layer?.borderColor = ScrollStyle.edge.cgColor
        }
    }

    private static func symbol(_ mode: ScrollingCapture.Mode) -> String {
        switch mode {
        case .down: "arrow.down"
        case .right: "arrow.right"
        case .both: "arrow.down.right"
        case .manual: "computermouse"
        }
    }

    /// The list's ground: a click on its edge is no click outside it.
    private final class ListSurface: NSView {
        override var isFlipped: Bool { true }
        override func mouseDown(with event: NSEvent) {}
    }

    /// One line of the list: its arrow, its name, what it does and, when gold, the Return badge.
    private final class WayRow: NSView {
        let mode: ScrollingCapture.Mode
        var pressed: (() -> Void)?
        var hovered: (() -> Void)?
        var gold = false { didSet { if gold != oldValue { needsDisplay = true } } }
        private let titleFont = NSFont.systemFont(ofSize: 16, weight: .semibold)
        private let detailFont = NSFont.systemFont(ofSize: 16)
        private let keyFont = NSFont.systemFont(ofSize: 16, weight: .medium)
        override var isFlipped: Bool { true }

        init(mode: ScrollingCapture.Mode) {
            self.mode = mode
            super.init(frame: .zero)
            let words = max((mode.title as NSString).size(withAttributes: [.font: titleFont]).width,
                            (mode.detail as NSString).size(withAttributes: [.font: detailFont]).width)
            frame.size = CGSize(width: (10 + 26 + 12 + words + 24 + 34 + 14).rounded(.up), height: 62)
            setAccessibilityElement(true)
            setAccessibilityRole(.menuItem)
            setAccessibilityLabel(mode.title)
            setAccessibilityHelp(mode.detail)
            addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .mouseMoved, .activeAlways, .inVisibleRect],
                                           owner: self, userInfo: nil))
        }

        required init?(coder: NSCoder) { fatalError() }

        override func mouseEntered(with event: NSEvent) { hovered?() }
        override func mouseMoved(with event: NSEvent) { hovered?() }
        override func mouseDown(with event: NSEvent) {}
        override func mouseUp(with event: NSEvent) {
            if bounds.contains(convert(event.locationInWindow, from: nil)) { pressed?() }
        }
        override func accessibilityPerformPress() -> Bool { pressed?(); return true }

        override func draw(_ dirtyRect: NSRect) {
            let ink = gold ? ScrollStyle.onSignal : ScrollStyle.ink
            if gold {
                ScrollStyle.signal.setFill()
                NSBezierPath(roundedRect: bounds, xRadius: 5, yRadius: 5).fill()
            }
            if let image = NSImage(systemSymbolName: ScrollWays.symbol(mode), accessibilityDescription: nil)?
                .withSymbolConfiguration(.init(pointSize: 21, weight: .semibold)) {
                let tinted = NSImage(size: image.size, flipped: false) { rect in
                    image.draw(in: rect)
                    ink.set()
                    rect.fill(using: .sourceAtop)
                    return true
                }
                tinted.draw(in: CGRect(x: 10 + (26 - image.size.width) / 2, y: (bounds.height - image.size.height) / 2,
                                       width: image.size.width, height: image.size.height),
                            from: .zero, operation: .sourceOver, fraction: 1, respectFlipped: true, hints: nil)
            }
            (mode.title as NSString).draw(at: CGPoint(x: 48, y: 8), withAttributes: [.font: titleFont, .foregroundColor: ink])
            (mode.detail as NSString).draw(at: CGPoint(x: 48, y: 31),
                                           withAttributes: [.font: detailFont, .foregroundColor: gold ? ScrollStyle.onSignal : ScrollStyle.muted])
            guard gold else { return }
            let badge = CGRect(x: bounds.maxX - 14 - 34, y: bounds.midY - 12, width: 34, height: 24)
            let outline = NSBezierPath(roundedRect: badge, xRadius: 6, yRadius: 6)
            outline.lineWidth = 1
            ink.setStroke()
            outline.stroke()
            let size = ("↩" as NSString).size(withAttributes: [.font: keyFont])
            ("↩" as NSString).draw(at: CGPoint(x: badge.midX - size.width / 2, y: badge.midY - size.height / 2),
                                   withAttributes: [.font: keyFont, .foregroundColor: ink])
        }
    }

    /// An arrow on the area: a disc with a two-tone ring, so it shows on any page; gold and larger when it
    /// is the way Return starts.
    private final class WayDisc: NSView {
        let mode: ScrollingCapture.Mode
        let center: CGPoint
        var pressed: (() -> Void)?
        var gold = false {
            didSet {
                guard gold != oldValue else { return }
                let side: CGFloat = gold ? 66 : 54
                frame = CGRect(x: center.x - side / 2, y: center.y - side / 2, width: side, height: side)
                needsDisplay = true
            }
        }

        init(mode: ScrollingCapture.Mode, center: CGPoint) {
            self.mode = mode
            self.center = center
            super.init(frame: CGRect(x: center.x - 27, y: center.y - 27, width: 54, height: 54))
            setAccessibilityElement(true)
            setAccessibilityRole(.button)
            setAccessibilityLabel(mode.title + " arrow")
        }

        required init?(coder: NSCoder) { fatalError() }

        override func mouseDown(with event: NSEvent) { pressed?() }
        override func accessibilityPerformPress() -> Bool { pressed?(); return true }

        override func draw(_ dirtyRect: NSRect) {
            // 46 pt (58 when gold) with a 2 pt light ring and a 1.5 pt dark ring outside it.
            let disc = bounds.insetBy(dx: 4, dy: 4)
            NSColor(srgbRed: 12 / 255, green: 19 / 255, blue: 34 / 255, alpha: 1).setFill()
            NSBezierPath(ovalIn: disc.insetBy(dx: -3.5, dy: -3.5).insetBy(dx: 0.5, dy: 0.5)).fill()
            NSColor(srgbRed: 253 / 255, green: 252 / 255, blue: 248 / 255, alpha: 1).setFill()
            NSBezierPath(ovalIn: disc.insetBy(dx: -2, dy: -2)).fill()
            (gold ? ScrollStyle.signal : ScrollStyle.floating).setFill()
            NSBezierPath(ovalIn: disc).fill()
            let ink = gold ? ScrollStyle.onSignal : ScrollStyle.ink
            guard let image = NSImage(systemSymbolName: ScrollWays.symbol(mode), accessibilityDescription: mode.title)?
                .withSymbolConfiguration(.init(pointSize: gold ? 26 : 22, weight: .semibold)) else { return }
            let tinted = NSImage(size: image.size, flipped: false) { rect in
                image.draw(in: rect)
                ink.set()
                rect.fill(using: .sourceAtop)
                return true
            }
            tinted.draw(in: CGRect(x: bounds.midX - image.size.width / 2, y: bounds.midY - image.size.height / 2,
                                   width: image.size.width, height: image.size.height),
                        from: .zero, operation: .sourceOver, fraction: 1, respectFlipped: true, hints: nil)
        }
    }
}
