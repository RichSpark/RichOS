import AppKit
import CoreVideo
import QuartzCore
import RichDesktopCore

/// Each picture gets its own click-through window. Paint it before ordering it
/// in. Require WindowServer to list that exact window on screen across a display
/// refresh. Reject a release timestamp earlier than confirmation, even when
/// input was queued while drawing. A stale picture cannot arm its successor.
@MainActor
final class DockOutline {
    private var panel: NSPanel?
    private var refresh: CVDisplayLink?
    private var confirmedAt: CFTimeInterval?
    private var shown: CFTimeInterval?
    private var choice: DockOffer?

    var windowNumber: Int { panel?.windowNumber ?? 0 }

    func clear() {
        stopRefresh()
        choice = nil
        shown = nil
        panel?.orderOut(nil)
        panel = nil
    }

    private func stopRefresh() {
        if let refresh { CVDisplayLinkStop(refresh) }
        refresh = nil
    }

    private var onScreen: Bool {
        guard let panel, panel.isVisible, panel.occlusionState.contains(.visible),
              let rows = CGWindowListCopyWindowInfo(.optionIncludingWindow, CGWindowID(panel.windowNumber)) as? [[String: Any]],
              let row = rows.first else { return false }
        return row[kCGWindowIsOnscreen as String] as? Bool == true &&
            (row[kCGWindowAlpha as String] as? Double ?? 0) > 0
    }

    func displayed(_ offer: DockOffer, by time: CFTimeInterval) -> Bool {
        choice == offer && displayed(by: time)
    }

    func displayed(by time: CFTimeInterval) -> Bool {
        shown.map { $0 <= time } == true && onScreen
    }

    private func confirm(_ display: CGDirectDisplayID, panel: NSPanel, span: DesktopTiming.Span) -> Bool {
        var link: CVDisplayLink?
        guard CVDisplayLinkCreateWithCGDisplay(display, &link) == kCVReturnSuccess, let link else { return false }
        confirmedAt = nil
        let status = CVDisplayLinkSetOutputHandler(link) { [weak self, weak panel] _, _, _, _, _ in
            let tick = CACurrentMediaTime()
            DispatchQueue.main.async {
                guard let self, let panel, self.panel === panel, self.shown == nil else { return }
                guard self.onScreen else { self.confirmedAt = nil; return }
                if let first = self.confirmedAt, tick > first {
                    self.shown = CACurrentMediaTime()
                    self.stopRefresh()
                    DesktopTiming.record(.dockPreview, span: span, outcome: .complete)
                } else if self.confirmedAt == nil { self.confirmedAt = CACurrentMediaTime() }
            }
            return kCVReturnSuccess
        }
        guard status == kCVReturnSuccess, CVDisplayLinkStart(link) == kCVReturnSuccess else { return false }
        refresh = link
        return true
    }

