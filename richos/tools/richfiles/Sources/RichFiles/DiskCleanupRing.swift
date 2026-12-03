import AppKit
import RichFilesCore
import SwiftUI

struct CleanupRingSlice: Equatable, Identifiable {
    enum Disposition: Equatable { case live, reviewed, trash, deleted, released, unaccounted, remainder }

    let id: URL
    let name: String
    let kind: CleanupCandidate.Kind
    let bytes: Int64
    let days: Int
    let folder: Bool
    let disposition: Disposition

    struct Child: Equatable {
        let id: URL
        let folder: Bool
        let reviewed: Bool
        let kind: CleanupCandidate.Kind
        let bytes: Int64
        let days: Int
    }
    var children: [Child] = []
    static let otherItemsID = URL(string: "richfiles-cleanup:other")!
    var interactive: Bool { disposition == .live || disposition == .reviewed || (disposition == .remainder && folder) }

    static func deletionResult(_ change: CleanupSpaceChange) -> [Self] {
        guard let released = change.releasedAllocation, let unaccounted = change.unaccounted else { return [] }
        var result: [Self] = []
        if released > 0 {
            result.append(Self(id: URL(string: "richfiles-cleanup:released")!, name: "Space released",
                               kind: .document, bytes: released, days: 0, folder: false, disposition: .released))
        }
        if unaccounted > 0 {
            result.append(Self(id: URL(string: "richfiles-cleanup:unaccounted")!, name: "Unaccounted for",
                               kind: .document, bytes: unaccounted, days: 0, folder: false, disposition: .unaccounted))
        }
        return result
    }

    static func color(_ kind: CleanupCandidate.Kind, dark: Bool) -> NSColor {
        let value: UInt32 = switch kind {
        case .folder: dark ? 0x7fb2f0 : 0x2f6fb5
        case .video: dark ? 0xc59af0 : 0x7a4fb5
        case .installer: dark ? 0x6fd0c4 : 0x1f7f76
        case .archive: dark ? 0xee8aa0 : 0xb04a66
        case .image: dark ? 0x63c7e8 : 0x1d7391
        case .document: dark ? 0x9bd67a : 0x437326
        }
        return rgb(value)
    }

    static func rgb(_ value: UInt32) -> NSColor {
        NSColor(srgbRed: Double((value >> 16) & 255) / 255, green: Double((value >> 8) & 255) / 255,
                blue: Double(value & 255) / 255, alpha: 1)
    }
}

enum CleanupZoomLevel {
    case overview, detail, maximum
}

struct DiskCleanupRing: NSViewRepresentable {
    let slices: [CleanupRingSlice]
    var settledSlices: [CleanupRingSlice]? = nil
    let raised: Bool
    let dark: Bool
    let selected: URL?
    let resetZoom: UUID
    let available: String
    let allocation: String
    let reduceMotion: Bool
    let onSelect: (URL) -> Void
    let onOpen: (URL) -> Void
    let onUp: () -> Void
    let onPreview: (URL) -> Void
    let onReview: (URL) -> Void
    let onZoom: (URL?, CleanupZoomLevel) -> Void
    var scope: URL? = nil
    var previewBytes: Int64? = nil
    var availableFraction: Double? = nil
    var capacityCaption = "available"
    var canGoUp = false
    var onInspect: (URL?) -> Void = { _ in }
    var onAnchor: (CGPoint) -> Void = { _ in }

    func makeNSView(context: Context) -> CleanupRingView { CleanupRingView() }

    func updateNSView(_ view: CleanupRingView, context: Context) {
        view.update(self)
    }
}

/// One renderer owns both the flat ring and the raised blocks. Faces, pointer
/// targets and the age ruler use the same projection at every window size.
final class CleanupRingView: NSView {
    private struct Sector {
        let slice: CleanupRingSlice
        let start: Double
        let end: Double
        var child: CleanupRingSlice.Child? = nil

        var id: URL { child?.id ?? slice.id }
        var folder: Bool { child?.folder ?? slice.folder }
        var reviewed: Bool { child?.reviewed ?? (slice.disposition == .reviewed) }
        var inner: Double { child == nil ? 53 : 84 }
        var outer: Double { child == nil ? 82 : 100 }
    }

    private struct Tile {
        let sector: Sector
        let index: Int
        let count: Int
        let start: Double
        let end: Double
        let depth: Double
        let height: Double
    }

    private struct Target {
        let id: URL
        let face: NSBezierPath
    }

