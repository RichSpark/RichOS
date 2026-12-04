import AppKit
import RichDesktopCore

/// Native drags stay with their owner. Only the release of a verified move can
/// ask the shared placement queue to write. Nothing in this path synthesizes input.
@MainActor
final class DockDrag {
    @MainActor private final class Press {
        let span = DesktopTiming.Span()
        let display: DisplayCoordinates
        let scale: CGFloat
        let start: CGPoint
        let row: WindowOrderEntry
        let capable: Bool
        var pull: DockPull
        var windows: [UUID: NativeWindow] = [:]
        var drop: DockDrop?
        var last: DockInput.Pointer
        var target: UUID?
        var offers: [DockOffer] = []
        var selected: DockOffer?
        var engaged = false
        var yielded = false
        var unavailable = false
        var timer: Timer?
        var message = ""

        init(_ event: DockInput.Pointer, _ row: WindowOrderEntry, _ display: DisplayCoordinates,
             _ scale: CGFloat, linked: Bool, capable: Bool) {
            self.display = display
            self.scale = scale
            self.row = row
            start = event.point
            last = event
            pull = DockPull(at: event.point, linked: linked)
            self.capable = capable
        }

        var names: [UUID: String] { windows.mapValues { $0.application.localizedName ?? "Window" } }
    }

    private let input = DockInput()
    private let outline = DockOutline()
    private let native: NativeFocus
    private var press: Press?
    private var permit: DockWritePermit?
    private var ids: [WindowIdentity: UUID] = [:]
    private var windows: [UUID: NativeWindow] = [:]
    private var layout = DockArrangement()
    private var history: [DockChange] = []
    private var sizes: [UUID: DockSizing] = [:]
    private var enabled = false
    var notice: (String) -> Void = { _ in }
    var changed: () -> Void = {}

    init(native: NativeFocus) {
        self.native = native
        input.pointer = { [weak self] in self?.receive($0) }
        input.cancel = { [weak self] in self?.cancel(at: $0) }
        input.lost = { [weak self] in self?.abort() }
    }

    func enable(_ value: Bool) {
        if !value || !AXIsProcessTrusted() {
            if enabled { abort(); input.stop() }
            enabled = false
            return
        }
        let starting = !enabled
        enabled = true
        input.start()
        if starting {
            DesktopTiming.record(.dockInput, span: DesktopTiming.Span(), outcome: input.ready && outline.available ? .complete : .unavailable)
        }
    }

    func abort() {
        permit?.cancel()
        finish()
    }

    private func finish() {
        press?.timer?.invalidate()
        press = nil
        input.finish()
        outline.clear()
    }

    private func receive(_ event: DockInput.Pointer) {
        guard enabled else { return }
        if event.type == .leftMouseDown {
            finish()
            let top = hit(event.point)
            guard let row = WindowAccessibility.order().first(where: { $0.number == top }) else { return }
            if let permit {
                permit.cancel(claiming: ids.keys.first { $0.number == row.number && $0.process == row.process })
                return
            }
            guard !event.modified, event.clicks == 1, event.window == 0 || event.window == row.number,
                  event.point.y - row.frame.minY < 42,
                  event.point.y - row.frame.minY >= 3,
                  let screen = NSScreen.screens.first(where: { DisplayCoordinates(screen: $0)?.nativeFrame.contains(event.point) == true }),
                  let display = DisplayCoordinates(screen: screen) else { return }
            let linked = ids.first { $0.key.number == row.number }.flatMap { layout.group(of: $0.value) } != nil
            let p = Press(event, row, display, screen.backingScaleFactor, linked: linked, capable: input.ready && outline.available)
            press = p
            let point = event.point
            Task { [weak self, weak p] in
                let candidates = await Task.detached(priority: .userInitiated) {
                    Self.candidates(row, point, display.nativeFrame)
                }.value
                guard let self, let p, self.press === p else { return }
                self.prepare(p, candidates)
            }
        } else if let p = press {
            p.last = event
            p.pull.move(to: event.point)
            if event.modified { p.yielded = true }
            if event.type == .leftMouseUp { release(p) }
            else { update(p) }
        }
    }

    /// Ask AppKit which window would receive a real click. WindowServer also
    /// lists screen-sized system drawing surfaces that do not receive clicks.
    /// Skip only our outline and the moving source. An intervening panel wins.
    private func hit(_ point: CGPoint, ignoring source: CGWindowID? = nil) -> CGWindowID? {
        let p = NSPoint(x: point.x, y: CGDisplayBounds(CGMainDisplayID()).height - point.y)
        var below = 0
        for _ in 0..<3 {
            let number = NSWindow.windowNumber(at: p, belowWindowWithWindowNumber: below)
            guard number > 0, number != below else { return nil }
            if number != outline.windowNumber && CGWindowID(number) != source { return CGWindowID(number) }
            below = number
        }
        return nil
    }

