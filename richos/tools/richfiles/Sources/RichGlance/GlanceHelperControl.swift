import AppKit
import OSLog
import RichFilesCore
import ServiceManagement

enum GlanceHelperControl {
    typealias Shortcut = GlanceHelper.Shortcut

    enum LoginState: String, Encodable, Sendable {
        case off, on, approval, unavailable, stopped

        init(_ service: SMAppService.Status, wanted: Bool, backgroundRunning: Bool) {
            switch service {
            case .enabled: self = backgroundRunning ? .on : .stopped
            case .requiresApproval: self = .approval
            case .notRegistered, .notFound: self = wanted ? .unavailable : .off
            @unknown default: self = .unavailable
            }
        }
    }

    struct Status: Encodable, Sendable {
        let available: Bool
        let enabled: Bool
        let registered: Bool
        let againRegistered: Bool
        let textRegistered: Bool
        let running: Bool
        let shortcut: Shortcut
        let againShortcut: Shortcut
        let textShortcut: Shortcut
        let background: Bool
        let menuBar: Bool
        let service: LoginState
    }

    private struct ShortcutChange: Decodable {
        let enabled: Bool
        let shortcut: Shortcut
    }

    private static let store = GlanceHelper.Store()
    private static let logger = Logger(subsystem: GlanceHelper.bundleID, category: "settings")
    private static var service: SMAppService { .loginItem(identifier: GlanceHelper.bundleID) }
    private static var bundle: URL { Bundle.main.bundleURL.appendingPathComponent(GlanceHelper.bundlePath, isDirectory: true) }
    private static var installed: Bool { Bundle(url: bundle)?.executableURL != nil }
    private static var richOS: NSRunningApplication? {
        NSRunningApplication.runningApplications(withBundleIdentifier: GlanceHelper.richOSID).first { !$0.isTerminated }
    }

    static func runCommand(_ arguments: [String]) -> Bool {
        guard arguments.first == GlanceHelper.command else { return false }
        do {
            let result: Status
            switch Array(arguments.dropFirst()) {
            case ["status"]:
                result = try status()
            case ["restore"]:
                result = try restore()
            case ["login-items"]:
                SMAppService.openSystemSettingsLoginItems()
                result = try status()
            case let values where values.count == 2 && values[0] == "configure":
                let change = try JSONDecoder().decode(ShortcutChange.self, from: Data(values[1].utf8))
                result = try setShortcut(change.shortcut, enabled: change.enabled)
            case let values where values.count == 2 && values[0] == "background" && Bool(values[1]) != nil:
                result = try setBackground(values[1] == "true")
            case let values where values.count == 2 && values[0] == "menu-bar" && Bool(values[1]) != nil:
                result = try setMenuBar(values[1] == "true")
            default:
                throw GlanceHelper.Problem("Unknown RichGlance Capture command.")
            }
            let data = try JSONEncoder().encode(result)
            RichFilesDiagnostics.flush()
            FileHandle.standardOutput.write(data)
        } catch {
            RichFilesDiagnostics.flush()
            FileHandle.standardError.write(Data(error.localizedDescription.utf8))
            exit(EXIT_FAILURE)
        }
        return true
    }

    static func restore() throws -> Status {
        guard installed else { return try status() }
        let lock = try store.lock("settings")
        defer { try? lock?.close() }
        let record = try store.read()
        let preferences = record.preferences
        if record.migratedBackground { try store.write(preferences) }
        let item = service
        do {
            if preferences.background && (item.status == .notRegistered || item.status == .notFound) {
                return try setBackground(true, record: record, userChoice: false)
            }
            if shouldRunSession(preferences, loginEnabled: item.status == .enabled) {
                _ = try startSessionIfNeeded()
            } else if item.status == .enabled {
                if try backgroundIsRunning() { return try status() }
                return try setBackground(true, record: record, userChoice: false)
            }
        } catch {
            // Return the observed state even when automatic repair fails.
            logger.error("capture settings action=restore outcome=failed")
        }
        return try status()
    }

    static func shouldRunSession(_ preferences: GlanceHelper.Preferences, loginEnabled: Bool) -> Bool {
        preferences.enabled && (!preferences.background || !loginEnabled)
    }

    static func status() throws -> Status {
        let preference = try store.read().preferences
        let endpoint = installed ? (try? store.send(.init(.status))) : nil
        let state = LoginState(service.status, wanted: preference.background, backgroundRunning: endpoint?.session == false)
        return Status(available: installed, enabled: preference.enabled, registered: endpoint?.registered == true,
                      againRegistered: endpoint?.againRegistered == true, textRegistered: endpoint?.textRegistered == true,
                      running: endpoint != nil, shortcut: preference.shortcut,
                      againShortcut: preference.againShortcut, textShortcut: preference.textShortcut, background: state == .on, menuBar: preference.menuBar,
                      service: state)
    }

    static func setShortcut(_ shortcut: Shortcut, enabled: Bool, for action: CaptureRequest.Action = .capture) throws -> Status {
        _ = try shortcut.carbon()
        return try update(requiring: action) {
            $0[action] = shortcut
            $0.enabled = enabled
        }
    }

    static func setMenuBar(_ enabled: Bool) throws -> Status {
        let started = ProcessInfo.processInfo.systemUptime
        var outcome: RichFilesDiagnostics.Outcome = .issues
        defer {
            RichFilesDiagnostics.record(.glanceCaptureHelperMenu, id: UUID(), outcome: outcome,
                                        started: started, total: 1, confirmed: outcome == .complete ? 1 : 0)
        }
        let result = try update { $0.menuBar = enabled }
        outcome = .complete
        return result
    }

