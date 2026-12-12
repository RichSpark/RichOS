import AppKit
import QuartzCore

/// Only cover the edges of the verified documents. An unrelated window,
/// missing member or overlapping layout must never get a guessed opening.
struct SweepOpening {
    let start: CGRect
    let end: CGRect

    static func plan(from current: [UUID: CGRect], to live: [UUID: CGRect], in bounds: CGRect) -> [Self]? {
        guard current.count > 1, current.keys == live.keys else { return nil }
        var openings: [Self] = []
        for (id, end) in live {
            guard bounds.contains(end), let tile = current[id],
                  !openings.contains(where: { $0.end.intersects(end) }) else { return nil }
            let start = tile.intersection(end)
            guard !start.isEmpty, start.width >= end.width * 0.75, start.height >= end.height * 0.75 else { return nil }
            openings.append(Self(start: start, end: end))
        }
        return openings.contains { $0.start != $0.end } ? openings : nil
    }
}

/// A temporary click-through edge and tint above the canvas. The documents
/// themselves stay at native resolution. Only the canvas can expose them,
/// by going behind them in the usual keyboard and stacking handoff.
@MainActor
final class SweepReveal: NSPanel {
    static let duration: TimeInterval = 0.15
    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }

    init?(canvas: NSWindow) {
        guard canvas.isVisible, !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion,
              !NSWorkspace.shared.accessibilityDisplayShouldReduceTransparency else { return nil }
        super.init(contentRect: canvas.frame, styleMask: [.borderless, .nonactivatingPanel],
                   backing: .buffered, defer: false)
        isOpaque = false
        backgroundColor = .clear
        hasShadow = false
        ignoresMouseEvents = true
        hidesOnDeactivate = false
        animationBehavior = .none
        collectionBehavior = [.transient, .ignoresCycle]
        level = .floating
        contentView?.wantsLayer = true
    }

    func play(_ openings: [SweepOpening], palette: DesktopDesign) {
        guard let host = contentView?.layer else { return }
        // Canvas coordinates are top-down. The panel has an unflipped view.
        func path(final: Bool, edges: Bool) -> CGPath {
            let result = CGMutablePath()
            for opening in openings {
                func local(_ rect: CGRect) -> CGRect {
                    CGRect(x: rect.minX, y: host.bounds.height - rect.maxY, width: rect.width, height: rect.height)
                }
                if edges { result.addRect(local(opening.end)) }
                result.addRoundedRect(in: local(final ? opening.end : opening.start), cornerWidth: 8, cornerHeight: 8)
            }
            return result
        }

        CATransaction.begin()
        CATransaction.setDisableActions(true)
        for edges in [true, false] {
            let layer = CAShapeLayer()
            layer.frame = host.bounds
            layer.fillRule = .evenOdd
            layer.fillColor = (edges ? palette.ground : palette.card).cgColor
            layer.opacity = 0
            layer.path = path(final: true, edges: edges)
            let expand = CABasicAnimation(keyPath: "path")
            expand.fromValue = path(final: false, edges: edges)
            expand.toValue = layer.path
            expand.duration = Self.duration
            expand.timingFunction = CAMediaTimingFunction(controlPoints: 0.33, 1, 0.67, 1)
            let fade = CABasicAnimation(keyPath: "opacity")
            fade.fromValue = edges ? 0.90 : 0.54
            fade.toValue = 0
            fade.duration = Self.duration
            host.addSublayer(layer)
            layer.add(expand, forKey: "expand")
            layer.add(fade, forKey: "fade")
        }
        CATransaction.commit()
        orderFrontRegardless()
    }
}
