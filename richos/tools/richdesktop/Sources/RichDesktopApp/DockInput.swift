import AppKit
import Carbon
import RichDesktopCore

/// All taps share one worker so a busy app, a menu or a slow paint cannot
/// hold up keyboard delivery. Only the mouse-down needs dispatch ordering
/// ahead of the native move. Motion and release are passive. Escape is
/// observed only during an identified gesture and its owed key release.
final class DockInput: @unchecked Sendable {
    enum DirectGesture {
        case sweep, resize, edgeResize

        var resizes: Bool { self != .sweep }
    }

    private struct MagneticMove {
        let press: UInt64
        let start: CGPoint
        let frame: CGRect
        let safe: CGRect
        let screen: CGRect
        var peers: [WindowOrderEntry]
        var magnet = WindowMagnet()
    }

    private var magneticMove: MagneticMove?

    func followMagnet(press: UInt64, start: CGPoint, frame: CGRect, safe: CGRect, screen: CGRect,
                      peers: [WindowOrderEntry]) {
        lock.withLock {
            guard keys.press == press else { return }
            if let current = magneticMove, current.press == press, current.safe == safe, current.screen == screen, current.frame == frame {
                magneticMove?.peers = peers
            } else {
                magneticMove = MagneticMove(press: press, start: start, frame: frame, safe: safe, screen: screen, peers: peers)
            }
        }
    }

    func clearMagnet() { lock.withLock { magneticMove = nil } }

    private let direct: Bool
    private var directAreas: [CGRect] = []
    private var resizeExcluded = Set<CGWindowID>()
    private var resizeMembers: Set<CGWindowID>?
    private var compactEdgeTargets = Set<CGWindowID>()
    private var observesNativeEdges = false
    private var pendingEdge: WindowOrderEntry?
    private var pendingSharedEdge: WindowEdge?
    private var claimedGesture: DirectGesture?
    private var pendingDirectPress: CGEvent?
    private var armedGesture: DirectGesture?
    private static let armedPress = UInt64.max

    init(direct: Bool = false) { self.direct = direct }

    func setDirectAreas(_ areas: [CGRect]) {
        lock.withLock { directAreas = areas }
    }

    func observeNativeEdges(_ enabled: Bool, excluding: Set<CGWindowID>, within members: Set<CGWindowID>?) {
        lock.withLock {
            observesNativeEdges = enabled
            resizeExcluded = excluding
            resizeMembers = members
        }
    }

    func setCompactEdgeTargets(_ numbers: Set<CGWindowID>) {
        lock.withLock { compactEdgeTargets = numbers }
    }

    func arm(_ gesture: DirectGesture) -> Bool {
        guard direct, ready else { return false }
        return lock.withLock {
            guard let loop, !directAreas.isEmpty, claimedGesture == nil, keys.owner == nil, !keys.held else { return false }
            if !enabled(escape) { escape = install([.keyDown, .keyUp], passive: false, on: loop) }
            guard enabled(escape) else { return false }
            keys.pointer(Self.armedPress)
            guard keys.engage(Self.armedPress) else { return false }
            armedGesture = gesture
            return true
        }
    }

    struct Pointer {
        let type: CGEventType
        let point: CGPoint
        let press: UInt64
        let secureAtPress: Bool
        let time: CFTimeInterval
        let modified: Bool
        let clicks: Int64
        let pressedWindow: WindowOrderEntry?
        let gesture: DirectGesture?
        let sharedEdge: WindowEdge?
    }

    @MainActor var windowAtPress: ((CGPoint) -> CGWindowID?)?
    @MainActor var pointer: ((Pointer) -> Void)?
    @MainActor var cancel: ((CGPoint) -> Void)?
    @MainActor var lost: (() -> Void)?

    // The lock protects tap lifetime and the small cancellation state only.
    // No AppKit, Accessibility, drawing or main queue waits under this lock.
    private let lock = NSLock()
    private var loop: CFRunLoop?
    private var starting = false
    private var down: CFMachPort?
    private var mouse: CFMachPort?
    private var escape: CFMachPort?
    private var keys = DockCancel()
    private var lastPoint = CGPoint.zero
    private var generation = 0

    private func enabled(_ port: CFMachPort?) -> Bool {
        port.map { CFMachPortIsValid($0) && CGEvent.tapIsEnabled(tap: $0) } == true
    }

    var observing: Bool { lock.withLock { enabled(down) && (direct || enabled(mouse)) } }
    var unavailableReason: String? {
        if !observing { return "Pointer observation stopped" }
        if !AXIsProcessTrusted() { return "Accessibility access is off" }
        if IsSecureEventInputEnabled() { return "Secure input is active" }
        return nil
    }
    var ready: Bool { unavailableReason == nil }
    var ownsCancel: Bool { lock.withLock { keys.owner != nil && enabled(escape) } }
    func stillDown(_ press: UInt64) -> Bool { lock.withLock { keys.press == press } }

