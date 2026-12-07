import AppKit
import Carbon
import Combine

struct DesktopShortcut: Codable, Equatable {
    let code: UInt32
    let modifiers: UInt32
    let key: String

    static let modifierNames: [(NSEvent.ModifierFlags, UInt32, String, String)] = [
        (.control, UInt32(controlKey), "⌃", "Control"),
        (.option, UInt32(optionKey), "⌥", "Option"),
        (.shift, UInt32(shiftKey), "⇧", "Shift"),
        (.command, UInt32(cmdKey), "⌘", "Command"),
    ]

    static func modifiers(_ flags: NSEvent.ModifierFlags) -> UInt32 {
        modifierNames.reduce(0) { flags.contains($1.0) ? $0 | $1.1 : $0 }
    }

    static func symbols(_ modifiers: UInt32) -> String {
        modifierNames.filter { modifiers & $0.1 != 0 }.map(\.2).joined()
    }

    var flags: NSEvent.ModifierFlags {
        Self.modifierNames.reduce([]) { modifiers & $1.1 != 0 ? $0.union($1.0) : $0 }
    }

    var keyName: String {
        let names = [" ": "Space", "\t": "Tab", "\r": "Return", "\u{7f}": "Delete", "\u{1b}": "Esc",
                     "\u{f700}": "↑", "\u{f701}": "↓", "\u{f702}": "←", "\u{f703}": "→",
                     "\u{f729}": "Home", "\u{f72b}": "End", "\u{f72c}": "Page Up", "\u{f72d}": "Page Down"]
        if let value = key.unicodeScalars.first?.value, (0xf704...0xf726).contains(value) {
            return "F" + String(value - 0xf703)
        }
        return names[key] ?? key.uppercased()
    }

    var label: String { Self.symbols(modifiers) + keyName }
    var spoken: String {
        let arrows = ["↑": "Up Arrow", "↓": "Down Arrow", "←": "Left Arrow", "→": "Right Arrow"]
        return (Self.modifierNames.filter { modifiers & $0.1 != 0 }.map(\.3)
                + [arrows[keyName] ?? keyName]).joined(separator: "-")
    }
    var isFunction: Bool { key.unicodeScalars.first.map { (0xf704...0xf726).contains($0.value) } ?? false }
    var isCharacter: Bool { key.unicodeScalars.first.map { $0.value > 32 && $0.value < 0xf700 } ?? false }

    func matches(_ other: Self) -> Bool { code == other.code && modifiers == other.modifiers }

    var webCode: String? {
        // KeyboardEvent.code describes the physical key, just as Carbon's
        // virtual code does. Option can change the character that WebKit sees.
        let ansi = ["a","s","d","f","h","g","z","x","c","v","IntlBackslash","b","q","w","e","r","y","t",
                    "Digit1","Digit2","Digit3","Digit4","Digit6","Digit5","Equal","Digit9","Digit7","Minus",
                    "Digit8","Digit0","BracketRight","o","u","BracketLeft","i","p","Enter","l","j","Quote",
                    "k","Semicolon","Backslash","Comma","Slash","n","m","Period","Tab","Space","Backquote","Backspace"]
        if code < ansi.count {
            let position = ansi[Int(code)]
            return position.count == 1 ? "Key" + position.uppercased() : position
        }
        if isFunction { return keyName }
        return [
            kVK_ANSI_KeypadEnter: "NumpadEnter", kVK_ForwardDelete: "Delete", kVK_Escape: "Escape",
            kVK_Home: "Home", kVK_End: "End", kVK_PageUp: "PageUp", kVK_PageDown: "PageDown",
            kVK_LeftArrow: "ArrowLeft", kVK_RightArrow: "ArrowRight",
            kVK_DownArrow: "ArrowDown", kVK_UpArrow: "ArrowUp",
        ][Int(code)]
    }

    var usesCommonAppCommand: Bool {
        (flags == .command || flags == [.command, .shift])
            && key.count == 1 && "cvxzasqwntopfhm,".contains(key)
    }

