import AppKit
import CoreServices
import Darwin
import os

enum DesktopUpdate {
    static let notice = Notification.Name("com.richos.app.suite-update.v1")
    private static let executable = "Contents/MacOS/RichDesktop"

    static func version(in bundle: URL) -> String? {
        let plist = bundle.appendingPathComponent("Contents/Info.plist")
        guard let data = try? Data(contentsOf: plist),
              let fields = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any] else { return nil }
        return fields["RichOSSuiteVersion"] as? String
    }

    static func target(for event: Notification, app: URL, running: String?) -> (bundle: URL, version: String)? {
        let owner = app.deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        guard let running, let updated = event.userInfo?["version"] as? String, updated != running,
              let path = event.object as? String,
              let pid = event.userInfo?["pid"] as? NSNumber,
              let sender = NSRunningApplication(processIdentifier: pid.int32Value),
              sender.bundleIdentifier == "com.richos.app",
              sender.bundleURL?.standardizedFileURL.path == path,
              let replacement = replacementBundle(app: app, owner: owner, publication: URL(fileURLWithPath: path)),
              version(in: replacement) == updated else { return nil }
        return (replacement, updated)
    }

    static func replacementBundle(app: URL, owner: URL, publication: URL,
                                  home: URL = FileManager.default.homeDirectoryForCurrentUser) -> URL? {
        if owner == publication { return app }
        let system = URL(fileURLWithPath: "/Applications/RichOS.app")
        let user = home.appendingPathComponent("Applications/RichOS.app")
        guard Set([owner.path, publication.path]) == Set([system.path, user.path]) else { return nil }
        return publication.appendingPathComponent("Contents/Applications/RichDesktop.app")
    }

    static func launchHelper(bundle: URL, version: String) -> Bool {
        let process = Process()
        process.executableURL = bundle.appendingPathComponent(executable)
        process.arguments = ["--reopen-updated", String(getpid()), version]
        do { try process.run(); return true }
        catch { return false }
    }

    private static func canonical(_ url: URL) -> String {
        let path = url.standardizedFileURL.resolvingSymlinksInPath().path
        let data = "/System/Volumes/Data"
        return path.hasPrefix(data + "/") ? String(path.dropFirst(data.count)) : path
    }

    private static func imagePath(of pid: pid_t) -> String? {
        var path = [CChar](repeating: 0, count: 4 * Int(MAXPATHLEN))
        guard proc_pidpath(pid, &path, UInt32(path.count)) > 0 else { return nil }
        return canonical(URL(fileURLWithPath: String(cString: path)))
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
               imagePath(of: app.processIdentifier) == canonical(bundle.appendingPathComponent(executable)) {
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