    nonisolated private static func candidates(_ row: WindowOrderEntry, _ point: CGPoint, _ display: CGRect) -> [NativeWindow] {
        let system = AXUIElementCreateSystemWide()
        AXUIElementSetMessagingTimeout(system, 0.08)
        var element: AXUIElement?
        guard AXUIElementCopyElementAtPosition(system, Float(point.x), Float(point.y), &element) == .success,
              let element, let role = WindowAccessibility.value(element, kAXRoleAttribute) as? String,
              [kAXWindowRole, kAXStaticTextRole, kAXGroupRole, kAXToolbarRole, "AXTitleBar"].contains(role) else { return [] }
        let hit = role == kAXWindowRole ? element : WindowAccessibility.value(element, kAXWindowAttribute)
        let all = WindowAccessibility.snapshot(on: display).filter { window in
            var move = DarwinBoolean(false), resize = DarwinBoolean(false)
            return AXUIElementIsAttributeSettable(window.element, kAXPositionAttribute as CFString, &move) == .success &&
                AXUIElementIsAttributeSettable(window.element, kAXSizeAttribute as CFString, &resize) == .success &&
                move.boolValue && resize.boolValue
        }
        guard let hit, all.contains(where: {
            $0.identity.number == row.number && $0.identity.process == row.process && CFEqual(hit, $0.element)
        }) else { return [] }
        return all
    }

    private func prepare(_ p: Press, _ candidates: [NativeWindow]) {
        for w in candidates {
            let id = ids[w.identity] ?? UUID()
            if let known = windows[id], !CFEqual(w.element, known.element) { continue }
            ids[w.identity] = id
            windows[id] = w
            p.windows[id] = w
        }
        guard let source = p.windows.first(where: { $0.value.identity.number == p.row.number })?.key else {
            if p.last.type == .leftMouseDragged { DesktopTiming.record(.dockSource, span: p.span, outcome: .unavailable) }
            return
        }
        var frames = p.windows.mapValues(\.frame)
        frames[source] = p.row.frame
        DesktopTiming.record(.dockSource, span: p.span, outcome: .complete)
        for (id, frame) in frames { sizes[id, default: DockSizing()].observe(frame.size) }
        p.drop = DockDrop(source: source, layout: layout, frames: frames, safe: p.display.nativeSafeFrame,
                          scale: p.scale, sizing: sizes)
        // The app can finish following a stationary pointer one frame later.
        let timer = Timer(timeInterval: 1 / 60, repeats: true) { [weak self, weak p] _ in
            MainActor.assumeIsolated {
                guard let self, let p, self.press === p else { return }
                self.update(p)
            }
        }
        RunLoop.main.add(timer, forMode: .common)
        p.timer = timer
        update(p)
    }

    private func cancel(at point: CGPoint) {
        guard let p = press, p.engaged else { return }
        p.pull.cancel(at: point)
        update(p)
    }

    private func competing(_ p: Press) -> Bool {
        // RichFiles WindowTile.atEdge reserves 12 points on every screen edge.
        // Also yield the menu bar, Dock and system tiling at the top.
        let r = p.display.nativeFrame.insetBy(dx: 13, dy: 13)
        return p.yielded || !r.contains(p.last.point) || !p.display.nativeSafeFrame.contains(p.last.point)
    }

    private func follows(_ p: Press, _ r: CGRect) -> Bool {
        let dx = p.last.point.x - p.start.x, dy = p.last.point.y - p.start.y
        return r.size == p.row.frame.size && hypot(r.minX - p.row.frame.minX, r.minY - p.row.frame.minY) >= 3 &&
            abs(r.minX - p.row.frame.minX - dx) <= 12 && abs(r.minY - p.row.frame.minY - dy) <= 12
    }

    private func destination(_ p: Press, stack: [WindowOrderEntry]) -> UUID? {
        guard !competing(p), !p.pull.canceled,
              let number = hit(p.last.point, ignoring: p.row.number),
              let row = stack.first(where: { $0.number == number && $0.frame.contains(p.last.point) }),
              let match = p.windows.first(where: { $0.value.identity.number == row.number && $0.value.identity.process == row.process }),
              row.frame == match.value.frame else { return nil }
        return match.key
    }