    private static func update(requiring required: CaptureRequest.Action? = nil,
                               _ change: (inout GlanceHelper.Preferences) -> Void) throws -> Status {
        guard installed else { throw GlanceHelper.Problem("The RichGlance capture helper could not be found in this installation.") }
        let lock = try store.lock("settings")
        defer { try? lock?.close() }
        let original = try store.read().preferences
        var next = original
        change(&next)
        let actions: [CaptureRequest.Action] = [.capture, .captureAgain, .copyText]
        for (index, action) in actions.enumerated() {
            guard !actions[..<index].contains(where: { next[$0] == next[action] }) else {
                throw GlanceHelper.Problem("That shortcut already belongs to another RichGlance action.")
            }
        }
        if shouldRunSession(next, loginEnabled: service.status == .enabled) { _ = try startSessionIfNeeded() }
        let command = GlanceHelper.Request(.configure, preferences: next, requiredShortcut: required)
        if try store.send(command) == nil { try store.write(next) }
        return try status()
    }

    static func setBackground(_ enabled: Bool) throws -> Status {
        guard installed else { throw GlanceHelper.Problem("The RichGlance capture helper could not be found in this installation.") }
        let lock = try store.lock("settings")
        defer { try? lock?.close() }
        return try setBackground(enabled, record: store.read(), userChoice: true)
    }

    private static func setBackground(_ enabled: Bool, record: GlanceHelper.Store.Record, userChoice: Bool) throws -> Status {
        let original = record.preferences
        let item = service
        let started = ProcessInfo.processInfo.systemUptime
        var outcome = RichFilesDiagnostics.Outcome.issues
        defer {
            RichFilesDiagnostics.record(.glanceCaptureHelperLogin, id: UUID(), outcome: outcome,
                                        started: started, total: 1, confirmed: outcome == .complete ? 1 : 0)
        }
        if enabled {
            let next = original.settingBackground(true, firstUse: record.firstUse, userChoice: userChoice)
            if item.status == .enabled && (try? backgroundIsRunning()) != true {
                // Service Management starts login items on register, including one that exited cleanly.
                // Respect a consent change that happened while the helper was starting.
                if try waitForHelper(backgroundOnly: true) == false, item.status == .enabled {
                    try stopSession()
                    try item.unregister()
                    guard try waitForStop() else {
                        throw GlanceHelper.Problem("RichGlance Capture is still closing. Try again.")
                    }
                }
            }
            if item.status == .notRegistered || item.status == .notFound {
                try stopSession()
                try store.write(next)
                do {
                    try item.register()
                } catch {
                    if item.status != .requiresApproval && item.status != .enabled {
                        try store.restore(record)
                        if original.enabled { _ = try? startSessionIfNeeded() }
                        logger.error("login-item action=enable outcome=failed")
                        throw GlanceHelper.Problem("macOS could not enable RichGlance Capture. Turn it on to try again.")
                    }
                }
            } else if next != original {
                try store.write(next)
            }
            if item.status == .enabled { _ = try waitForHelper(backgroundOnly: true) }
            else if shouldRunSession(next, loginEnabled: false) { _ = try startSessionIfNeeded() }
        } else {
            try stopSession()
            try store.write(original.settingBackground(false, firstUse: false))
            if item.status == .enabled || item.status == .requiresApproval {
                do { try item.unregister() }
                catch {
                    try store.restore(record)
                    logger.error("login-item action=disable outcome=failed")
                    throw GlanceHelper.Problem("macOS could not turn off RichGlance Capture. Try again.")
                }
                guard try waitForStop() else {
                    throw GlanceHelper.Problem("RichGlance Capture is still closing. Try again.")
                }
            }
            if original.enabled { _ = try startSessionIfNeeded() }
        }
        let result = try status()
        outcome = result.background == enabled && (enabled || result.service == .off) ? .complete : .unavailable
        logger.info("login-item enabled=\(enabled) status=\(item.status.rawValue)")
        return result
    }

    private static func stopSession() throws {
        guard try store.send(.init(.status))?.session == true else { return }
        _ = try store.send(.init(.stopSession))
        guard try waitForStop() else { throw GlanceHelper.Problem("RichGlance Capture is still closing. Try again.") }
    }

    private static func waitForStop() throws -> Bool {
        let end = ProcessInfo.processInfo.systemUptime + 2
        repeat {
            if let owner = try store.lock("owner", nonblocking: true) {
                try owner.close()
                return true
            }
            Thread.sleep(forTimeInterval: 0.05)
        } while ProcessInfo.processInfo.systemUptime < end
        return false
    }

    private static func startSessionIfNeeded() throws -> Bool {
        guard let richOS, !richOS.isTerminated else { return false }
        if try store.send(.init(.status)) != nil { return true }
        let command = Process()
        command.executableURL = URL(fileURLWithPath: "/usr/bin/open")
        command.arguments = ["-gj", "-a", bundle.path, "--args", "--richos-session", String(richOS.processIdentifier)]
        command.standardOutput = FileHandle.nullDevice
        command.standardError = FileHandle.nullDevice
        try command.run()
        command.waitUntilExit()
        guard command.terminationStatus == 0, try waitForHelper() else {
            throw GlanceHelper.Problem("RichGlance Capture could not start.")
        }
        return true
    }

    private static func backgroundIsRunning() throws -> Bool {
        try store.send(.init(.status))?.session == false
    }

    private static func waitForHelper(backgroundOnly: Bool = false) throws -> Bool {
        let end = ProcessInfo.processInfo.systemUptime + 3
        repeat {
            if let response = try store.send(.init(.status)), !backgroundOnly || !response.session { return true }
            Thread.sleep(forTimeInterval: 0.05)
        } while ProcessInfo.processInfo.systemUptime < end
        return false
    }
}
