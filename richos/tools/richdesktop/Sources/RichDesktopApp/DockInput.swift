import AppKit
import Carbon
import RichDesktopCore

/// WindowServer may deliver the first movement before a passive observer
/// receives mouse-down. Sample the starting bounds in dispatch order. Only
/// mouse-down takes this path. Always pass it through unchanged. The worker
/// never waits for the main thread, Accessibility or a target application.
private final class PressBounds: @unchecked Sendable {
    private let lock = NSLock()
    private var sample: (UInt64, [WindowOrderEntry])?

    func install() -> CFMachPort? {
        guard let port = CGEvent.tapCreate(tap: .cgSessionEventTap, place: .headInsertEventTap,
                options: .defaultTap, eventsOfInterest: 1 << CGEventType.leftMouseDown.rawValue,
                callback: { _, type, event, context in
                    if type == .leftMouseDown, let context {
                        Unmanaged<PressBounds>.fromOpaque(context).takeUnretainedValue().capture(event)
                    }
                    return Unmanaged.passUnretained(event)
                }, userInfo: Unmanaged.passUnretained(self).toOpaque()),
              let source = CFMachPortCreateRunLoopSource(nil, port, 0) else { return nil }
        let worker = Thread { [self] in
            withExtendedLifetime(self) {
                CFRunLoopAddSource(CFRunLoopGetCurrent(), source, .defaultMode)
                while CFMachPortIsValid(port) {
                    autoreleasepool { _ = CFRunLoopRunInMode(.defaultMode, 1, true) }
                }
            }
        }
        worker.name = "RichDesktop press bounds"
        worker.qualityOfService = .userInteractive
        worker.start()
        return port
    }

    private func capture(_ event: CGEvent) {
        let number = CGWindowID(truncatingIfNeeded: event.getIntegerValueField(.mouseEventWindowUnderMousePointerThatCanHandleThisEvent))
        let point = event.location
        let rows = number == 0 ? WindowAccessibility.order().filter { $0.frame.contains(point) }
            : [WindowAccessibility.row(number)].compactMap { $0 }
        lock.withLock { sample = (event.timestamp, rows) }
    }

    func take(_ timestamp: UInt64, number: CGWindowID?) -> WindowOrderEntry? {
        lock.withLock {
            guard let (time, rows) = sample, time == timestamp else { return nil }
            sample = nil
            return rows.first { $0.number == number }
        }
    }
}

/// Only primary mouse transitions are observed at rest. During an identified
/// gesture the cancel handler compares the Escape virtual key only. No text is
/// requested. An Escape held past mouse-up still owns its matching release.
@MainActor
final class DockInput {
    struct Pointer {
        let type: CGEventType
        let point: CGPoint
        let press: UInt64
        let secureAtPress: Bool
        let time: CFTimeInterval
        let modified: Bool
        let clicks: Int64
        let pressedWindow: WindowOrderEntry?
    }

    var windowAtPress: ((CGPoint) -> CGWindowID?)?
    var pointer: ((Pointer) -> Void)?
    var cancel: ((CGPoint) -> Void)?
    var lost: (() -> Void)?
    private let bounds = PressBounds()
    private var down: CFMachPort?
    private var mouse: CFMachPort?
    private var escape: CFMachPort?
    private var keys = DockCancel()
    private var lastPoint = CGPoint.zero

    var observing: Bool {
        guard let down, let mouse else { return false }
        return CGEvent.tapIsEnabled(tap: down) && CGEvent.tapIsEnabled(tap: mouse)
    }
    var unavailableReason: String? {
        if !observing { return "Pointer observation stopped" }
        if !AXIsProcessTrusted() { return "Accessibility access is off" }
        if IsSecureEventInputEnabled() { return "Secure input is active" }
        return nil
    }

    var ready: Bool { unavailableReason == nil }
    var ownsCancel: Bool { keys.owner != nil && escape.map { CGEvent.tapIsEnabled(tap: $0) } == true }

