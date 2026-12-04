import AppKit
import ApplicationServices
import OSLog
import RichDesktopCore

@MainActor
final class NativeFocus {
    private let owner = ProcessInfo.processInfo.processIdentifier
    private let placements = NativePlacementQueue()
    private let trace = Logger(subsystem: "app.richos.richdesktop", category: "placement")
    private(set) var members: [NativeWindow] = []
    private var parentOrder: NativeOrder?
    var orderIssue: (() -> Void)?

    private var foreground: pid_t? {
        guard let pid = NSWorkspace.shared.frontmostApplication?.processIdentifier, pid != owner else { return nil }
        return pid
    }
    var ungroupedFrontWindows: Set<WindowIdentity> = []

    func selectionChanged() {
        placements.invalidate()
        members.removeAll()
        ungroupedFrontWindows = []
    }

    func finishPendingPlacement() async {
        await placements.finishPendingPlacement()
    }

    func apply(_ desired: [WindowPlacement], windows: [UUID: NativeWindow], resize: Set<UUID> = []) async -> [WindowPlacement] {
        let generation = placements.currentGeneration
        if parentOrder == nil, let first = desired.first,
           let display = safeAreas().first(where: { $0.intersects(first.frame) }) {
            let active = foreground
            let captured = await placements.run { NativeOrder.capture(on: display, foreground: active) }
            guard !Task.isCancelled, placements.currentGeneration == generation else { return [] }
            parentOrder = captured
        }
        let accepted = await placements.apply(desired, windows: windows, resize: resize, safeAreas: safeAreas(),
                                              generation: generation)
        guard !Task.isCancelled, placements.currentGeneration == generation else { return [] }
        members = accepted.compactMap { windows[$0.windowID] }
        parentOrder?.visited.formUnion(members.map(\.identity))
        return accepted
    }

    func captureOrder(on display: CGRect, visiting members: [NativeWindow]) async -> NativeOrder? {
        let active = foreground
        var order = await placements.run { NativeOrder.capture(on: display, foreground: active) }
        order?.visited = Set(members.map(\.identity))
        return order
    }

    func returnOrder(_ order: NativeOrder) async {
        if await restoreOrder(order, generation: placements.currentGeneration) == .issues { orderIssue?() }
    }

    func placeDock(_ request: DockPlacement, borrowed: Bool = false) async -> DockPlacement.Result {
        let generation = placements.currentGeneration
        var result = await placements.dock(request, generation: generation)
        if let frames = result.accepted, generation != placements.currentGeneration || !request.permit.active {
            result.accepted = nil
            if safeAreas().contains(request.safe) {
                result.unrestored = await placements.run { request.repairAfterCancellation(frames) }
            } else {
                result.unrestored = Set(frames.keys)
            }
        }
        if borrowed, let frames = result.accepted {
            await placements.adopt(request, frames: frames)
        }
        return result
    }

    func reassert(on panel: NSPanel, display: CGRect, keeping key: NativeWindow?) async -> Bool {
        let generation = placements.currentGeneration
        let before = WindowAccessibility.order()
        let ids = Set(members.map { $0.identity.number })
        let allowed = Set(ungroupedFrontWindows.map(\.number))
        guard !ids.isEmpty else { return true }
        let foreign = before.filter { $0.process != owner && $0.frame.intersects(display) }
        guard members.allSatisfy({ $0.isCurrent(in: foreign) }) else { return false }

        if let firstUnselected = foreign.first(where: { !ids.contains($0.number) && !allowed.contains($0.number) }) {
            panel.order(.above, relativeTo: Int(firstUnselected.number))
        } else if let lastSelected = foreign.last(where: { ids.contains($0.number) }) {
            panel.order(.below, relativeTo: Int(lastSelected.number))
        }
        let selected = key ?? members.first
        let ordered = members.reversed().filter { $0.identity != selected?.identity } + [selected].compactMap { $0 }
        await placements.raise(ordered, generation: generation)
        guard !Task.isCancelled, placements.currentGeneration == generation else { return false }
        let stable = await observe(timeout: .milliseconds(180)) { self.isOrdered(on: panel, display: display) }
        if !stable {
            let stack = WindowAccessibility.order().filter { $0.frame.intersects(display) }
            let labels = stack.map { entry in
                if ids.contains(entry.number) { return "member" }
                if Int(entry.number) == panel.windowNumber { return "backdrop" }
                if entry.process == owner { return "control" }
                return "other"
            }
            trace.info("stack did not settle: \(labels.joined(separator: ","), privacy: .public)")
        }
        return stable
    }

