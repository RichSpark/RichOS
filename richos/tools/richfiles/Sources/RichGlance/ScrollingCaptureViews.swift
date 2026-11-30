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
    var primary: Bool { didSet { needsDisplay = true; invalidateIntrinsicContentSize() } }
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
    private var keySize: CGSize { (key as NSString).size(withAttributes: [.font: keyFont]) }

    override var intrinsicContentSize: NSSize {
        NSSize(width: (14 + titleSize.width + 10 + max(22, keySize.width + 12) + 10).rounded(.up), height: 40)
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
        let keyWidth = max(22, keySize.width + 12)
        let badge = NSRect(x: body.maxX - 10 - keyWidth, y: body.midY - 12, width: keyWidth, height: 24)
        let outline = NSBezierPath(roundedRect: badge, xRadius: 5, yRadius: 5)
        outline.lineWidth = 1.2
        foreground.setStroke()
        outline.stroke()
        (key as NSString).draw(at: NSPoint(x: badge.midX - keySize.width / 2, y: badge.midY - keySize.height / 2),
                               withAttributes: [.font: keyFont, .foregroundColor: foreground])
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
    init(part: Int, buttons: [NSView]) {
        super.init(frame: .zero)
        let arrow = NSImageView(image: NSImage(systemSymbolName: "arrow.down", accessibilityDescription: nil)?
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
            origin.x = dx > 0 ? region.maxX - 40 - size.width / 2 : region.midX - size.width / 2
            origin.y = dy < 0 ? region.minY + 40 - size.height / 2 : region.midY - size.height / 2
        }
        window = NSWindow(contentRect: CGRect(origin: origin, size: size), styleMask: .borderless, backing: .buffered, defer: false)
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

    func show() {
        window.orderFrontRegardless()
        // Bounded to the capture: the motion stops when the mark closes.
        if let disc = content as? ArrowDisc { disc.startMoving() }
        if let coach = content as? Coach { coach.startMoving() }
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