    private func install(_ types: [CGEventType], passive: Bool) -> CFMachPort? {
        let mask = types.reduce(CGEventMask(0)) { $0 | 1 << $1.rawValue }
        guard let port = CGEvent.tapCreate(tap: .cgSessionEventTap, place: .headInsertEventTap,
                options: passive ? .listenOnly : .defaultTap, eventsOfInterest: mask,
                callback: { _, type, event, context in
                    guard let context else { return Unmanaged.passUnretained(event) }
                    return MainActor.assumeIsolated {
                        let input = Unmanaged<DockInput>.fromOpaque(context).takeUnretainedValue()
                        return input.receive(type, event) ? nil : Unmanaged.passUnretained(event)
                    }
                }, userInfo: Unmanaged.passUnretained(self).toOpaque()),
              let source = CFMachPortCreateRunLoopSource(nil, port, 0) else { return nil }
        CFRunLoopAddSource(CFRunLoopGetMain(), source, .commonModes)
        return port
    }

    func start() {
        guard !observing, AXIsProcessTrusted() else { return }
        stop()
        mouse = install([.leftMouseDown, .leftMouseDragged, .leftMouseUp], passive: true)
        // Install last, ahead of the passive observer at the same tap.
        if mouse != nil { down = bounds.install() }
        if down == nil { stop() }
    }

    func stop() {
        if let down { CFMachPortInvalidate(down) }
        down = nil
        if let mouse { CFMachPortInvalidate(mouse) }
        mouse = nil
        keys.pointer(nil)
        finish()
    }

    func stillDown(_ press: UInt64) -> Bool { keys.press == press }

    func engage(_ press: UInt64) -> Bool {
        guard ready, !CGEventSource.keyState(.combinedSessionState, key: CGKeyCode(kVK_Escape)),
              keys.engage(press) else { return false }
        escape = install([.keyDown, .keyUp], passive: false)
        guard ownsCancel else { finish(); return false }
        return true
    }

    func finish() {
        keys.finish()
        if !keys.held, let escape {
            CFMachPortInvalidate(escape)
            self.escape = nil
        }
    }

    private func receive(_ type: CGEventType, _ event: CGEvent) -> Bool {
        if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
            keys = DockCancel()
            finish()
            lost?()
            return false
        }
        if type == .keyDown || type == .keyUp {
            guard event.getIntegerValueField(.keyboardEventKeycode) == kVK_Escape else { return false }
            let action = keys.escape(down: type == .keyDown,
                                     repeating: event.getIntegerValueField(.keyboardEventAutorepeat) != 0)
            if keys.owner == nil && !keys.held { finish() }
            if action == .cancel {
                let point = lastPoint
                let owner = keys.owner
                DispatchQueue.main.async { [weak self] in
                    guard let self, self.keys.owner == owner else { return }
                    self.cancel?(point)
                }
            }
            return action != .pass
        }
        if type == .leftMouseDown { keys.pointer(event.timestamp) }
        guard let press = keys.press else { return false }
        if type == .leftMouseUp { keys.pointer(nil) }
        lastPoint = event.location
        let modifiers: CGEventFlags = [.maskCommand, .maskControl, .maskAlternate, .maskShift, .maskSecondaryFn]
        var row: WindowOrderEntry?
        if type == .leftMouseDown {
            let number = CGWindowID(truncatingIfNeeded: event.getIntegerValueField(.mouseEventWindowUnderMousePointerThatCanHandleThisEvent))
            row = bounds.take(event.timestamp, number: number == 0 ? windowAtPress?(lastPoint) : number)
        }
        let sample = Pointer(type: type, point: lastPoint, press: press,
                             secureAtPress: type == .leftMouseDown && IsSecureEventInputEnabled(),
                             time: Double(event.timestamp) / 1_000_000_000,
                             modified: !event.flags.intersection(modifiers).isEmpty,
                             clicks: event.getIntegerValueField(.mouseEventClickState),
                             pressedWindow: row)
        // Preserve ordering with cancel. No drawing or app query runs in the callback.
        DispatchQueue.main.async { [weak self] in self?.pointer?(sample) }
        return false
    }

    deinit {
        if let down { CFMachPortInvalidate(down) }
        if let mouse { CFMachPortInvalidate(mouse) }
        if let escape { CFMachPortInvalidate(escape) }
    }
}
