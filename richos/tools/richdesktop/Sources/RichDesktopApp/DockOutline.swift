import AppKit
import Metal
import QuartzCore
import RichDesktopCore

/// A click-through drawing above the native drag. A drawable's presentation
/// timestamp is the receipt for this particular preview. A queued redraw or
/// even a completed render can still be waiting for the next display refresh.
@MainActor
final class DockOutline {
    private let panel = NSPanel(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel],
                                backing: .buffered, defer: false)
    private let surface = CAMetalLayer()
    private let queue = MTLCreateSystemDefaultDevice()?.makeCommandQueue()
    private var revision: UInt64 = 0
    private var shown: CFTimeInterval?
    private var choice: DockOffer?

    init() {
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = false
        panel.ignoresMouseEvents = true
        panel.hidesOnDeactivate = false
        panel.level = .floating
        panel.collectionBehavior = [.transient, .ignoresCycle, .fullScreenAuxiliary]
        surface.device = queue?.device
        surface.pixelFormat = .bgra8Unorm
        surface.isOpaque = false
        surface.framebufferOnly = false
        surface.allowsNextDrawableTimeout = true
        let view = NSView()
        view.layer = surface
        view.wantsLayer = true
        panel.contentView = view
    }

    var available: Bool { queue != nil }
    var windowNumber: Int { panel.isVisible ? panel.windowNumber : 0 }

    func clear() {
        revision &+= 1
        choice = nil
        shown = nil
        panel.orderOut(nil)
    }

    func displayed(_ offer: DockOffer, by time: CFTimeInterval) -> Bool {
        guard panel.isVisible, panel.occlusionState.contains(.visible), choice == offer, let shown else { return false }
        return shown > 0 && shown <= time
    }

    @discardableResult
    func show(on display: DisplayCoordinates, scale: CGFloat, source: UUID, names: [UUID: String],
              offers: [DockOffer], selected: DockOffer?, frames: [UUID: CGRect] = [:],
              message: String, anchor: CGPoint) -> Bool {
        revision &+= 1
        let token = revision
        shown = nil
        choice = selected
        let bounds = display.nativeFrame
        let width = Int((bounds.width * scale).rounded()), height = Int((bounds.height * scale).rounded())
        let stride = ((width * 4 + 255) / 256) * 256
        guard width > 0, height > 0, let queue,
              let buffer = queue.device.makeBuffer(length: stride * height, options: .storageModeShared),
              let context = CGContext(data: buffer.contents(), width: width, height: height, bitsPerComponent: 8,
                                      bytesPerRow: stride, space: CGColorSpaceCreateDeviceRGB(),
                                      bitmapInfo: CGBitmapInfo.byteOrder32Little.rawValue | CGImageAlphaInfo.premultipliedFirst.rawValue)
        else { clear(); return false }
        panel.setFrame(display.appKitFrame, display: false)
        surface.contentsScale = scale
        surface.drawableSize = CGSize(width: width, height: height)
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
        panel.setAccessibilityLabel(message)
        panel.orderFrontRegardless()
        guard let drawable = surface.nextDrawable(), drawable.texture.width == width, drawable.texture.height == height,
              let command = queue.makeCommandBuffer(), let blit = command.makeBlitCommandEncoder() else {
            clear()
            return false
        }
        blit.copy(from: buffer, sourceOffset: 0, sourceBytesPerRow: stride, sourceBytesPerImage: stride * height,
                  sourceSize: MTLSize(width: width, height: height, depth: 1), to: drawable.texture,
                  destinationSlice: 0, destinationLevel: 0, destinationOrigin: MTLOrigin(x: 0, y: 0, z: 0))
        blit.endEncoding()
        let span = DesktopTiming.Span()
        drawable.addPresentedHandler { [weak self] frame in
            let time = frame.presentedTime
            DispatchQueue.main.async {
                guard let self, self.revision == token else { return }
                self.shown = time
                DesktopTiming.record(.dockPreview, span: span, outcome: time > 0 ? .complete : .issues)
            }
        }
        command.present(drawable)
        command.commit()
        return true
    }
}