    private func install(_ types: [CGEventType], passive: Bool, on loop: CFRunLoop) -> CFMachPort? {
        let mask = types.reduce(CGEventMask(0)) { $0 | 1 << $1.rawValue }
        guard let port = CGEvent.tapCreate(tap: .cgSessionEventTap, place: .headInsertEventTap,
                options: passive ? .listenOnly : .defaultTap, eventsOfInterest: mask,
                callback: { proxy, type, event, context in
                    guard let context else { return Unmanaged.passUnretained(event) }
                    let input = Unmanaged<DockInput>.fromOpaque(context).takeUnretainedValue()
                    return input.receive(proxy, type, event) ? nil : Unmanaged.passUnretained(event)
                }, userInfo: Unmanaged.passUnretained(self).toOpaque()),
              let source = CFMachPortCreateRunLoopSource(nil, port, 0) else { return nil }
        CFRunLoopAddSource(loop, source, .defaultMode)
        CFRunLoopWakeUp(loop)
        return port
    }

    func start() {
        guard AXIsProcessTrusted() else { return }
        lock.withLock {
            guard !starting, !enabled(down) || (!direct && !enabled(mouse)) else { return }
            stopLocked()
            if let loop { installMouse(on: loop); return }
            starting = true
            let worker = Thread { [weak self] in
                let loop = CFRunLoopGetCurrent()!
                guard let started = self?.begin(on: loop), started else { return }
                // Retain the callback owner throughout each run loop turn.
                while self?.runOneTurn() == true {}
            }
            worker.name = "RichDesktop window gestures"
            worker.qualityOfService = .userInteractive
            worker.start()
        }
    }

    private func begin(on loop: CFRunLoop) -> Bool {
        lock.withLock {
            guard starting, self.loop == nil else { return false }
            starting = false
            self.loop = loop
            installMouse(on: loop)
            return true
        }
    }

    private func installMouse(on loop: CFRunLoop) {
        if direct {
            // Claim the whole mouse sequence on one tap. Leaving a drag
            // or release in the app after swallowing its press is unsafe.
            down = install([.leftMouseDown, .leftMouseDragged, .leftMouseUp], passive: false, on: loop)
        } else {
            mouse = install([.leftMouseDragged, .leftMouseUp], passive: false, on: loop)
            down = install([.leftMouseDown], passive: false, on: loop)
        }
        if down == nil || (!direct && mouse == nil) { stopLocked() }
        let installed = down != nil
        DispatchQueue.main.async {
            DesktopTiming.record(.dockInput, span: DesktopTiming.Span(), outcome: installed ? .complete : .unavailable)
        }
    }

    private func runOneTurn() -> Bool {
        let active = lock.withLock {
            if down == nil && escape == nil { loop = nil; return false }
            return true
        }
        if active {
            withExtendedLifetime(self) {
                autoreleasepool { _ = CFRunLoopRunInMode(.defaultMode, 1, true) }
            }
        }
        return active
    }

    func stop() { lock.withLock { stopLocked() } }

    private func stopLocked() {
        generation &+= 1
        starting = false
        if let down { CFMachPortInvalidate(down) }
        down = nil
        if let mouse { CFMachPortInvalidate(mouse) }
        mouse = nil
        claimedGesture = nil
        pendingDirectPress = nil
        pendingEdge = nil
        pendingSharedEdge = nil
        armedGesture = nil
        keys.pointer(nil)
        magneticMove = nil
        finishLocked()
        if let loop { CFRunLoopWakeUp(loop) }
    }

    func engage(_ press: UInt64) -> Bool {
        guard ready else { return false }
        return lock.withLock {
            guard let loop, !CGEventSource.keyState(.combinedSessionState, key: CGKeyCode(kVK_Escape)),
                  keys.engage(press) else { return false }
            escape = install([.keyDown, .keyUp], passive: false, on: loop)
            guard enabled(escape) else { finishLocked(); return false }
            return true
        }
    }

    func finish() { lock.withLock { finishLocked() } }

    private func finishLocked() {
        armedGesture = nil
        if keys.press == Self.armedPress { keys.pointer(nil) }
        keys.finish()
        if !keys.held, let escape {
            CFMachPortInvalidate(escape)
            self.escape = nil
        }
    }