    func isOrdered(on panel: NSPanel, display: CGRect) -> Bool {
        let ids = Set(members.map { $0.identity.number })
        let allowed = Set(ungroupedFrontWindows.map(\.number))
        let ordered = WindowAccessibility.order()
        guard let backdrop = ordered.firstIndex(where: { $0.process == owner && Int($0.number) == panel.windowNumber }) else { return false }
        let above = ordered[..<backdrop].filter { $0.process != owner && $0.frame.intersects(display) }
        return Set(above.map(\.number)).subtracting(allowed) == ids
    }

    func activate(_ window: NativeWindow) async -> Bool {
        let activated: Bool
        if #available(macOS 14, *) {
            if !NSApp.isActive { NSApp.activate() }
            guard await observe({ NSApp.isActive }) else { return false }
            NSApp.yieldActivation(to: window.application)
            activated = window.application.activate(from: NSRunningApplication.current, options: [])
        } else {
            activated = window.application.activate(options: [.activateIgnoringOtherApps])
        }
        guard activated, await observe({ window.application.isActive }), !Task.isCancelled else { return false }
        await placements.raise([window], generation: placements.currentGeneration)
        return true
    }

    func exit() async {
        members.removeAll()
        let generation = placements.currentGeneration
        await placements.restore(safeAreas: safeAreas(), generation: generation)
        guard !Task.isCancelled, generation == placements.currentGeneration, let original = parentOrder else { return }
        let span = DesktopTiming.Span()
        let outcome = await restoreOrder(original, generation: generation)
        guard !Task.isCancelled, generation == placements.currentGeneration else { return }
        parentOrder = nil
        DesktopTiming.record(.dockReturn, span: span, outcome: outcome)
        if outcome == .issues { orderIssue?() }
    }

    func bringForward(_ members: [NativeWindow], key: NativeWindow) async -> Bool {
        let generation = placements.currentGeneration
        guard let display = safeAreas().first(where: { $0.intersects(key.frame) }) else { return false }
        let stack = await placements.run { WindowAccessibility.snapshot(on: display) }
        let ids = Set(members.map(\.identity))
        guard let depth = DockOrder.raiseDepth(members.map(\.identity), in: stack.map(\.identity)),
              generation == placements.currentGeneration else { return false }
        // Keep the original member elements. Never substitute a newly
        // discovered document for one of the windows the user requested.
        let ordered = members + stack.prefix(depth).filter { !ids.contains($0.identity) }
        let target = NativeOrder(display: display, parent: ordered, key: key, visited: ids)
        return await restoreOrder(target, generation: generation, explicit: true) == .complete
    }

    private func restoreOrder(_ original: NativeOrder, generation: Int, explicit: Bool = false) async -> DesktopTiming.Outcome {
        let active = foreground
        if await placements.run({ original.verified() }) { return .complete }
        guard let plan = await placements.run({ original.repairPlan(foreground: explicit ? nil : active) }),
              placements.currentGeneration == generation, !Task.isCancelled, foreground == active else { return .issues }
        guard case .raise(let start, let windows) = plan else { return .interrupted }
        // Activation alone can leave the visited document key. Give the
        // transition a real key window while raising passive documents.
        let panel = NSPanel(contentRect: NSRect(x: 0, y: 0, width: 218, height: 38),
                            styleMask: [.titled, .fullSizeContentView], backing: .buffered, defer: false)
        panel.title = explicit ? "Bringing windows forward…" : "Returning to Desktop…"
        panel.titleVisibility = .hidden
        panel.titlebarAppearsTransparent = true
        panel.animationBehavior = .none
        panel.hidesOnDeactivate = false
        panel.isMovable = false
        let label = NSTextField(labelWithString: panel.title)
        label.font = DesktopFonts.text(16, weight: .medium)
        label.sizeToFit()
        label.setFrameOrigin(CGPoint(x: (218 - label.frame.width) / 2, y: (38 - label.frame.height) / 2))
        panel.contentView?.addSubview(label)
        if let screen = NSScreen.screens.first(where: { DisplayCoordinates(screen: $0)?.nativeSafeFrame == original.display }) {
            panel.setFrameTopLeftPoint(CGPoint(x: screen.visibleFrame.midX - 109, y: screen.visibleFrame.maxY - 12))
        }
        panel.makeKeyAndOrderFront(nil)
        defer { if panel.isVisible { panel.orderOut(nil) } }
        if !NSApp.isActive {
            if #available(macOS 14, *) { NSApp.activate() } else { NSApp.activate(ignoringOtherApps: true) }
            if !NSApp.isActive {
                let process = owner
                await placements.run {
                    let own = AXUIElementCreateApplication(process)
                    AXUIElementSetMessagingTimeout(own, 0.12)
                    _ = AXUIElementSetAttributeValue(own, kAXFrontmostAttribute as CFString, kCFBooleanTrue)
                }
            }
        }
        guard await observe({ NSApp.isActive && panel.isKeyWindow }), placements.currentGeneration == generation, !Task.isCancelled else {
            trace.notice("Order return could not establish temporary keyboard ownership")
            return .issues
        }
        let queue = placements
        let ordered = await queue.run { original.reorder(from: start, raising: windows) { queue.currentGeneration == generation } }
        guard NSApp.isActive, placements.currentGeneration == generation, !Task.isCancelled else { return .issues }
        // Retire our key surface before the handoff. Ordering out a key
        // panel after activating the document can disturb its first responder.
        panel.orderOut(nil)
        let target = original.key.application
        if #available(macOS 14, *) {
            NSApp.yieldActivation(to: target)
            _ = target.activate(from: .current, options: [])
        } else {
            _ = target.activate(options: [.activateIgnoringOtherApps])
        }
        guard await observe({ target.isActive }), placements.currentGeneration == generation, !Task.isCancelled else {
            trace.notice("Order return could not reactivate the intended application")
            return .issues
        }
        // Activation can precede the document becoming key. Observe the
        // final result without another raise or redirecting a newer choice.
        let verified = await placements.run {
            let deadline = ProcessInfo.processInfo.systemUptime + 0.35
            repeat {
                guard queue.currentGeneration == generation, original.key.application.isActive else { return false }
                if original.verified() { return true }
                Thread.sleep(forTimeInterval: 0.012)
            } while ProcessInfo.processInfo.systemUptime < deadline
            return false
        }
        if !ordered { trace.notice("Order return could not establish the intermediate stack") }
        if !verified { trace.notice("Order return could not verify the final stack and keyboard destination") }
        return ordered && verified ? .complete : .issues
    }

    private func safeAreas() -> [CGRect] {
        NSScreen.screens.compactMap(DisplayCoordinates.init(screen:)).map(\.nativeSafeFrame)
    }

    private func observe(timeout: Duration = .milliseconds(350), _ condition: () -> Bool) async -> Bool {
        let deadline = ContinuousClock.now + timeout
        while !Task.isCancelled && ContinuousClock.now < deadline {
            if condition() { return true }
            try? await Task.sleep(for: .milliseconds(20))
        }
        return !Task.isCancelled && condition()
    }
}

