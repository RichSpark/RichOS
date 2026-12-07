import AppKit
import OSLog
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
        let unavailableAtPress: String?
        var motion = DockMotion()
        var pull: DockPull
        var windows: [UUID: NativeWindow] = [:]
        var drop: DockDrop?
        var last: DockInput.Pointer
        var target: UUID?
        var offers: [DockOffer] = []
        var selected: DockOffer?
        var pointedPad: DockOffer?
        var enteredPadAt: TimeInterval?
        var engaged = false
        var yielded = false
        var unavailable = false
        var resizing = false
        var resizeOnly = false
        var resizeChange: DockChange?
        var timer: Timer?
        var message = ""
        var reportedLoss = false
        var reportedLowerHit = false
        var exposedOrder: [CGRect] = []
        var paintQueued = false
        var resolving = false
        var attempts = 0
        var rejected = false
        var nextLookup: TimeInterval = 0
        var observed: [CGRect] = []
        var lookupIssue = "pending"
        var border = false
        var magnet = WindowMagnet()
        var magnetDisplay: DisplayCoordinates?
        var snapped: CGRect?
        var drewMagnet = false

        func unchangedWindow(_ row: WindowOrderEntry) -> UUID? {
            windows.first {
                $0.value.identity.number == row.number && $0.value.identity.process == row.process && $0.value.frame == row.frame
            }?.key
        }

        init(_ event: DockInput.Pointer, _ row: WindowOrderEntry, _ display: DisplayCoordinates,
             _ scale: CGFloat, linked: Bool, unavailableAtPress: String?) {
            self.display = display
            self.scale = scale
            self.row = row
            observed = [row.frame]
            start = event.point
            last = event
            pull = DockPull(at: event.point, linked: linked)
            self.unavailableAtPress = unavailableAtPress
        }

        var names: [UUID: String] = [:]
        var icons: [UUID: NSImage] = [:]
    }

    private struct GripEdit {
        let target: DockGrips.Target
        let display: DisplayCoordinates
        let scale: CGFloat
        let start: CGPoint
        let drop: DockDrop
        let seams: [DockLayout.Seam]
        var seam: DockLayout.Seam?
        var change: DockChange?
        var moved = false
        var canceled = false
        var magnet = WindowMagnet()
    }

    private let trace = Logger(subsystem: "app.richos.richdesktop", category: "placement")
    private let grips = DockGrips()
    private var grip: GripEdit?
    private var command: Command?
    private let input = DockInput()
    private let outline = DockOutline()
    private let undoOutline = DockOutline()
    private let native: NativeFocus
    private var press: Press?
    private var pending: DockPlacement?
    private var placementTask: Task<Void, Never>?
    private var fillOrders: [UUID: NativeOrder] = [:]
    private var permit: DockWritePermit? { pending?.permit }
    private var ids: [WindowIdentity: UUID] = [:]
    private var windows: [UUID: NativeWindow] = [:]
    private var layout = DockArrangement()
    private var history = DockHistory()
    private var madeLayoutChange = false
    private let borrowed: Bool
    private var resting: RestingDesktop
    var edited: (DockChange, DockChange?) -> DockChange.CanvasEdit? = { _, _ in nil }
    var joinHint: (DockChange.Join) -> String? = { _ in nil }
    var undoCanvas: (DockChange.CanvasEdit) -> Bool = { _ in false }
    var canvasMatches: (Workspace) -> Bool = { _ in false }

    var canvasPicture: () -> (DisplayCoordinates, CGFloat, [UUID: CGRect])? = { nil }

    func recordArrange(from before: Workspace, to after: Workspace, picture: [UUID: CGRect], name: String = "Arrange") {
        var entry = DockChange(name: name, before: layout, after: layout, original: picture, result: [:])
        entry.canvas = .init(before: before, after: after)
        history.record(entry)
        madeLayoutChange = true
        changed()
    }
    var arrangement: DockArrangement { layout }
    var showsUndo: Bool { madeLayoutChange || !layout.groups.isEmpty }
    var busy: Bool { press != nil || grip != nil || pending != nil }
    private var suspended = Set<UUID>()
    private var needsExactCheck = Set<UUID>()
    private var checkingResting = false
    private var nextCheck: TimeInterval = 0
    private var activity = 0
    private var reportedSkip = false
    private(set) var reportedWriteFailure = false
    private var enabled = false
    var notice: (String) -> Void = { _ in }
    var clearNotice: () -> Void = {}
    var changed: () -> Void = {}
    var showMagnet: ([WindowMagnet.Snap], CGRect, DisplayCoordinates) -> Void = { _, _, _ in }
    var isCompactTarget: (CGWindowID) -> Bool = { _ in false }
    var allowsPointerPress: () -> Bool = { true }

    init(native: NativeFocus, borrowed: Bool = false) {
        self.native = native
        self.borrowed = borrowed
        resting = borrowed ? RestingDesktop() : RestingDesktop.read(Self.restingFile)
        // Reserve stable member IDs even on quiet launch. A key alone
        // never establishes a link. The complete receipt must match below.
        for group in resting.groups.values {
            for (id, owner) in group.owners { ids[owner.identity] = id }
        }
        input.windowAtPress = { [weak self] point in self?.hit(point) }
        input.pointer = { [weak self] in self?.receive($0) }
        input.cancel = { [weak self] in self?.cancel(at: $0) }
        input.lost = { [weak self] in
            guard let self else { return }
            if self.press?.engaged == true { self.explainInterruption("Gesture input was interrupted") }
            self.abort()
        }
        grips.action = { [weak self] target, event in self?.handle(target, event) }
        grips.fill = { [weak self] id in self?.fillFromHandle(id) }
        grips.members = { [weak self] target in
            guard let self, let group = layout.groups[target.group] else { return "" }
            let tree = target.seam.flatMap { group.plan()?.nodes[$0.path]?.tree } ?? group.tree
            return tree.members.compactMap { self.windows[$0]?.displayName }.joined(separator: ", ")
        }
        grips.keyboard = { [weak self] target, event in
            guard let self, let member = self.layout.groups[target.group]?.tree.members.first else { return }
            self.showCommand(target.seam == nil ? .move : .divide, member: member, seam: target.seam?.path,
                             firstStep: event.flatMap(DockCommandPanel.adjustment))
        }
        grips.cancel = { [weak self] in
            self?.grip?.canceled = true
            self?.outline.clear()
        }
    }

    func enable(_ value: Bool) {
        if !value || !AXIsProcessTrusted() {
            if enabled {
                abort()
                input.stop()
                suspended.formUnion(resting.groups.keys)
                needsExactCheck = suspended
                nextCheck = 0
            }
            enabled = false
            return
        }
        if !enabled {
            outline.prepare(CGMainDisplayID())
            // Opening the system hit-test connection on the first moving
            // title can take most of a short drag. Pay that cost once while
            // idle. Never keep an element or infer intent from this query.
            Task.detached(priority: .utility) {
                let root = AXUIElementCreateSystemWide()
                AXUIElementSetMessagingTimeout(root, 0.08)
                var ignored: AXUIElement?
                _ = AXUIElementCopyElementAtPosition(root, 0, 0, &ignored)
            }
        }
        enabled = true
        checkResting()
        refreshGrips()
        input.start()
    }

    func leaveContext() {
        permit?.leaveContext()
        abort()
    }

    /// Assign the same IDs to a miniature and its real windows. A stale
    /// WindowServer number must never transfer a selection to a replacement.
    func desktopMembers(_ stack: [NativeWindow], on coordinates: DisplayCoordinates) -> (windows: [UUID: NativeWindow], links: DockArrangement) {
        var live: [UUID: NativeWindow] = [:]
        for window in stack {
            let key = window.identity
            if let id = ids[key], let old = windows[id], !CFEqual(old.element, window.element) { continue }
            let id = ids[key] ?? UUID()
            ids[key] = id
            windows[id] = window
            live[id] = window
        }
        guard let display = RestingDesktop.Display(coordinates: coordinates) else { return (live, .init()) }
        return (live, resting.confirmed(on: display, owners: live.mapValues { $0.identity.attachment },
                                        frames: live.mapValues(\.frame), active: layout))
    }

    func linkedNumbers(containing row: WindowOrderEntry) -> Set<CGWindowID> {
        guard let member = windows.first(where: { $0.value.identity.process == row.process &&
                                                   $0.value.identity.number == row.number }),
              let id = layout.group(of: member.key), let group = layout.groups[id] else { return [] }
        return Set(group.tree.members.compactMap { windows[$0]?.identity.number })
    }

    var linkedWindowNumbers: Set<CGWindowID> {
        Set(layout.groups.values.flatMap { group in
            group.tree.members.compactMap { windows[$0]?.identity.number }
        })
    }

    func finishPlacement() async { await placementTask?.value }

    /// A visit can only link windows it actually placed. Keep the same
    /// gesture engine and checks, with a private in-memory return record.
    func attach(_ live: [UUID: NativeWindow], frames: [UUID: CGRect], links: DockArrangement, scale: CGFloat) {
        guard borrowed, pending == nil else { return }
        windows = live.filter { frames[$0.key] != nil }
        ids = Dictionary(uniqueKeysWithValues: windows.map { ($0.value.identity, $0.key) })
        layout = links
        for (id, group) in links.groups where !group.matches(frames, scale: scale) {
            layout.groups[id] = nil
            layout.filledFrom[id] = nil
            for member in group.tree.members { layout.looseSizes[member] = nil }
        }
        resting = RestingDesktop()
        suspended.removeAll()
        needsExactCheck.removeAll()
        remember(DockArrangement(), observed: frames)
    }

    private func current(_ display: DisplayCoordinates, scale: CGFloat) -> Bool {
        AXIsProcessTrusted() && NSScreen.screens.contains {
            $0.backingScaleFactor == scale && DisplayCoordinates(screen: $0) == display
        }
    }

    func abort() {
        activity += 1
        undoOutline.clear()
        closeCommand()
        permit?.cancel()
        grip = nil
        grips.hide()
        finish()
    }

    private func finish() {
        if let p = press, p.drewMagnet { showMagnet([], .zero, p.display) }
        press?.timer?.invalidate()
        press = nil
        input.clearMagnet()
        input.finish()
        outline.clear()
    }

    private func receive(_ event: DockInput.Pointer) {
        guard enabled, grip == nil else { return }
        if event.type == .leftMouseDown {
            guard allowsPointerPress() else { return }
            undoOutline.clear()
            if let command {
                guard let row = event.pressedWindow, row.process != getpid(), !command.revealing else { return }
                closeCommand()
            }
            activity += 1
            finish()
            guard let row = event.pressedWindow, row.process != getpid() else { return }
            if let pending {
                // Only a new claim on a participant can supersede this edit.
                // A click in a separate document must leave the placement alone.
                if let identity = pending.original.keys.lazy.compactMap({ pending.windows[$0]?.identity })
                    .first(where: { $0.number == row.number && $0.process == row.process }) {
                    pending.permit.claim(identity)
                }
                return
            }
            let membership = ids.first { $0.key.number == row.number && $0.key.process == row.process }
                .flatMap { layout.group(of: $0.value) }
            let linked = membership != nil
            let title = event.point.y - row.frame.minY < 42 && event.point.y - row.frame.minY >= 3
            let border = linked && !row.frame.insetBy(dx: 6, dy: 6).contains(event.point)
            guard !event.modified, event.clicks == 1,
                  title || border,
                  let screen = NSScreen.screens.first(where: { DisplayCoordinates(screen: $0)?.nativeFrame.contains(event.point) == true }),
                  let display = DisplayCoordinates(screen: screen) else { return }
            let p = Press(event, row, display, screen.backingScaleFactor, linked: linked,
                          unavailableAtPress: event.secureAtPress ? "Secure input is active" : input.unavailableReason)
            press = p
            // A native outer resize already has verified participants. A
            // second hit test at the original point can miss a moving border.
            // Require the exposed window number and the whole starting layout,
            // then revalidate the exact AX elements before any placement.
            if border && !title, let membership, let group = layout.groups[membership] {
                let stack = WindowAccessibility.order()
                var actual: [UUID: CGRect] = [:]
                let members = group.tree.members.compactMap { id -> NativeWindow? in
                    guard let window = windows[id], window.isCurrent(in: stack),
                          let frame = stack.first(where: { $0.number == window.identity.number })?.frame else { return nil }
                    actual[id] = frame
                    return NativeWindow(identity: window.identity, application: window.application, element: window.element,
                                        title: window.title, document: window.document, frame: frame)
                }
                guard group.matches(actual, scale: p.scale) else { finish(); return }
                p.resizeOnly = true
                track(p)
                prepare(p, members)
                return
            }
            p.border = border
            track(p)
            resolve(p)
        } else if let p = press, p.last.press == event.press {
            // The previous stack can disarm or request a paint. Only a fresh
            // native hit and current geometry can authorize the actual drop.
            let crossed = DockOrder.crossesDocument(from: p.last.point, to: event.point, frontToBack: p.exposedOrder)
            p.last = event
            p.pull.move(to: event.point)
            if event.modified { p.yielded = true }
            // Process every exit, even when a busy display combines several
            // moves into one paint. Never restore the previous confirmation
            // merely because the pointer came back to the same pad.
            let exited = p.selected?.pad.map { !$0.contains(event.point) } ?? false
            if exited || crossed {
                p.selected = nil
                p.message = ""
            }
            if event.type == .leftMouseUp { release(p); return }
            // A change of choice need not wait another timer interval.
            // Queue at most one paint and always use the latest sample.
            // The timer still tracks native movement under a resting pointer.
            guard !p.paintQueued, crossed || exited || (p.selected == nil && p.offers.contains {
                $0.pad?.contains(event.point) == true
            }) else { return }
            p.paintQueued = true
            DispatchQueue.main.async { [weak self, weak p] in
                guard let self, let p, self.press === p else { return }
                p.paintQueued = false
                self.update(p)
            }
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

    /// A moving title can pass the hit test point between two processes'
    /// replies. Retry only during this same observed native move. Never retry
    /// an identified control, sheet or different window as a docking source.
    private func resolve(_ p: Press) {
        let now = ProcessInfo.processInfo.systemUptime
        guard !p.rejected, p.attempts < 24, input.stillDown(p.last.press) else { return }
        let row = p.row, point = p.start, border = p.border, display = p.display.nativeFrame
        if p.attempts > 0 {
            guard let live = WindowAccessibility.row(row.number), live.process == row.process,
                  follows(p, live.frame) else { return }
            // During native tracking AX can report an earlier position for
            // several display frames. Remember only positions actually held
            // by this exact WindowServer number during the current press.
            if p.observed.last != live.frame {
                if p.observed.count == 48 { p.observed.removeFirst() }
                p.observed.append(live.frame)
            }
        }
        guard !p.resolving, now >= p.nextLookup else { return }
        let observed = p.observed
        p.attempts += 1
        p.nextLookup = now + 0.025
        p.resolving = true
        Task { [weak self, weak p] in
            let result = await Task.detached(priority: .userInitiated) {
                Self.lookup(row, point, border: border, display: display, observed: observed)
            }.value
            guard let self, let p, self.press === p else { return }
            p.resolving = false
            switch result {
            case .retry(let reason): p.lookupIssue = reason
            case .reject(let reason):
                p.lookupIssue = reason
                p.timer?.invalidate()
                p.rejected = true
            case .ready(let candidates, let captions):
                self.prepare(p, candidates, captions: captions)
            }
        }
    }

    private enum Lookup {
        case retry(String), reject(String), ready([NativeWindow], [String])
    }

    nonisolated private static func lookup(_ row: WindowOrderEntry, _ point: CGPoint, border: Bool, display: CGRect,
                                           observed: [CGRect]) -> Lookup {
        let number = row.number, pid = row.process
        guard let app = NSRunningApplication(processIdentifier: pid), let launched = app.windowLaunchDate else {
            return .reject("unverified app lifetime")
        }
        guard let before = WindowAccessibility.row(number), before.process == pid else {
            return .retry("pressed window unavailable")
        }
        guard border || before.frame.size == row.frame.size else { return .reject("size changed") }
        let root = AXUIElementCreateSystemWide()
        AXUIElementSetMessagingTimeout(root, 0.08)
        let x = before.frame.minX + point.x - row.frame.minX
        let y = before.frame.minY + point.y - row.frame.minY
        var element: AXUIElement?
        var owner: pid_t = 0
        guard AXUIElementCopyElementAtPosition(root, Float(x), Float(y), &element) == .success,
              let element, AXUIElementGetPid(element, &owner) == .success, owner == pid,
              let role = WindowAccessibility.value(element, kAXRoleAttribute) as? String else { return .retry("hit unavailable") }
        guard let sampled = WindowAccessibility.row(number), sampled.process == pid else {
            return .retry("pressed window unavailable")
        }
        if role == kAXApplicationRole { return .retry("application only") }
        guard let raw = role == kAXWindowRole ? element : WindowAccessibility.value(element, kAXWindowAttribute),
              CFGetTypeID(raw) == AXUIElementGetTypeID() else { return .retry("no window at hit") }
        let hit = raw as! AXUIElement
        guard let actual = WindowAccessibility.frame(hit) else { return .retry("missing frame") }
        if before.frame != sampled.frame || actual != sampled.frame {
            // Both native samples must put the hit on this title. A control
            // reported while the window moves may describe a different spot.
            let spot = CGPoint(x: x, y: y)
            guard role == kAXWindowRole, actual.size == row.frame.size, sampled.frame.size == row.frame.size,
                  sampled.frame.contains(spot), (3..<42).contains(y - sampled.frame.minY) else {
                return .retry("title moved during hit")
            }
            let peers = WindowAccessibility.order().filter { $0.process == pid && $0.number != number }
            guard !peers.contains(where: { $0.frame == actual || $0.frame.contains(spot) }) else {
                return .retry("ambiguous moving title")
            }
            if actual != before.frame && actual != sampled.frame && !observed.contains(actual) {
                // A fast drag can skip a sampled position altogether. Only
                // accept that case when both services expose exactly one
                // possible window and the hit is that very AX element.
                let owner = AXUIElementCreateApplication(pid)
                AXUIElementSetMessagingTimeout(owner, 0.08)
                guard peers.isEmpty,
                      let all = WindowAccessibility.value(owner, kAXWindowsAttribute) as? [AXUIElement],
                      all.count == 1, CFEqual(all[0], hit) else { return .retry("moving frame mismatch") }
            }
        }
        guard border || [kAXWindowRole, kAXStaticTextRole, kAXGroupRole, kAXToolbarRole, "AXTitleBar"].contains(role) else {
            switch role {
            case kAXButtonRole: return .reject("button")
            case kAXTextAreaRole, kAXTextFieldRole: return .reject("editor")
            case kAXScrollAreaRole: return .reject("scroll area")
            default: return .reject("other control")
            }
        }
        guard WindowAccessibility.eligible(hit) else { return .reject("ineligible window") }
        let source = NativeWindow(identity: WindowIdentity(process: pid, launched: launched, number: number),
                                  application: app, element: hit, title: app.localizedName ?? "Window",
                                  document: nil, frame: row.frame)
        switch placementAccess(source) {
        case .success: break
        case .cannotComplete: return .retry("placement check timed out")
        default: return .reject("window cannot move or resize")
        }
        let windows = WindowAccessibility.snapshot(on: display, excluding: source)
            .filter { placementAccess($0) == .success } + [source]
        // The pressed window comes last. Only ask for a title when another
        // eligible window has the same app label. Keep it local to this press.
        let apps = windows.map { $0.application.localizedName ?? "Window" }
        let captions = windows.indices.map { i -> (app: String, title: String) in
            let app = apps[i]
            guard apps.firstIndex(of: app) != apps.lastIndex(of: app) else { return (app, "") }
            let title = WindowAccessibility.value(windows[i].element, kAXTitleAttribute) as? String
            return (app, title ?? "")
        }
        return .ready(windows, dockCaptions(captions, moving: windows.count - 1))
    }

    /// An app settling its previous size can miss a capability query.
    /// Only a timeout is transient. A fixed window stays native for the press.
    nonisolated private static func placementAccess(_ window: NativeWindow) -> AXError {
        for key in [kAXPositionAttribute, kAXSizeAttribute] {
            var settable = DarwinBoolean(false)
            let result = AXUIElementIsAttributeSettable(window.element, key as CFString, &settable)
            guard result == .success else { return result }
            guard settable.boolValue else { return .attributeUnsupported }
        }
        return .success
    }

    private func picture(source: UUID, frames: [UUID: CGRect], safe: CGRect, scale: CGFloat) -> DockDrop {
        var sizes: [UUID: DockSizing] = [:]
        for id in frames.keys {
            if let window = windows[id] { sizes[id] = native.sizing(window, scale: scale) }
        }
        return DockDrop(source: source, layout: layout, frames: frames, safe: safe, scale: scale, sizing: sizes)
    }

    private var checkingClosed = false
    private func forgetClosed(outside candidates: [NativeWindow]) {
        guard !borrowed, !checkingClosed else { return }
        checkingClosed = true
        let visible = Set(candidates.map(\.identity))
        Task {
            let closed = await native.closedDocuments(outside: visible, known: windows)
            checkingClosed = false
            for (identity, element) in closed {
                // Group closure also repairs the gap and the restart record.
                // Leave those members to the existing reconciliation pass.
                guard let id = ids[identity], let old = windows[id], CFEqual(old.element, element),
                      layout.group(of: id) == nil,
                      !resting.groups.values.contains(where: { $0.owners[id] != nil }) else { continue }
                windows[id] = nil
                ids[identity] = nil
            }
        }
    }

    private func prepare(_ p: Press, _ candidates: [NativeWindow], captions: [String]? = nil) {
        forgetClosed(outside: candidates)
        for (index, w) in candidates.enumerated() {
            guard !suspendedMember(w.identity) else { continue }
            if borrowed && ids[w.identity] == nil { continue }
            let id = ids[w.identity] ?? UUID()
            if let known = windows[id], !CFEqual(w.element, known.element) { continue }
            ids[w.identity] = id
            windows[id] = w
            p.windows[id] = w
            p.names[id] = captions?[index] ?? w.application.localizedName ?? "Window"
        }
        guard let source = p.windows.first(where: { $0.value.identity.number == p.row.number })?.key else {
            return
        }
        var frames = p.windows.mapValues(\.frame)
        frames[source] = p.row.frame
        DesktopTiming.record(.dockSource, span: p.span, outcome: .complete, total: candidates.count, confirmed: frames.count)
        for (id, window) in p.windows {
            if let frame = frames[id] { native.measure(window, scale: p.scale, actual: frame.size) }
        }
        p.drop = picture(source: source, frames: frames, safe: p.display.nativeSafeFrame,
                          scale: p.scale)
        update(p)
        // Resolving a cold app icon can take longer than the remaining
        // drag. Names are always ready. Decoration never delays a picture.
        let applications = p.windows.mapValues(\.application)
        DispatchQueue.global(qos: .utility).async {
            let icons: [UUID: NSImage] = applications.compactMapValues { $0.icon }
            DispatchQueue.main.async { [weak p] in p?.icons = icons }
        }
    }

    private func track(_ p: Press) {
        // The app can finish following a stationary pointer one frame later.
        let timer = Timer(timeInterval: 1 / 60, repeats: true) { [weak self, weak p] _ in
            MainActor.assumeIsolated {
                guard let self, let p, self.press === p else { return }
                self.update(p)
            }
        }
        RunLoop.main.add(timer, forMode: .common)
        p.timer = timer
    }

    private func cancel(at point: CGPoint) {
        guard let p = press, p.engaged else { return }
        p.pull.cancel(at: point)
        update(p)
    }

    private func movingDisplay(for p: Press, drop: DockDrop, frame: CGRect) -> DisplayCoordinates {
        guard !p.resizeOnly, layout.group(of: drop.source) == nil else { return p.display }
        let center = CGPoint(x: frame.midX, y: frame.midY)
        if p.display.nativeFrame.contains(center) { return p.display }
        return NSScreen.screens.compactMap(DisplayCoordinates.init(screen:)).first {
            $0.nativeFrame.contains(center)
        } ?? p.display
    }

    private func competing(_ p: Press, on display: DisplayCoordinates? = nil) -> Bool {
        let display = display ?? p.display
        let frame = display.nativeFrame
        let safe = display.nativeSafeFrame
        let point = p.last.point
        return p.yielded || !safe.contains(point) || point.x - frame.minX <= 3 ||
            frame.maxX - point.x <= 3 || point.y - safe.minY <= 3
    }

    private func moveStart(_ p: Press, on display: DisplayCoordinates, observed: CGRect) -> CGRect {
        guard display != p.display else { return p.row.frame }
        // AppKit may change the document's size during a display crossing.
        // The title grab still has to follow its original origin and pointer.
        return CGRect(origin: p.row.frame.origin, size: observed.size)
    }

    private func follows(_ p: Press, _ r: CGRect, stack: [WindowOrderEntry] = [],
                         on display: DisplayCoordinates? = nil) -> Bool {
        let display = display ?? p.display
        // Reuse this sample's stack. A neighboring edge can explain title
        // motion, but only the normal hit and displayed preview allow docking.
        let above = p.last.point.y < r.minY ? stack.first { row in
            row.frame.contains(p.last.point) && abs(row.frame.maxY - r.minY) <= 2 &&
                p.unchangedWindow(row) != nil
        }?.frame : nil
        return p.motion.follows(from: p.start, to: p.last.point, original: moveStart(p, on: display, observed: r), now: r,
                                safe: display.nativeSafeFrame, display: display.nativeFrame, above: above)
    }

    private func destination(_ p: Press, stack: [WindowOrderEntry]) -> UUID? {
        guard !competing(p), !p.pull.canceled else { return nil }
        let recipient = hit(p.last.point, ignoring: p.row.number)
        let covering = stack.filter { $0.frame.contains(p.last.point) }
        guard let number = DockOrder.destination(covering: covering.map(\.number), hit: recipient,
                                                moving: p.row.number, overlays: grips.windowNumbers),
              let row = covering.first(where: { $0.number == number }) else { return nil }
        if recipient != number, !p.reportedLowerHit {
            trace.notice("Dock picture used the front document above a different click recipient")
            p.reportedLowerHit = true
        }
        return p.unchangedWindow(row)
    }

    private func explainInterruption(_ reason: String) {
        // Only fixed capability descriptions reach diagnostics.
        trace.notice("Dock picture unavailable: \(reason, privacy: .public)")
        notice("Drag docking unavailable · \(reason) · Use Dock…")
    }

    private func engage(_ p: Press) -> Bool {
        if p.engaged { return true }
        guard !p.unavailable, input.stillDown(p.last.press) else { return false }
        guard p.unavailableAtPress == nil, input.engage(p.last.press) else {
            explainInterruption(p.unavailableAtPress ?? input.unavailableReason ?? "Exclusive cancel is unavailable")
            p.unavailable = true
            return false
        }
        clearNotice()
        p.engaged = true
        DesktopTiming.record(.dockApproach, span: p.span, outcome: .complete)
        return true
    }

    private func update(_ p: Press) {
        guard p.last.type == .leftMouseDragged else { return }
        guard let drop = p.drop else { resolve(p); return }
        if p.engaged && (!input.ready || !input.ownsCancel) {
            explainInterruption(input.unavailableReason ?? "Exclusive cancel was interrupted")
            DesktopTiming.record(.dockApproach, span: p.span, outcome: .interrupted, total: p.windows.count)
            abort()
            return
        }
        let linked = layout.group(of: drop.source) != nil
        let pointerLeftDisplay = !linked && !p.resizeOnly && !p.display.nativeFrame.contains(p.last.point)
        let stack = WindowAccessibility.order()
        guard let source = stack.first(where: { $0.number == p.row.number && $0.process == p.row.process }) else {
            if pointerLeftDisplay { clearMoveMagnet(p); outline.clear() }
            else { abort() }
            return
        }
        let display = movingDisplay(for: p, drop: drop, frame: source.frame)
        if display != p.display || pointerLeftDisplay {
            // The pointer can cross before its window does. Clear the old
            // dock offers without ending the verified drag between displays.
            if p.magnetDisplay != display {
                outline.clear()
                p.target = nil
                p.offers = []
                p.selected = nil
                p.pointedPad = nil
                p.enteredPadAt = nil
                p.message = ""
            }
            if !competing(p, on: display), !p.pull.canceled,
               follows(p, source.frame, stack: stack, on: display), engage(p) {
                updateMoveMagnet(p, stack: stack, on: display, observed: source.frame)
            } else {
                clearMoveMagnet(p)
            }
            return
        }
        if competing(p) {
            clearMoveMagnet(p)
            // Once the native owner takes over, no later sample from this
            // press can dock or restore. Keep one truthful cue while we still
            // owe Escape, including on an interrupted linked resize.
            let message = "Move freely · Docking off for this drag"
            guard p.engaged, p.message != message else { return }
            p.target = nil
            p.offers = []
            p.selected = nil
            p.pointedPad = nil
            p.enteredPadAt = nil
            p.resizeChange = nil
            p.message = message
            if !outline.show(on: p.display, scale: p.scale, source: drop.source, names: [:],
                             offers: [], selected: nil, message: message, anchor: p.last.point), linked { abort() }
            return
        }
        let moving = follows(p, source.frame, stack: stack)
        if linked && (p.resizing || source.frame.size != p.row.frame.size) {
            clearMoveMagnet(p)
            updateResize(p, drop: drop, frame: source.frame)
            return
        }
        guard !p.resizeOnly else { return }
        let overlays = grips.windowNumbers
        p.exposedOrder = stack.compactMap { row in
            row.number == p.row.number || overlays.contains(row.number) ? nil : row.frame
        }
        // While drawing, the native pointer may have moved ahead of the
        // last delivered sample. Keep an already verified destination only
        // if the title is still under one of those positions. The live
        // pointer never selects a pad or authorizes release.
        func onTitle(_ point: CGPoint) -> Bool {
            source.frame.contains(point) && point.y - source.frame.minY <= 42
        }
        let continuing = !moving && p.target != nil && source.frame.size == p.row.frame.size &&
            (onTitle(p.last.point) || CGEvent(source: nil).map { onTitle($0.location) } == true)
        let hit = (moving || continuing) && (!linked || p.pull.pulled) ? destination(p, stack: stack) : nil
        let target = moving || hit == p.target ? hit : nil
        if target == nil, !p.pull.canceled, p.selected?.pad?.contains(p.last.point) == true, !p.reportedLoss {
            p.reportedLoss = true
            if moving || continuing {
                trace.notice("Dock picture withdrew because the exposed destination changed")
            } else {
                trace.notice("Dock picture withdrew because native title movement could no longer be verified")
            }
        }
        if moving, (!linked || p.pull.pulled), !p.pull.canceled, p.selected == nil {
            updateMoveMagnet(p, stack: stack, on: display, observed: source.frame)
        } else {
            clearMoveMagnet(p)
        }
        guard p.engaged || target != nil || moving else { return }
        guard engage(p) else { return }
        if !linked, target == nil, p.target == nil, !p.pull.canceled {
            outline.clear()
            return
        }
        let changedTarget = target != p.target
        if changedTarget {
            p.target = target
            p.offers = target.map { drop.offers(for: $0) } ?? []
        }
        let pointed = p.offers.first { $0.pad?.contains(p.last.point) == true }
        let now = ProcessInfo.processInfo.systemUptime
        if pointed != p.pointedPad {
            p.pointedPad = pointed
            p.enteredPadAt = pointed == nil ? nil : now
        }
        let selected = p.enteredPadAt.map { now - $0 >= 0.14 } == true ? pointed : nil
        if selected != nil { clearMoveMagnet(p) }
        var message = "Drop on an edge picture · Esc cancels"
        if p.pull.canceled { message = p.pull.freely ? "Move freely" : "Canceled" }
        else if let selected {
            let side = selected.side.rawValue.capitalized + (selected.side.horizontal ? " of " : " ")
            let names = selected.span.compactMap { p.names[$0] }
            let target = names.count > 2 ? "all \(names.count) windows" : names.joined(separator: " and ")
            message = selected.change == nil ? "Doesn’t fit here" : side + target
            if let join = selected.change?.join, let hint = joinHint(join) { message += " · " + hint }
            if selected.checksSize { message += " · Size needs checking" }
            message += " · Esc cancels"
        } else if linked {
            message = p.pull.pulled ? "Release to undock · Esc cancels" : "Pull farther to undock · Use the bar to move together"
        }
        else if target == nil { message = "Move · Esc cancels" }
        guard changedTarget || message != p.message || selected != p.selected else { return }
        var gap: [UUID: CGRect] = [:]
        if linked, p.pull.pulled, !p.pull.canceled, selected == nil,
           let group = layout.group(of: drop.source) {
            if layout.filledFrom[group] != nil {
                message = "Back to Size before changing the group"
            } else if var frames = drop.detached(at: source.frame)?.result {
                frames[drop.source] = nil
                gap = frames
            }
        }
        p.message = message
        p.selected = selected
        guard outline.show(on: p.display, scale: p.scale, source: drop.source, names: p.names,
                           offers: p.offers, selected: selected, frames: gap, message: message, anchor: p.last.point,
                           icons: p.icons) else { abort(); return }
    }

    private func clearMoveMagnet(_ p: Press) {
        input.clearMagnet()
        p.snapped = nil
        p.magnet = WindowMagnet()
        if p.drewMagnet {
            showMagnet([], .zero, p.magnetDisplay ?? p.display)
            p.drewMagnet = false
        }
        p.magnetDisplay = nil
    }

    private func magnetPeers(_ stack: [WindowOrderEntry], display: DisplayCoordinates,
                             excluding: Set<CGWindowID>) -> [WindowOrderEntry] {
        let rows = stack.filter { $0.process != ProcessInfo.processInfo.processIdentifier || isCompactTarget($0.number) }
        return exposedWindowEdges(in: rows, on: display.nativeFrame, excluding: excluding)
    }

    private func updateMoveMagnet(_ p: Press, stack: [WindowOrderEntry], on display: DisplayCoordinates, observed: CGRect) {
        if p.magnetDisplay != display { clearMoveMagnet(p); p.magnetDisplay = display }
        let original = moveStart(p, on: display, observed: observed)
        let frame = DockMotion.endpoint(from: p.start, to: p.last.point, original: original, scale: display.scale)
        let peers = magnetPeers(stack, display: display, excluding: [p.row.number])
        input.followMagnet(press: p.last.press, start: p.start, frame: original,
                           safe: display.nativeSafeFrame, screen: display.nativeFrame, peers: peers)
        let aligned = p.magnet.moving(frame, beside: peers, inside: display.nativeSafeFrame, screen: display.nativeFrame)
        let snaps = p.magnet.snaps
        if !snaps.isEmpty {
            p.snapped = aligned
            showMagnet(snaps, aligned, display)
            p.drewMagnet = true
        } else {
            p.snapped = nil
            if p.drewMagnet { showMagnet([], .zero, display); p.drewMagnet = false }
        }
    }

    private func release(_ p: Press) {
        defer { finish() }
        if p.drop == nil, let row = WindowAccessibility.row(p.row.number),
           row.process == p.row.process, row.frame != p.row.frame {
            DesktopTiming.record(.dockSource, span: p.span, outcome: .unavailable)
            trace.notice("Dock picture unavailable after \(p.attempts) checks: \(p.lookupIssue, privacy: .public)")
        }
        let stack = WindowAccessibility.order()
        let row = stack.first { $0.number == p.row.number && $0.process == p.row.process }
        let display = p.drop.flatMap { drop in row.map { movingDisplay(for: p, drop: drop, frame: $0.frame) } } ?? p.display
        let competed = competing(p, on: display)
        guard let drop = p.drop, let row, p.engaged, input.ready, input.ownsCancel, !competed,
              current(p.display, scale: p.scale), current(display, scale: display.scale) else {
            if let drop = p.drop {
                if competed, let group = layout.group(of: drop.source), layout.filledFrom[group] == nil,
                   let initial = drop.frames[drop.source], let row, !row.frame.dockMatches(initial, tolerance: 1 / p.scale) {
                    let previous = layout
                    layout.releaseChangedMember(drop.source, scale: p.scale)
                    remember(previous)
                    changed()
                }
                DesktopTiming.record(.dockApproach, span: p.span, outcome: competed ? .interrupted : .unavailable,
                                     total: p.windows.count, confirmed: p.engaged ? 1 : 0)
            }
            return
        }
        if p.pull.canceled {
            guard p.resizing || p.pull.restore, row.frame != p.row.frame else { return }
            // Native snapping can change the final grab offset. An engaged,
            // canceled drag already owns this exact window and pressed frame.
            let source = drop.source
            let request = DockPlacement(windows: p.windows, released: [source: row.frame],
                                        original: [source: p.row.frame], desired: [source: p.row.frame],
                                        safe: drop.safe, tolerance: 1 / p.scale, permit: DockWritePermit())
            submit(request, change: nil)
            return
        }
        if p.resizing { releaseResize(p, drop: drop, frame: row.frame); return }
        guard follows(p, row.frame, stack: stack, on: display) || row.frame == p.row.frame else {
            trace.notice("Dock picture ended without a verified native release position")
            if p.pull.restore { notice("Couldn’t verify the last move. Check the window’s position.") }
            return
        }
        let selected = (display == p.display ? p.selected : nil).flatMap { offer -> DockOffer? in
            guard destination(p, stack: stack) == p.target, offer.pad?.contains(p.last.point) == true else {
                trace.notice("Dock picture rejected because the release destination changed")
                return nil
            }
            guard outline.displayed(offer, by: p.last.time) else {
                trace.notice("Dock picture was not confirmed by release")
                return nil
            }
            return offer
        }
        DesktopTiming.record(.dockRelease, span: p.span, outcome: selected == nil ? .canceled : .complete)
        var change = selected?.change
        if selected == nil, !p.pull.restore, layout.group(of: drop.source) == nil {
            if display != p.display {
                settleDisplayCrossing(p, source: drop.source, released: row, on: display)
                return
            }
            if p.snapped != nil, p.magnetDisplay == display {
                snapReleasedWindow(p, source: drop.source, row: row, on: display, stack: stack)
                return
            }
        }
        if selected == nil && !p.pull.restore {
            guard let group = layout.group(of: drop.source) else { return }
            if layout.filledFrom[group] != nil {
                // Leave the native pull intact. The next idle check returns
                // only unchanged peers to their local footprint.
                nextCheck = 0
                return
            }
            var loose = row.frame
            if let size = layout.looseSizes[drop.source] {
                loose.size = size
                loose.origin.x = p.last.point.x - min(size.width - 15, p.start.x - p.row.frame.minX)
            }
            change = drop.detached(at: loose)
        }
        let original = change?.original ?? [drop.source: p.row.frame]
        var request = DockPlacement(windows: p.windows, released: [drop.source: row.frame], original: original,
                                    desired: change?.result ?? original, safe: drop.safe, tolerance: 1 / p.scale,
                                    permit: DockWritePermit())
        request.titleEndpoint = (drop.source, DockMotion.endpoint(from: p.start, to: p.last.point,
                                                                  original: p.row.frame, scale: p.scale))
        submit(request, change: change, nudge: !p.pull.canceled && selected == nil)
    }

    private func settleDisplayCrossing(_ p: Press, source: UUID, released: WindowOrderEntry,
                                       on display: DisplayCoordinates) {
        let revision = activity
        let presses = NativeFocus.presses
        Task { [weak self] in
            // WindowServer can finish changing the native window's size
            // after its owner receives mouse-up on the destination display.
            try? await Task.sleep(for: .milliseconds(35))
            guard let self, self.enabled, self.activity == revision, NativeFocus.presses == presses,
                  self.press == nil, self.pending == nil, self.grip == nil,
                  self.current(display, scale: display.scale) else { return }
            let stack = WindowAccessibility.order()
            guard let row = stack.first(where: { $0.number == released.number && $0.process == released.process }),
                  display.nativeFrame.contains(CGPoint(x: row.frame.midX, y: row.frame.midY)) else { return }
            let original = self.moveStart(p, on: display, observed: row.frame)
            let endpoint = DockMotion.endpoint(from: p.start, to: p.last.point, original: original, scale: display.scale)
            guard row.frame.origin == released.frame.origin || row.frame.origin == endpoint.origin else { return }
            self.snapReleasedWindow(p, source: source, row: row, on: display, stack: stack)
        }
    }

    private func snapReleasedWindow(_ p: Press, source: UUID, row: WindowOrderEntry,
                                    on display: DisplayCoordinates, stack: [WindowOrderEntry]) {
        // Recompute with the observed release size and current peers.
        let original = moveStart(p, on: display, observed: row.frame)
        let raw = DockMotion.endpoint(from: p.start, to: p.last.point, original: original, scale: display.scale)
        let peers = magnetPeers(stack, display: display, excluding: [p.row.number])
        let safe = display.nativeSafeFrame
        var magnet = p.magnetDisplay == display ? p.magnet : WindowMagnet()
        let frame = magnet.moving(raw, beside: peers, inside: safe, screen: display.nativeFrame)
        guard !magnet.snaps.isEmpty, frame != row.frame, safe.contains(frame) else { return }
        let request = DockPlacement(windows: p.windows, released: [source: row.frame],
                                    original: [source: display == p.display ? p.row.frame : row.frame],
                                    desired: [source: frame], safe: safe, tolerance: 1 / display.scale,
                                    permit: DockWritePermit())
        submit(request, change: nil)
    }

    private func resized(_ p: Press, drop: DockDrop, frame: CGRect) -> DockChange? {
        guard let id = layout.group(of: drop.source), layout.filledFrom[id] == nil,
              let group = layout.groups[id], let proposed = group.resizing(drop.source, from: p.row.frame, to: frame,
                                                                         inside: drop.safe, scale: drop.scale),
              let nextGroup = proposed.aligned(from: group, sizing: drop.sizing, inside: drop.safe, scale: drop.scale) else { return nil }
        var next = layout
        next.groups[id] = nextGroup
        return drop.edit("Resize Group", to: next)
    }

    private func updateResize(_ p: Press, drop: DockDrop, frame: CGRect) {
        guard let id = layout.group(of: drop.source), layout.filledFrom[id] == nil else {
            p.resizeChange = nil
            outline.clear()
            return
        }
        guard engage(p) else { return }
        p.resizing = true
        let next = p.pull.canceled ? nil : resized(p, drop: drop, frame: frame)
        let message = p.pull.canceled ? "Canceled" : next == nil ? "Resize this window" : "Resize together · Esc cancels"
        guard next != p.resizeChange || message != p.message else { return }
        p.resizeChange = next
        p.message = message
        if !outline.show(on: p.display, scale: p.scale, source: drop.source, names: p.names, offers: [], selected: nil,
                         frames: next?.result ?? [:], message: message, anchor: p.last.point) { abort() }
    }

    private func releaseResize(_ p: Press, drop: DockDrop, frame: CGRect) {
        let source = drop.source
        guard frame != p.row.frame else { return }
        guard let change = p.resizeChange, resized(p, drop: drop, frame: frame) == change,
              outline.displayed(by: p.last.time) else {
            let previous = layout
            layout.releaseChangedMember(source, scale: drop.scale)
            remember(previous)
            changed()
            notice("Kept your resize. The window is now separate.")
            return
        }
        // The user's completed native resize is the repair destination. Layout
        // Undo still owns the pre-press frame in the independent change record.
        var repair = change.original
        repair[source] = frame
        var request = DockPlacement(windows: p.windows, released: [source: frame], original: repair,
                                    desired: change.result, safe: drop.safe, tolerance: 1 / drop.scale,
                                    permit: DockWritePermit())
        if let id = layout.group(of: source), let old = layout.groups[id], let proposed = change.after.groups[id] {
            request.correction = { [sizes = drop.sizing] answers in
                guard answers.count == 1, let refusal = answers.first else { return nil }
                guard let adjusted = proposed.settlingResize(from: old, member: refusal.id, observed: refusal.observed,
                                                             inside: drop.safe, scale: drop.scale,
                                                             step: sizes[refusal.id]?.correctionLimit) else { return nil }
                var next = change.after
                next.groups[id] = adjusted
                return drop.edit(change.name, to: next)
            }
        }
        submit(request, change: change, nativeResize: source)
    }

    var undoTitle: String? {
        guard command == nil, permit == nil, press == nil, grip == nil, let entry = history.last,
              enabled || (entry.canvas != nil && entry.result.isEmpty) else { return nil }
        return "Undo " + entry.name
    }

    func previewUndo(_ show: Bool) {
        undoOutline.clear()
        guard show, let title = undoTitle, let entry = history.last else { return }
        let display: DisplayCoordinates, scale: CGFloat, frames: [UUID: CGRect], names: [UUID: String]
        if let edit = entry.canvas, entry.result.isEmpty {
            guard canvasMatches(edit.after), let (screen, factor, now) = canvasPicture() else { return }
            display = screen
            scale = factor
            let origin = display.nativeSafeFrame.origin
            let changed = entry.original.filter { now[$0.key] != $0.value }
            // Grouping or renaming can change relationships without moving
            // a frame. Keep the original picture visible in that case.
            frames = (changed.isEmpty ? entry.original : changed).mapValues {
                $0.offsetBy(dx: origin.x, dy: origin.y)
            }
            names = Dictionary(uniqueKeysWithValues: edit.before.windows.map { ($0.id, $0.label) })
        } else {
            guard let destination = undoDestination(entry) else { return }
            display = destination.0
            scale = destination.1
            frames = entry.original
            names = windows.mapValues { $0.application.localizedName ?? "Window" }
        }
        guard let first = frames.keys.first else { return }
        let safe = display.nativeSafeFrame
        _ = undoOutline.show(on: display, scale: scale, source: first, names: names,
                             offers: [], selected: nil, frames: frames, message: title,
                             anchor: CGPoint(x: safe.midX, y: safe.maxY - 8))
    }

    private func undoDestination(_ entry: DockChange) -> (DisplayCoordinates, CGFloat, [UUID: CGRect], DockArrangement)? {
        let stack = WindowAccessibility.order()
        var current: [UUID: CGRect] = [:]
        for id in entry.result.keys {
            guard let w = windows[id], w.isCurrent(in: stack) else { continue }
            current[id] = stack.first { $0.number == w.identity.number }?.frame
        }
        guard let screen = NSScreen.screens.first(where: { screen in
            guard let display = DisplayCoordinates(screen: screen) else { return false }
            return current.values.contains { display.nativeFrame.intersects($0) } && entry.canRestore(on: display.nativeSafeFrame)
        }), let display = DisplayCoordinates(screen: screen),
              let previous = entry.reversed(in: layout, frames: current, tolerance: 1 / screen.backingScaleFactor) else { return nil }
        return (display, screen.backingScaleFactor, current, previous)
    }

    func undo() {
        undoOutline.clear()
        guard undoTitle != nil, let entry = history.last else { return }
        if let canvas = entry.canvas, entry.result.isEmpty {
            guard canvasMatches(canvas.after) else {
                history.consume(entry)
                notice("The workspace changed. Skipped this Arrange edit.")
                changed()
                return
            }
            if undoCanvas(canvas) { history.consume(entry); changed() }
            return
        }
        guard let (display, scale, current, previous) = undoDestination(entry) else {
            history.consume(entry)
            notice("Can’t undo " + entry.name + ". The windows changed. Nothing moved.")
            changed()
            return
        }
        let reversal = DockChange(name: "Undo " + entry.name, before: layout, after: previous,
                                  original: current, result: entry.original)
        let request = DockPlacement(windows: windows, released: [:], original: current, desired: entry.original,
                                    safe: display.nativeSafeFrame, tolerance: 1 / scale,
                                    permit: DockWritePermit())
        submit(request, change: reversal, undoing: entry)
    }

    private func submit(_ request: DockPlacement, change: DockChange?, nudge: Bool = false, nativeResize: UUID? = nil,
                        undoing: DockChange? = nil, returningFromFill: UUID? = nil, recordUndo: Bool = true) {
        var request = request
        if let change { request.groups = change.groups.compactMap { change.after.groups[$0] } }
        clearNotice()
        activity += 1
        pending = request
        let entering = change.flatMap { Set($0.after.filledFrom.keys).subtracting($0.before.filledFrom.keys).first }
        let leaving = change.flatMap { Set($0.before.filledFrom.keys).subtracting($0.after.filledFrom.keys).first }
        request.allowsRedraw = request.allowsRedraw || entering != nil || leaving != nil || undoing != nil
        let revision = activity
        placementTask = Task {
            defer {
                pending = nil
                placementTask = nil
                refreshGrips()
                changed()
            }
            var order: NativeOrder?
            if entering != nil {
                let members = request.original.keys.compactMap { request.windows[$0] }
                order = await native.captureOrder(on: request.safe, visiting: members)
                guard order != nil, activity == revision, request.permit.active else {
                    notice("Couldn’t confirm the window order. Select a group member and try Fill again.")
                    return
                }
            }
            let span = DesktopTiming.Span()
            let progress = Task { @MainActor in
                try? await Task.sleep(for: .milliseconds(250))
                guard !Task.isCancelled, request.permit.active else { return false }
                notice(entering != nil ? "Filling the display…" : leaving != nil ? "Returning windows to size…" : "Arranging windows…")
                return true
            }
            let result = await native.placeDock(request, borrowed: borrowed)
            progress.cancel()
            if await progress.value { clearNotice() }
            DesktopTiming.record(.dockPlacement, span: span, outcome: result.accepted == nil ? .issues : .complete,
                                 total: request.original.count, confirmed: result.accepted?.count ?? 0)
            guard permit === request.permit else { return }
            if let refusal = result.refusal, request.permit.active {
                if let window = request.windows[refusal.id] {
                    native.measure(window, scale: 1 / request.tolerance, actual: refusal.observed,
                                   requested: refusal.requested, cell: refusal.cell)
                }
            }
            let previous = layout
            if let accepted = result.accepted, request.permit.active, let change = result.adjusted ?? change {
                for (id, frame) in accepted {
                    if let window = request.windows[id] {
                        native.measure(window, scale: 1 / request.tolerance, actual: frame.size)
                    }
                }
                layout = change.after
                if result.adjusted != nil, let id = result.refusal?.id, let frame = accepted[id],
                   let screen = NSScreen.screens.first(where: { DisplayCoordinates(screen: $0)?.nativeFrame.contains(frame) == true }),
                   let display = DisplayCoordinates(screen: screen), display.nativeSafeFrame == request.safe {
                    outline.show(on: display, scale: screen.backingScaleFactor, source: id, names: [:],
                                 offers: [], selected: nil, frames: accepted, message: "", anchor: frame.origin,
                                 settlingFrom: request.desired)
                }
                var verified = DockChange(name: change.name, before: change.before, after: change.after,
                                          original: change.original, result: accepted)
                verified.join = change.join
                verified.canvas = edited(verified, undoing)
                if let undoing { history.consume(undoing) }
                else if recordUndo {
                    history.record(verified, returningFromFill: returningFromFill)
                    madeLayoutChange = true
                }
            } else if let nativeResize {
                layout.releaseChangedMember(nativeResize, scale: 1 / request.tolerance)
                notice("The group couldn’t take that size. Check the separate window.")
            } else if !result.unrestored.isEmpty {
                // A late partial size and a newer user move can both prevent
                // exact repair. Name the affected app without claiming which
                // fields changed. Never send these labels to diagnostics.
                let apps = Set(result.unrestored.compactMap { request.windows[$0]?.application.localizedName })
                let subject = apps.count == 1 ? apps.first.map { "in " + $0 } : nil
                notice("Layout incomplete. Check the size and position " + (subject ?? "of the affected windows") + " before trying again.")
            } else if result.accepted == nil {
                notice(result.refusal == nil ? "Couldn’t place the windows. Check them and try again." :
                    "That size didn’t fit. Drag again for updated choices or choose Dock… to recheck sizes.")
            } else if nudge {
                if let member = request.original.keys.first, let group = layout.group(of: member) {
                    grips.indicate(group)
                }
                notice("Drag the highlighted handle to move the group.")
            }
            if previous != layout { remember(previous, observed: result.accepted ?? [:]) }
            guard result.accepted != nil, request.permit.active else { return }
            if let entering, let order {
                fillOrders[entering] = order
                let members = order.parent.filter { order.visited.contains($0.identity) }
                if revision == activity, let key = members.first, !(await native.bringForward(members, key: key)) {
                    notice("Filled the group. Select a member to bring it forward.")
                }
            }
            if let leaving, let order = fillOrders.removeValue(forKey: leaving) {
                await native.returnOrder(order)
            }
        }
    }

    private func refreshGrips() {
        guard enabled, command == nil else { grips.hide(); return }
        guard grip == nil, press == nil, permit == nil else { return }
        guard !layout.groups.isEmpty else {
            grips.hide()
            return
        }
        let order = WindowAccessibility.order()
        let stack = order.filter { $0.process != getpid() }
        var next: [DockGrips.Target] = []
        for (id, group) in layout.groups {
            guard !suspended.contains(id),
                  let screen = NSScreen.screens.first(where: { DisplayCoordinates(screen: $0)?.nativeSafeFrame.contains(group.frame) == true }),
                  let display = DisplayCoordinates(screen: screen) else { continue }
            var actual: [UUID: CGRect] = [:]
            let indices = group.tree.members.compactMap { member -> Int? in
                guard let w = windows[member], w.isCurrent(in: stack),
                      let index = stack.firstIndex(where: { $0.number == w.identity.number }) else { return nil }
                actual[member] = stack[index].frame
                return index
            }
            guard group.matches(actual, scale: screen.backingScaleFactor),
                  let rear = indices.max(), let front = indices.min() else { continue }
            let covers = (0..<rear).filter { !indices.contains($0) }.map { stack[$0].frame }
            let anchor = Int(stack[front].number)
            for seam in group.seams(avoiding: covers, scale: screen.backingScaleFactor) {
                next.append(.init(group: id, frame: seam.frame, anchor: anchor, seam: seam, count: indices.count))
            }
            let filled = layout.filledFrom[id] != nil
            let size = CGSize(width: filled ? 142 : 76, height: 24)
            if let frame = group.handle(inside: display.nativeSafeFrame, avoiding: covers, size: size) {
                let wide = frame.insetBy(dx: -58, dy: 0)
                let canExpand = display.nativeSafeFrame.contains(wide) && !group.frame.intersects(wide) &&
                    !covers.contains { $0.intersects(wide) }
                next.append(.init(group: id, frame: frame, anchor: anchor, seam: nil, count: indices.count,
                                  expanded: canExpand && !filled ? wide : nil, filled: filled))
            }
        }
        grips.show(next, order: order)
        let pointer = CGEvent(source: nil)?.location
        let title = pointer.flatMap { point in stack.first { $0.frame.contains(point) } }
        let member = title.flatMap { row in windows.first { $0.value.identity.number == row.number }?.key }
        let nearTitle = pointer.map { $0.y - (title?.frame.minY ?? -.infinity) < 42 } ?? false
        grips.point(at: nearTitle ? member.flatMap { layout.group(of: $0) } : nil)
    }

    private func handle(_ target: DockGrips.Target, _ event: NSEvent) {
        guard let group = layout.groups[target.group], let source = group.tree.members.first,
              let panel = event.window, let screen = panel.screen, let display = DisplayCoordinates(screen: screen) else { return }
        let mouse = panel.convertPoint(toScreen: event.locationInWindow)
        let point = CGPoint(x: mouse.x, y: CGDisplayBounds(CGMainDisplayID()).height - mouse.y)
        if event.type == .leftMouseDown {
            guard permit == nil, press == nil else { return }
            let scale = screen.backingScaleFactor
            let drop = picture(source: source, frames: layout.frames(scale: scale),
                                safe: display.nativeSafeFrame, scale: scale)
            activity += 1
            grip = GripEdit(target: target, display: display, scale: scale, start: point, drop: drop,
                            seams: group.seams(avoiding: [], scale: scale))
            return
        }
        guard var edit = grip, edit.target == target else { return }
        let delta = CGPoint(x: point.x - edit.start.x, y: point.y - edit.start.y)
        if !edit.moved, hypot(delta.x, delta.y) >= 3 {
            edit.moved = true
            if target.seam == nil, layout.filledFrom[target.group] != nil {
                notice("Choose Back to Size before moving the group.")
                edit.canceled = true
            }
        }
        // A final mouse-up may be farther along than the last delivered drag.
        // Recompute with the same rounding and limits. Only a matching picture
        // may commit, even when several pointer positions share one boundary.
        let change = edit.moved && !edit.canceled ? gripChange(&edit, group: group, point: point, delta: delta) : nil
        if event.type == .leftMouseUp {
            grip = nil
            defer { outline.clear(); showMagnet([], .zero, edit.display); panel.resignKey() }
            guard !edit.canceled, current(edit.display, scale: edit.scale) else { return }
            if !edit.moved, target.seam == nil {
                if event.clickCount == 2 { toggleFill(target.group, drop: edit.drop) }
                else { bringForward(group) }
                return
            }
            guard let change, change == edit.change, outline.displayed(by: event.timestamp) else { return }
            var request = adjustment(change, drop: edit.drop, group: target.group, divider: edit.seam?.path)
            request.allowsRedraw = true
            submit(request, change: change)
            return
        }
        guard change != edit.change else { grip = edit; return }
        edit.change = change
        grip = edit
        guard let change else { outline.clear(); return }
        outline.show(on: edit.display, scale: edit.scale, source: edit.drop.source,
                     names: windows.mapValues { $0.application.localizedName ?? "Window" },
                     offers: [], selected: nil, frames: change.result, message: change.name + " · Esc cancels", anchor: point)
    }

    /// A keyboard adjustment and a dragged divider have the same single
    /// chance to accommodate a measured cell increment inside the picture.
    private func adjustment(_ change: DockChange, drop: DockDrop, group: UUID?, divider: [Bool]?) -> DockPlacement {
        var request = placement(change, drop: drop)
        if let id = group, let divider, let proposed = change.after.groups[id] {
            request.correction = { [sizes = drop.sizing] answers in
                guard answers.count == 1, let refusal = answers.first else { return nil }
                guard let adjusted = proposed.settlingDivider(divider, member: refusal.id, observed: refusal.observed,
                                                              step: sizes[refusal.id]?.correctionLimit,
                                                              inside: drop.safe, scale: drop.scale) else { return nil }
                var next = change.after
                next.groups[id] = adjusted
                return drop.edit(change.name, to: next)
            }
        }
        return request
    }

    private func gripChange(_ edit: inout GripEdit, group: DockLayout, point: CGPoint, delta: CGPoint) -> DockChange? {
        let proposed: DockLayout?
        if edit.target.seam != nil {
            edit.seam = edit.seam ?? DockLayout.seam(at: edit.start, movingTo: point, among: edit.seams)
            guard let seam = edit.seam else { return nil }
            let edge = CGPoint(x: seam.frame.midX + delta.x, y: seam.frame.midY + delta.y)
            proposed = group.dividing(seam.path, at: edge, scale: edit.scale)?
                .aligned(from: group, divider: seam.path, sizing: edit.drop.sizing, inside: edit.drop.safe, scale: edit.scale)
        } else {
            let excluded = Set(group.tree.members.compactMap { windows[$0]?.identity.number })
            let peers = magnetPeers(WindowAccessibility.order(), display: edit.display, excluding: excluded)
            let raw = group.frame.offsetBy(dx: delta.x, dy: delta.y)
            let aligned = edit.magnet.moving(raw, beside: peers, inside: edit.drop.safe, screen: edit.display.nativeFrame)
            showMagnet(edit.magnet.snaps, aligned, edit.display)
            let motion = CGPoint(x: aligned.minX - group.frame.minX, y: aligned.minY - group.frame.minY)
            proposed = group.translated(by: motion, inside: edit.drop.safe, scale: edit.scale)
        }
        guard let proposed else { return nil }
        var next = layout
        next.groups[edit.target.group] = proposed
        return edit.drop.edit(edit.target.seam == nil ? "Move Group" : "Adjust Divider", to: next)
    }

    private func placement(_ change: DockChange, drop: DockDrop) -> DockPlacement {
        DockPlacement(windows: windows, released: [:], original: change.original, desired: change.result,
                      safe: drop.safe, tolerance: 1 / drop.scale, permit: DockWritePermit())
    }

    func endFills() async {
        await placementTask?.value
        for id in Array(layout.filledFrom.keys) {
            guard AXIsProcessTrusted(), let group = layout.groups[id], let source = group.tree.members.first,
                  let screen = NSScreen.screens.first(where: { DisplayCoordinates(screen: $0)?.nativeFrame.contains(group.frame) == true }),
                  let display = DisplayCoordinates(screen: screen) else { continue }
            let scale = screen.backingScaleFactor
            let drop = picture(source: source, frames: layout.frames(scale: scale),
                                safe: display.nativeSafeFrame, scale: scale)
            toggleFill(id, drop: drop)
            await placementTask?.value
        }
    }

    private func fillFromHandle(_ id: UUID) {
        guard enabled, permit == nil, press == nil, grip == nil, let group = layout.groups[id],
              let source = group.tree.members.first,
              let screen = NSScreen.screens.first(where: { DisplayCoordinates(screen: $0)?.nativeFrame.contains(group.frame) == true }),
              let display = DisplayCoordinates(screen: screen) else { return }
        let scale = screen.backingScaleFactor
        toggleFill(id, drop: picture(source: source, frames: layout.frames(scale: scale),
                                    safe: display.nativeSafeFrame, scale: scale))
    }

    private func toggleFill(_ id: UUID, drop: DockDrop) {
        let returning = layout.filledFrom[id] != nil
        guard let change = drop.togglingFill(id) else {
            notice("The group doesn’t fit here. Check its windows and try again.")
            return
        }
        submit(placement(change, drop: drop), change: change, returningFromFill: returning ? id : nil)
    }

    private func bringForward(_ group: DockLayout) {
        let members = group.tree.members.compactMap { windows[$0] }
        let stack = WindowAccessibility.order()
        let ordered = stack.compactMap { row in members.first { $0.identity.number == row.number } }
        guard ordered.count == members.count, let key = ordered.first else { return }
        Task {
            if !(await native.bringForward(ordered, key: key)) {
                notice("Couldn’t bring the whole group forward. Select an individual window.")
            }
        }
    }
}

extension DockDrag {
    private static let restingFile = FileManager.default.homeDirectoryForCurrentUser
        .appendingPathComponent("Library/Application Support/RichDesktop/Resting.json")

    func retryResting() {
        guard reportedWriteFailure, !busy else { return }
        publishResting(retrying: true)
        if !reportedWriteFailure { notice("Desktop links saved for restart.") }
        changed()
    }

    private func publishResting(retrying: Bool = false) {
        guard !borrowed else { return }
        do {
            try resting.write(Self.restingFile)
            reportedWriteFailure = false
        } catch {
            if retrying || !reportedWriteFailure {
                notice("Couldn’t save Desktop links for restart. Retry in the RichDesktop menu or use + to save a view.")
                reportedWriteFailure = true
            }
        }
    }

    /// Replace only the groups changed by a verified operation. In particular,
    /// a second display or a pair on another Space can still be suspended.
    private func remember(_ previous: DockArrangement, observed: [UUID: CGRect] = [:], replacing priorRecord: RestingDesktop? = nil) {
        let prior = priorRecord ?? resting
        var frames = observed
        for group in prior.groups.values { frames.merge(group.observed) { latest, _ in latest } }
        for id in Set(previous.groups.keys).union(layout.groups.keys)
            where previous.groups[id] != layout.groups[id] || previous.filledFrom[id] != layout.filledFrom[id] {
            guard layout.filledFrom[id] == nil else { continue }
            resting.groups[id] = nil
            suspended.remove(id)
            guard let group = layout.groups[id],
                  let screen = NSScreen.screens.compactMap(RestingDesktop.Display.init).first(where: { $0.frame.contains(group.frame) })
            else { continue }
            let members = Set(group.tree.members)
            resting.groups[id] = .init(display: screen, layout: group,
                                      owners: windows.filter { members.contains($0.key) }.mapValues { $0.identity.attachment },
                                      observed: frames.filter { members.contains($0.key) },
                                      looseSizes: layout.looseSizes.filter { members.contains($0.key) })
        }
        if resting != prior || reportedWriteFailure { publishResting() }
    }

    private func suspendedMember(_ identity: WindowIdentity) -> Bool {
        resting.groups.contains { id, group in
            (suspended.contains(id) || layout.groups[id] == nil) && group.owners.values.contains(identity.attachment)
        }
    }

    /// Use the existing controls heartbeat. Never issue an AX request on the
    /// input thread or apply a snapshot taken across a drag, visit or edit.
    private func checkResting() {
        guard enabled, command == nil, !checkingResting, !resting.groups.isEmpty, press == nil, grip == nil, permit == nil,
              NSEvent.pressedMouseButtons == 0, ProcessInfo.processInfo.systemUptime >= nextCheck else { return }
        checkingResting = true
        nextCheck = ProcessInfo.processInfo.systemUptime + 0.8
        let snapshot = resting, known = windows, revision = activity
        Task {
            let sample = await Task.detached(priority: .utility) {
                RestingWindows.observe(snapshot, known: known)
            }.value
            checkingResting = false
            guard enabled, activity == revision, snapshot == resting, AXIsProcessTrusted(),
                  press == nil, grip == nil, permit == nil, NSEvent.pressedMouseButtons == 0 else { return }
            reconcile(sample)
        }
    }

    private func reconcile(_ sample: RestingWindows) {
        let displays = NSScreen.screens.compactMap(RestingDesktop.Display.init)
        let stack = WindowAccessibility.order()
        let before = layout, previous = resting
        let previouslySuspended = suspended
        defer {
            if suspended != previouslySuspended {
                trace.info("Suspended group count changed from \(previouslySuspended.count, privacy: .public) to \(self.suspended.count, privacy: .public)")
            }
        }
        var skipped = false
        for (id, group) in previous.groups {
            let members = Set(group.owners.keys)
            let active = layout.groups[id] != nil && !needsExactCheck.contains(id)
            let gone = members.intersection(sample.gone)
            let live = sample.visible.filter { member, window in
                members.contains(member) && window.isCurrent(in: stack) &&
                    stack.first(where: { $0.number == window.identity.number })?.frame == window.frame
            }
            let frames = live.mapValues(\.frame)
            let scale = group.display.scale
            suspended.insert(id)
            if layout.filledFrom[id] != nil, let filled = layout.groups[id] {
                guard live.count + gone.count == members.count else { continue }
                if gone.isEmpty, filled.matches(frames, scale: scale) {
                    suspended.remove(id)
                    needsExactCheck.remove(id)
                    continue
                }
                guard before == layout, previous == resting else { continue }
                endBrokenFill(id, observed: frames, display: group.display)
                refreshGrips()
                changed()
                return
            }
            guard gone.isEmpty else {
                if active {
                    if before != layout || previous != resting { continue }
                    if closeGap(id, missing: gone, remaining: live, display: group.display) {
                        refreshGrips()
                        changed()
                        return
                    }
                    for member in gone { layout.releaseChangedMember(member, scale: scale) }
                } else {
                    forgetGroup(id)
                    skipped = true
                }
                for member in gone {
                    if let old = windows.removeValue(forKey: member) {
                        ids[old.identity] = nil
                        native.forgetSizes(old)
                    }
                }
                continue
            }
            guard live.count == members.count, let display = displays.first(where: { $0.id == group.display.id }) else { continue }
            guard group.matches(display: display, owners: live.mapValues { $0.identity.attachment }, frames: frames) else {
                if active {
                    for member in members where frames[member] != group.observed[member] {
                        layout.releaseChangedMember(member, scale: scale)
                    }
                } else {
                    forgetGroup(id)
                    skipped = true
                }
                continue
            }
            for (member, window) in live {
                ids[window.identity] = member
                windows[member] = window
                native.measure(window, scale: scale, actual: window.frame.size)
            }
            layout.groups[id] = group.layout
            layout.looseSizes.merge(group.looseSizes) { _, saved in saved }
            suspended.remove(id)
            needsExactCheck.remove(id)
        }
        if before != layout { remember(before, replacing: previous) }
        else if previous != resting { publishResting() }
        if skipped && !reportedSkip {
            reportedSkip = true
            notice("Some window links changed. Use Saved Views to reopen a layout.")
        }
        refreshGrips()
        if before != layout { changed() }
    }

    private func endBrokenFill(_ id: UUID, observed: [UUID: CGRect], display: RestingDesktop.Display) {
        let before = layout
        let placed = before.groups[id]?.plan(scale: display.scale)?.frames ?? [:]
        let remaining = observed.filter { placed[$0.key] == $0.value }
        forgetGroup(id)
        fillOrders[id] = nil
        history.retireFill(id)
        publishResting()
        guard !remaining.isEmpty else { return }
        guard let recovery = before.afterBrokenFill(id, keeping: Set(remaining.keys), scale: display.scale),
              let screen = NSScreen.screens.first(where: { RestingDesktop.Display($0) == display }),
              let safe = DisplayCoordinates(screen: screen)?.nativeSafeFrame,
              recovery.frames.values.allSatisfy({ safe.contains($0) }) else {
            notice("Fill ended. Check the remaining windows on this display.")
            return
        }
        var next = layout
        if let group = recovery.group {
            next.groups[id] = group
            for member in remaining.keys { next.looseSizes[member] = before.looseSizes[member] }
        }
        let change = DockChange(name: "Back to Size", before: layout, after: next, original: remaining, result: recovery.frames)
        let request = DockPlacement(windows: windows, released: [:], original: remaining, desired: recovery.frames,
                                    safe: safe, tolerance: 1 / display.scale, permit: DockWritePermit())
        submit(request, change: change, recordUndo: false)
    }

    /// Only close a gap for a confirmed live closure. A missing document at
    /// launch, on another Space or during a visit never authorizes a write.
    /// First retain exactly the branches still true at their current edges.
    /// This is also the repair destination if a surviving app refuses.
    private func closeGap(_ id: UUID, missing: Set<UUID>, remaining: [UUID: NativeWindow],
                          display: RestingDesktop.Display) -> Bool {
        guard let original = layout.groups[id], layout.filledFrom[id] == nil,
              let screen = NSScreen.screens.first(where: { RestingDesktop.Display($0) == display }),
              let safe = DisplayCoordinates(screen: screen)?.nativeSafeFrame,
              let expected = resting.groups[id]?.observed,
              remaining.count + missing.count == original.tree.members.count,
              remaining.allSatisfy({ expected[$0.key] == $0.value.frame }),
              let survivor = remaining.keys.first, remaining.count > 1 else { return false }
        let previous = layout
        var compact = layout
        for member in missing {
            compact.detach(member, limits: [:], scale: display.scale)
            layout.releaseChangedMember(member, scale: display.scale)
        }
        remember(previous)
        for member in missing {
            if let old = windows.removeValue(forKey: member) {
                ids[old.identity] = nil
                native.forgetSizes(old)
            }
        }
        let drop = picture(source: survivor, frames: remaining.mapValues(\.frame),
                            safe: safe, scale: display.scale)
        guard let change = drop.edit("Close Gap", to: compact) else { return true }
        submit(placement(change, drop: drop), change: change, recordUndo: false)
        return true
    }

    private func forgetGroup(_ id: UUID) {
        for member in resting.groups[id]?.layout.tree.members ?? [] { layout.looseSizes[member] = nil }
        layout.groups[id] = nil
        layout.filledFrom[id] = nil
        resting.groups[id] = nil
        suspended.remove(id)
        needsExactCheck.remove(id)
    }
}

extension DockDrag {
    @MainActor private final class Command {
        let panel = DockCommandPanel()
        let screen: NSScreen
        let display: DisplayCoordinates
        let scale: CGFloat
        let members: [UUID]
        let names: [UUID: String]
        let frames: [UUID: CGRect]
        var source: UUID
        var target: UUID?
        var action: DockCommandPanel.Action
        var side = DockSide.right
        var span = 0
        var delta = CGPoint.zero
        var change: DockChange?
        var revealing = false

        init(screen: NSScreen, display: DisplayCoordinates, members: [UUID], names: [UUID: String],
             frames: [UUID: CGRect], source: UUID, action: DockCommandPanel.Action) {
            self.screen = screen
            self.display = display
            self.scale = screen.backingScaleFactor
            self.members = members
            self.names = names
            self.frames = frames
            self.source = source
            self.action = action
        }

        var targets: [UUID] { members.filter { $0 != source } }
        func name(_ id: UUID) -> String { names[id] ?? "Window" }
    }

    func focusControls() {
        // Let the menu finish tracking and any active Fill finish restoring
        // order before making the destination panel the keyboard owner.
        Task { [weak self] in
            await self?.placementTask?.value
            guard let self else { return }
            // A main-actor task can still run inside AppKit's menu tracking
            // loop. Transfer keyboard ownership in the ordinary event loop,
            // after the menu has returned the previous responder.
            let revision = activity
            RunLoop.main.perform(inModes: [.default]) { [weak self] in
                MainActor.assumeIsolated {
                    guard let self, self.activity == revision, self.enabled else { return }
                    self.refreshGrips()
                    if !self.grips.focus() {
                        self.notice("No exposed group controls here. Use Dock… to choose a window and an action.")
                    }
                }
            }
        }
    }

    func showCommand(_ action: DockCommandPanel.Action = .dock, member: UUID? = nil, seam: [Bool]? = nil,
                     firstStep: (DockSide, CGFloat)? = nil) {
        closeCommand()
        guard enabled else {
            if !AXIsProcessTrusted() { notice("Allow Accessibility for RichDesktop in System Settings, then try again.") }
            else if !DesktopPreferences.enabled(.windowDocking) {
                notice("Turn on window docking in RichDesktop Settings to arrange windows.")
            } else if WindowAccessibility.stageManagerEnabled {
                notice("Docking is paused in Stage Manager. Open windows individually or turn off Stage Manager to dock them.")
            } else { notice("Return to your working windows to arrange them.") }
            return
        }
        guard press == nil, grip == nil, permit == nil else { notice("Finish the current window change first."); return }
        let screen = member.flatMap { windows[$0] }.flatMap { w in
            NSScreen.screens.first { DisplayCoordinates(screen: $0)?.nativeFrame.contains(w.frame.origin) == true }
        } ?? NSScreen.main
        guard let screen, let display = DisplayCoordinates(screen: screen) else { return }
        let front = NSWorkspace.shared.frontmostApplication
        activity += 1
        let revision = activity
        Task {
            let (candidates, focused) = await Task.detached(priority: .userInitiated) {
                let candidates = WindowAccessibility.snapshot(on: display.nativeFrame)
                return (candidates.filter { Self.placementAccess($0) == .success },
                        front.flatMap { WindowAccessibility.focusedStandardWindow(in: $0, on: display.nativeFrame) })
            }.value
            guard activity == revision, enabled, press == nil, grip == nil, permit == nil else { return }
            forgetClosed(outside: candidates)
            var members: [UUID] = [], titles: [String] = [], frames: [UUID: CGRect] = [:]
            for window in candidates where !suspendedMember(window.identity) {
                if borrowed && ids[window.identity] == nil { continue }
                let id = ids[window.identity] ?? UUID()
                if let old = windows[id], !CFEqual(old.element, window.element) { continue }
                ids[window.identity] = id
                windows[id] = window
                members.append(id)
                titles.append(window.displayName)
                frames[id] = window.frame
                native.measure(window, scale: screen.backingScaleFactor, actual: window.frame.size)
            }
            guard let first = members.first else {
                notice("No movable windows here. Show a resizable document, close any sheet or separate overlapping copies.")
                return
            }
            var names: [UUID: String] = [:]
            for (index, id) in members.enumerated() {
                let title = titles[index]
                names[id] = titles.firstIndex(of: title) == titles.lastIndex(of: title) ? title :
                    title + " · " + String(index + 1) + " from front"
            }
            let preferred = member ?? focused.flatMap { ids[$0] }
            let source = preferred.flatMap { members.contains($0) ? $0 : nil } ?? first
            let c = Command(screen: screen, display: display, members: members, names: names,
                            frames: frames, source: source, action: action)
            if let seam, let id = layout.group(of: source), let group = layout.groups[id] {
                c.span = group.seams(avoiding: [], scale: c.scale).firstIndex { $0.path == seam } ?? 0
            }
            // A disappearing handle must never redirect its first arrow to
            // an unrelated window or a different divider.
            if let member, action == .move || action == .divide {
                guard source == member, let id = layout.group(of: member), let group = layout.groups[id],
                      seam == nil || group.seams(avoiding: [], scale: c.scale).contains(where: { $0.path == seam })
                else { notice("That control changed. Choose the group again."); return }
            }
            command = c
            grips.hide()
            c.panel.dismiss = { [weak self] in self?.closeCommand() }
            c.panel.choose = { [weak self] in self?.choose($0) }
            c.panel.arrow = { [weak self] in self?.step($0, amount: $1) }
            c.panel.apply = { [weak self] in self?.acceptCommand() }
            c.panel.reveal = { [weak self] in self?.revealCommandWindow(target: $0) }
            if let (side, amount) = firstStep { step(side, amount: amount) }
            else { updateCommand() }
        }
    }

    private func closeCommand() {
        guard let c = command else { return }
        command = nil
        c.panel.orderOut(nil)
        outline.clear()
        refreshGrips()
    }

    private func choose(_ field: NSPopUpButton) {
        guard let c = command, field.indexOfSelectedItem >= 0 else { return }
        let i = field.indexOfSelectedItem
        c.delta = .zero
        c.span = 0
        switch field {
        case c.panel.action: c.action = DockCommandPanel.Action.allCases[i]
        case c.panel.source: c.source = c.members[i]
        case c.panel.target: c.target = c.targets[i]
        case c.panel.side: c.side = DockSide.allCases[i]
        case c.panel.span: c.span = i
        default: return
        }
        updateCommand()
    }

    private func step(_ side: DockSide, amount: CGFloat) {
        guard let c = command else { return }
        switch c.action {
        case .dock:
            c.span = side == c.side ? (c.span + 1) % max(1, c.panel.span.numberOfItems) : 0
            c.side = side
        case .move, .divide:
            switch side {
            case .left: c.delta.x -= amount
            case .right: c.delta.x += amount
            case .above: c.delta.y -= amount
            case .below: c.delta.y += amount
            }
        default: return
        }
        updateCommand()
    }

    private func revealCommandWindow(target: Bool) {
        guard let c = command, let id = target ? c.target : c.source, let window = windows[id] else { return }
        c.revealing = true
        outline.clear()
        Task {
            let shown = await native.bringForward([window], key: window)
            guard command === c else { return }
            c.revealing = false
            updateCommand()
            if !shown { notice("Couldn’t identify that document. Separate the windows and try again.") }
        }
    }

    private func updateCommand() {
        guard let c = command else { return }
        let p = c.panel
        let groupID = layout.group(of: c.source)
        let group = groupID.flatMap { layout.groups[$0] }
        let filled = groupID.flatMap { layout.filledFrom[$0] } != nil
        let safe = c.display.nativeSafeFrame
        let drop = picture(source: c.source, frames: c.frames, safe: safe, scale: c.scale)
        let actions = DockCommandPanel.Action.allCases
        p.options(p.action, actions.map { $0 == .fill && filled ? "Back to Size" : $0.rawValue },
                  index: actions.firstIndex(of: c.action) ?? 0)
        p.options(p.source, c.members.map(c.name), index: c.members.firstIndex(of: c.source) ?? 0)
        if c.target == nil || c.target == c.source { c.target = c.targets.first }
        p.options(p.target, c.action == .dock ? c.targets.map(c.name) : [], index: c.target.flatMap { c.targets.firstIndex(of: $0) } ?? 0)
        p.options(p.side, c.action == .dock ? ["Left", "Right", "Above", "Below"] : [],
                  index: DockSide.allCases.firstIndex(of: c.side) ?? 0)
        var choices: [String] = []
        var hint = "Choose a window in an arrangement."
        var label = c.action.rawValue
        var change: DockChange?
        var pads: [DockOffer] = []
        var selected: DockOffer?
        switch c.action {
        case .dock:
            hint = "Show another resizable document here. Separate identical windows or close an attached sheet."
            if let target = c.target {
                pads = drop.offers(for: target)
                let options = drop.offers(for: target, menu: true).filter { $0.side == c.side }
                choices = options.map { $0.span.map(c.name).joined(separator: " + ") }
                if !options.indices.contains(c.span) { c.span = 0 }
                hint = "Choose Back to Size before docking into a filled group."
                if options.indices.contains(c.span) {
                    let offer = options[c.span]
                    selected = pads.first { $0.side == offer.side && $0.span == offer.span }
                    change = offer.change
                    hint = change == nil ? "Doesn’t fit here. Choose another side or include more windows." :
                        (offer.checksSize ? "Size needs checking. " : "") + "Arrows choose a side. Press again for a wider span. Return docks. Esc cancels."
                    if let join = change?.join, let detail = joinHint(join) { hint = detail + ". " + hint }
                }
            }
        case .undock:
            if let frame = c.frames[c.source], let group {
                let size = layout.looseSizes[c.source] ?? frame.size
                var loose = CGRect(x: frame.minX + 32, y: frame.minY + 32,
                                   width: min(size.width, safe.width), height: min(size.height, safe.height))
                loose.origin.x = max(safe.minX, min(loose.minX, safe.maxX - loose.width))
                loose.origin.y = max(safe.minY, min(loose.minY, safe.maxY - loose.height))
                change = drop.detached(at: loose)
                hint = "Keep this window open and separate it from the other " + String(group.tree.members.count - 1) + "."
            }
        case .move:
            if var group, let id = groupID {
                group = group.translated(by: c.delta, inside: safe, scale: c.scale) ?? group
                var next = layout
                next.groups[id] = group
                change = drop.edit("Move Group", to: next)
                hint = "Use arrows to move the group. Shift moves one point. Return places it. Esc cancels."
            }
        case .divide:
            if let group, let id = groupID {
                let seams = group.seams(avoiding: [], scale: c.scale)
                choices = seams.enumerated().map { index, seam in
                    (seam.horizontalMove ? "Vertical" : "Horizontal") + " divider " + String(index + 1)
                }
                if !seams.indices.contains(c.span) { c.span = 0 }
                if seams.indices.contains(c.span) {
                    let seam = seams[c.span]
                    let point = CGPoint(x: seam.frame.midX + c.delta.x, y: seam.frame.midY + c.delta.y)
                    if let proposed = group.dividing(seam.path, at: point, scale: c.scale)?
                        .aligned(from: group, divider: seam.path, sizing: drop.sizing, inside: safe, scale: c.scale) {
                        var next = layout
                        next.groups[id] = proposed
                        change = drop.edit("Adjust Divider", to: next)
                    }
                    hint = (seam.horizontalMove ? "Left or right" : "Up or down") + " moves this divider. Shift moves one point. Return places it."
                }
            }
        case .fill:
            if let id = groupID, group != nil {
                label = filled ? "Back to Size" : "Fill"
                change = drop.togglingFill(id)
                hint = filled ? "Keep the proportions and retire this Fill and its divider changes from Undo." :
                    "Use the display for this group. Back to Size returns it here."
            }
        case .forward:
            if group != nil { hint = "Bring these windows forward together." }
        }
        if filled && [.move, .undock, .dock].contains(c.action) {
            hint = "Choose Back to Size first."
            change = nil
        }
        // Only forget evidence for the groups in this command. Recompute
        // the picture first, even when the previous result was blocked.
        var affected: Set<UUID> = [c.source]
        if c.action == .dock, let target = c.target { affected.insert(target) }
        for id in Array(affected) {
            if let group = layout.group(of: id), let tree = layout.groups[group]?.tree {
                affected.formUnion(tree.members)
            }
        }
        p.recheck = nil
        if affected.contains(where: { drop.sizing[$0]?.hasRefusals == true }) {
            p.recheck = { [weak self, weak c] in
                guard let self, let c, self.command === c else { return }
                for id in affected {
                    if let window = self.windows[id], let frame = c.frames[id] {
                        self.native.forgetSizes(window)
                        self.native.measure(window, scale: c.scale, actual: frame.size)
                    }
                }
                self.updateCommand()
            }
        }
        p.options(p.span, choices, index: c.span)
        c.change = change
        let picture = change?.result ?? group?.plan(scale: c.scale)?.frames ?? [:]
        outline.clear()
        if !picture.isEmpty || !pads.isEmpty {
            _ = outline.show(on: c.display, scale: c.scale, source: c.source, names: c.names, offers: pads,
                             selected: selected, frames: picture, message: "", anchor: safe.origin)
        }
        p.present(hint, commit: label, available: change != nil || (c.action == .forward && group != nil), on: c.screen)
    }

    private func acceptCommand() {
        guard let c = command, !c.revealing, current(c.display, scale: c.scale), permit == nil else { return }
        let id = layout.group(of: c.source)
        if c.action == .forward, let id, let group = layout.groups[id] {
            closeCommand()
            bringForward(group)
            return
        }
        guard let change = c.change, change.before == layout, outline.displayed(by: NSApp.currentEvent?.timestamp ?? ProcessInfo.processInfo.systemUptime) else {
            notice("Check the picture, then press Return.")
            return
        }
        let returning = c.action == .fill && id.flatMap { layout.filledFrom[$0] } != nil
        let drop = picture(source: c.source, frames: c.frames, safe: c.display.nativeSafeFrame,
                            scale: c.scale)
        var divider: [Bool]?
        if c.action == .divide, let id, let group = layout.groups[id] {
            let seams = group.seams(avoiding: [], scale: c.scale)
            guard seams.indices.contains(c.span) else { return }
            divider = seams[c.span].path
        }
        var request = adjustment(change, drop: drop, group: id, divider: divider)
        request.allowsRedraw = true
        closeCommand()
        submit(request, change: change, returningFromFill: returning ? id : nil)
    }
}