    private func receive(_ proxy: CGEventTapProxy, _ type: CGEventType, _ event: CGEvent) -> Bool {
        if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
            lock.withLock {
                if !enabled(escape) { keys = DockCancel() }
                stopLocked()
            }
            DispatchQueue.main.async { [weak self] in self?.lost?() }
            return false
        }
        if type == .keyDown || type == .keyUp {
            guard event.getIntegerValueField(.keyboardEventKeycode) == kVK_Escape else { return false }
            return lock.withLock {
                let action = keys.escape(down: type == .keyDown,
                                         repeating: event.getIntegerValueField(.keyboardEventAutorepeat) != 0)
                if keys.owner == nil && !keys.held { finishLocked() }
                if action == .cancel {
                    armedGesture = nil
                    pendingDirectPress = nil
                    pendingEdge = nil
                    pendingSharedEdge = nil
                    let point = lastPoint
                    let owner = keys.owner
                    DispatchQueue.main.async { [weak self] in
                        guard let self, self.lock.withLock({ self.keys.owner == owner }) else { return }
                        self.cancel?(point)
                    }
                }
                return action != .pass
            }
        }
        let point = event.location
        let modifiers: CGEventFlags = [.maskCommand, .maskControl, .maskAlternate, .maskShift, .maskSecondaryFn]
        let flags = event.flags.intersection(modifiers)
        let secure = type == .leftMouseDown && IsSecureEventInputEnabled()
        let count = event.getIntegerValueField(.mouseEventClickState)
        let target = CGWindowID(truncatingIfNeeded: event.getIntegerValueField(.mouseEventWindowUnderMousePointerThatCanHandleThisEvent))
        var edge: WindowOrderEntry?
        var sharedEdge: WindowEdge?
        if direct, type == .leftMouseDown, count == 1, flags.isEmpty, !secure {
            let context = lock.withLock { () -> (CGRect, Set<CGWindowID>, Set<CGWindowID>, Set<CGWindowID>?)? in
                guard observesNativeEdges, armedGesture == nil,
                      let area = directAreas.first(where: { $0.contains(point) }) else { return nil }
                return (area, compactEdgeTargets, resizeExcluded, resizeMembers)
            }
            if let (area, compacts, excluded, members) = context {
                let ownProcess = ProcessInfo.processInfo.processIdentifier
                let hit = target > 0 ? WindowAccessibility.row(target) : nil
                let possibleGap = hit.map { $0.process == ownProcess || !$0.frame.contains(point) } ?? true
                let rows = possibleGap || !compacts.isEmpty ? WindowAccessibility.order() : []
                let painted = rows.first { $0.frame.contains(point) }
                let eligible: (WindowOrderEntry) -> Bool = { row in
                    compacts.contains(row.number) || (row.process != ownProcess &&
                        !excluded.contains(row.number) && members?.contains(row.number) != false)
                }
                // WindowServer can route the space between two resize borders to
                // the wallpaper/backdrop or to only one of the neighboring apps.
                if possibleGap, let grab = ConnectedWindowLine.grab(at: point, in: rows, on: area, eligible: eligible),
                   compacts.contains(grab.row.number) || WindowAccessibility.desktopAccess(to: grab.row) == .available {
                    edge = grab.row
                    sharedEdge = grab.edge
                // WindowServer may route a press just inside a compact tile
                // to a touching native window's outside resize border.
                } else if let painted, compacts.contains(painted.number),
                   DesktopResizeDrag.isAtEdge(point, of: painted.frame),
                   rows.contains(where: { row in
                       row.process != ownProcess &&
                       (target == 0 || target == painted.number || target == row.number) &&
                       !row.frame.contains(point) && row.frame.insetBy(dx: -6, dy: -6).contains(point)
                   }) {
                    edge = painted
                } else {
                    // Before WindowServer supplies a target, use the first
                    // painted window, exactly as for a native title press.
                    if let row = target > 0 ? hit : painted, row.process != ownProcess, eligible(row),
                       row.frame.insetBy(dx: -4, dy: -4).contains(point),
                       !row.frame.insetBy(dx: 4, dy: 4).contains(point),
                       WindowAccessibility.desktopAccess(to: row) == .available { edge = row }
                }
            }
        }
        var consume = false
        var click: CGEvent?
        var start: CGPoint?
        var initialEdge: WindowOrderEntry?
        var initialSharedEdge: WindowEdge?
        let state: (UInt64, Int, DirectGesture?)? = lock.withLock {
            guard down != nil else { return nil }
            if type == .leftMouseDown {
                if direct {
                    claimedGesture = nil
                    guard let gesture = armedGesture ?? edge.map({ _ in DirectGesture.edgeResize }) else { return nil }
                    if gesture == .edgeResize {
                        guard let loop else { return nil }
                        if !enabled(escape) { escape = install([.keyDown, .keyUp], passive: false, on: loop) }
                        guard enabled(escape) else { return nil }
                    }
                    guard !secure, directAreas.contains(where: { $0.contains(point) }),
                          let copy = event.copy() else {
                        // Pass this press through and end the visible mode.
                        finishLocked()
                        DispatchQueue.main.async { [weak self] in self?.lost?() }
                        return nil
                    }
                    self.armedGesture = nil
                    claimedGesture = gesture
                    pendingDirectPress = copy
                    pendingEdge = gesture == .edgeResize ? edge : nil
                    pendingSharedEdge = gesture == .edgeResize ? sharedEdge : nil
                    keys.finish()
                    keys.pointer(event.timestamp)
                    _ = keys.engage(event.timestamp)
                    consume = true
                    return nil
                }
                keys.pointer(event.timestamp)
                magneticMove = nil
            }
            let gesture = claimedGesture
            if direct && gesture == nil { return nil }
            guard let press = keys.press else { return nil }
            if let pending = pendingDirectPress {
                if type == .leftMouseUp {
                    // Keep the original flags, click count and target. Post
                    // the down beyond our tap before forwarding the up.
                    click = pending
                    pendingDirectPress = nil
                    pendingEdge = nil
                    pendingSharedEdge = nil
                    claimedGesture = nil
                    keys.pointer(nil)
                    DispatchQueue.main.async { [weak self] in self?.lost?() }
                    return nil
                }
                consume = true
                let origin = pending.location
                guard hypot(point.x - origin.x, point.y - origin.y) >= 4 else { return nil }
                start = origin
                initialEdge = pendingEdge
                initialSharedEdge = pendingSharedEdge
                pendingEdge = nil
                pendingSharedEdge = nil
                pendingDirectPress = nil
            }
            if var follow = magneticMove, follow.press == press, flags.isEmpty,
               follow.safe.insetBy(dx: 3, dy: 3).contains(point) {
                let raw = follow.frame.offsetBy(dx: point.x - follow.start.x, dy: point.y - follow.start.y)
                let aligned = follow.magnet.moving(raw, beside: follow.peers, inside: follow.safe, screen: follow.screen)
                event.location = CGPoint(x: point.x + aligned.minX - raw.minX, y: point.y + aligned.minY - raw.minY)
                magneticMove = follow
            }
            if type == .leftMouseUp {
                keys.pointer(nil)
                claimedGesture = nil
                magneticMove = nil
            }
            lastPoint = point
            return (press, generation, gesture)
        }
        guard let (press, generation, gesture) = state else {
            if let click {
                click.tapPostEvent(proxy)
                DispatchQueue.main.async { [weak self] in self?.lost?() }
            }
            return consume
        }
        let modified = !flags.isEmpty
        let clicks = event.getIntegerValueField(.mouseEventClickState)
        let time = Double(event.timestamp) / 1_000_000_000
        let number = target
        // Capture native bounds before forwarding the press. Only the fallback
        // click-through test needs AppKit. Match it to this frozen list.
        let rows: [WindowOrderEntry]
        if direct || type != .leftMouseDown { rows = [] }
        else if number == 0 { rows = WindowAccessibility.order().filter { $0.frame.contains(point) } }
        else { rows = [WindowAccessibility.row(number)].compactMap { $0 } }
        let initial = start.map {
            Pointer(type: .leftMouseDown, point: $0, press: press, secureAtPress: false,
                    time: Double(press) / 1_000_000_000, modified: gesture != .edgeResize, clicks: 1,
                    pressedWindow: initialEdge, gesture: gesture, sharedEdge: initialSharedEdge)
        }
        DispatchQueue.main.async { [weak self] in
            guard let self, self.lock.withLock({ self.generation == generation }) else { return }
            var hit: CGWindowID? = number
            if type == .leftMouseDown && number == 0 {
                hit = self.windowAtPress?(point)
                // AppKit can return no click target on a secondary display.
                // Keep the first painted window as a candidate for the same
                // Accessibility title verification, never a window behind it.
                if hit == nil && !CGDisplayBounds(CGMainDisplayID()).contains(point) {
                    hit = rows.first?.number
                }
            }
            if let initial { self.pointer?(initial) }
            self.pointer?(Pointer(type: type, point: point, press: press, secureAtPress: secure,
                                  time: time, modified: modified, clicks: clicks,
                                  pressedWindow: rows.first { $0.number == hit }, gesture: gesture, sharedEdge: nil))
        }
        return direct
    }

    deinit {
        if let down { CFMachPortInvalidate(down) }
        if let mouse { CFMachPortInvalidate(mouse) }
        if let escape { CFMachPortInvalidate(escape) }
    }
}