    var usedByRichOS: Bool {
        // The app menu owns editing, window and Quit commands before WebKit dispatch.
        switch (flags, key) {
        case (.command, "q"), (.command, "h"), (.command, "z"), (.command, "x"),
             (.command, "c"), (.command, "v"), (.command, "a"), (.command, "m"), (.command, "w"):
            return true
        default:
            break
        }
        if flags == [.command, .shift], key == "z" { return true }
        if flags == [.command, .option], key == "h" { return true }
        if flags == [.command, .control], key == "f" { return true }
        // RichOS accepts either Control or Command for its web shortcuts.
        guard flags.contains(.command) || flags.contains(.control) else { return false }
        if flags.contains(.shift) {
            return key == "t" || (!flags.contains(.option) && (webCode == "KeyS" || webCode == "KeyO"))
        }
        return key == "n" || webCode == "KeyJ"
    }
}

@MainActor
final class DesktopShortcuts: ObservableObject {
    enum Command: UInt32, CaseIterable {
        case overview = 1, desktop, stepOut, stepIn, back, forward, save, saved, layoutUndo, dock, fill, desktopSweep, desktopResize
        case canvasStepOut, findProject, minimized

        var global: Bool { self != .canvasStepOut && self != .findProject }

        var spokenTitle: String { self == .canvasStepOut ? "Step out on the canvas" : title }

        var title: String {
            switch self {
            case .overview: return "Overview"
            case .desktop: return "Desktop"
            case .stepOut, .canvasStepOut: return "Step out one level"
            case .stepIn: return "Step back in"
            case .back: return "Back"
            case .forward: return "Forward"
            case .save: return "Save This View"
            case .saved: return "Saved Views, then type a name"
            case .layoutUndo: return "Undo layout change"
            case .dock: return "Dock…"
            case .fill: return "Fill or Back to Size"
            case .desktopSweep: return "Sweep Desktop windows"
            case .desktopResize: return "Resize a Desktop window"
            case .findProject: return "Find a project in RichOS"
            case .minimized: return "Minimized Windows"
            }
        }

        var standard: DesktopShortcut {
            let nav = UInt32(controlKey | optionKey)
            let fields: (Int, UInt32, String)
            switch self {
            case .overview: fields = (kVK_Space, nav, " ")
            case .desktop: fields = (kVK_ANSI_D, nav, "d")
            case .stepOut: fields = (kVK_UpArrow, nav, "\u{f700}")
            case .stepIn: fields = (kVK_DownArrow, nav, "\u{f701}")
            case .back: fields = (kVK_ANSI_LeftBracket, nav, "[")
            case .forward: fields = (kVK_ANSI_RightBracket, nav, "]")
            case .save: fields = (kVK_ANSI_S, UInt32(optionKey | cmdKey), "s")
            case .saved: fields = (kVK_Space, UInt32(optionKey), " ")
            case .layoutUndo: fields = (kVK_ANSI_Z, nav, "z")
            case .dock: fields = (kVK_ANSI_K, nav, "k")
            case .fill: fields = (kVK_ANSI_F, nav, "f")
            case .desktopSweep: fields = (kVK_ANSI_S, nav, "s")
            case .desktopResize: fields = (kVK_ANSI_R, nav, "r")
            case .canvasStepOut: fields = (kVK_Escape, 0, "\u{1b}")
            case .findProject: fields = (kVK_ANSI_K, UInt32(cmdKey), "k")
            case .minimized: fields = (kVK_ANSI_M, nav, "m")
            }
            return DesktopShortcut(code: UInt32(fields.0), modifiers: fields.1, key: fields.2)
        }
    }

    struct Refusal { let lead: String; let detail: String }
    struct Conflict { let owner: Command; let shortcut: DesktopShortcut; let resets: [Command] }
    enum Override: Codable, Equatable { case off, key(DesktopShortcut) }
    typealias Choices = [UInt32: Override]

    private static let signature: UInt32 = 0x5244534B
    private var handler: EventHandlerRef?
    private var registrations: [Command: EventHotKeyRef] = [:]
    private var choices = loadChoices()
    private var recorder: Any?
    private var flashTask: Task<Void, Never>?
    private var undoTask: Task<Void, Never>?
    weak var recordingRegion: NSView?

