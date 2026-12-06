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
    private var handler: EventHandlerRef?
    private var registrations: [Command: EventHotKeyRef] = [:]
    private let perform: (Command) -> Void

    init(perform: @escaping (Command) -> Void) {
        self.perform = perform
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
                shortcuts.perform(command)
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
        let target = GetApplicationEventTarget()
        let voice = NSWorkspace.shared.isVoiceOverEnabled
        for command in Command.allCases {
            let chord = command.chord
            if voice && chord.modifiers == UInt32(controlKey | optionKey) {
                if let old = registrations.removeValue(forKey: command) { UnregisterEventHotKey(old) }
                continue
            }
            guard !isRegistered(command) else { continue }
            var registration: EventHotKeyRef?
            let id = EventHotKeyID(signature: Self.signature, id: command.rawValue)
            if RegisterEventHotKey(chord.code, chord.modifiers, id, target, UInt32(kEventHotKeyExclusive), &registration) == noErr,
               let registration {
                registrations[command] = registration
            } else {
                NSLog("RichDesktop shortcut unavailable: %@", command.title)
            }
        }
    }

    func isRegistered(_ command: Command) -> Bool { registrations[command] != nil }

    var unavailable: [String] {
        Command.allCases.filter { !isRegistered($0) }.map { $0.chord.label }
    }

    deinit {
        for registration in registrations.values { UnregisterEventHotKey(registration) }
        if let handler { RemoveEventHandler(handler) }
    }
}
