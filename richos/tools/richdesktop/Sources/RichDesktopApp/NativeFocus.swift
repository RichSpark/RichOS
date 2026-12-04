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
        let accepted = await placements.apply(desired, windows: windows, resize: resize, safeAreas: safeAreas(),
                                              generation: generation)
        guard !Task.isCancelled, placements.currentGeneration == generation else { return [] }
        members = accepted.compactMap { windows[$0.windowID] }
        return accepted
    }

    func placeDock(_ request: DockPlacement) async -> DockPlacement.Result {
        await placements.dock(request, generation: placements.currentGeneration)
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
        await placements.restore(safeAreas: safeAreas(), generation: placements.currentGeneration)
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
            let prior = moves[window.identity]
            let oldOrigin = prior?.applied.origin == original.origin ? prior?.original.origin ?? original.origin : original.origin
            let oldSize = prior?.applied.size == original.size ? prior?.original.size ?? original.size : original.size
            moves[window.identity] = Move(window: window, original: CGRect(origin: oldOrigin, size: oldSize), applied: actual)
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

    private func run<T>(_ action: @escaping () -> T) async -> T {
        await withCheckedContinuation { continuation in
            queue.async { continuation.resume(returning: action()) }
        }
    }
}
