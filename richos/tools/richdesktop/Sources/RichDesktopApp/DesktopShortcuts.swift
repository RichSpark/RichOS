import AppKit
import Carbon
import Combine

@MainActor
final class DesktopShortcuts: ObservableObject {
    enum Command: UInt32, CaseIterable {
        case overview = 1, desktop, stepOut, stepIn, back, forward, save, saved, layoutUndo, dock, fill, desktopSweep, desktopResize

        var title: String {
            switch self {
            case .overview: return "Overview"
            case .desktop: return "Desktop"
            case .stepOut: return "Step Out"
            case .stepIn: return "Step In"
            case .back: return "Back"
            case .forward: return "Forward"
            case .save: return "Save This View"
            case .saved: return "Saved Views"
            case .layoutUndo: return "Undo Layout Change"
            case .dock: return "Dock…"
            case .fill: return "Fill or Back to Size"
            case .desktopSweep: return "Sweep Desktop Windows"
            case .desktopResize: return "Resize Desktop Window"
            }
        }

        var chord: (code: UInt32, modifiers: UInt32, label: String) {
            let navigation = UInt32(controlKey | optionKey)
            switch self {
            case .overview: return (UInt32(kVK_Space), navigation, "⌃⌥Space")
            case .desktop: return (UInt32(kVK_ANSI_D), navigation, "⌃⌥D")
            case .stepOut: return (UInt32(kVK_UpArrow), navigation, "⌃⌥↑")
            case .stepIn: return (UInt32(kVK_DownArrow), navigation, "⌃⌥↓")
            case .back: return (UInt32(kVK_ANSI_LeftBracket), navigation, "⌃⌥[")
            case .forward: return (UInt32(kVK_ANSI_RightBracket), navigation, "⌃⌥]")
            case .save: return (UInt32(kVK_ANSI_S), UInt32(optionKey | cmdKey), "⌥⌘S")
            case .saved: return (UInt32(kVK_Space), UInt32(optionKey), "⌥Space")
            case .layoutUndo: return (UInt32(kVK_ANSI_Z), navigation, "⌃⌥Z")
            case .dock: return (UInt32(kVK_ANSI_K), navigation, "⌃⌥K")
            case .fill: return (UInt32(kVK_ANSI_F), navigation, "⌃⌥F")
            case .desktopSweep: return (UInt32(kVK_ANSI_S), navigation, "⌃⌥S")
            case .desktopResize: return (UInt32(kVK_ANSI_R), navigation, "⌃⌥R")
            }
        }
    }

    private static let signature: UInt32 = 0x5244534B
    private struct Custom: Codable {
        let code: UInt32
        let modifiers: UInt32
        let key: String

        var flags: NSEvent.ModifierFlags {
            var flags: NSEvent.ModifierFlags = []
            if modifiers & UInt32(controlKey) != 0 { flags.insert(.control) }
            if modifiers & UInt32(optionKey) != 0 { flags.insert(.option) }
            if modifiers & UInt32(shiftKey) != 0 { flags.insert(.shift) }
            if modifiers & UInt32(cmdKey) != 0 { flags.insert(.command) }
            return flags
        }

        var label: String {
            let flags = flags
            let prefix = [(NSEvent.ModifierFlags.control, "⌃"), (.option, "⌥"), (.shift, "⇧"), (.command, "⌘")]
                .filter { flags.contains($0.0) }.map(\.1).joined()
            let names = [" ": "Space", "\t": "Tab", "\r": "Return", "\u{7f}": "Delete",
                         "\u{f700}": "↑", "\u{f701}": "↓", "\u{f702}": "←", "\u{f703}": "→"]
            if let value = key.unicodeScalars.first?.value, (0xf704...0xf726).contains(value) {
                return prefix + "F" + String(value - 0xf703)
            }
            return prefix + (names[key] ?? key.uppercased())
        }
    }

    private var handler: EventHandlerRef?
    private var registrations: [Command: EventHotKeyRef] = [:]
    private var custom: [UInt32: Custom] = [:]
    private var recorder: Any?
    @Published private(set) var recording: Command?
    @Published private(set) var feedback: String?
    var changed: (() -> Void)?
    private let perform: (Command) -> Void

