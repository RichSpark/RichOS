import AppKit
import CoreServices
import os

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

    static func reopen(bundle: URL, waitingFor previous: pid_t, version expected: String,
                       open: (URL, NSWorkspace.OpenConfiguration, pid_t) -> Bool = openReplacement,
                       wait: (TimeInterval) -> Void = Thread.sleep(forTimeInterval:)) -> Bool {
        let deadline = Date().addingTimeInterval(8)
        while let app = NSRunningApplication(processIdentifier: previous), !app.isTerminated, Date() < deadline {
            RunLoop.current.run(until: Date().addingTimeInterval(0.05))
        }
        guard NSRunningApplication(processIdentifier: previous)?.isTerminated != false else { return false }
        let configuration = NSWorkspace.OpenConfiguration()
        configuration.activates = false
        configuration.addsToRecentItems = false
        // LaunchServices can still route an open to the exited process after a bundle exchange.
        configuration.promptsUserIfNeeded = false

        for delay in [0.0, 0.25, 0.75, 1.5, 3.0] {
            if delay > 0 { wait(delay) }
            guard version(in: bundle) == expected else { return false }
            if open(bundle, configuration, previous) { return true }
        }
        NSLog("RichDesktop update reopen: LaunchServices did not reopen the application")
        return false
    }

    private static func openReplacement(_ bundle: URL, _ configuration: NSWorkspace.OpenConfiguration,
                                        _ previous: pid_t) -> Bool {
        let registration = LSRegisterURL(bundle as CFURL, true)
        let completed = DispatchSemaphore(value: 0)
        let launched = OSAllocatedUnfairLock(initialState: false)
        NSWorkspace.shared.openApplication(at: bundle, configuration: configuration) { app, error in
            if let app, !app.isTerminated, app.processIdentifier != previous {
                launched.withLock { $0 = true }
                NSLog("RichDesktop update reopen: ready pid %d", app.processIdentifier)
            } else if let error = error as NSError? {
                NSLog("RichDesktop update reopen: LaunchServices %@ (%ld), registration %d",
                      error.domain, error.code, registration)
            }
            completed.signal()
        }
        return completed.wait(timeout: .now() + 4) == .success && launched.withLock { $0 }
    }
}