/// All Accessibility mutations for temporary layout run on one queue. The generation changes
/// immediately when the user leaves a view, even if its current Accessibility call is blocked.
private final class NativePlacementQueue: @unchecked Sendable {
    private struct Move {
        let window: NativeWindow
        let original: CGRect
        let applied: CGRect
    }

    private let queue = DispatchQueue(label: "app.richos.richdesktop.placement", qos: .userInitiated)
    private let gate = NSLock()
    private var generation = 0
    private var moves: [WindowIdentity: Move] = [:]

    var currentGeneration: Int { gate.withLock { generation } }

    func invalidate() { gate.withLock { generation += 1 } }

    func finishPendingPlacement() async { await run {} }

    func apply(_ desired: [WindowPlacement], windows: [UUID: NativeWindow], resize: Set<UUID>,
               safeAreas: [CGRect], generation: Int) async -> [WindowPlacement] {
        await run {
            guard self.currentGeneration == generation else { return [] }
            let selected = Set(desired.compactMap { windows[$0.windowID]?.identity })
            self.restore(keeping: selected, safeAreas: safeAreas)
            var accepted: [WindowPlacement] = []
            for placement in desired {
                guard self.currentGeneration == generation else { break }
                guard let window = windows[placement.windowID], let actual = self.place(window, at: placement.frame,
                    resize: resize.contains(placement.windowID), safeAreas: safeAreas, generation: generation)
                else { continue }
                accepted.append(WindowPlacement(windowID: placement.windowID, frame: actual))
            }
            return accepted
        }
    }

