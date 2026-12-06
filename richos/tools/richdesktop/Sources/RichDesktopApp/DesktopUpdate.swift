import AppKit
import CoreServices
import Darwin
import os

enum DesktopUpdate {
    static let notice = Notification.Name("com.richos.app.suite-update.v1")
    private static let executable = "Contents/MacOS/RichDesktop"
    private static let embeddedExecutable = "Contents/Applications/RichDesktop.app/" + executable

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
        process.executableURL = bundle.appendingPathComponent(executable)
        process.arguments = ["--reopen-updated", String(getpid()), version]
        do { try process.run(); return true }
        catch { return false }
    }

    static func finish(bundle: URL, displaced: URL, version expected: String, reopenIfAbsent: Bool = true) -> Bool {
        let span = DesktopTiming.Span()
        let installed = canonical(bundle.appendingPathComponent(executable))
        let displacedPath = canonical(displaced)
        guard let identifier = Bundle.main.bundleIdentifier, displacedPath != installed,
              let journal = journalContaining(displacedPath) else { return false }
        func isPredecessor(_ app: NSRunningApplication) -> Bool {
            guard !app.isTerminated, let path = imagePath(of: app.processIdentifier) else { return false }
            return path == displacedPath || earlierImage(path, in: journal)
        }
        let predecessors = NSRunningApplication.runningApplications(withBundleIdentifier: identifier)
            .filter(isPredecessor)
        if predecessors.isEmpty && !reopenIfAbsent { return true }
        var finished = false
        defer {
            DesktopTiming.record(.updateRestart, span: span, outcome: finished ? .complete : .issues,
                                 total: 1, confirmed: finished ? 1 : 0, flush: true)
        }
        // The predecessor owns its UI state. The update notification asks it
        // to save and quit. This observer must never force it to do so.
        guard waitForExit(predecessors, seconds: 20) else { return false }
        finished = reopen(bundle: bundle, waitingFor: 0, version: expected, background: true)
        return finished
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

    private static func journalContaining(_ displaced: String) -> String? {
        let parts = displaced.split(separator: "/")
        guard let index = parts.lastIndex(of: ".richos-updater") else { return nil }
        let journal = "/" + parts[...index].joined(separator: "/")
        return archivedImage(displaced, in: journal) == nil ? nil : journal
    }

    private static func archivedImage(_ path: String, in journal: String) -> (transaction: URL, archive: String)? {
        let prefix = journal + "/"
        guard path.hasPrefix(prefix) else { return nil }
        let parts = path.dropFirst(prefix.count).split(separator: "/", maxSplits: 2)
        guard parts.count == 3, parts[0].utf8.count == 64,
              parts[0].utf8.allSatisfy({ (48...57).contains($0) || (97...102).contains($0) }),
              parts[1] == "incoming.app" || parts[1] == "retiring.app",
              parts[2] == embeddedExecutable else { return nil }
        return (URL(fileURLWithPath: prefix + parts[0], isDirectory: true), String(parts[1]))
    }

    static func earlierImage(_ path: String, in journal: String) -> Bool {
        guard let (transaction, archive) = archivedImage(path, in: journal),
              let data = try? Data(contentsOf: transaction.appendingPathComponent("previous.json")),
              let receipt = try? JSONDecoder().decode([String: String].self, from: data),
              let previous = receipt["version"] else { return false }
        // An incoming archive also exists before an exchange. The previous
        // receipt and the bundle version must agree that this is the old app.
        return version(in: transaction.appendingPathComponent(archive), key: "CFBundleShortVersionString") == previous
    }

    private static func waitForExit(_ applications: [NSRunningApplication], seconds: TimeInterval) -> Bool {
        let deadline = ProcessInfo.processInfo.systemUptime + seconds
        while applications.contains(where: { !$0.isTerminated }), ProcessInfo.processInfo.systemUptime < deadline {
            RunLoop.current.run(until: Date().addingTimeInterval(0.05))
        }
        return applications.allSatisfy(\.isTerminated)
    }

    static func reopenFromHandoff(bundle: URL, previous: pid_t, version expected: String) -> Bool {
        // Nightly 141 starts this exact child only after its edit has closed.
        // A handoff from a still-running parent is the authority to recover
        // its AppKit quit deadlock. A startup helper has no such authority.
        if getppid() == previous, let app = NSRunningApplication(processIdentifier: previous),
           app.bundleIdentifier == Bundle.main.bundleIdentifier,
           let path = imagePath(of: previous), let journal = journalContaining(path),
           earlierImage(path, in: journal), version(in: bundle) == expected,
           !waitForExit([app], seconds: 8), getppid() == previous, imagePath(of: previous) == path {
            NSLog("RichDesktop update reopen: retiring a predecessor that began its handoff pid %d", previous)
            _ = app.forceTerminate()
        }
        return reopen(bundle: bundle, waitingFor: previous, version: expected, background: true)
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
