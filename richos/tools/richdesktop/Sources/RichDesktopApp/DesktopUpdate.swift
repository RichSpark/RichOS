import AppKit
import CoreServices
import Darwin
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

    static func finish(bundle: URL, displaced: URL, version expected: String) -> Bool {
        let span = DesktopTiming.Span()
        let installed = bundle.appendingPathComponent("Contents/MacOS/RichDesktop")
        guard let identifier = Bundle.main.bundleIdentifier,
              canonical(displaced) != canonical(installed) else { return false }
        let predecessors = NSRunningApplication.runningApplications(withBundleIdentifier: identifier).filter {
            !$0.isTerminated && image(of: $0.processIdentifier, matches: displaced)
        }
        var finished = false
        defer {
            DesktopTiming.record(.updateRestart, span: span, outcome: finished ? .complete : .issues,
                                 total: 1, confirmed: finished ? 1 : 0, flush: true)
        }
        // Give the retiring app its normal window and docking cleanup first.
        // The update notice alone cannot retire a predecessor stuck in AppKit's
        // asynchronous quit. Only the exact displaced executable is eligible.
        if !waitForExit(predecessors, seconds: 2) {
            for app in predecessors where !app.isTerminated && image(of: app.processIdentifier, matches: displaced) {
                _ = app.terminate()
            }
            if !waitForExit(predecessors, seconds: 8) {
                for app in predecessors where !app.isTerminated && image(of: app.processIdentifier, matches: displaced) {
                    NSLog("RichDesktop update reopen: retiring unresponsive predecessor pid %d", app.processIdentifier)
                    _ = app.forceTerminate()
                }
                guard waitForExit(predecessors, seconds: 4) else { return false }
            }
        }
        finished = reopen(bundle: bundle, waitingFor: 0, version: expected, background: true)
        return finished
    }

    private static func canonical(_ url: URL) -> String {
        let path = url.standardizedFileURL.resolvingSymlinksInPath().path
        let data = "/System/Volumes/Data"
        return path.hasPrefix(data + "/") ? String(path.dropFirst(data.count)) : path
    }

    private static func image(of pid: pid_t, matches executable: URL) -> Bool {
        var path = [CChar](repeating: 0, count: 4 * Int(MAXPATHLEN))
        guard proc_pidpath(pid, &path, UInt32(path.count)) > 0 else { return false }
        let loaded = URL(fileURLWithPath: String(cString: path))
        return canonical(loaded) == canonical(executable)
    }

    private static func waitForExit(_ applications: [NSRunningApplication], seconds: TimeInterval) -> Bool {
        let deadline = ProcessInfo.processInfo.systemUptime + seconds
        while applications.contains(where: { !$0.isTerminated }), ProcessInfo.processInfo.systemUptime < deadline {
            RunLoop.current.run(until: Date().addingTimeInterval(0.05))
        }
        return applications.allSatisfy(\.isTerminated)
    }

    static func reopen(bundle: URL, waitingFor previous: pid_t, version expected: String,
                       background: Bool = false,
                       open: (URL, NSWorkspace.OpenConfiguration, pid_t) -> Bool = openReplacement,
                       wait: (TimeInterval) -> Void = Thread.sleep(forTimeInterval:)) -> Bool {
        if previous > 1, let app = NSRunningApplication(processIdentifier: previous),
           !waitForExit([app], seconds: 8) { return false }
        let configuration = NSWorkspace.OpenConfiguration()
        configuration.activates = false
        configuration.addsToRecentItems = false
        if background { configuration.arguments = ["--suite-background"] }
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
            if let app, !app.isTerminated, app.processIdentifier != previous,
               image(of: app.processIdentifier, matches: bundle.appendingPathComponent("Contents/MacOS/RichDesktop")) {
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
