import AppKit

enum DesktopUpdate {
    static let notice = Notification.Name("com.richos.app.suite-update.v1")

    static func version(in bundle: URL, key: String = "RichOSSuiteVersion") -> String? {
        let plist = bundle.appendingPathComponent("Contents/Info.plist")
        guard let data = try? Data(contentsOf: plist),
              let fields = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any] else { return nil }
        return fields[key] as? String
    }

    static func target(for event: Notification, app: URL, running: String?) -> String? {
        let owner = app.deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        guard let running, let updated = event.userInfo?["version"] as? String, updated != running,
              event.object as? String == owner.path, version(in: app) == updated,
              let pid = event.userInfo?["pid"] as? NSNumber,
              let sender = NSRunningApplication(processIdentifier: pid.int32Value),
              sender.bundleIdentifier == "com.richos.app", sender.bundleURL?.standardizedFileURL.path == owner.path else { return nil }
        return updated
    }

    static func launchHelper(bundle: URL, version: String) -> Bool {
        let process = Process()
        process.executableURL = bundle.appendingPathComponent("Contents/MacOS/RichDesktop")
        process.arguments = ["--reopen-updated", String(getpid()), version]
        do { try process.run(); return true }
        catch { return false }
    }

    static func reopen(bundle: URL, waitingFor previous: pid_t, version expected: String) -> Bool {
        let deadline = Date().addingTimeInterval(8)
        while let app = NSRunningApplication(processIdentifier: previous), !app.isTerminated, Date() < deadline {
            RunLoop.current.run(until: Date().addingTimeInterval(0.05))
        }
        guard NSRunningApplication(processIdentifier: previous)?.isTerminated != false,
              version(in: bundle) == expected else { return false }
        let handshake = DispatchSemaphore(value: 0)
        let configuration = NSWorkspace.OpenConfiguration()
        configuration.activates = false
        configuration.addsToRecentItems = false
        NSWorkspace.shared.openApplication(at: bundle, configuration: configuration) { _, _ in handshake.signal() }
        return handshake.wait(timeout: .now() + 4) == .success
    }
}
