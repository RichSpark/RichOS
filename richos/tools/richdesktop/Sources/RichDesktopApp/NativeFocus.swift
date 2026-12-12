import AppKit
import ApplicationServices
import OSLog
import RichDesktopCore

/// A saved frame tells us where to put a relaunched window. It isn't
/// guaranteed to exist: working views park without saving a Desktop tile,
/// and an app can remember a parked frame after its tile is gone.
struct CompactRecovery {
    // At launch a sibling can arrive first. For an already running app,
    // consider only windows present on entry, with no usable sibling.
    struct Visit {
        enum Entry {
            case launch
            case activation(Set<CGWindowID>)
        }
        var entry: Entry = .launch
        let process: pid_t
        let date: Date
        var presented = Set<CGWindowID>()

        func includes(_ id: WindowIdentity) -> Bool {
            guard id.process == process, id.launched == date, !presented.contains(id.number) else { return false }
            switch entry {
            case .launch: return true
            case .activation(let initial): return presented.isEmpty && initial.contains(id.number)
            }
        }
    }

    let row: WindowOrderEntry
    let record: DesktopGestures.CompactRecord?
    let cornerDisplay: CGRect?

    func accepts(focused: Bool) -> Bool { record != nil || focused }

    func origin(on display: CGRect, safe: CGRect) -> CGPoint {
        if let record {
            return CGPoint(x: record.frame.minX + display.minX - record.home.frame.minX,
                           y: record.frame.minY + display.minY - record.home.frame.minY)
        }
        return CGPoint(x: safe.minX + floor(max(0, safe.width - row.frame.width) / 2),
                       y: safe.minY + floor(max(0, safe.height - row.frame.height) / 2))
    }

    static func candidates(rows: [WindowOrderEntry], launch: Date, opening: Visit?, displays: [CGRect],
                           records: [DesktopGestures.CompactRecord], compact: Set<WindowIdentity>) -> [Self] {
        rows.compactMap { row in
            let identity = WindowIdentity(process: row.process, launched: launch, number: row.number)
            guard !compact.contains(identity) else { return nil }
            guard NativeFocus.isParkedOnDesktop(row.frame, displays: displays),
                  rows.filter({ $0.frame == row.frame }).count == 1 else { return nil }
            let matches = records.filter { $0.observed == row.frame && $0.identity.launched != launch }
            if matches.count == 1 {
                return Self(row: row, record: matches.first, cornerDisplay: nil)
            }
            // An edge trace by itself is normal. With no unique record, require
            // a first presentation at an actual parking origin, including
            // AppKit's vertical adjustment. The AX match must be focused.
            guard opening?.includes(identity) == true,
                  row.frame.width > FocusLayout.reachableTitleWidth,
                  let screen = displays.first(where: { !$0.intersection(row.frame).isEmpty }),
                  row.frame.intersection(screen).width == 1,
                  NativeFocus.desktopParkingOrigins(for: row.frame.size, displays: displays).contains(where: {
                      $0.x == row.frame.minX && (0...NativeFocus.parkingTitleAllowance).contains($0.y - row.frame.minY)
                  }) else { return nil }
            return Self(row: row, record: nil, cornerDisplay: screen)
        }
    }
}

@MainActor
final class NativeFocus {
    nonisolated static let parkingTitleAllowance: CGFloat = 170

    private let owner = ProcessInfo.processInfo.processIdentifier
    private let placements = NativePlacementQueue()

    // The same live document can have a different member ID in every
    // workspace. Its observed sizes follow the verified element, while
    // each gesture freezes its own copy for preview and release.
    private struct Measurement {
        let element: AXUIElement
        let scale: CGFloat
        var sizes = DockSizing()
    }
    private var measurements: [WindowIdentity: Measurement] = [:]

    func sizing(_ window: NativeWindow, scale: CGFloat) -> DockSizing? {
        guard let value = measurements[window.identity], value.scale == scale,
              CFEqual(value.element, window.element) else { return nil }
        return value.sizes
    }

