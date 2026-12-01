import AppKit
import ServiceManagement

enum DesktopLogin {
    enum Status: String, Encodable {
        case enabled, requiresApproval, off, unavailable
    }

    static var status: Status {
        switch SMAppService.mainApp.status {
        case .enabled: return .enabled
        case .requiresApproval: return .requiresApproval
        case .notRegistered: return .off
        case .notFound: return .unavailable
        @unknown default: return .unavailable
        }
    }

    private static var requested: Bool { status == .enabled || status == .requiresApproval }

    static func set(_ enabled: Bool) -> Bool {
        let service = SMAppService.mainApp
        do {
            if enabled {
                if !requested { try service.register() }
            } else if requested {
                try service.unregister()
            }
        } catch {
            // Registration can complete before another process observes it.
        }
        return requested == enabled
    }

    static var suite: URL? {
        let applications = Bundle.main.bundleURL.standardizedFileURL.deletingLastPathComponent()
        let contents = applications.deletingLastPathComponent()
        guard applications.lastPathComponent == "Applications", contents.lastPathComponent == "Contents" else { return nil }
        return contents.deletingLastPathComponent()
    }

    static func isRunning(_ bundle: URL, identifier: String) -> Bool {
        NSRunningApplication.runningApplications(withBundleIdentifier: identifier).contains {
            $0.processIdentifier != getpid() && $0.bundleURL?.standardizedFileURL == bundle && !$0.isTerminated
        }
    }

    static func launchQuietly(_ bundle: URL) -> Bool {
        guard let identifier = Bundle.main.bundleIdentifier else { return false }
        if isRunning(bundle, identifier: identifier) { return true }
        let launch = Process()
        launch.executableURL = URL(fileURLWithPath: "/usr/bin/open")
        // Start the menu bar companion without taking focus from the suite's window.
        launch.arguments = ["-g", "-a", bundle.path, "--args", "--suite-background"]
        do {
            try launch.run()
            launch.waitUntilExit()
            return launch.terminationStatus == 0
        } catch {
            return false
        }
    }
}
