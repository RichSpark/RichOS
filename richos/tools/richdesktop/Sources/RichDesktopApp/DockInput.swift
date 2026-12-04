import AppKit
import Carbon
import RichDesktopCore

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

    var windowAtPress: ((CGPoint) -> WindowOrderEntry?)?
    var pointer: ((Pointer) -> Void)?
    var cancel: ((CGPoint) -> Void)?
    var lost: (() -> Void)?
    private var mouse: CFMachPort?
    private var escape: CFMachPort?
    private var keys = DockCancel()
    private var lastPoint = CGPoint.zero

    var observing: Bool { mouse.map { CGEvent.tapIsEnabled(tap: $0) } == true }
    var ready: Bool { observing && AXIsProcessTrusted() && !IsSecureEventInputEnabled() }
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
        if let mouse { CFMachPortInvalidate(mouse) }
        mouse = install([.leftMouseDown, .leftMouseDragged, .leftMouseUp], passive: true)
    }

    func stop() {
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
        // Freeze only the native window number and bounds before dispatching
        // any work. A continuous drag may leave the press location immediately.
        // This calls WindowServer only. No app receives an AX query here.
        let row = type == .leftMouseDown ? windowAtPress?(lastPoint) : nil
        let number = CGWindowID(truncatingIfNeeded: event.getIntegerValueField(.mouseEventWindowUnderMousePointerThatCanHandleThisEvent))
        let sample = Pointer(type: type, point: lastPoint, press: press,
                             secureAtPress: type == .leftMouseDown && IsSecureEventInputEnabled(),
                             time: Double(event.timestamp) / 1_000_000_000,
                             modified: !event.flags.intersection(modifiers).isEmpty,
                             clicks: event.getIntegerValueField(.mouseEventClickState),
                             pressedWindow: number == 0 || number == row?.number ? row : nil)
        // Preserve ordering with cancel. No drawing or app query runs in the callback.
        DispatchQueue.main.async { [weak self] in self?.pointer?(sample) }
        return false
    }

    deinit {
        if let mouse { CFMachPortInvalidate(mouse) }
        if let escape { CFMachPortInvalidate(escape) }
    }
}