    private var input: DiskCleanupRing?
    private var sectors: [Sector] = []
    private var settledSectors: [Sector]?
    private var hitTargets: [Target] = []
    private var hover: URL?
    private var zoomTarget: URL?
    private var keyboardTarget: URL?
    private var wheelNavigated = false
    private var wheelChangedZoom = false
    private var limitTravel = 0.0
    private var lastNavigation: TimeInterval?
    private static let maximumZoom = 2.7
    private var lastWheelTime: TimeInterval?
    private var wheelMonitor: Any?
    private var tracking: NSTrackingArea?
    private var dragStart: CGPoint = .zero
    private var dragRotation = 0.0
    private var didDrag = false
    private var rotation = -0.48
    private var rotations: [URL: Double] = [:]
    private var zoom = 1.0
    private var zoomLevel: CleanupZoomLevel {
        if zoom == Self.maximumZoom { return .maximum }
        return zoom > 1 ? .detail : .overview
    }
    private var displayedZoom = 1.0
    private var displayedOffset = CGPoint.zero
    private var lift = 0.0
    private var liftTarget = 0.0
    private var sink = 1.0
    private var latestReset: UUID?
    private var previousDeleted = Set<URL>()
    private var animation: Timer?
    private var tickTime = 0.0
    private var filterOffset = CGPoint.zero

    override var isFlipped: Bool { true }
    override var acceptsFirstResponder: Bool { true }

    override func viewWillMove(toWindow newWindow: NSWindow?) {
        if newWindow == nil { animation?.invalidate(); animation = nil }
        super.viewWillMove(toWindow: newWindow)
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if let wheelMonitor { NSEvent.removeMonitor(wheelMonitor); self.wheelMonitor = nil }
        guard window != nil else { return }
        // SwiftUI can deliver wheel events to the hosting view while the pointer is over
        // a projected face. Route only events inside this visible chart in its own window.
        wheelMonitor = NSEvent.addLocalMonitorForEvents(matching: .scrollWheel) { [weak self] event in
            guard let self, let window = self.window, event.window === window, window.isKeyWindow,
                  window.attachedSheet == nil, !self.isHiddenOrHasHiddenAncestor,
                  self.visibleRect.contains(self.convert(event.locationInWindow, from: nil)) else { return event }
            return self.handleWheel(event) ? nil : event
        }
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let tracking { removeTrackingArea(tracking) }
        let area = NSTrackingArea(rect: .zero, options: [.inVisibleRect, .activeInKeyWindow, .mouseMoved, .mouseEnteredAndExited],
                                  owner: self)
        addTrackingArea(area)
        tracking = area
    }

    func update(_ next: DiskCleanupRing) {
        let changed = input?.slices != next.slices || input?.previewBytes != next.previewBytes
        if input?.settledSlices != next.settledSlices {
            settledSectors = next.settledSlices.map { Self.layout($0) }
        }
        if let scope = input?.scope, scope != next.scope { rotations[scope] = rotation }
        let previousScope = input?.scope
        let scopeChanged = previousScope != next.scope
        input = next
        if latestReset != next.resetZoom || scopeChanged {
            latestReset = next.resetZoom
            limitTravel = 0
            zoom = 1
            displayedZoom = 1
            displayedOffset = .zero
            if scopeChanged { rotation = next.scope.flatMap { rotations[$0] } ?? -0.48 }
            hover = nil
            zoomTarget = nil
            keyboardTarget = nil
            filterOffset = .zero
        }
        if changed {
            let deleted = Set(next.slices.filter { $0.disposition == .deleted }.map(\.id))
            if !deleted.subtracting(previousDeleted).isEmpty { sink = next.reduceMotion ? 1 : 0 }
            previousDeleted = deleted
            sectors = Self.layout(next.slices, previewBytes: next.previewBytes)
        }
        if scopeChanged, !next.reduceMotion, let previousScope, let scope = next.scope {
            if scope.deletingLastPathComponent().standardizedFileURL == previousScope.standardizedFileURL {
                displayedZoom = 0.82
                animate()
            } else if previousScope.deletingLastPathComponent().standardizedFileURL == scope.standardizedFileURL {
                displayedZoom = 1.28
                if let sector = sectors.first(where: { $0.slice.id == previousScope }) {
                    let a = (sector.start + sector.end) / 2 + rotation * ease(lift)
                    displayedOffset = CGPoint(x: -cos(a) * bounds.width * 0.07,
                                              y: -sin(a) * bounds.height * 0.04)
                }
                animate()
            }
        }
        liftTarget = next.raised ? 1 : 0
        if next.reduceMotion { lift = liftTarget; sink = 1 }
        else if lift != liftTarget || sink < 1 { animate() }
        setAccessibilityElement(true)
        setAccessibilityRole(.group)
        setAccessibilityLabel("Disk usage ring. Use arrow keys to select blocks.")
        setAccessibilityValue(next.selected.flatMap { url in next.slices.first { $0.id == url }?.name } ?? next.available)
        needsDisplay = true
    }