    func measure(_ window: NativeWindow, scale: CGFloat, actual: CGSize, requested: CGSize? = nil, cell: CGSize? = nil) {
        if sizing(window, scale: scale) == nil {
            measurements[window.identity] = Measurement(element: window.element, scale: scale)
        }
        measurements[window.identity]?.sizes.observe(actual, requested: requested, cell: cell)
    }

    // A missing document may just be minimized or on another Space.
    // On the next Desktop inventory, drop only positively dead elements.
    // Do the AX reads away from input and never infer closure from a timeout.
    func closedDocuments(outside visible: Set<WindowIdentity>, known: [UUID: NativeWindow]) async -> [WindowIdentity: AXUIElement] {
        var unseen = measurements.mapValues(\.element)
        for window in known.values { unseen[window.identity] = window.element }
        for id in visible { unseen[id] = nil }
        guard !unseen.isEmpty else { return [:] }
        let closed = await Task.detached(priority: .utility) { [unseen] in
            unseen.filter { id, element in
                if kill(id.process, 0) != 0 && errno == ESRCH { return true }
                var role: CFTypeRef?
                return AXUIElementCopyAttributeValue(element, kAXRoleAttribute as CFString, &role) == .invalidUIElement
            }
        }.value
        for (id, element) in closed {
            if let current = measurements[id], CFEqual(current.element, element) { measurements[id] = nil }
        }
        return closed
    }

    func forgetSizes(_ window: NativeWindow) {
        measurements[window.identity] = nil
    }

    private let trace = Logger(subsystem: "app.richos.richdesktop", category: "placement")
    private(set) var members: [NativeWindow] = []
    func showMember(_ window: NativeWindow, visible: Bool) {
        members.removeAll { $0.identity == window.identity }
        if visible { members.append(window) }
    }
    private var parentOrder: NativeOrder?
    var trackingCommand: () -> Bool = { false }
    var orderIssue: (() -> Void)?
    var frameIssue: (() -> Void)?

    private var foreground: pid_t? {
        guard let pid = NSWorkspace.shared.frontmostApplication?.processIdentifier, pid != owner else { return nil }
        return pid
    }
    var ungroupedFrontWindows: Set<WindowIdentity> = []

    func selectionChanged(leavingContext: Bool = false) {
        placements.invalidate(leavingContext: leavingContext)
        members.removeAll()
        ungroupedFrontWindows = []
    }

    func finishPendingPlacement() async {
        await placements.finishPendingPlacement()
    }

    func recordWorkingMove(_ window: NativeWindow, from previous: CGRect, to frame: CGRect) {
        placements.recordWorkingMove(window, from: previous, to: frame)
    }

    struct VisitResult {
        var live: [WindowPlacement] = []
        var links = DockArrangement()
        var incompleteRepair = false
        var separatedForFit = false
        var sweepLimit: DockPlacement.Refusal?
        var sizes: [UUID: DockSizing] = [:]
    }

