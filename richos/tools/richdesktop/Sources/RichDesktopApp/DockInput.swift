import AppKit
import Carbon

/// Only primary mouse transitions are observed at rest. During an identified
/// gesture the cancel handler compares the Escape virtual key only. No text is
/// requested. An Escape held past mouse-up still owns its matching release.
@MainActor
final class DockInput {
    struct Pointer {
        let type: CGEventType
        let point: CGPoint
        let time: CFTimeInterval
        let modified: Bool
        let clicks: Int64
        let window: CGWindowID
    }

    var pointer: ((Pointer) -> Void)?
    var cancel: ((CGPoint) -> Void)?
    var lost: (() -> Void)?
    private var mouse: CFMachPort?
    private var escape: CFMachPort?
    private var active = false
    private var released = false
    private var held = false
    private var lastPoint = CGPoint.zero

    var observing: Bool { mouse.map { CGEvent.tapIsEnabled(tap: $0) } == true }
    var ready: Bool { observing && AXIsProcessTrusted() && !IsSecureEventInputEnabled() }
    var ownsCancel: Bool { active && escape.map { CGEvent.tapIsEnabled(tap: $0) } == true }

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
        finish()
    }

    func engage() -> Bool {
        guard ready else { return false }
        if active { return ownsCancel }
        guard !held, !CGEventSource.keyState(.combinedSessionState, key: CGKeyCode(kVK_Escape)) else { return false }
        released = false
        escape = install([.keyDown, .keyUp], passive: false)
        active = escape != nil
        return ownsCancel
    }

    func finish() {
        active = false
        if !held, let escape {
            CFMachPortInvalidate(escape)
            self.escape = nil
        }
    }

    private func receive(_ type: CGEventType, _ event: CGEvent) -> Bool {
        if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
            held = false
            finish()
            lost?()
            return false
        }
        if type == .keyDown || type == .keyUp {
            guard event.getIntegerValueField(.keyboardEventKeycode) == kVK_Escape else { return false }
            if type == .keyUp {
                guard held else { return false }
                held = false
                if !active { finish() }
                return true
            }
            if held { return true }
            guard active && !released else { return false }
            held = true
            let point = lastPoint
            DispatchQueue.main.async { [weak self] in self?.cancel?(point) }
            return true
        }
        if type == .leftMouseUp { released = true }
        lastPoint = event.location
        let modifiers: CGEventFlags = [.maskCommand, .maskControl, .maskAlternate, .maskShift, .maskSecondaryFn]
        let sample = Pointer(type: type, point: lastPoint, time: Double(event.timestamp) / 1_000_000_000,
                             modified: !event.flags.intersection(modifiers).isEmpty,
                             clicks: event.getIntegerValueField(.mouseEventClickState),
                             window: CGWindowID(truncatingIfNeeded: event.getIntegerValueField(.mouseEventWindowUnderMousePointerThatCanHandleThisEvent)))
        // Preserve ordering with cancel. No drawing or app query runs in the callback.
        DispatchQueue.main.async { [weak self] in self?.pointer?(sample) }
        return false
    }

    deinit {
        if let mouse { CFMachPortInvalidate(mouse) }
        if let escape { CFMachPortInvalidate(escape) }
    }
}