    @discardableResult
    func show(on display: DisplayCoordinates, scale: CGFloat, source: UUID, names: [UUID: String],
              offers: [DockOffer], selected: DockOffer?, frames: [UUID: CGRect] = [:],
              message: String, anchor: CGPoint) -> Bool {
        let span = DesktopTiming.Span()
        stopRefresh()
        shown = nil
        choice = selected
        let bounds = display.nativeFrame
        let panel = NSPanel(contentRect: display.appKitFrame, styleMask: [.borderless, .nonactivatingPanel],
                            backing: .buffered, defer: false)
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = false
        panel.ignoresMouseEvents = true
        panel.hidesOnDeactivate = false
        panel.animationBehavior = .none
        panel.level = .floating
        panel.collectionBehavior = [.transient, .ignoresCycle, .fullScreenAuxiliary]
        let width = Int((bounds.width * scale).rounded()), height = Int((bounds.height * scale).rounded())
        guard width > 0, height > 0,
              let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8,
                                      bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(),
                                      bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue)
        else { clear(); return false }
        context.scaleBy(x: scale, y: scale)
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(cgContext: context, flipped: false)
        let theme = DesktopDesign(panel.effectiveAppearance)
        func local(_ r: CGRect) -> CGRect {
            CGRect(x: r.minX - bounds.minX, y: bounds.maxY - r.maxY, width: r.width, height: r.height)
        }
        func box(_ rect: CGRect, _ fill: NSColor, _ stroke: NSColor, _ weight: CGFloat = 1,
                 radius: CGFloat = 9, dashed: Bool = false) {
            let path = NSBezierPath(roundedRect: rect, xRadius: radius, yRadius: radius)
            fill.setFill()
            path.fill()
            stroke.setStroke()
            path.lineWidth = weight
            if dashed { path.setLineDash([7, 5], count: 2, phase: 0) }
            path.stroke()
        }
        func label(_ text: String, at point: CGPoint, edge: NSColor) {
            guard !text.isEmpty else { return }
            let attrs: [NSAttributedString.Key: Any] = [.font: DesktopFonts.text(16, weight: .medium),
                                                       .foregroundColor: theme.ink]
            let string = NSAttributedString(string: text, attributes: attrs)
            let size = string.size()
            let area = local(display.nativeSafeFrame).insetBy(dx: 5, dy: 5)
            let w = min(area.width, size.width + 26), h = size.height + 16
            let rect = CGRect(x: min(area.maxX - w, max(area.minX, point.x - w / 2)),
                              y: min(area.maxY - h, max(area.minY, point.y - h / 2)), width: w, height: h)
            box(rect, theme.card, edge, 1.5, radius: 12)
            string.draw(with: rect.insetBy(dx: 13, dy: 8), options: [.truncatesLastVisibleLine, .usesLineFragmentOrigin])
        }
        let destinations = selected?.change?.result ?? frames
        for (id, rect) in destinations {
            let r = local(rect).insetBy(dx: 3, dy: 3)
            let line = id == source ? theme.goldText : theme.ink
            box(r, (id == source ? theme.gold : theme.ground).withAlphaComponent(0.18), theme.ground, 4)
            box(r, .clear, line, 2, dashed: true)
            label(names[id] ?? "", at: CGPoint(x: r.midX, y: r.midY), edge: line)
        }
        for offer in offers {
            guard let pad = offer.pad else { continue }
            let r = local(pad), active = offer == selected
            box(r, theme.card, active ? theme.goldText : theme.control, active ? 3 : 1.5)
            guard let change = offer.change, let group = change.after.group(of: source),
                  let layout = change.after.groups[group], let plan = layout.plan(scale: scale) else {
                label("×", at: CGPoint(x: r.midX, y: r.midY), edge: theme.attention)
                continue
            }
            let inner = r.insetBy(dx: 12, dy: 9)
            for (id, cell) in plan.frames {
                let x = inner.width / layout.frame.width, y = inner.height / layout.frame.height
                let tile = CGRect(x: inner.minX + (cell.minX - layout.frame.minX) * x,
                                  y: inner.minY + (layout.frame.maxY - cell.maxY) * y,
                                  width: cell.width * x, height: cell.height * y)
                box(tile.insetBy(dx: 1, dy: 1), id == source ? theme.gold : .clear, theme.ink, radius: 2)
            }
        }
        let p = selected?.pad ?? CGRect(origin: anchor, size: .zero)
        let y = p.minY - display.nativeSafeFrame.minY > 55 ? p.minY - 26 : p.maxY + 26
        label(message, at: CGPoint(x: p.midX - bounds.minX, y: bounds.maxY - y), edge: theme.goldText)
        NSGraphicsContext.restoreGraphicsState()
        guard let image = context.makeImage() else { clear(); return false }
        let view = NSImageView(frame: CGRect(origin: .zero, size: bounds.size))
        view.image = NSImage(cgImage: image, size: bounds.size)
        view.imageScaling = .scaleAxesIndependently
        panel.contentView = view
        panel.setAccessibilityLabel(message)
        panel.display()
        let prior = self.panel
        self.panel = panel
        panel.orderFrontRegardless()
        prior?.orderOut(nil)
        CATransaction.flush()
        if (selected != nil || !frames.isEmpty) && !confirm(display.id, panel: panel, span: span) { clear(); return false }
        return true
    }

    deinit {
        if let refresh { CVDisplayLinkStop(refresh) }
    }
}