    private static func layout(_ slices: [CleanupRingSlice], previewBytes: Int64? = nil) -> [Sector] {
        let slices = slices.filter { $0.bytes > 0 }
        // Leave unlisted space empty until the remaining entries arrive.
        let shown = slices.reduce(0.0) { $0 + Double($1.bytes) }
        let total = max(shown, Double(previewBytes ?? 0))
        guard total > 0 else { return [] }
        let tau = Double.pi * 2
        var angle = -Double.pi / 2
        return slices.flatMap { slice -> [Sector] in
            let width = Double(max(1, slice.bytes)) / total * tau
            let gap = min(width * 0.23, 0.017)
            let sector = Sector(slice: slice, start: angle + gap, end: angle + width - gap)
            angle += width
            var result = [sector]
            var cursor = sector.start
            for child in slice.children where child.bytes > 0 {
                let span = (sector.end - sector.start) * Double(child.bytes) / Double(max(1, slice.bytes))
                let next = min(sector.end, cursor + span)
                if next - cursor > 0.007 {
                    result.append(Sector(slice: slice, start: cursor, end: next - 0.004, child: child))
                }
                cursor = next
            }
            return result
        }
    }

    private func animate() {
        guard animation == nil else { return }
        tickTime = ProcessInfo.processInfo.systemUptime
        let timer = Timer(timeInterval: 1 / 60, target: self, selector: #selector(tick), userInfo: nil, repeats: true)
        RunLoop.main.add(timer, forMode: .common)
        animation = timer
    }

    @objc private func tick() {
        let now = ProcessInfo.processInfo.systemUptime
        let dt = min(0.07, now - tickTime)
        tickTime = now
        if lift < liftTarget { lift = min(liftTarget, lift + dt / 0.94) }
        else { lift = max(liftTarget, lift - dt / 0.68) }
        let step = 1 - exp(-dt * 26)
        displayedZoom += (zoom - displayedZoom) * step
        displayedOffset.x += (filterOffset.x - displayedOffset.x) * step
        displayedOffset.y += (filterOffset.y - displayedOffset.y) * step
        let cameraSettled = abs(displayedZoom - zoom) < 0.001 &&
            hypot(displayedOffset.x - filterOffset.x, displayedOffset.y - filterOffset.y) < 0.2
        if cameraSettled { displayedZoom = zoom; displayedOffset = filterOffset }
        sink = min(1, sink + dt / 0.9)
        needsDisplay = true
        if cameraSettled && lift == liftTarget && sink == 1 { animation?.invalidate(); animation = nil }
    }

    private func ease(_ progress: Double) -> Double { progress * progress * (3 - 2 * progress) }

    override func draw(_ dirtyRect: NSRect) {
        guard let input, !bounds.isEmpty else { return }
        NSBezierPath(rect: bounds).addClip()
        hitTargets = []
        let raised = ease(lift)
        let dark = input.dark
        let body = CleanupRingSlice.rgb(dark ? 0x182440 : 0xe8e9e6)
        let signal = CleanupRingSlice.rgb(dark ? 0xc2a35c : 0x715715)
        let ink = CleanupRingSlice.rgb(dark ? 0xdfe4ee : 0x0c1322)
        let muted = CleanupRingSlice.rgb(dark ? 0xa0a6b1 : 0x53575e)
        let outline = CleanupRingSlice.rgb(dark ? 0x7e92b8 : 0x5d7199)
        let tilt = 0.92 * raised
        let angle = rotation * raised
        let flatScale = min(bounds.width, bounds.height) / 226
        let tiltedScale = min(bounds.width / 233, bounds.height / 180)
        let scale = (flatScale + (tiltedScale - flatScale) * raised) * displayedZoom
        let offset = displayedOffset
        let center = CGPoint(x: bounds.midX + offset.x,
                             y: bounds.midY + min(bounds.height * 0.09, 44) * raised + offset.y)
        func project(_ radius: Double, _ a: Double, _ height: Double) -> CGPoint {
            let a = a + angle
            return CGPoint(x: center.x + radius * cos(a) * scale,
                           y: center.y + (radius * sin(a) * cos(tilt) - height * sin(tilt)) * scale)
        }

        if raised > 0 {
            let floor = NSBezierPath(ovalIn: NSRect(x: center.x - 109 * scale,
                y: center.y - 109 * scale * cos(tilt), width: 218 * scale, height: 218 * scale * cos(tilt)))
            body.withAlphaComponent(0.74 * raised).setFill()
            floor.fill()
            outline.withAlphaComponent(0.42 * raised).setStroke()
            floor.stroke()
        }
        let sectors = sink == 1 ? (settledSectors ?? self.sectors) : self.sectors
        guard !sectors.isEmpty else {
            text("No measured items", at: center, width: bounds.width - 20, ink: muted)
            return
        }

        if lift == 0 {
            drawFlat(sectors, input: input, center: center, scale: scale, signal: signal, outline: outline, ink: ink)
            return
        }
        var tiles: [Tile] = []
        for sector in sectors {
            let steps = max(1, Int(ceil((sector.end - sector.start) / 0.07)))
            let increment = (sector.end - sector.start) / Double(steps)
            let rise = ease(max(0, min(1, lift * 1.65 - 0.65 * (sector.start + Double.pi / 2) / (2 * Double.pi))))
            let days = Double(max(0, min(420, sector.child?.days ?? sector.slice.days)))
            let heightScale: Double = switch sector.slice.disposition {
            case .deleted: 1 - ease(sink)
            case .released, .unaccounted: 0
            default: 1
            }
            let height = (4 + days / 420 * 62) * rise * heightScale * (sector.child == nil ? 1 : 0.55)
            for index in 0..<steps {
                let start = sector.start + Double(index) * increment
                let end = start + increment
                tiles.append(Tile(sector: sector, index: index, count: steps, start: start, end: end,
                                  depth: (sector.inner + sector.outer) / 2 * sin((start + end) / 2 + angle), height: height))
            }
        }
        tiles.sort { $0.depth < $1.depth }
        if raised > 0.01 {
            NSColor.black.withAlphaComponent((dark ? 0.33 : 0.16) * raised).setFill()
            for sector in sectors where sector.slice.interactive {
                let age = min(420, sector.child?.days ?? sector.slice.days)
                let shift = CGFloat(4 + Double(age) / 420 * 9) * raised * scale
                let count = max(1, Int(ceil((sector.end - sector.start) / 0.07)))
                let arc = (0...count).map { sector.start + (sector.end - sector.start) * Double($0) / Double(count) }
                let floor = arc.map { project(sector.outer, $0, 0) } + arc.reversed().map { project(sector.inner, $0, 0) }
                polygon(floor.map { CGPoint(x: $0.x + shift, y: $0.y + shift * 0.6) }).fill()
            }
        }
        var chips: [URL: CGPoint] = [:]
        for tile in tiles {
            let slice = tile.sector.slice
            let base = tile.sector.reviewed ? raised * 6 : 0
            let radius = tile.sector.outer
            let topZ = base + tile.height
            let inner = tile.sector.inner
            let viewer = tile.sector.id == input.selected || tile.sector.id == hover
            let faded = slice.disposition == .trash
            let flatResult = slice.disposition == .released || slice.disposition == .unaccounted ||
                (slice.disposition == .deleted && sink > 0.95)
            let hue = switch slice.disposition {
            case .live: tile.sector.reviewed ? signal : CleanupRingSlice.color(tile.sector.child?.kind ?? slice.kind, dark: dark)
            case .reviewed, .released: signal
            case .deleted: sink > 0.95 ? outline : signal
            case .unaccounted: CleanupRingSlice.rgb(dark ? 0xd69b6a : 0x8b541c)
            case .trash, .remainder: outline
            }
            let tint = viewer ? hue.blended(withFraction: 0.18, of: dark ? .white : .black) ?? hue : hue
            func face(_ points: [CGPoint], shade: Double, alpha: Double = 1) {
                let path = polygon(points)
                let color = tint.blended(withFraction: shade, of: .black) ?? tint
                color.withAlphaComponent(alpha).setFill()
                path.fill()
                if alpha == 1 {
                    color.setStroke()
                    path.lineWidth = 0.55
                    path.stroke()
                }
                if slice.interactive { hitTargets.append(Target(id: tile.sector.id, face: path)) }
            }
            let a = tile.start, b = tile.end
            let top = [project(inner, a, topZ), project(radius, a, topZ),
                       project(radius, b, topZ), project(inner, b, topZ)]
            if tile.sector.child == nil && tile.index == tile.count / 2 { chips[slice.id] = project(radius + 5, (a + b) / 2, topZ) }
            if flatResult {
                let released = slice.disposition == .released
                face(top, shade: 0, alpha: released ? 0.12 : 0.22)
                stroke([top[1], top[2]], color: hue, width: 1.6, dashed: !released)
                stroke([top[0], top[3]], color: hue, width: 1.6, dashed: !released)
                if tile.index == 0 { stroke([top[0], top[1]], color: hue, width: 1.6, dashed: !released) }
                if tile.index == tile.count - 1 { stroke([top[2], top[3]], color: hue, width: 1.6, dashed: !released) }
                continue
            }
            let alpha = faded ? 0.42 : 1.0
            if tile.height > 0.1 {
                let r = tile.depth < 0 ? inner : radius
                face([project(r, a, base), project(r, b, base), project(r, b, topZ), project(r, a, topZ)],
                     shade: tile.depth < 0 ? 0.48 : 0.26, alpha: alpha)
                if tile.index == 0 || tile.index == tile.count - 1 {
                    let cut = tile.index == 0 ? a : b
                    face([project(inner, cut, base), project(radius, cut, base),
                          project(radius, cut, topZ), project(inner, cut, topZ)], shade: 0.22, alpha: alpha)
                }
            }
            let facing = sin((a + b) / 2 + angle)
            face(top, shade: raised * 0.055 * (1 - facing), alpha: alpha)
            if raised > 0.1 && !faded {
                let rim = tint.blended(withFraction: 0.32, of: .white) ?? tint
                stroke([top[1], top[2]], color: rim.withAlphaComponent(raised * 0.75), width: 1)
            }
            if faded || viewer || tile.sector.reviewed {
                stroke([top[1], top[2]], color: viewer ? ink : faded ? outline : signal,
                       width: viewer ? 2 : 1.3, dashed: faded)
            }
            if base > 1 {
                stroke([project(radius, a, 0), project(radius, b, 0)], color: signal, width: 1.3, dashed: true)
            }
        }

        if raised < 0.4 { drawHub(input, at: center, scale: scale, ink: ink, outline: outline, signal: signal) }
        if raised > 0.6 && zoom < 1.1 {
            let start = project(0, 0, 0)
            let x = CGFloat(13)
            stroke([CGPoint(x: x, y: start.y), CGPoint(x: x, y: start.y - 72 * sin(tilt) * scale)], color: outline, width: 1)
            for (days, label) in [(30.0, "30 d"), (180, "6 mo"), (365, "1 yr")] {
                let y = project(0, 0, 4 + days / 420 * 62).y
                stroke([CGPoint(x: x - 5, y: y), CGPoint(x: x + 5, y: y)], color: ink, width: 1)
                if bounds.width > 320 {
                    let plate = NSRect(x: x + 7, y: y - 9, width: 38, height: 19)
                    body.withAlphaComponent(0.95).setFill()
                    NSBezierPath(roundedRect: plate, xRadius: 3, yRadius: 3).fill()
                    text(label, at: CGPoint(x: plate.midX, y: y), width: 38, ink: ink)
                }
            }
        }
        if bounds.width > 350 {
            let slices = sectors.filter { $0.child == nil }.map(\.slice)
            let prominent = slices.filter(\.interactive).prefix(3).map(\.id)
            let shown = slices.filter { $0.id == input.selected || $0.id == hover ||
                (raised > 0.65 && zoom < 1.08 && (prominent.contains($0.id) || $0.disposition == .reviewed || !$0.interactive)) }
            var labels: [CGRect] = []
            for slice in shown.prefix(6) {
                guard let anchor = chips[slice.id], bounds.insetBy(dx: 10, dy: 16).contains(anchor) else { continue }
                let x = min(bounds.width - 95, max(147, anchor.x))
                var y = anchor.y - 10
                var rect = CGRect(x: x - 88, y: y - 26, width: 176, height: 51)
                while labels.contains(where: { $0.intersects(rect) }) && y > 80 {
                    y -= 52
                    rect.origin.y = y - 26
                }
                guard bounds.insetBy(dx: 2, dy: 2).contains(rect) else { continue }
                labels.append(rect)
                let badge = NSBezierPath(roundedRect: rect, xRadius: 6, yRadius: 6)
                body.setFill(); badge.fill()
                (slice.disposition == .reviewed ? signal : outline).setStroke(); badge.stroke()
                let detail = switch slice.disposition {
                case .trash: "In Trash · \(formattedBytes(slice.bytes))"
                case .deleted: "Deleted · \(formattedBytes(slice.bytes))"
                case .released, .unaccounted: formattedBytes(slice.bytes)
                case .remainder: formattedBytes(slice.bytes)
                default: "\(formattedBytes(slice.bytes)) · \(slice.days) days"
                }
                text(slice.name, at: CGPoint(x: x, y: y - 10), width: 162, ink: ink, size: 16, bold: true)
                text(detail, at: CGPoint(x: x, y: y + 10), width: 162, ink: muted, size: 16)
            }
        }
    }

    private func drawFlat(_ sectors: [Sector], input: DiskCleanupRing, center: CGPoint, scale: CGFloat,
                          signal: NSColor, outline: NSColor, ink: NSColor) {
        for sector in sectors {
            let slice = sector.slice
            let a = sector.start * 180 / .pi, b = sector.end * 180 / .pi
            let path = NSBezierPath()
            path.appendArc(withCenter: center, radius: sector.outer * scale, startAngle: a, endAngle: b)
            path.appendArc(withCenter: center, radius: sector.inner * scale, startAngle: b, endAngle: a, clockwise: true)
            path.close()
            let color: NSColor = switch slice.disposition {
            case .live: sector.reviewed ? signal : CleanupRingSlice.color(sector.child?.kind ?? slice.kind, dark: input.dark)
            case .reviewed: signal
            case .released, .deleted: signal.withAlphaComponent(0.24)
            case .unaccounted: .systemOrange
            case .remainder, .trash: outline
            }
            color.setFill()
            path.fill()
            if slice.interactive { hitTargets.append(Target(id: sector.id, face: path)) }
            if sector.id == input.selected || sector.id == hover || slice.disposition == .released {
                (slice.disposition == .released ? signal : ink).setStroke()
                path.lineWidth = 2
                path.stroke()
            }
            if sector.child == nil { drawArcLabel(sector, center: center, radius: 67 * scale, dark: input.dark) }
        }
        drawHub(input, at: center, scale: scale, ink: ink, outline: outline, signal: signal)
    }

    private func drawHub(_ input: DiskCleanupRing, at center: CGPoint, scale: CGFloat,
                         ink: NSColor, outline: NSColor, signal: NSColor) {
        let radius = 48 * scale
        let track = NSBezierPath(ovalIn: NSRect(x: center.x - radius, y: center.y - radius,
                                                width: radius * 2, height: radius * 2))
        outline.setStroke()
        track.lineWidth = 1.6
        track.stroke()
        if let fraction = input.availableFraction, fraction > 0 {
            let arc = NSBezierPath()
            arc.appendArc(withCenter: center, radius: radius, startAngle: -90, endAngle: -90 + 360 * min(1, fraction))
            arc.lineWidth = 3.5
            signal.setStroke()
            arc.stroke()
        }
        // Losing a leading digit changes the meaning of the capacity. Fade the
        // whole label before any part leaves the chart. The header stays visible.
        let width = min(220, max(0, radius * 1.8))
        let opacity = Self.hubLabelOpacity(in: bounds, center: center, width: width)
        guard opacity > 0 else { return }
        let ink = ink.withAlphaComponent(opacity)
        text(input.available, at: CGPoint(x: center.x, y: center.y - 17), width: width, ink: ink,
             size: min(24, max(15, radius * 0.22)), bold: true)
        text(input.capacityCaption, at: center, width: width, ink: ink)
        text(input.allocation, at: CGPoint(x: center.x, y: center.y + 18), width: width, ink: ink)
    }

    static func hubLabelOpacity(in bounds: CGRect, center: CGPoint, width: CGFloat) -> CGFloat {
        let horizontal = min(center.x - bounds.minX, bounds.maxX - center.x) - width / 2
        let vertical = min(center.y - bounds.minY, bounds.maxY - center.y) - 34
        return min(1, max(0, min(horizontal, vertical) / 24))
    }

    private func drawArcLabel(_ sector: Sector, center: CGPoint, radius: CGFloat, dark: Bool) {
        let available = radius * (sector.end - sector.start) - 12
        guard available > 46, sector.slice.interactive else { return }
        let attrs: [NSAttributedString.Key: Any] = [.font: NSFont.systemFont(ofSize: 14, weight: .semibold),
            .foregroundColor: dark ? NSColor.black : NSColor.white]
        let full = sector.slice.name + " · " + formattedBytes(sector.slice.bytes)
        var label = full as NSString
        if label.size(withAttributes: attrs).width > available {
            var name = sector.slice.name
            if (name as NSString).size(withAttributes: attrs).width > available {
                repeat { name.removeLast() }
                while !name.isEmpty && ((name + "…") as NSString).size(withAttributes: attrs).width > available
                name += "…"
            }
            label = name as NSString
        }
        let mid = (sector.start + sector.end) / 2
        let direction: Double = sin(mid) > 0 ? -1 : 1
        var distance = -label.size(withAttributes: attrs).width / 2
        for character in label as String {
            let glyph = String(character) as NSString
            let size = glyph.size(withAttributes: attrs)
            let a = mid + direction * (distance + size.width / 2) / radius
            NSGraphicsContext.saveGraphicsState()
            let transform = NSAffineTransform()
            transform.translateX(by: center.x + radius * cos(a), yBy: center.y + radius * sin(a))
            transform.rotate(byRadians: a + direction * .pi / 2)
            transform.concat()
            glyph.draw(at: CGPoint(x: -size.width / 2, y: -size.height / 2), withAttributes: attrs)
            NSGraphicsContext.restoreGraphicsState()
            distance += size.width
        }
    }

    private func polygon(_ points: [CGPoint]) -> NSBezierPath {
        let path = NSBezierPath()
        if let first = points.first {
            path.move(to: first)
            points.dropFirst().forEach { path.line(to: $0) }
            path.close()
        }
        return path
    }

    private func stroke(_ points: [CGPoint], color: NSColor, width: CGFloat, dashed: Bool = false) {
        guard let first = points.first else { return }
        let line = NSBezierPath()
        line.move(to: first)
        points.dropFirst().forEach { line.line(to: $0) }
        color.setStroke()
        line.lineWidth = width
        if dashed { line.setLineDash([3, 3], count: 2, phase: 0) }
        line.stroke()
    }

    private func text(_ label: String, at point: CGPoint, width: CGFloat, ink: NSColor,
                      size: CGFloat = 14, bold: Bool = false) {
        guard width > 0 else { return }
        let paragraph = NSMutableParagraphStyle()
        paragraph.alignment = .center
        paragraph.lineBreakMode = .byTruncatingTail
        let font = NSFont.systemFont(ofSize: size, weight: bold ? .semibold : .regular)
        (label as NSString).draw(with: CGRect(x: point.x - width / 2, y: point.y - size / 2 - 1,
            width: width, height: size + 5), options: [.usesLineFragmentOrigin, .truncatesLastVisibleLine],
            attributes: [.foregroundColor: ink, .font: font, .paragraphStyle: paragraph])
    }

    private func target(at point: CGPoint) -> URL? {
        hitTargets.reversed().first { $0.face.contains(point) }?.id
    }

    override func mouseMoved(with event: NSEvent) {
        let point = convert(event.locationInWindow, from: nil)
        let next = target(at: point)
        // The path to the card or inspector can cross other blocks. Hover may
        // highlight those faces, but only an explicit selection can move the card.
        if hover != next {
            if next == CleanupRingSlice.otherItemsID, zoomLevel == .overview, bounds.width > 0, bounds.height > 0 {
                input?.onAnchor(CGPoint(x: point.x / bounds.width, y: point.y / bounds.height))
            }
            hover = next
            input?.onInspect(next)
            needsDisplay = true
        }
    }

    override func mouseExited(with event: NSEvent) {
        if hover != nil { hover = nil; input?.onInspect(nil); needsDisplay = true }
    }

    override func mouseDown(with event: NSEvent) {
        window?.makeFirstResponder(self)
        dragStart = convert(event.locationInWindow, from: nil)
        dragRotation = rotation
        didDrag = false
    }

    override func mouseDragged(with event: NSEvent) {
        guard liftTarget > 0 else { return }
        let point = convert(event.locationInWindow, from: nil)
        if abs(point.x - dragStart.x) + abs(point.y - dragStart.y) > 4 { didDrag = true }
        if didDrag { rotation = dragRotation + Double(point.x - dragStart.x) / 120; needsDisplay = true }
    }

    override func mouseUp(with event: NSEvent) {
        let point = convert(event.locationInWindow, from: nil)
        guard !didDrag, let id = target(at: point) else { return }
        keyboardTarget = id
        if event.clickCount > 1 && sectors.contains(where: { $0.id == id && $0.folder }) {
            input?.onOpen(id)
        } else {
            if zoomLevel != .overview, id != zoomTarget, bounds.width > 0, bounds.height > 0 {
                limitTravel = 0
                zoomTarget = id
                input?.onAnchor(CGPoint(x: point.x / bounds.width, y: point.y / bounds.height))
                input?.onZoom(id, zoomLevel)
            }
            input?.onSelect(id)
        }
    }

    override func scrollWheel(with event: NSEvent) {
        if !handleWheel(event) { super.scrollWheel(with: event) }
    }

    private func handleWheel(_ event: NSEvent) -> Bool {
        guard event.momentumPhase.isEmpty else { return wheelNavigated || zoomLevel != .overview }
        let phase = event.phase
        let idle = lastWheelTime.map { event.timestamp - $0 } ?? .infinity
        // Trackpads delimit gestures explicitly. Treat a pause between wheel
        // notches as a new gesture and allow nearby notches to add up at a limit.
        if phase.contains(.began) || (phase.isEmpty && idle > 0.24) {
            wheelNavigated = false
            wheelChangedZoom = false
            // Slow mechanical notches can be almost a second apart.
            let travelTimeout = event.hasPreciseScrollingDeltas ? 0.7 : 1.2
            if phase.contains(.began) || idle > travelTimeout { limitTravel = 0 }
        }
        lastWheelTime = event.timestamp
        let sinceNavigation = lastNavigation.map { event.timestamp - $0 } ?? .infinity
        guard sinceNavigation >= 0.6 else { return true }
        guard !wheelNavigated, !phase.contains(.cancelled), !phase.contains(.ended) else {
            return wheelNavigated || zoomLevel != .overview
        }

        let point = convert(event.locationInWindow, from: nil)
        let delta = event.scrollingDeltaY
        guard delta != 0, abs(delta) >= abs(event.scrollingDeltaX) else { return false }
        // AppKit may report a fraction of a line for one slow wheel notch.
        // Keep every discrete notch useful while preserving precise pixel input.
        let precise = event.hasPreciseScrollingDeltas
        let amount = precise ? abs(delta) : max(1, abs(delta))
        let id = zoomTarget ?? target(at: point)
        let returning = zoomLevel == .overview && delta < 0 && input?.canGoUp == true
        let entering = zoomLevel == .maximum && delta > 0 && sectors.contains { $0.id == id && $0.folder }
        if returning || entering {
            // Let users stop at the overview or read the fully enlarged card.
            // Crossing a folder boundary takes a separate, deliberate scroll.
            guard !wheelChangedZoom else { return true }
            limitTravel += precise ? min(60, amount) : 60
            guard limitTravel > 200, sinceNavigation >= 0.7 else { return true }
            wheelNavigated = true
            lastNavigation = event.timestamp
            limitTravel = 0
            if returning { input?.onUp() }
            else if let id { input?.onOpen(id) }
            return true
        }
        guard id != nil || zoomLevel != .overview || event.modifierFlags.contains(.control) else {
            return false
        }
        let previous = zoom
        let step = amount * (precise ? 0.019 : 0.20)
        applyZoom(exp(delta > 0 ? step : -step), at: point, id: id)
        if previous != zoom { wheelChangedZoom = true }
        return true
    }

    override func magnify(with event: NSEvent) {
        let point = convert(event.locationInWindow, from: nil)
        applyZoom(1 + event.magnification, at: point, id: zoomTarget ?? target(at: point))
    }

    private func applyZoom(_ factor: Double, at point: CGPoint, id: URL?) {
        if zoomTarget == nil, id != nil, bounds.width > 0, bounds.height > 0 {
            input?.onAnchor(CGPoint(x: point.x / bounds.width, y: point.y / bounds.height))
        }
        limitTravel = 0
        let previous = zoom
        // Snap only on approach so small wheel and pinch movements can always
        // leave either limit. The card and navigation use the same zoom state.
        let proposed = previous * factor
        if factor < 1 && proposed <= 1.02 {
            zoom = 1
        } else if factor > 1 && proposed >= Self.maximumZoom / 1.02 {
            zoom = Self.maximumZoom
        } else {
            zoom = proposed
        }
        let effectiveRatio = zoom / previous
        if zoomLevel != .overview {
            let anchor = CGPoint(x: bounds.midX, y: bounds.midY + min(bounds.height * 0.09, 44) * ease(lift))
            let limit = bounds.width * 0.8
            filterOffset.x = max(-limit, min(limit, filterOffset.x * effectiveRatio + (1 - effectiveRatio) * (point.x - anchor.x)))
            filterOffset.y = max(-limit, min(limit, filterOffset.y * effectiveRatio + (1 - effectiveRatio) * (point.y - anchor.y)))
            zoomTarget = id
        } else {
            filterOffset = .zero
            zoomTarget = nil
        }
        if input?.reduceMotion == true {
            displayedZoom = zoom
            displayedOffset = filterOffset
        } else { animate() }
        input?.onZoom(zoomTarget, zoomLevel)
        needsDisplay = true
    }

    override func keyDown(with event: NSEvent) {
        guard let input else { super.keyDown(with: event); return }
        let candidates = input.slices.filter(\.interactive)
        guard !candidates.isEmpty else { super.keyDown(with: event); return }
        let index = candidates.firstIndex { $0.id == (keyboardTarget ?? input.selected) }
        let current = candidates[index ?? 0]
        switch event.keyCode {
        case 125, 126:
            let next = index.map { ($0 + candidates.count + (event.keyCode == 125 ? 1 : -1)) % candidates.count } ?? 0
            keyboardTarget = candidates[next].id
            input.onSelect(candidates[next].id)
        case 124: if current.folder { input.onOpen(current.id) }
        case 123: input.onUp()
        case 49: input.onPreview(current.id)
        case 36:
            if current.disposition == .remainder || (current.folder && current.id == input.selected) { input.onOpen(current.id) }
            else if current.id == input.selected { input.onReview(current.id) }
            else { input.onSelect(current.id) }
        default: super.keyDown(with: event)
        }
    }
}
