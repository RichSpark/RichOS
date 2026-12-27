import AppKit
import Foundation

/// The tab strip of round 162 (`richos-hq/design/mockups/rounds/round-162`, CEO 2026-12-21): the + never
/// leaves, the wheel and the trackpad scroll the tabs and always come to rest on a whole tab, a count at each
/// end says how many tabs are out of sight there, the selected tab stays wholly visible (held at the end it
/// was scrolled past) and a tab is dragged into a new place the way Chrome does it.
///
/// This is the round's `NewStrip` (index.html) carried over number for number: geometry, rest positions,
/// easing and drawing. It holds no views. `BrowserTabStrip` draws what `frame` publishes, and the
/// tab order it changes is `BrowserModel.tabs`, through `move`.
@MainActor
final class BrowserTabStripLayout: ObservableObject {
    /// The round's spacing rules: 4 between tabs, 4 before +, + 32 wide, each count 48 wide. Widths scale
    /// with the app's text size, as the tabs' own height does.
    struct Metrics: Equatable {
        var gap: CGFloat = 4
        var plusGap: CGFloat = 4
        var plus: CGFloat = 32
        var count: CGFloat = 48
        var minimumTab: CGFloat = 100
        var maximumTab: CGFloat = 240

        static func scaled(_ scale: CGFloat) -> Metrics {
            Metrics(plus: (32 * scale).rounded(), count: (48 * scale).rounded(),
                    minimumTab: (100 * scale).rounded(), maximumTab: (240 * scale).rounded())
        }
    }

    enum Held: Equatable { case leading, trailing }

    /// One tab as it is drawn this frame, in the scrolling viewport's coordinates.
    struct TabFrame: Equatable {
        var x: CGFloat
        var width: CGFloat
        var cutLeading: CGFloat = 0
        var cutTrailing: CGFloat = 0
        var hidden = false
        var held: Held?
        /// Sliding back from a held place: drawn above its neighbors, as the round's `.out`.
        var returning = false
        var lifted = false

        var visibleWidth: CGFloat { max(0, width - cutLeading - cutTrailing) }
    }

    struct Frame: Equatable {
        var overflow = false
        var viewportX: CGFloat = 0
        var viewportWidth: CGFloat = 0
        var plusX: CGFloat = 0
        var trailingCountX: CGFloat = 0
        var hiddenLeading = 0
        var hiddenTrailing = 0
        var bumpLeading = 0
        var bumpTrailing = 0
        var clipLeading: CGFloat = 0
        var clipTrailing: CGFloat = 0
        var shadeLeading = false
        var shadeTrailing = false
        var tabs: [UUID: TabFrame] = [:]
    }

    @Published private(set) var frame = Frame()

    var select: (UUID) -> Void = { _ in }
    var move: (UUID, Int) -> Void = { _, _ in }

    private(set) var order: [UUID] = []
    private(set) var selected: UUID?
    private var natural: [UUID: CGFloat] = [:]
    private(set) var metrics = Metrics()
    private var regionWidth: CGFloat = 0

    // Layout (the round's `layout`).
    private(set) var overflow = false
    private(set) var viewport: CGFloat = 0
    private var length: CGFloat = 0
    private var targetViewportX: CGFloat = 0
    private var targetPlusX: CGFloat = 0
    private var tx: [UUID: CGFloat] = [:]
    private var tw: [UUID: CGFloat] = [:]
    private(set) var stops: [CGFloat] = [0]
    private var maximum: CGFloat { stops.last ?? 0 }

    // Motion.
    private(set) var scroll: CGFloat = 0
    private(set) var target: CGFloat = 0
    private var follow = false
    private var viewportX: CGFloat = 0
    private var viewportWidth: CGFloat = 0
    private var plusX: CGFloat = 0
    private var clipLeading: CGFloat = 0
    private var clipTrailing: CGFloat = 0
    private var anim: [UUID: (x: CGFloat, w: CGFloat, hold: CGFloat)] = [:]
    private var visible: (l: CGFloat, r: CGFloat)?
    private var lastCounts: (l: Int?, r: Int?) = (nil, nil)
    private var bumps = (l: 0, r: 0)