    init(perform: @escaping (Command) -> Void) {
        self.perform = perform
        if let data = DesktopPreferences.shortcutData {
            custom = (try? JSONDecoder().decode([UInt32: Custom].self, from: data)) ?? [:]
        }
        let target = GetApplicationEventTarget()
        var eventType = EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed))
        let context = Unmanaged.passUnretained(self).toOpaque()
        guard InstallEventHandler(target, { _, event, pointer in
            guard let event, let pointer else { return OSStatus(eventNotHandledErr) }
            var key = EventHotKeyID()
            let result = GetEventParameter(event, EventParamName(kEventParamDirectObject), EventParamType(typeEventHotKeyID),
                                           nil, MemoryLayout<EventHotKeyID>.size, nil, &key)
            guard result == noErr else { return result }
            return MainActor.assumeIsolated {
                guard key.signature == DesktopShortcuts.signature, let command = Command(rawValue: key.id) else {
                    return OSStatus(eventNotHandledErr)
                }
                let shortcuts = Unmanaged<DesktopShortcuts>.fromOpaque(pointer).takeUnretainedValue()
                if shortcuts.recording == command { shortcuts.cancelRecording() }
                else if shortcuts.recording != nil { shortcuts.feedback = "Already assigned to " + command.title + "." }
                else { shortcuts.perform(command) }
                return noErr
            }
        }, 1, &eventType, context, &handler) == noErr else { return }
        refresh()
    }

    // VoiceOver uses Control-Option, including Space to press a control.
    // Leave those chords to the system even if Carbon would grant them.
    func refresh() {
        guard handler != nil else { return }
        objectWillChange.send()
        for command in Command.allCases {
            let chord = chord(for: command)
            if reservedForVoiceOver(chord.modifiers) {
                if let old = registrations.removeValue(forKey: command) { UnregisterEventHotKey(old) }
                continue
            }
            guard !isRegistered(command) else { continue }
            if let registration = register(command, code: chord.code, modifiers: chord.modifiers) {
                registrations[command] = registration
            } else {
                NSLog("RichDesktop shortcut unavailable: %@", command.title)
            }
        }
    }

    private func register(_ command: Command, code: UInt32, modifiers: UInt32) -> EventHotKeyRef? {
        guard handler != nil, !reservedForVoiceOver(modifiers) else { return nil }
        var registration: EventHotKeyRef?
        let id = EventHotKeyID(signature: Self.signature, id: command.rawValue)
        let status = RegisterEventHotKey(code, modifiers, id, GetApplicationEventTarget(),
                                        UInt32(kEventHotKeyExclusive), &registration)
        return status == noErr ? registration : nil
    }

    private func reservedForVoiceOver(_ modifiers: UInt32) -> Bool {
        let voice = UInt32(controlKey | optionKey)
        return NSWorkspace.shared.isVoiceOverEnabled && modifiers & voice == voice
    }

    func chord(for command: Command) -> (code: UInt32, modifiers: UInt32, label: String) {
        guard let binding = custom[command.rawValue] else { return command.chord }
        return (binding.code, binding.modifiers, binding.label)
    }

    func menuKey(for command: Command) -> (String, NSEvent.ModifierFlags)? {
        custom[command.rawValue].map { ($0.key, $0.flags) }
    }

    func isCustom(_ command: Command) -> Bool { custom[command.rawValue] != nil }

    func record(_ command: Command) {
        cancelRecording()
        recording = command
        recorder = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            let code = event.keyCode
            let repeating = event.isARepeat
            let rawFlags = event.modifierFlags.rawValue
            let key = event.charactersIgnoringModifiers?.lowercased()
            let handled = MainActor.assumeIsolated { () -> Bool in
                guard let self, self.recording == command else { return false }
                if code == kVK_Escape {
                    self.cancelRecording()
                } else if !repeating {
                    self.record(code: code, flags: NSEvent.ModifierFlags(rawValue: rawFlags), key: key, for: command)
                }
                return true
            }
            return handled ? nil : event
        }
    }

    func cancelRecording() {
        if let recorder { NSEvent.removeMonitor(recorder) }
        recorder = nil
        recording = nil
        feedback = nil
    }

    func reset(_ command: Command) {
        cancelRecording()
        if replace(command, with: nil) { changed?() }
    }

    private func record(code: UInt16, flags: NSEvent.ModifierFlags, key: String?, for command: Command) {
        var modifiers: UInt32 = 0
        if flags.contains(.control) { modifiers |= UInt32(controlKey) }
        if flags.contains(.option) { modifiers |= UInt32(optionKey) }
        if flags.contains(.command) { modifiers |= UInt32(cmdKey) }
        guard modifiers != 0, let key, key.count == 1 else {
            feedback = "Press a key with Control, Option or Command."
            return
        }
        if flags.contains(.shift) { modifiers |= UInt32(shiftKey) }
        if replace(command, with: Custom(code: UInt32(code), modifiers: modifiers, key: key)) {
            cancelRecording()
            changed?()
        }
    }

    private func replace(_ command: Command, with binding: Custom?) -> Bool {
        let next = binding.map { ($0.code, $0.modifiers, $0.label) } ?? command.chord
        let previous = chord(for: command)
        if let other = Command.allCases.first(where: {
            let existing = chord(for: $0)
            return $0 != command && existing.code == next.0 && existing.modifiers == next.1
        }) {
            feedback = "Already assigned to " + other.title + "."
            return false
        }
        if let old = registrations.removeValue(forKey: command) { UnregisterEventHotKey(old) }
        guard let trial = register(command, code: next.0, modifiers: next.1) else {
            registrations[command] = register(command, code: previous.code, modifiers: previous.modifiers)
            feedback = next.2 + " is unavailable. The previous shortcut is kept."
            return false
        }
        var revised = custom
        revised[command.rawValue] = binding
        guard let data = try? JSONEncoder().encode(revised), DesktopPreferences.saveShortcuts(data) else {
            UnregisterEventHotKey(trial)
            registrations[command] = register(command, code: previous.code, modifiers: previous.modifiers)
            feedback = "Couldn’t save the shortcut. The previous shortcut is kept."
            return false
        }
        objectWillChange.send()
        registrations[command] = trial
        custom = revised
        return true
    }

    func isRegistered(_ command: Command) -> Bool { registrations[command] != nil }

    var unavailable: [String] {
        Command.allCases.filter { !isRegistered($0) }.map { chord(for: $0).label }
    }

    deinit {
        if let recorder { NSEvent.removeMonitor(recorder) }
        for registration in registrations.values { UnregisterEventHotKey(registration) }
        if let handler { RemoveEventHandler(handler) }
    }
}