    /// Extend the existing visit receipt after a confirmed layout change.
    /// Preserve the parent only on axes the visit still owns. Independent
    /// app changes become the new return value on that axis.
    func adopt(_ request: DockPlacement, frames: [UUID: CGRect]) async {
        await run {
            for (id, frame) in frames {
                guard let window = request.windows[id], let before = request.original[id] else { continue }
                self.remember(window, before: before, after: frame)
            }
        }
    }

    private func remember(_ window: NativeWindow, before: CGRect, after: CGRect) {
        let prior = moves[window.identity]
        let origin = prior?.applied.origin == before.origin ? prior?.original.origin ?? before.origin : before.origin
        let size = prior?.applied.size == before.size ? prior?.original.size ?? before.size : before.size
        let original = CGRect(origin: origin, size: size)
        moves[window.identity] = original == after ? nil : Move(window: window, original: original, applied: after)
    }

    func dock(_ request: DockPlacement, generation: Int) async -> DockPlacement.Result {
        await run { request.apply { self.currentGeneration == generation } }
    }

    func raise(_ windows: [NativeWindow], generation: Int) async {
        await run {
            let visible = WindowAccessibility.order()
            for window in windows {
                guard self.currentGeneration == generation else { break }
                if window.isCurrent(in: visible) { window.raise() }
            }
        }
    }

    func restore(safeAreas: [CGRect], generation: Int) async {
        await run {
            guard self.currentGeneration == generation else { return }
            self.restore(keeping: [], safeAreas: safeAreas)
        }
    }

    private func place(_ window: NativeWindow, at frame: CGRect, resize: Bool, safeAreas: [CGRect], generation: Int) -> CGRect? {
        guard window.isCurrent(in: WindowAccessibility.order()), let original = window.currentFrame() else { return nil }
        if original.size != frame.size {
            guard resize, safeAreas.contains(where: { $0.contains(frame) }) else { return nil }
            _ = WindowAccessibility.resize(window.element, to: frame.size)
        }
        if original.origin != frame.origin || original.size != frame.size, currentGeneration == generation {
            _ = WindowAccessibility.move(window.element, to: frame.origin)
        }
        guard let actual = window.currentFrame() else { return nil }
        if actual != original {
            remember(window, before: original, after: actual)
        }
        // WindowServer can snap a point to the physical pixel grid on a scaled display.
        // Keep the observed frame and reject any relocation beyond that rounding difference.
        let verified = abs(actual.minX - frame.minX) <= 1 && abs(actual.minY - frame.minY) <= 1 && actual.size == frame.size
        if !verified { restore(window: window.identity, safeAreas: safeAreas) }
        return verified ? actual : nil
    }

    private func restore(keeping selected: Set<WindowIdentity>, safeAreas: [CGRect]) {
        for identity in Array(moves.keys) where !selected.contains(identity) {
            restore(window: identity, safeAreas: safeAreas)
        }
    }

    private func restore(window identity: WindowIdentity, safeAreas: [CGRect]) {
        guard let move = moves.removeValue(forKey: identity),
              move.window.isCurrent(in: WindowAccessibility.order()),
              let liveFrame = move.window.currentFrame() else { return }
        let restoreSize = move.original.size != move.applied.size && liveFrame.size == move.applied.size
        let restoreOrigin = move.original.origin != move.applied.origin && liveFrame.origin == move.applied.origin
        let before = CGRect(origin: restoreOrigin ? move.original.origin : liveFrame.origin,
                            size: restoreSize ? move.original.size : liveFrame.size)
        let titleStrip = CGRect(x: before.minX, y: before.minY, width: before.width, height: min(22, before.height))
        let canReach = safeAreas.contains { area in
            let visible = area.intersection(titleStrip)
            return visible.width >= min(80, titleStrip.width) && visible.height == titleStrip.height
        }
        guard canReach else { return }
        if restoreSize { _ = WindowAccessibility.resize(move.window.element, to: before.size) }
        if restoreOrigin, move.window.currentFrame()?.origin == liveFrame.origin {
            _ = WindowAccessibility.move(move.window.element, to: before.origin)
        }
    }


    func run<T>(_ action: @escaping () -> T) async -> T {
        await withCheckedContinuation { continuation in
            queue.async { continuation.resume(returning: action()) }
        }
    }
}