    // Input.
    /// `grab`: where in the tab the pointer went down, so a lifted tab keeps that point under the pointer.
    private struct Press { let id: UUID; let x0: CGFloat; let grab: CGFloat? }
    private struct Drag { let id: UUID; let grab: CGFloat; let from: Int }
    private var press: Press?
    private var drag: Drag?
    /// After Esc, the rest of that pointer gesture is ignored until the button comes up.
    private var swallowing = false
    private var pointer: CGFloat = 0
    private var gesture: CGFloat?
    private var direction: CGFloat = 0
    private var settleWork: DispatchWorkItem?
    private var keyMonitor: Any?

    private var timer: Timer?
    private var lastTick: TimeInterval = 0
    private var laidOut = false

    var isDragging: Bool { drag != nil }
    var draggedTab: UUID? { drag?.id }

    // MARK: - What the browser tells it

    /// The model's tabs (in order), the selected tab, each tab's natural width and the strip's width.
    func update(order newOrder: [UUID], selected newSelected: UUID, natural widths: [UUID: CGFloat],
                width: CGFloat, metrics newMetrics: Metrics) {
        let widthsChanged = widths != natural
        let structure = Set(newOrder) != Set(order)
        let reordered = !structure && newOrder != order
        let selectionChanged = newSelected != selected
        let resized = width != regionWidth || newMetrics != metrics
        guard widthsChanged || structure || reordered || selectionChanged || resized || !laidOut else { return }
        if let drag, !newOrder.contains(drag.id) { endDrag() }
        let added = Set(newOrder).subtracting(order)
        for gone in Set(order).subtracting(newOrder) { anim.removeValue(forKey: gone) }
        order = newOrder
        selected = newSelected
        natural = widths
        metrics = newMetrics
        regionWidth = width
        guard width > 0, order.allSatisfy({ natural[$0] != nil }) else { return }

        if !laidOut || resized {
            laidOut = true
            layout(instant: true)
            ensure(newSelected, instant: true)
            draw(instant: true)
            return
        }
        layout(instant: false)
        for id in added { anim[id] = (tx[id] ?? 0, 0, 0) }   // a new tab grows in its place
        if drag != nil { return }
        if press?.id == newSelected && !structure {
            recomputeStops()
        } else {
            ensure(newSelected)
        }
    }

    // MARK: - Geometry

    /// A tab's width: the name's width, capped so one long name cannot take the strip (the path is in its tooltip).
    func tabWidth(natural width: CGFloat) -> CGFloat {
        min(metrics.maximumTab, max(metrics.minimumTab, (width + 1).rounded()))
    }

    private func layout(instant: Bool) {
        let n = order.count, R = regionWidth
        guard R > 0 else { return }
        var widths = order.map { tabWidth(natural: natural[$0] ?? 0) }
        let gaps = metrics.gap * CGFloat(max(0, n - 1)), room = R - metrics.plusGap - metrics.plus
        let scrolling = R - 2 * metrics.count - 2 * metrics.gap - metrics.plusGap - metrics.plus
        overflow = widths.reduce(0, +) + gaps > room
        if overflow {
            // In a narrow window long names are cut short, so that the selected tab, held at an end, still
            // leaves room for any other tab to rest whole beside it: no tab is wider than half the strip.
            // Without that a hidden tab could have no place to be drawn (two 240-point tabs and a 343-point
            // strip) or the selected tab would have to scroll out of sight.
            let half = max(0, ((scrolling - metrics.gap) / 2).rounded(.down))
            widths = widths.map { min($0, half) }
            if widths.reduce(0, +) + gaps <= room {
                // Cut short, they all fit without scrolling: cut only the longest, only as far as needed.
                let level = Self.level(order.map { tabWidth(natural: natural[$0] ?? 0) }, room: room - gaps)
                widths = order.map { min(tabWidth(natural: natural[$0] ?? 0), level) }
                overflow = false
            }
        }
        viewport = overflow ? scrolling : room
        let len = widths.reduce(0, +) + gaps
        length = len
        targetViewportX = overflow ? metrics.count + metrics.gap : 0
        tx = [:]; tw = [:]
        var x: CGFloat = 0
        for (id, w) in zip(order, widths) { tx[id] = x; tw[id] = w; x += w + metrics.gap }
        targetPlusX = overflow ? R - metrics.plus : len + metrics.plusGap
        recomputeStops()
        if !overflow {
            target = 0
            if instant { scroll = 0 }
        } else if instant {
            scroll = snapNear(scroll); target = scroll
        }
        target = clamp(target, 0, maximum)
        for id in order {
            if anim[id] == nil { anim[id] = (tx[id] ?? 0, instant ? (tw[id] ?? 0) : 0, 0) }
            if instant && drag?.id != id { anim[id]?.x = tx[id] ?? 0; anim[id]?.w = tw[id] ?? 0 }
        }
        if instant { viewportX = targetViewportX; viewportWidth = viewport; plusX = targetPlusX }
        kick()
    }