    func apply(_ desired: [WindowPlacement], windows: [UUID: NativeWindow], resize: Set<UUID> = [],
               working: WorkingLayout? = nil, keeping parents: Set<WindowIdentity> = [],
               recent: [NativeWindow] = [], sweepPresses: UInt32? = nil,
               compactOrigins: [UUID: CGRect] = [:]) async -> VisitResult {
        let generation = placements.currentGeneration
        if parentOrder == nil, let first = desired.first,
           let display = safeAreas().first(where: { $0.intersects(first.frame) }) {
            let active = foreground
            let captured = await placements.run { NativeOrder.capture(on: display, foreground: active, recent: recent) }
            guard !Task.isCancelled, placements.currentGeneration == generation else { return VisitResult() }
            parentOrder = captured
        }
        var sizes: [UUID: DockSizing] = [:]
        if let scale = working?.layout.scale {
            for item in desired {
                guard let window = windows[item.windowID] else { continue }
                var facts = sizing(window, scale: scale) ?? DockSizing()
                facts.observe(window.frame.size)
                sizes[item.windowID] = facts
            }
        }
        // On macOS 14 the companion must be active to yield activation.
        // Start that first hop after capturing the parent, while the worker
        // resizes. The destination app still waits for verified placement.
        if #available(macOS 14, *), let sweepPresses, sweepPresses == Self.presses,
           let primary = working?.layout.primary, let key = windows[primary],
           desired.contains(where: { $0.windowID == primary }),
           !key.application.isActive, !NSApp.isActive, !Task.isCancelled,
           placements.currentGeneration == generation {
            NSApp.activate()
        }
        let accepted = await placements.apply(desired, windows: windows, resize: resize, safeAreas: safeAreas(),
                                              generation: generation, working: working, sizes: sizes, keeping: parents,
                                              compactOrigins: compactOrigins)
        guard !Task.isCancelled, placements.currentGeneration == generation else { return VisitResult() }
        if let scale = working?.layout.scale {
            for (id, facts) in accepted.sizes {
                guard let window = windows[id] else { continue }
                measurements[window.identity] = Measurement(element: window.element, scale: scale, sizes: facts)
            }
        }
        if accepted.incompleteRepair { frameIssue?() }
        members = accepted.live.compactMap { windows[$0.windowID] }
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
        if let frames = result.accepted, generation != placements.currentGeneration || !request.permit.active
            || !request.matchesNativeFrames(frames) {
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

    nonisolated static func desktopParkingOrigins(for size: CGSize, displays: [CGRect]) -> [CGPoint] {
        guard let left = displays.map(\.minX).min(), let right = displays.map(\.maxX).max() else { return [] }
        // Start at the left edge so extending the desktop to the right does
        // not expose parked windows while WindowServer configures the display.
        let leftCorners = displays.filter { $0.minX == left }
            .map { CGPoint(x: left - size.width + 1, y: $0.maxY - 1) }
        let rightCorners = displays.filter { $0.maxX == right }
            .map { CGPoint(x: right - 1, y: $0.maxY - 1) }
        return (leftCorners + rightCorners).filter { point in
            // Allow for the title bar being kept within reach at the bottom.
            let footprint = CGRect(x: point.x, y: point.y - parkingTitleAllowance,
                                   width: size.width, height: size.height + parkingTitleAllowance)
            return isParkedOnDesktop(footprint, displays: displays)
        }
    }

    nonisolated static func isParkedOnDesktop(_ frame: CGRect, displays: [CGRect]) -> Bool {
        guard let left = displays.map(\.minX).min(), let right = displays.map(\.maxX).max() else { return false }
        let visible = displays.map { frame.intersection($0) }.filter { !$0.isEmpty }
        guard let strip = visible.first else { return true }
        return visible.count == 1 && strip.width <= 1 && (strip.minX == left || strip.maxX == right)
    }

    /// A parked app can resize or shift along the edge without reopening.
    /// Keep the same exposed strip on this display and no other display.
    nonisolated static func remainsParked(_ frame: CGRect, from recorded: CGRect, on display: CGRect,
                                          displays: [CGRect]) -> Bool {
        let prior = recorded.intersection(display)
        let current = frame.intersection(display)
        return !prior.isEmpty && !current.isEmpty && prior.width == 1 && current.width == 1 &&
            current.minX == prior.minX && isParkedOnDesktop(frame, displays: displays)
    }

    enum DesktopParkingResult {
        case parked(CGRect)
        case unchanged
        case unverified
    }

    func parkDesktopWindow(_ window: NativeWindow, from original: CGRect, at point: CGPoint,
                           displays: [CGRect]) async -> DesktopParkingResult {
        let generation = placements.currentGeneration
        return await placements.run {
            guard self.placements.currentGeneration == generation, AXIsProcessTrusted(),
                  let row = WindowAccessibility.row(window.identity.number), window.isCurrent(in: [row]),
                  row.frame == original, WindowAccessibility.eligibleFrame(window.element) == original else {
                return .unchanged
            }
            _ = WindowAccessibility.move(window.element, to: point)
            if let parked = self.waitForDesktopWindow(window, matching: { frame in
                frame.size == original.size && abs(frame.minX - point.x) < 0.5 &&
                    Self.isParkedOnDesktop(frame, displays: displays)
            }) { return .parked(parked) }
            // An AX timeout can follow a completed write. Compare both native
            // reports before attempting to move a window back.
            guard let after = self.waitForDesktopWindow(window, matching: { $0.size == original.size }) else {
                return .unverified
            }
            if after == original { return .unchanged }
            guard abs(after.minX - point.x) <= 40 ||
                displays.contains(where: { abs(after.minX - ($0.minX - after.width + 40)) < 0.5 })
            else { return .unverified }
            _ = WindowAccessibility.move(window.element, to: original.origin)
            return self.waitForDesktopWindow(window, matching: { $0 == original }) == nil ? .unverified : .unchanged
        }
    }

    private nonisolated func waitForDesktopWindow(_ window: NativeWindow, matching: (CGRect) -> Bool) -> CGRect? {
        let deadline = ProcessInfo.processInfo.systemUptime + 0.25
        repeat {
            if let row = WindowAccessibility.row(window.identity.number), window.isCurrent(in: [row]),
               matching(row.frame), WindowAccessibility.frame(window.element) == row.frame { return row.frame }
            Thread.sleep(forTimeInterval: 0.01)
        } while ProcessInfo.processInfo.systemUptime < deadline
        return nil
    }

    func fixedDesktopWindow(_ window: NativeWindow) async -> Bool {
        await placements.run {
            var settable = DarwinBoolean(false)
            return AXUIElementIsAttributeSettable(window.element, kAXSizeAttribute as CFString, &settable) == .success &&
                !settable.boolValue
        }
    }

    // Only compare the press count during a handoff. There is no global
    // click listener, content capture or synthesized input.
    nonisolated static var presses: UInt32 {
        CGEventSource.counterForEventType(.combinedSessionState, eventType: .leftMouseDown)
    }

    func reassert(on panel: NSPanel, display: CGRect, keeping key: NativeWindow?,
                  since presses: UInt32? = nil) async -> Bool {
        let generation = placements.currentGeneration
        let ids = Set(members.map { $0.identity.number })
        guard !ids.isEmpty else { return true }
        // Finish keyboard transfer and any required raises behind the same
        // canvas the user is already watching. Once a document is exposed
        // its first click must never race another handoff or panel raise.
        if let presses, let key {
            panel.level = NSWindow.Level(rawValue: NSWindow.Level.normal.rawValue + 1)
            _ = await activate(key, since: presses)
            guard !Task.isCancelled, placements.currentGeneration == generation else { return false }
        }
        let foreign = WindowAccessibility.order().filter { $0.process != owner && $0.frame.intersects(display) }
        guard members.allSatisfy({ $0.isCurrent(in: foreign) }) else {
            panel.level = .normal
            return false
        }
        let selected = key ?? members.first
        let ordered = members.reversed().filter { $0.identity != selected?.identity } + [selected].compactMap { $0 }
        let wanted = ordered.reversed().map(\.identity.number)
        if foreign.prefix(wanted.count).map(\.number) != wanted, presses == nil || Self.presses == presses {
            await placements.raise(ordered, generation: generation, since: presses)
        }
        guard !Task.isCancelled, placements.currentGeneration == generation else { return false }
        panel.level = .normal
        placeBackdrop(panel, display: display)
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

    func placeBackdrop(_ panel: NSPanel, display: CGRect) {
        let visible = Set(members.map { $0.identity.number }).union(ungroupedFrontWindows.map(\.number))
        // Cover the first unrelated window. Ordering below the last document
        // can send the canvas behind unrelated apps on the same display.
        let first = WindowAccessibility.order().first {
            $0.process != owner && $0.frame.intersects(display) && !visible.contains($0.number)
        }
        if let first {
            panel.order(.above, relativeTo: Int(first.number))
        } else {
            panel.orderBack(nil)
        }
    }

    func isOrdered(on panel: NSPanel, display: CGRect) -> Bool {
        let ids = Set(members.map { $0.identity.number })
        let allowed = Set(ungroupedFrontWindows.map(\.number))
        let ordered = WindowAccessibility.order()
        guard let backdrop = ordered.firstIndex(where: { $0.process == owner && Int($0.number) == panel.windowNumber }) else { return false }
        let above = ordered[..<backdrop].filter { $0.process != owner && $0.frame.intersects(display) }
        return Set(above.map(\.number)).subtracting(allowed) == ids
    }

    func hasKeyboard(_ window: NativeWindow) async -> Bool {
        guard window.application.isActive else { return false }
        return await placements.run {
            window.isCurrent(in: WindowAccessibility.order()) && NativeOrder.focused(window)
        }
    }

    func activate(_ window: NativeWindow, since presses: UInt32? = nil) async -> Bool {
        let generation = placements.currentGeneration
        if await hasKeyboard(window) { return true }
        guard !Task.isCancelled, placements.currentGeneration == generation,
              presses == nil || presses == Self.presses,
              window.isCurrent(in: WindowAccessibility.order()) else { return false }
        let activated: Bool
        if #available(macOS 14, *) {
            if !NSApp.isActive { NSApp.activate() }
            guard await observe(promptly: true, { NSApp.isActive }) else { return false }
            guard presses == nil || presses == Self.presses else { return false }
            NSApp.yieldActivation(to: window.application)
            activated = window.application.activate(from: NSRunningApplication.current, options: [])
        } else {
            activated = window.application.activate(options: [.activateIgnoringOtherApps])
        }
        guard activated, await observe(promptly: true, { window.application.isActive }), !Task.isCancelled else { return false }
        guard placements.currentGeneration == generation else { return false }
        if await hasKeyboard(window) { return true }
        await placements.raise([window], generation: generation, since: presses)
        guard !Task.isCancelled, placements.currentGeneration == generation else { return false }
        return await hasKeyboard(window)
    }

    func exit() async {
        members.removeAll()
        let generation = placements.currentGeneration
        let restored = await placements.restore(safeAreas: safeAreas(), generation: generation)
        if !restored, generation == placements.currentGeneration { frameIssue?() }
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
        if WindowAccessibility.stageManagerEnabled {
            guard members.count == 1, stack.contains(where: {
                $0.identity == key.identity && CFEqual($0.element, key.element)
            }), generation == placements.currentGeneration else { return false }
            return await activate(key)
        }
        let ids = Set(members.map(\.identity))
        guard let depth = DockOrder.raiseDepth(members.map(\.identity), in: stack.map(\.identity)),
              generation == placements.currentGeneration else { return false }
        // Keep the original member elements. Never substitute a newly
        // discovered document for one of the windows the user requested.
        let ordered = members + stack.prefix(depth).filter { !ids.contains($0.identity) }
        let target = NativeOrder(display: display, parent: ordered, key: key, visited: ids)
        return await restoreOrder(target, generation: generation, explicit: true) == .complete
    }

    /// Activating an app dismisses a status menu, dropping the user's next
    /// command. Wait for normal event delivery, then recheck the visit.
    private func finishMenuTracking() async {
        guard trackingCommand() else { return }
        await withCheckedContinuation { continuation in
            RunLoop.main.perform(inModes: [.default]) { continuation.resume() }
        }
    }

    private func restoreOrder(_ original: NativeOrder, generation: Int, explicit: Bool = false) async -> DesktopTiming.Outcome {
        let active = foreground
        let presses = Self.presses
        if await placements.run({ original.verified() }) { return .complete }
        guard !WindowAccessibility.stageManagerEnabled,
              let plan = await placements.run({ original.repairPlan(foreground: explicit ? nil : active) }),
              placements.currentGeneration == generation, !Task.isCancelled, foreground == active,
              Self.presses == presses else { return .issues }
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
        await finishMenuTracking()
        guard placements.currentGeneration == generation, !Task.isCancelled, foreground == active,
              Self.presses == presses else { return .interrupted }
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
        // AppKit can report a key panel while the previous document is
        // still in front. A raise then lands behind that document. Wait for
        // the actual ordering boundary before moving any passive window.
        guard await observe({
            guard NSApp.isActive, panel.isKeyWindow else { return false }
            let front = WindowAccessibility.order().first { $0.frame.intersects(original.display) }
            return front?.number == CGWindowID(panel.windowNumber)
        }), placements.currentGeneration == generation, !Task.isCancelled else {
            trace.notice("Order return could not establish temporary keyboard ownership")
            return .issues
        }
        let queue = placements
        await queue.run { original.reorder(from: start, raising: windows) {
            queue.currentGeneration == generation && NativeFocus.presses == presses && !WindowAccessibility.stageManagerEnabled
        } }
        await finishMenuTracking()
        guard NSApp.isActive, placements.currentGeneration == generation, !Task.isCancelled,
              Self.presses == presses else { return .issues }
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
        // Activating the intended document can itself finish the return.
        // Intermediate checks govern permission for the next raise. Only
        // the verified final stack and keyboard owner decide the result.
        if !verified { trace.notice("Order return could not verify the final stack and keyboard destination") }
        return verified ? .complete : .issues
    }

    private func safeAreas() -> [CGRect] {
        NSScreen.screens.compactMap(DisplayCoordinates.init(screen:)).map(\.nativeSafeFrame)
    }

    private func observe(timeout: Duration = .milliseconds(350), promptly: Bool = false,
                         _ condition: () -> Bool) async -> Bool {
        let deadline = ContinuousClock.now + timeout
        // Activation often completes on the next main-loop turn. Check the
        // local active flag promptly, then back off for slower applications.
        var interval: Duration = .milliseconds(promptly ? 2 : 20)
        while !Task.isCancelled && ContinuousClock.now < deadline {
            if condition() { return true }
            try? await Task.sleep(for: interval)
            interval = min(interval * 2, .milliseconds(20))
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

    // Only one request can be writing on this queue. A normal navigation
    // may still repair its last verified fields. A display or Space change
    // also withdraws permission to repair in the old coordinate system.
    private var writing: DockWritePermit?

    func invalidate(leavingContext: Bool) {
        gate.withLock {
            generation += 1
            if leavingContext { writing?.leaveContext() }
        }
    }

    private func placeVerified(_ request: DockPlacement, generation expected: Int) -> DockPlacement.Result {
        gate.withLock {
            writing = request.permit
            if generation != expected { request.permit.leaveContext() }
        }
        defer { gate.withLock { writing = nil } }
        return request.apply { self.currentGeneration == expected }
    }

    func finishPendingPlacement() async { await run {} }

    func apply(_ desired: [WindowPlacement], windows: [UUID: NativeWindow], resize: Set<UUID>,
               safeAreas: [CGRect], generation: Int, working: WorkingLayout?,
               sizes: [UUID: DockSizing], keeping parents: Set<WindowIdentity>,
               compactOrigins: [UUID: CGRect]) async -> NativeFocus.VisitResult {
        await run {
            guard self.currentGeneration == generation else { return .init() }
            let selected = Set(desired.compactMap { windows[$0.windowID]?.identity })
            var result = NativeFocus.VisitResult(sizes: sizes)
            result.incompleteRepair = !self.restore(keeping: selected.union(parents), safeAreas: safeAreas, generation: generation)
            guard let working else {
                for item in desired {
                    guard self.currentGeneration == generation else { break }
                    guard let window = windows[item.windowID], let actual = self.place(window, at: item.frame,
                        resize: resize.contains(item.windowID), safeAreas: safeAreas, generation: generation) else { continue }
                    result.live.append(WindowPlacement(windowID: item.windowID, frame: actual))
                }
                return result
            }

            // Normally verify one independent piece at a time. A smaller
            // display can require reflow across pieces as apps reveal limits.
            let links = working.layout.arrangement
            let scale = working.layout.scale
            let targets = Dictionary(uniqueKeysWithValues: desired.map { ($0.windowID, $0.frame) })
            var placed: [UUID: CGRect] = [:]

            func piece(_ id: UUID) -> Set<UUID> {
                guard let key = links.group(of: id), let group = links.groups[key] else { return [id] }
                return Set(group.tree.members)
            }

            // Use the same verified transaction for a single piece and a
            // whole display. Only the scope of a permitted correction differs.
            func place(_ ids: Set<UUID>, together: Bool) -> DockPlacement.Result? {
                let participants = windows.filter { ids.contains($0.key) }
                // Verify the actual parked frame before writing. Repair
                // and Step Out must use the reachable pre-compaction frame.
                let current = participants.mapValues(\.frame)
                let original = compactOrigins.isEmpty ? current : compactOrigins.filter { ids.contains($0.key) }
                let released = compactOrigins.isEmpty ? [:] : current
                let frames = targets.filter { ids.contains($0.key) }
                guard original.keys == frames.keys, frames.count == ids.count,
                      let safe = safeAreas.first(where: { area in frames.values.allSatisfy { area.contains($0) } })
                else { return nil }
                var request = DockPlacement(windows: participants, released: released, original: original,
                                            desired: frames, safe: safe, tolerance: 1 / scale, permit: DockWritePermit())
                request.sizes = result.sizes
                request.allowsRedraw = true
                request.groups = links.groups.values.filter { ids.isSuperset(of: $0.tree.members) }
                request.correction = { answers in
                    guard let refusal = answers.last,
                          let limits = WorkingLayout.measuredLimits(answers.map { ($0.id, $0.requested, $0.observed) })
                    else { return nil }
                    return together ? working.refitting(original, limits: limits)
                             : working.correctingSizeRefusal(refusal.id, observed: refusal.observed,
                                                            original: original, limits: limits)
                }
                let answer = self.placeVerified(request, generation: generation)
                result.sizes = answer.sizes
                if !answer.unrestored.isEmpty { result.incompleteRepair = true }
                guard let accepted = answer.accepted else { return answer }
                for (id, frame) in accepted {
                    guard let window = participants[id], let before = original[id] else { continue }
                    self.remember(window, before: before, after: frame)
                    placed[id] = frame
                }
                let actual = answer.adjusted?.after ?? links
                for (key, group) in actual.groups where ids.isSuperset(of: group.tree.members) {
                    result.links.groups[key] = group
                    result.links.filledFrom[key] = actual.filledFrom[key]
                    for id in group.tree.members { result.links.looseSizes[id] = actual.looseSizes[id] }
                }
                if together { result.separatedForFit = actual.groups.count < links.groups.count }
                return answer
            }

            var remaining = Set(targets.keys)
            if working.scaledDown || working.placesSweepTogether {
                guard let answer = place(remaining, together: true) else { return result }
                if working.placesSweepTogether, answer.accepted != nil { result.sweepLimit = answer.refusal }
                // Only a known size refusal and complete repair allow us to
                // continue with the independent pieces that did not refuse.
                remaining.removeAll()
                if answer.accepted == nil, !result.incompleteRepair, let failed = answer.refusal?.id {
                    remaining = Set(targets.keys).subtracting(piece(failed))
                }
            }
            for item in desired where remaining.contains(item.windowID) {
                guard self.currentGeneration == generation else { break }
                let ids = piece(item.windowID)
                remaining.subtract(ids)
                _ = place(ids, together: false)
            }
            result.live = desired.compactMap { item in
                placed[item.windowID].map { WindowPlacement(windowID: item.windowID, frame: $0) }
            }
            return result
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

    func recordWorkingMove(_ window: NativeWindow, from previous: CGRect, to frame: CGRect) {
        queue.async {
            if let move = self.moves[window.identity] {
                guard CFEqual(move.window.element, window.element), move.applied == previous else { return }
            }
            guard window.isCurrent(in: WindowAccessibility.order()), window.currentFrame() == frame else { return }
            self.remember(window, before: previous, after: frame)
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
        await run { self.placeVerified(request, generation: generation) }
    }

    func raise(_ windows: [NativeWindow], generation: Int, since presses: UInt32? = nil) async {
        await run {
            let visible = WindowAccessibility.order()
            for window in windows {
                guard self.currentGeneration == generation else { break }
                if let presses, NativeFocus.presses != presses { break }
                if window.isCurrent(in: visible) { window.raise() }
            }
        }
    }

    func restore(safeAreas: [CGRect], generation: Int) async -> Bool {
        await run { self.restore(keeping: [], safeAreas: safeAreas, generation: generation) }
    }

    /// Use the same identity check, readback and bounded repair as a live
    /// edit. Never adopt an unrelated move between the size and position.
    private func position(_ window: NativeWindow, from original: CGRect, to frame: CGRect,
                          safe: CGRect, generation: Int, returning: Bool = false) -> CGRect? {
        guard currentGeneration == generation, window.isCurrent(in: WindowAccessibility.order()) else { return nil }
        if original == frame { return window.currentFrame() == original ? original : nil }
        let id = UUID()
        var request = DockPlacement(windows: [id: window], released: [:], original: [id: original], desired: [id: frame],
                                    safe: safe, tolerance: 0.5, permit: DockWritePermit())
        request.allowsRedraw = true
        request.returning = returning
        return placeVerified(request, generation: generation).accepted?[id]
    }

    private func place(_ window: NativeWindow, at frame: CGRect, resize: Bool, safeAreas: [CGRect], generation: Int) -> CGRect? {
        guard let original = window.currentFrame(), resize || original.size == frame.size,
              let safe = safeAreas.first(where: { $0.contains(frame) }) ??
                safeAreas.first(where: { original.size == frame.size && $0.intersects(frame) }),
              let actual = position(window, from: original, to: frame, safe: safe, generation: generation) else { return nil }
        if actual != original { remember(window, before: original, after: actual) }
        return actual
    }

    private func restore(keeping selected: Set<WindowIdentity>, safeAreas: [CGRect], generation: Int) -> Bool {
        let trace = Logger(subsystem: "app.richos.richdesktop", category: "placement")
        var complete = true
        for identity in Array(moves.keys) where !selected.contains(identity) {
            guard currentGeneration == generation else { return false }
            guard let move = moves[identity], move.window.isCurrent(in: WindowAccessibility.order()),
                  let live = NativeOrder.confirmedFrame(move.window) else {
                trace.notice("Return could not verify a retained window")
                moves[identity] = nil
                complete = false
                continue
            }
            let before = CGRect(origin: live.origin == move.applied.origin ? move.original.origin : live.origin,
                                size: live.size == move.applied.size ? move.original.size : live.size)
            if live != move.applied { trace.info("Return preserved independently changed native geometry") }
            let safe = safeAreas.first { FocusLayout.hasReachableTitle(in: before, area: $0, occupied: []) }
            guard let safe, let actual = position(move.window, from: live, to: before, safe: safe, generation: generation, returning: true) else {
                trace.notice("Return could not place a retained window")
                if currentGeneration == generation { moves[identity] = nil }
                complete = false
                continue
            }
            moves[identity] = nil
            if actual != before { complete = false }
        }
        return complete
    }

    func run<T>(_ action: @escaping () -> T) async -> T {
        await withCheckedContinuation { continuation in
            queue.async { continuation.resume(returning: action()) }
        }
    }
}
