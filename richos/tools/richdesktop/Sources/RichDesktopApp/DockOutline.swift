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
    private var displayClock: (id: CGDirectDisplayID, link: CVDisplayLink)?

    /// Display discovery can be slow on the first approach. Prepare the
    /// stopped clock once. Each picture still has its own panel and callback.
    func prepare(_ display: CGDirectDisplayID) {
        guard displayClock?.id != display else { return }
        var link: CVDisplayLink?
        guard CVDisplayLinkCreateWithCGDisplay(display, &link) == kCVReturnSuccess, let link else { return }
        displayClock = (display, link)
    }
    private var preview = DockPreview()
    private var choice: DockOffer?

    var windowNumber: Int { panel?.windowNumber ?? 0 }

    func clear() {
        stopRefresh()
        choice = nil
        preview = DockPreview()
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
        preview.displayed(by: time) && onScreen
    }

    private func confirm(_ display: CGDirectDisplayID, panel: NSPanel, span: DesktopTiming.Span) -> Bool {
        prepare(display)
        guard let clock = displayClock, clock.id == display else { return false }
        let link = clock.link
        let status = CVDisplayLinkSetOutputHandler(link) { [weak self, weak panel] _, _, _, _, _ in
            let tick = CACurrentMediaTime()
            DispatchQueue.main.async {
                guard let self, let panel, self.panel === panel, self.refresh != nil else { return }
                if self.preview.observe(visible: self.onScreen, tick: tick, now: CACurrentMediaTime()) {
                    self.stopRefresh()
                    DesktopTiming.record(.dockPreview, span: span, outcome: .complete)
                }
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
              message: String, anchor: CGPoint, icons: [UUID: NSImage] = [:], settlingFrom: [UUID: CGRect]? = nil) -> Bool {
        let span = DesktopTiming.Span()
        stopRefresh()
        preview = DockPreview()
        choice = selected
        let destinations = selected?.change?.result ?? frames
        let marker = selected?.pad ?? CGRect(origin: anchor, size: CGSize(width: 1, height: 1))
        let shapes = Array(destinations.values) + offers.compactMap(\.pad)
        // AppKit shifts a short panel away from the menu bar. Clip the
        // bitmap to the usable display before converting any coordinates.
        let bounds = dockPictureBounds(anchor: marker, shapes: shapes, display: display.nativeSafeFrame)
        guard !bounds.isNull else { clear(); return false }
        let expected = display.appKitRect(fromNative: bounds)
        let panel = NSPanel(contentRect: expected, styleMask: [.borderless, .nonactivatingPanel],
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
        let visible = local(display.nativeSafeFrame.intersection(bounds)).insetBy(dx: 5, dy: 5)
        var occupied = offers.compactMap(\.pad).map(local)
        @discardableResult
        func label(_ text: String, at point: CGPoint, edge: NSColor, cell: CGRect? = nil, icon: NSImage? = nil) -> Bool {
            guard !text.isEmpty else { return false }
            let attrs: [NSAttributedString.Key: Any] = [.font: DesktopFonts.text(16, weight: .medium),
                                                       .foregroundColor: theme.ink]
            let string = NSAttributedString(string: text, attributes: attrs)
            let size = string.size()
            let area = cell.map { visible.intersection($0) } ?? visible
            let inset: CGFloat = icon == nil ? 0 : 26
            let extent = CGSize(width: min(area.width, size.width + 26 + inset), height: size.height + 16)
            // A document name may truncate. Never truncate the gesture or
            // cancellation cue. Fall back to a short instruction instead.
            guard extent.width > inset + 32, cell != nil || extent.width >= size.width + 26,
                  let rect = dockCaption(size: extent, near: point, inside: area, avoiding: occupied) else { return false }
            occupied.append(rect)
            box(rect, theme.card, edge, 1.5, radius: 10)
            icon?.draw(in: CGRect(x: rect.minX + 10, y: rect.midY - 10, width: 20, height: 20))
            let textRect = CGRect(x: rect.minX + 13 + inset, y: rect.minY + 8,
                                  width: rect.width - 26 - inset, height: size.height)
            string.draw(with: textRect, options: [.truncatesLastVisibleLine, .usesLineFragmentOrigin])
            return true
        }
        for (id, rect) in destinations {
            if let settlingFrom {
                guard let prior = settlingFrom[id] else { continue }
                var edges: [CGRect] = []
                for (x, old) in [(rect.minX, prior.minX), (rect.maxX, prior.maxX)] where x != old {
                    edges.append(CGRect(x: x - 1, y: rect.minY, width: 2, height: rect.height))
                }
                for (y, old) in [(rect.minY, prior.minY), (rect.maxY, prior.maxY)] where y != old {
                    edges.append(CGRect(x: rect.minX, y: y - 1, width: rect.width, height: 2))
                }
                for edge in edges { box(local(edge), theme.goldText, theme.ground, radius: 0) }
                continue
            }
            let r = local(rect).insetBy(dx: 3, dy: 3)
            let line = id == source ? theme.goldText : theme.ink
            box(r, (id == source ? theme.gold : theme.ground).withAlphaComponent(0.18), theme.ground, 4)
            box(r, .clear, line, 2, dashed: true)
        }
        for offer in offers {
            guard let pad = offer.pad else { continue }
            let r = local(pad), active = offer == selected
            box(r, theme.card, active ? theme.goldText : theme.control, active ? 3 : 1.5)
            guard let change = offer.change, let group = change.after.group(of: source),
                  let layout = change.after.groups[group], let plan = layout.plan(scale: scale) else {
                let cross = NSBezierPath()
                for sign: CGFloat in [-1, 1] {
                    cross.move(to: CGPoint(x: r.midX - 7, y: r.midY - sign * 7))
                    cross.line(to: CGPoint(x: r.midX + 7, y: r.midY + sign * 7))
                }
                theme.attention.setStroke()
                cross.lineWidth = 2
                cross.stroke()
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
        let caption = CGPoint(x: p.midX - bounds.minX, y: bounds.maxY - y)
        if !message.isEmpty && !label(message, at: caption, edge: theme.goldText) {
            let brief = message.hasSuffix("Esc cancels") ? "Esc cancels" : message
            guard label(brief, at: caption, edge: theme.goldText) else {
                NSGraphicsContext.restoreGraphicsState()
                clear()
                return false
            }
        }
        if settlingFrom == nil {
            for (id, rect) in destinations {
                let cell = local(rect).insetBy(dx: 8, dy: 8)
                label(names[id] ?? "", at: CGPoint(x: cell.midX, y: cell.midY),
                      edge: id == source ? theme.goldText : theme.ink, cell: cell, icon: icons[id])
            }
        }
        NSGraphicsContext.restoreGraphicsState()
        guard let image = context.makeImage() else { clear(); return false }
        // The bitmap already has the display's exact backing dimensions.
        // Hand it directly to the compositor without drawing a second
        // full-size AppKit image on the input thread.
        let view = NSView(frame: CGRect(origin: .zero, size: bounds.size))
        let layer = CALayer()
        layer.contentsScale = scale
        layer.contents = image
        view.layer = layer
        view.wantsLayer = true
        panel.contentView = view
        panel.setAccessibilityLabel(message)
        panel.display()
        let prior = self.panel
        self.panel = panel
        panel.orderFrontRegardless()
        prior?.orderOut(nil)
        guard panel.frame == expected else { clear(); return false }
        CATransaction.flush()
        if settlingFrom != nil {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.25) { [weak self, weak panel] in
                guard let self, let panel, self.panel === panel else { return }
                self.clear()
            }
            return true
        }
        if (selected != nil || !frames.isEmpty) && !confirm(display.id, panel: panel, span: span) { clear(); return false }
        return true
    }

    deinit {
        if let refresh { CVDisplayLinkStop(refresh) }
    }
}