    /// The widest a tab may be so that tabs this wide fill `room` exactly, the narrower ones keeping their width.
    static func level(_ widths: [CGFloat], room: CGFloat) -> CGFloat {
        var left = room
        for (i, w) in widths.sorted().enumerated() {
            let share = left / CGFloat(widths.count - i)
            if w > share { return share.rounded(.down) }
            left -= w
        }
        return .infinity
    }

    private func recomputeStops() { stops = computeStops() }

    /// Every place the strip may come to rest: the first tab drawn (after the selected tab, when that is held
    /// at the leading end) starts exactly at the leading edge. The last is the first after which everything fits.
    private func computeStops() -> [CGFloat] {
        guard overflow, let selected, let selectedIndex = order.firstIndex(of: selected) else { return [0] }
        let held = (tw[selected] ?? 0) + metrics.gap
        var out: [CGFloat] = []
        for (j, id) in order.enumerated() {
            let after = selectedIndex < j
            let start = (tx[id] ?? 0) - (after ? held : 0)
            if start < 0 { continue }
            if out.isEmpty || start > out[out.count - 1] + 0.5 { out.append(start) }
            if length - (tx[id] ?? 0) <= viewport - (after ? held : 0) + 0.5 { break }
        }
        return out.isEmpty ? [0] : out
    }

    func snapNear(_ s: CGFloat) -> CGFloat {
        var best: CGFloat = 0, distance = CGFloat.infinity
        for v in stops where abs(v - s) < distance { distance = abs(v - s); best = v }
        return best
    }

    func snapDirection(_ s: CGFloat, _ dir: CGFloat) -> CGFloat {
        if dir > 0 { return stops.first { $0 >= s - 1 } ?? maximum }
        return stops.last { $0 <= s + 1 } ?? 0
    }

    func stepStop(_ s: CGFloat, _ dir: CGFloat) -> CGFloat {
        let i = stops.firstIndex(of: snapNear(s)) ?? 0
        return stops[min(stops.count - 1, max(0, i + Int(dir)))]
    }

    /// The selected tab is brought wholly into view, never left cut.
    func ensure(_ id: UUID, instant: Bool = false) {
        recomputeStops()
        guard overflow else {
            target = 0
            if instant { scroll = 0 }
            kick()
            return
        }
        guard let x = tx[id], let w = tw[id] else { return }
        var s = snapNear(target)
        if x < s { s = snapDirection(x, -1) } else if x + w > s + viewport + 0.5 { s = snapDirection(x + w - viewport, 1) }
        target = s
        follow = false
        if instant { scroll = s }
        kick()
    }

    // MARK: - Input