    private func update(_ p: Press) {
        guard let drop = p.drop, p.last.type == .leftMouseDragged else { return }
        if p.engaged && (!input.ready || !input.ownsCancel) { abort(); return }
        let stack = WindowAccessibility.order()
        guard let source = stack.first(where: { $0.number == p.row.number }) else { abort(); return }
        let moving = follows(p, source.frame)
        let linked = layout.group(of: drop.source) != nil
        let target = moving && (!linked || p.pull.pulled) ? destination(p, stack: stack) : nil
        guard p.engaged || target != nil || (linked && moving && !competing(p)) else { return }
        if !p.engaged {
            guard !p.unavailable, p.capable, input.engage() else {
                if !p.unavailable { notice("Drag docking unavailable · Use Dock…") }
                p.unavailable = true
                return
            }
            p.engaged = true
            DesktopTiming.record(.dockApproach, span: p.span, outcome: .complete)
        }
        let changedTarget = target != p.target
        if changedTarget {
            p.target = target
            p.offers = target.map { drop.offers(for: $0) } ?? []
        }
        let selected = p.offers.first { $0.pad?.contains(p.last.point) == true }
        var message = "Drop on an edge picture · Esc cancels"
        if p.pull.canceled { message = p.pull.freely ? "Move freely" : "Canceled" }
        else if competing(p) { message = "Move freely" }
        else if let selected {
            message = selected.change == nil ? "Doesn’t fit here" :
                selected.side.rawValue.capitalized + " · " + selected.span.compactMap { p.names[$0] }.joined(separator: " + ")
        } else if linked { message = p.pull.pulled ? "Release to undock · Esc cancels" : "Pull farther to undock" }
        else if target == nil { message = "Move · Esc cancels" }
        guard changedTarget || message != p.message || selected != p.selected else { return }
        p.message = message
        p.selected = selected
        guard outline.show(on: p.display, scale: p.scale, source: drop.source, names: p.names,
                           offers: p.offers, selected: selected, message: message, anchor: p.last.point) else { abort(); return }
    }

    private func release(_ p: Press) {
        defer { finish() }
        guard let drop = p.drop, p.engaged, input.ready, input.ownsCancel, !competing(p) else { return }
        let stack = WindowAccessibility.order()
        guard let row = stack.first(where: { $0.number == p.row.number && $0.process == p.row.process }),
              follows(p, row.frame) || row.frame == p.row.frame else { return }
        let selected = p.selected.flatMap { offer in
            destination(p, stack: stack) == p.target && offer.pad?.contains(p.last.point) == true &&
                outline.displayed(offer, by: p.last.time) ? offer : nil
        }
        DesktopTiming.record(.dockRelease, span: p.span, outcome: selected == nil ? .canceled : .complete)
        var change = selected?.change
        if selected == nil && !p.pull.restore {
            guard layout.group(of: drop.source) != nil else { return }
            var loose = row.frame
            if let size = layout.looseSizes[drop.source] {
                loose.size = size
                loose.origin.x = p.last.point.x - min(size.width - 15, p.start.x - p.row.frame.minX)
            }
            change = drop.detached(at: loose)
        }
        let original = change?.original ?? [drop.source: p.row.frame]
        let request = DockPlacement(windows: p.windows, released: [drop.source: row.frame], original: original,
                                    desired: change?.result ?? original, safe: drop.safe, tolerance: 1 / p.scale,
                                    permit: DockWritePermit())
        permit = request.permit
        Task {
            let span = DesktopTiming.Span()
            let result = await native.placeDock(request)
            DesktopTiming.record(.dockPlacement, span: span, outcome: result.accepted == nil ? .issues : .complete,
                                 total: request.original.count, confirmed: result.accepted?.count ?? 0)
            guard permit === request.permit else { return }
            permit = nil
            if let refusal = result.refusal, request.permit.active {
                sizes[refusal.id, default: DockSizing()].observe(refusal.observed, requested: refusal.requested, cell: refusal.cell)
            }
            if let accepted = result.accepted, request.permit.active, let change {
                for (id, frame) in accepted { sizes[id, default: DockSizing()].observe(frame.size) }
                layout = change.after
                history.append(change)
            } else if !result.unrestored.isEmpty {
                notice("Some windows changed. Check their positions before trying again.")
            } else if result.accepted == nil {
                notice("The windows couldn’t take those positions. Try another side.")
            } else if !p.pull.canceled && selected == nil {
                notice("Use the handle to move the group.")
            }
            changed()
        }
    }
}
