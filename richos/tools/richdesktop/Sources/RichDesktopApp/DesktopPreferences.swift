import AppKit
import CoreFoundation
import Foundation
import ServiceManagement

enum DesktopPreferences {
    static let changed = Notification.Name("app.richos.richdesktop.settings-changed")
    private static let pendingPreviewPermission = "WindowPreviewsPermissionPending" as CFString

    enum Key: String {
        case alwaysOn = "AlwaysOn"
        case windowDocking = "WindowDocking"
        case windowPreviews = "WindowPreviews"
        case wheelSensitivity = "WheelSensitivity"
        case reverseWheel = "InvertWheel"
        case showButtonNames = "ShowPanelLabels"
        case seeThroughPanels = "SeeThroughPanels"
        case wheelHintSeen = "WheelHintSeen"
        case fillHintSeen = "FillHintSeen"
    }

    enum Sensitivity: String, Encodable, CaseIterable {
        case less, standard, more

        var threshold: Double {
            switch self {
            case .less: return 1.45
            case .standard: return 1
            case .more: return 0.72
            }
        }

        init(threshold: Double) {
            self = threshold > 1.1 ? .less : threshold < 0.9 ? .more : .standard
        }
    }

    struct ProjectShortcut: Encodable {
        let enabled: Bool
        let key: String?
        let code: String?
        let label: String
        let control: Bool
        let option: Bool
        let shift: Bool
        let command: Bool
        let controlAlias: Bool

        @MainActor init() {
            let choices = DesktopShortcuts.loadChoices()
            let shortcut = DesktopShortcuts.binding(.findProject, in: choices)
            let alternate = DesktopShortcut(code: DesktopShortcuts.Command.findProject.standard.code,
                                            modifiers: DesktopShortcut.modifiers(.control), key: "k")
            controlAlias = choices[DesktopShortcuts.Command.findProject.rawValue] == nil &&
                DesktopShortcuts.otherOwner(of: alternate, than: .findProject, in: choices) == nil
            let flags = shortcut?.flags
            let voiceOverReserved = NSWorkspace.shared.isVoiceOverEnabled &&
                flags?.contains([.control, .option]) == true
            enabled = shortcut != nil && !voiceOverReserved
            key = shortcut?.key
            code = shortcut?.webCode
            label = shortcut?.label ?? ""
            control = flags?.contains(.control) == true
            option = flags?.contains(.option) == true
            shift = flags?.contains(.shift) == true
            command = flags?.contains(.command) == true
        }
    }

    @MainActor struct Snapshot: Encodable {
        let alwaysOn = enabled(.alwaysOn)
        let windowDocking = enabled(.windowDocking)
        let loginStatus = DesktopLogin.status
        let windowPreviews = enabled(.windowPreviews)
        let wheelSensitivity = Sensitivity(threshold: threshold)
        let reverseWheel = enabled(.reverseWheel)
        let showButtonNames = enabled(.showButtonNames)
        let seeThroughPanels = enabled(.seeThroughPanels)
        let projectShortcut = ProjectShortcut()
    }

    private static func value(_ key: Key) -> NSNumber? {
        CFPreferencesCopyAppValue(key.rawValue as CFString, kCFPreferencesCurrentApplication) as? NSNumber
    }

    static func enabled(_ key: Key) -> Bool {
        value(key)?.boolValue ?? (key == .showButtonNames || key == .windowDocking)
    }

    static var threshold: Double { value(.wheelSensitivity)?.doubleValue ?? 1 }

    @discardableResult
    static func synchronize() -> Bool {
        CFPreferencesAppSynchronize(kCFPreferencesCurrentApplication)
    }

    static func set(_ key: Key, _ value: NSNumber) {
        CFPreferencesSetAppValue(key.rawValue as CFString, value, kCFPreferencesCurrentApplication)
    }

    private static let desktopShortcuts = "DesktopGestureShortcuts" as CFString

    static var shortcutData: Data? {
        CFPreferencesCopyAppValue(desktopShortcuts, kCFPreferencesCurrentApplication) as? Data
    }

    static func saveShortcuts(_ data: Data) -> Bool {
        let before = shortcutData
        CFPreferencesSetAppValue(desktopShortcuts, data as CFData, kCFPreferencesCurrentApplication)
        if synchronize() { return true }
        CFPreferencesSetAppValue(desktopShortcuts, before as CFData?, kCFPreferencesCurrentApplication)
        return false
    }

    static func takePreviewPermissionRequest() -> Bool {
        let pending = CFPreferencesCopyAppValue(pendingPreviewPermission, kCFPreferencesCurrentApplication) as? Bool == true
        guard pending else { return false }
        CFPreferencesSetAppValue(pendingPreviewPermission, nil, kCFPreferencesCurrentApplication)
        synchronize()
        return enabled(.windowPreviews)
    }

    private static func setBackground(_ name: String, _ value: String, bundle: URL) -> Bool {
        guard let on = Bool(value) else { return false }
        if on, !DesktopLogin.launchQuietly(bundle) { return false }
        let previous = DesktopLogin.status
        guard DesktopLogin.set(on) else { return false }
        if name == Key.alwaysOn.rawValue || on {
            set(.alwaysOn, NSNumber(value: on))
            if !synchronize() {
                _ = DesktopLogin.set(previous == .enabled || previous == .requiresApproval)
                return false
            }
        }
        if name == "StartAtLogin", on, previous == .requiresApproval {
            SMAppService.openSystemSettingsLoginItems()
        }
        return true
    }

    private static func update(_ arguments: ArraySlice<String>, bundle: URL) -> Bool {
        let fields = Array(arguments)
        guard fields.count == 2 else { return false }
        let (name, raw) = (fields[0], fields[1])
        if name == Key.alwaysOn.rawValue || name == "StartAtLogin" {
            return setBackground(name, raw, bundle: bundle)
        }
        guard let key = Key(rawValue: name) else { return false }
        let value: NSNumber
        if key == .wheelSensitivity {
            guard let level = Sensitivity(rawValue: raw) else { return false }
            value = NSNumber(value: level.threshold)
        } else {
            guard let enabled = Bool(raw) else { return false }
            value = NSNumber(value: enabled)
        }
        if key == .windowPreviews {
            if value.boolValue && !enabled(key) {
                CFPreferencesSetAppValue(pendingPreviewPermission, kCFBooleanTrue, kCFPreferencesCurrentApplication)
            } else if !value.boolValue {
                CFPreferencesSetAppValue(pendingPreviewPermission, nil, kCFPreferencesCurrentApplication)
            }
        }
        set(key, value)
        return synchronize()
    }

    /// The suite calls the bundled binary without starting a second menu bar app.
    @MainActor static func answer(_ arguments: ArraySlice<String>, bundle: URL) -> Bool {
        let span = DesktopTiming.Span()
        let operation: DesktopTiming.Operation = arguments.isEmpty ? .settingsRead : .settingsWrite
        var outcome = DesktopTiming.Outcome.issues
        defer { DesktopTiming.record(operation, span: span, outcome: outcome, flush: true) }
        guard synchronize() else { return false }
        if !arguments.isEmpty {
            guard update(arguments, bundle: bundle) else { return false }
            DistributedNotificationCenter.default().postNotificationName(changed, object: bundle.path,
                userInfo: nil, deliverImmediately: true)
        }
        guard let encoded = try? JSONEncoder().encode(Snapshot()) else { return false }
        FileHandle.standardOutput.write(encoded)
        outcome = .complete
        return true
    }
}