    /// A wheel or trackpad event over the strip, in the browser's sense (positive moves toward the last tab).
    /// A mouse wheel (no precise deltas) steps one whole tab a notch; a trackpad follows the fingers 1:1,
    /// with a little give at either end, and settles on a whole tab 130 ms after its last event.
    @discardableResult
    func wheel(dx: CGFloat, dy: CGFloat, precise: Bool) -> Bool {
        guard overflow, drag == nil else { return false }
        let d = abs(dx) > abs(dy) ? dx : dy
        guard d != 0 else { return true }
        if !precise {
            target = stepStop(target, d > 0 ? 1 : -1)
            follow = false
        } else {
            if gesture == nil { gesture = target }
            var t = target + d
            if t < 0 || t > maximum { t = target + d * 0.3 }
            target = clamp(t, -48, maximum + 48)
            follow = true
            direction = d > 0 ? 1 : -1
            settleWork?.cancel()
            let work = DispatchWorkItem { [weak self] in MainActor.assumeIsolated { self?.settleGesture() } }
            settleWork = work
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.13, execute: work)
        }
        kick()
        return true
    }

    /// The end of a trackpad movement: onward in its direction, or back for a movement under 14 px.
    func settleGesture() {
        guard let from = gesture else { return }
        settleWork?.cancel(); settleWork = nil
        gesture = nil
        let moved = abs(target - from)
        target = moved < 14 ? snapNear(target) : snapDirection(clamp(target, 0, maximum), direction)
        follow = false
        kick()
    }

    /// A press on a count: the hidden tabs on that side come into view, a whole screen of them.
    func page(_ dir: Int) {
        let s = snapNear(target)
        guard let visible, let selected else { return }
        // Where the strip's ends will be once it has moved: the selected tab, scrolled past, is held at the end
        // it was scrolled past and takes its width from that end.
        let index = order.firstIndex(of: selected) ?? 0
        let held = (tw[selected] ?? 0) + metrics.gap
        func lo(_ id: UUID) -> CGFloat { index < (order.firstIndex(of: id) ?? 0) ? max(visible.l, held) : visible.l }
        func hi(_ id: UUID) -> CGFloat { index > (order.firstIndex(of: id) ?? 0) ? min(visible.r, viewport - held) : visible.r }
        if dir > 0 {
            let next = order.first { $0 != selected && (tx[$0] ?? 0) + (tw[$0] ?? 0) > s + visible.r + 0.5 }
            target = next.map { snapDirection(min((tx[$0] ?? 0) - lo($0), maximum), 1) } ?? maximum
            if target <= s { target = stepStop(s, 1) }
        } else {
            let before = order.filter { $0 != selected && (tx[$0] ?? 0) < s + visible.l - 0.5 }
            target = before.last.map { snapDirection((tx[$0] ?? 0) + (tw[$0] ?? 0) - hi($0), 1) } ?? 0
            if target >= s { target = stepStop(s, -1) }
        }
        follow = false
        kick()
    }

    /// The pointer went down on a tab (`x` in the viewport's coordinates). A tab is chosen on press, as in Chrome.
    func pointerDown(on id: UUID, at x: CGFloat) {
        guard press == nil, !swallowing, order.contains(id) else { return }
        pointer = x
        press = Press(id: id, x0: x, grab: anim[id].map { x - ($0.x - scroll + $0.hold) })
        if selected != id {
            selected = id
            recomputeStops()
            select(id)
            kick()
        }
    }

    /// Moved more than 4 px sideways, the pressed tab lifts and follows the pointer, the point it was pressed at
    /// under the pointer. Measured from the press, not from where it lifts: when the app is busy (choosing the
    /// tab on press opens its folder) the moves of a quick drag can arrive as one, at the release point, and a
    /// tab measured from there would not move at all.
    func pointerMoved(to x: CGFloat) {
        pointer = x
        guard let press, !swallowing else { return }
        if drag == nil, abs(x - press.x0) > 4, let a = anim[press.id], let from = order.firstIndex(of: press.id) {
            let shown = a.x - scroll + a.hold
            anim[press.id] = (shown + scroll, a.w, 0)
            drag = Drag(id: press.id, grab: press.grab ?? x - shown, from: from)
            scroll = clamp(scroll, 0, maximum); target = scroll
            follow = true
            keyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
                guard event.keyCode == 53 else { return event }   // Esc
                let cancelled = MainActor.assumeIsolated { () -> Bool in
                    guard let self, self.drag != nil else { return false }
                    self.cancelDrag()
                    return true
                }
                return cancelled ? nil : event
            }
        }
        kick()
    }

    /// The button came up `dx` from where it went down: drop a dragged tab into the gap under the pointer there
    /// (not the last one a frame computed, which a quick release can beat), or bring a pressed tab wholly into
    /// view. The release is the gesture's distance from the press, added to where the press went down.
    func pointerUp(movedBy dx: CGFloat? = nil) {
        if let drag {
            if let dx, let press { pointer = press.x0 + dx }
            placeDragged(drag)
            drop(cancel: false)
        } else if let press, !swallowing {
            ensure(press.id)
        }
        press = nil
        swallowing = false
    }

    /// Esc while dragging puts every tab back where it was.
    func cancelDrag() {
        guard drag != nil else { return }
        drop(cancel: true)
        swallowing = true
    }

    private func drop(cancel: Bool) {
        guard let drag else { return }
        if cancel, let now = order.firstIndex(of: drag.id), now != drag.from {
            order.remove(at: now)
            order.insert(drag.id, at: min(drag.from, order.count))
            move(drag.id, drag.from)
        }
        endDrag()
        press = nil
        follow = false
        layout(instant: false)
        ensure(drag.id)
    }

    /// The dragged tab goes under the pointer, and the tabs make way: it takes the slot whose start is nearest
    /// its leading edge.
    private func placeDragged(_ drag: Drag) {
        let width = tw[drag.id] ?? 0
        anim[drag.id]?.x = clamp(pointer + scroll - drag.grab, 0, max(0, length - width))
        let x = anim[drag.id]?.x ?? 0
        let others = order.filter { $0 != drag.id }
        var best = 0, bestDistance = CGFloat.infinity, start: CGFloat = 0
        for j in 0...others.count {
            if abs(start - x) < bestDistance { bestDistance = abs(start - x); best = j }
            if j < others.count { start += (tw[others[j]] ?? 0) + metrics.gap }
        }
        if best != order.firstIndex(of: drag.id) {
            var reordered = others
            reordered.insert(drag.id, at: best)
            order = reordered
            layout(instant: false)
            move(drag.id, best)
        }
    }

    private func endDrag() {
        drag = nil
        if let keyMonitor { NSEvent.removeMonitor(keyMonitor) }
        keyMonitor = nil
    }

    // MARK: - Motion

    private func kick() {
        guard timer == nil else { return }
        lastTick = ProcessInfo.processInfo.systemUptime
        let timer = Timer(timeInterval: 1.0 / 60, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.tick() }
        }
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer
    }

    private func tick() {
        let now = ProcessInfo.processInfo.systemUptime
        let dt = min(48, (now - lastTick) * 1000)
        lastTick = now
        if !step(milliseconds: dt) {
            timer?.invalidate()
            timer = nil
        }
    }

    /// Runs the motion until it comes to rest, at once. Tests use it to read the resting strip.
    func settle() {
        if gesture != nil { settleGesture() }
        draw(instant: true)
        timer?.invalidate()
        timer = nil
    }

    /// One frame of motion; returns whether anything is still moving.
    @discardableResult
    func step(milliseconds dt: Double) -> Bool { draw(instant: false, dt: dt) }

    @discardableResult
    private func draw(instant: Bool, dt: Double = 16) -> Bool {
        var busy = false
        func ease(_ tau: Double) -> CGFloat { instant ? 1 : CGFloat(1 - exp(-dt / tau)) }
        func step(_ current: CGFloat, _ goal: CGFloat, _ tau: Double) -> CGFloat {
            let v = current + (goal - current) * ease(tau)
            if abs(goal - v) > 0.25 { busy = true; return v }
            return goal
        }
        guard regionWidth > 0, laidOut else { return false }
        let G = metrics.gap

        // Dragging: the tab stays under the pointer; near either end the strip scrolls by itself.
        if let drag {
            busy = true
            if overflow {
                let edge: CGFloat = 44
                var v: CGFloat = 0
                if pointer < edge { v = -min(1.6, (edge - pointer) / edge) }
                else if pointer > viewport - edge { v = min(1.6, (pointer - (viewport - edge)) / edge) }
                scroll = clamp(scroll + v * 9 * CGFloat(dt) / 16, 0, max(0, length - viewport))
                target = scroll
            }
            placeDragged(drag)
        }

        // Scrolling.
        scroll = follow ? target : step(scroll, target, 70)
        if scroll != target || gesture != nil { busy = true }
        viewportX = step(viewportX, targetViewportX, 60)
        viewportWidth = step(viewportWidth, viewport, 60)
        plusX = step(plusX, targetPlusX, 60)

        let V = viewport, s = scroll
        // 1. Is the selected tab held at an end? Scrolled past, it stays in the strip.
        var held: Held?
        let dragged = drag?.id
        if overflow, let selected, let a = anim[selected], dragged != selected {
            let x = a.x - s
            if x < -0.5 { held = .leading } else if x + a.w > V + 0.5 { held = .trailing }
        }
        let selectedWidth = selected.flatMap { anim[$0]?.w } ?? 0
        let lo = held == .leading ? selectedWidth + G : 0
        let hi = held == .trailing ? V - selectedWidth - G : V
        // 2. At rest only whole tabs are drawn; while the fingers or a drag move the strip, everything slides.
        var cl = lo, cr = hi
        if overflow && !follow && drag == nil {
            cr = lo
            for id in order where !(held != nil && id == selected) && anim[id] != nil {
                let x0 = (tx[id] ?? 0) - target, x1 = x0 + (tw[id] ?? 0)
                if x0 >= lo - 0.5 && x1 <= hi + 0.5 { cr = max(cr, x1) }
            }
            cl = lo
            cr = min(hi, cr - (scroll - target))
        }
        if overflow {
            clipLeading = instant ? cl : step(clipLeading, cl, 60)
            clipTrailing = instant ? cr : step(clipTrailing, cr, 60)
        } else {
            // Nothing is cut while the tabs fit. Not eased: easing toward an end these replace never comes to rest.
            clipLeading = 0; clipTrailing = V + 400
        }
        visible = (lo, hi)

        // 3. Draw.
        var tabs: [UUID: TabFrame] = [:]
        for id in order {
            guard var a = anim[id] else { continue }
            let dragging = dragged == id
            if !dragging { a.x = step(a.x, tx[id] ?? 0, 55) }
            a.w = step(a.w, tw[id] ?? 0, 55)
            let x = a.x - s
            var side: Held?
            if id == selected, let held {
                side = held
                a.hold = (held == .leading ? 0 : V - a.w) - x
            } else if a.hold != 0 {
                a.hold = step(a.hold, 0, 70)
            }
            anim[id] = a
            let sx = x + a.hold
            let returning = side == nil && abs(a.hold) > 0.5
            var cutL: CGFloat = 0, cutR: CGFloat = 0
            if overflow && side == nil && !dragging && !returning {
                cutL = clamp(clipLeading - sx, 0, a.w)
                cutR = clamp(sx + a.w - clipTrailing, 0, a.w)
            }
            let hidden = a.w < 2 || cutL + cutR >= a.w - 0.5
            tabs[id] = TabFrame(x: sx, width: max(0, a.w), cutLeading: cutL, cutTrailing: cutR, hidden: hidden,
                                held: side, returning: returning, lifted: dragging)
        }

        // 4. The counts at each end: tabs not (mostly) drawn.
        var hiddenL = 0, hiddenR = 0
        if overflow {
            for id in order where !(held != nil && id == selected) {
                guard let a = anim[id] else { continue }
                let x0 = a.x - s + (id == selected ? a.hold : 0), x1 = x0 + a.w
                let shown = max(0, min(x1, clipTrailing) - max(x0, clipLeading))
                if shown < a.w / 2 {
                    if x0 + a.w / 2 < (clipLeading + clipTrailing) / 2 { hiddenL += 1 } else { hiddenR += 1 }
                }
            }
        }
        if overflow {
            if let last = lastCounts.l, hiddenL > last { bumps.l += 1 }
            if let last = lastCounts.r, hiddenR > last { bumps.r += 1 }
            lastCounts = (hiddenL, hiddenR)
        }
        let moving = follow || drag != nil || abs(scroll - target) > 1
        frame = Frame(overflow: overflow, viewportX: viewportX, viewportWidth: viewportWidth,
                      plusX: overflow ? plusX : viewportX + plusX,
                      trailingCountX: regionWidth - metrics.plus - metrics.plusGap - metrics.count,
                      hiddenLeading: hiddenL, hiddenTrailing: hiddenR, bumpLeading: bumps.l, bumpTrailing: bumps.r,
                      clipLeading: clipLeading, clipTrailing: clipTrailing,
                      shadeLeading: overflow && moving && hiddenL > 0, shadeTrailing: overflow && moving && hiddenR > 0,
                      tabs: tabs)
        return busy
    }

    private func clamp(_ v: CGFloat, _ low: CGFloat, _ high: CGFloat) -> CGFloat { max(low, min(high, v)) }
}