    @Published private(set) var recording: Command?
    @Published private(set) var typed = ""
    @Published private(set) var refusal: Refusal?
    @Published private(set) var conflict: Conflict?
    @Published private(set) var flash = Set<Command>()
    @Published private(set) var defaultsUndo: Choices?

    var changed: (() -> Void)?
    private let perform: (Command) -> Void

    init(perform: @escaping (Command) -> Void) {
        self.perform = perform
        let target = GetApplicationEventTarget()
        var eventType = EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed))
        let context = Unmanaged.passUnretained(self).toOpaque()
        guard InstallEventHandler(target, { _, event, pointer in
            guard let event, let pointer else { return OSStatus(eventNotHandledErr) }
            var id = EventHotKeyID()
            let result = GetEventParameter(event, EventParamName(kEventParamDirectObject), EventParamType(typeEventHotKeyID),
                                           nil, MemoryLayout<EventHotKeyID>.size, nil, &id)
            guard result == noErr else { return result }
            return MainActor.assumeIsolated {
                guard id.signature == DesktopShortcuts.signature, let command = Command(rawValue: id.id) else { return OSStatus(eventNotHandledErr) }
                let owner = Unmanaged<DesktopShortcuts>.fromOpaque(pointer).takeUnretainedValue()
                if owner.recording != nil, let shortcut = owner.binding(command) { owner.propose(shortcut) }
                else { owner.perform(command) }
                return noErr
            }
        }, 1, &eventType, context, &handler) == noErr else { return }
        refresh()
    }

    static func loadChoices() -> Choices {
        guard let data = DesktopPreferences.shortcutData,
              let saved = try? JSONDecoder().decode(Choices.self, from: data) else { return [:] }
        return saved.filter { Command(rawValue: $0.key) != nil }
    }

    static func binding(_ command: Command, in choices: Choices) -> DesktopShortcut? {
        switch choices[command.rawValue] {
        case .off: return nil
        case .key(let key): return key
        case nil: return command.standard
        }
    }

    func binding(_ command: Command) -> DesktopShortcut? { Self.binding(command, in: choices) }
    func isCustom(_ command: Command) -> Bool { choices[command.rawValue] != nil }
    func isRegistered(_ command: Command) -> Bool { registrations[command] != nil }
    var changedCount: Int { choices.count - (isCustom(.stepOut) && isCustom(.canvasStepOut) ? 1 : 0) }
    var voiceOverActive: Bool { NSWorkspace.shared.isVoiceOverEnabled }

    func usesVoiceOver(_ shortcut: DesktopShortcut) -> Bool {
        let voice = UInt32(controlKey | optionKey)
        return NSWorkspace.shared.isVoiceOverEnabled && shortcut.modifiers & voice == voice
    }

    func unavailable(_ command: Command) -> Bool {
        guard let key = binding(command) else { return false }
        if command == .findProject { return usesVoiceOver(key) }
        return command.global && !isRegistered(command)
    }

    func refresh() {
        objectWillChange.send()
        for command in Command.allCases where command.global {
            guard let key = binding(command), !usesVoiceOver(key) else {
                unregister(command)
                continue
            }
            if !isRegistered(command) { registrations[command] = register(command, key) }
        }
    }

    private func register(_ command: Command, _ shortcut: DesktopShortcut) -> EventHotKeyRef? {
        guard handler != nil, !usesVoiceOver(shortcut) else { return nil }
        var registration: EventHotKeyRef?
        let id = EventHotKeyID(signature: Self.signature, id: command.rawValue)
        let status = RegisterEventHotKey(shortcut.code, shortcut.modifiers, id, GetApplicationEventTarget(),
                                        UInt32(kEventHotKeyExclusive), &registration)
        return status == noErr ? registration : nil
    }

    private func unregister(_ command: Command) {
        if let old = registrations.removeValue(forKey: command) { UnregisterEventHotKey(old) }
    }

    private func systemUses(_ key: DesktopShortcut) -> Bool {
        var result: Unmanaged<CFArray>?
        guard CopySymbolicHotKeys(&result) == noErr,
              let keys = result?.takeRetainedValue() as? [[String: Any]] else { return false }
        return keys.contains {
            ($0["kHISymbolicHotKeyEnabled"] as? Bool) == true &&
                ($0["kHISymbolicHotKeyCode"] as? UInt32) == key.code &&
                ($0["kHISymbolicHotKeyModifiers"] as? UInt32) == key.modifiers
        }
    }

    func record(_ command: Command) {
        cancelRecording()
        recording = command
        recorder = NSEvent.addLocalMonitorForEvents(matching: [.keyDown, .flagsChanged, .leftMouseDown]) { [weak self] event in
            let type = event.type
            let code = UInt32(event.keyCodeIfKeyboard)
            let key = type == .keyDown ? event.charactersIgnoringModifiers?.lowercased() : nil
            let character = type == .keyDown ? event.characters : nil
            let flags = DesktopShortcut.modifiers(event.modifierFlags)
            let repeats = type == .keyDown && event.isARepeat
            let point = event.locationInWindow
            let window = event.windowNumber
            let handled = MainActor.assumeIsolated { () -> Bool in
                guard let self, self.recording == command else { return false }
                if type == .leftMouseDown {
                    if let region = self.recordingRegion, region.window?.windowNumber == window,
                       region.convert(region.bounds, to: nil).contains(point) { return false }
                    self.cancelRecording()
                    return false
                }
                if type == .flagsChanged {
                    if self.conflict == nil && self.refusal == nil { self.typed = DesktopShortcut.symbols(flags) }
                    return false
                }
                if code == kVK_Escape && flags == 0 { self.cancelRecording() }
                else if !repeats && self.conflict == nil {
                    if flags == 0 && (code == kVK_Delete || code == kVK_ForwardDelete) {
                        self.turnOff()
                    } else if let key, key.count == 1 {
                        self.propose(DesktopShortcut(code: code, modifiers: flags, key: key), character: character)
                    }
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
        recordingRegion = nil
        tryAnother()
    }

    func tryAnother() {
        typed = ""
        refusal = nil
        conflict = nil
    }

    private func propose(_ key: DesktopShortcut, character: String? = nil) {
        guard let command = recording else { return }
        tryAnother()
        typed = key.label
        if command == .canvasStepOut {
            guard key.modifiers == 0 else {
                refusal = Refusal(lead: "Use a single key.", detail: "This shortcut works while the RichDesktop canvas has the keyboard.")
                return
            }
        } else if (key.modifiers == 0 || key.modifiers == UInt32(shiftKey)) && !key.isFunction {
            refusal = Refusal(lead: key.keyName + " alone would stop you typing " + key.keyName + ".",
                              detail: "Add Control, Option or Command.")
            return
        } else if key.modifiers == UInt32(optionKey) && key.isCharacter {
            refusal = Refusal(lead: key.label + " types “" + (character ?? key.key) + "”.", detail: "Add Control or Command.")
            return
        } else if command == .findProject, key.usedByRichOS {
            refusal = Refusal(lead: "RichOS already uses " + key.label + ".", detail: "Press another combination.")
            return
        } else if command != .findProject, key.usesCommonAppCommand {
            let lead = key.label == "⌘C" ? "⌘C is Copy in every app." : key.label + " is an app shortcut."
            refusal = Refusal(lead: lead, detail: "Add Control or Option.")
            return
        } else if usesVoiceOver(key) {
            refusal = Refusal(lead: "VoiceOver uses Control-Option while it is on.", detail: "Choose one without both of them.")
            return
        } else if command != .canvasStepOut, systemUses(key) {
            let name = key.key == " " && key.modifiers == UInt32(cmdKey) ? " for Spotlight" : ""
            refusal = Refusal(lead: "macOS uses " + key.label + name + ".", detail: "Press another combination.")
            return
        }
        assign(key, to: command)
    }

    static func otherOwner(of key: DesktopShortcut, than command: Command, in choices: Choices) -> Command? {
        Command.allCases.first { $0 != command && binding($0, in: choices)?.matches(key) == true }
    }

    private func otherOwner(of key: DesktopShortcut, than command: Command) -> Command? {
        Self.otherOwner(of: key, than: command, in: choices)
    }

    private func assign(_ key: DesktopShortcut, to command: Command) {
        if let other = otherOwner(of: key, than: command) {
            conflict = Conflict(owner: other, shortcut: key, resets: [])
            return
        }
        var next = choices
        next[command.rawValue] = key.matches(command.standard) ? nil : .key(key)
        apply(next, flash: [command])
    }

    func turnOff() {
        guard let command = recording else { return }
        var next = choices
        next[command.rawValue] = .off
        apply(next, flash: [command])
    }

    func resetRow(_ row: [Command]) {
        let targets = row.filter(isCustom)
        guard !targets.isEmpty else { return }
        for command in targets {
            if let other = otherOwner(of: command.standard, than: command), !targets.contains(other) {
                if recording != command { record(command) }
                typed = command.standard.label
                refusal = nil
                conflict = Conflict(owner: other, shortcut: command.standard, resets: targets)
                return
            }
        }
        var next = choices
        for command in targets { next[command.rawValue] = nil }
        apply(next, flash: Set(targets), permitUnavailable: true)
    }

    func takeConflict() {
        guard let command = recording, let conflict else { return }
        var next = choices
        next[conflict.owner.rawValue] = .off
        if conflict.resets.isEmpty {
            next[command.rawValue] = conflict.shortcut.matches(command.standard) ? nil : .key(conflict.shortcut)
        } else {
            for reset in conflict.resets { next[reset.rawValue] = nil }
        }
        self.conflict = nil
        apply(next, flash: Set([command, conflict.owner] + conflict.resets))
    }

    func resetAll() {
        let before = choices
        guard apply([:], flash: [], permitUnavailable: true) else { return }
        defaultsUndo = before
        undoTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(10))
            if !Task.isCancelled { self?.defaultsUndo = nil }
        }
    }

    func undoReset() {
        if let defaultsUndo { apply(defaultsUndo, flash: [], permitUnavailable: true) }
    }

    @discardableResult
    private func apply(_ next: Choices, flash: Set<Command>, permitUnavailable: Bool = false) -> Bool {
        let affected = Command.allCases.filter { command in
            command.global && binding(command) != Self.binding(command, in: next)
        }
        for command in affected { unregister(command) }
        func rollback() {
            for command in affected { unregister(command) }
            refresh()
        }
        for command in affected {
            guard let key = Self.binding(command, in: next) else { continue }
            registrations[command] = register(command, key)
            if !permitUnavailable && !isRegistered(command) {
                rollback()
                refusal = Refusal(lead: "Another app is already using " + key.label + ".", detail: "Press another combination.")
                return false
            }
        }
        if !permitUnavailable, let key = Self.binding(.findProject, in: next), binding(.findProject) != key {
            guard let probe = register(.findProject, key) else {
                rollback()
                refusal = Refusal(lead: "Another app is already using " + key.label + ".", detail: "Press another combination.")
                return false
            }
            UnregisterEventHotKey(probe)
        }
        guard let data = try? JSONEncoder().encode(next), DesktopPreferences.saveShortcuts(data) else {
            rollback()
            refusal = Refusal(lead: "Couldn’t save the shortcuts.", detail: "Your previous shortcuts are still in place.")
            return false
        }
        objectWillChange.send()
        choices = next
        cancelRecording()
        undoTask?.cancel()
        defaultsUndo = nil
        changed?()
        self.flash = flash
        flashTask?.cancel()
        flashTask = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(400))
            if !Task.isCancelled { self?.flash = [] }
        }
        return true
    }

    deinit {
        if let recorder { NSEvent.removeMonitor(recorder) }
        for registration in registrations.values { UnregisterEventHotKey(registration) }
        if let handler { RemoveEventHandler(handler) }
    }
}

private extension NSEvent {
    var keyCodeIfKeyboard: UInt16 {
        switch type {
        case .keyDown, .keyUp, .flagsChanged: return keyCode
        default: return 0
        }
    }
}
