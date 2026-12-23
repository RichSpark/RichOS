import Foundation

/// Which OTHER processes are using the microphone, as JSON lines for the app (`richos-companion
/// watch`; Granola PRD V4, "Meeting prompts and automatic completion").
///
/// The app needs two facts from this: a call app started using the microphone (an unscheduled call
/// to prompt for) and the call app stopped using it (the end of the call, after the app's own grace
/// interval). A device-wide "mic in use" flag cannot give the second while RichOS itself holds the
/// microphone for a capture, so the unit here is the PROCESS: Core Audio's per-process
/// `kAudioProcessPropertyIsRunningInput`, with RichOS's own processes excluded by the caller.
///
/// Everything in this file is pure: the executable reads Core Audio into `[AudioProcess]` and hands
/// each reading to `MicActivityTracker.update`, which says what changed.
public struct AudioProcess: Equatable {
    public let pid: Int32
    public let bundleId: String?
    public let runningInput: Bool
    public let runningOutput: Bool
    /// The process macOS holds responsible for this one: itself for an app the Dock or Finder
    /// opened, the app for its children and for the XPC services that work for it. RichOS's own
    /// webview records the microphone ("Make a video") in WebKit's media process
    /// (`com.apple.WebKit.GPU`), whose pid and bundle id are not the app's; only this names RichOS
    /// as its owner. Safari's media process names Safari, so a call there is still a call.
    public let responsiblePid: Int32?

    public init(pid: Int32, bundleId: String?, runningInput: Bool, runningOutput: Bool, responsiblePid: Int32? = nil) {
        self.pid = pid
        self.bundleId = bundleId
        self.runningInput = runningInput
        self.runningOutput = runningOutput
        self.responsiblePid = responsiblePid
    }

    /// The app this process belongs to, by bundle id. Chrome, Edge, Brave and Electron apps run
    /// audio in helper processes whose bundle id is the app's plus `.helper` (and sometimes a
    /// further suffix: `com.google.Chrome.helper.renderer`); a call is the app's, not the helper's.
    public var family: String? { AudioProcess.family(of: bundleId) }

    /// WebKit's shared bundle can match another app. Ask only the responsible
    /// app and this media process, even if the responsible app has exited.
    public func appName(familyName: (String) -> String?, processName: (Int32) -> String?) -> String? {
        if family?.hasPrefix("com.apple.WebKit.") == true {
            return responsiblePid.flatMap(processName) ?? processName(pid)
        }
        if let family, let name = familyName(family) { return name }
        return processName(pid)
    }

    public static func family(of bundleId: String?) -> String? {
        guard let id = bundleId, !id.isEmpty else { return nil }
        let parts = id.split(separator: ".", omittingEmptySubsequences: false)
        if let i = parts.firstIndex(where: { $0.lowercased() == "helper" }), i > 0 {
            return parts[..<i].joined(separator: ".")
        }
        return id
    }
}

/// Processes the watcher must never report: RichOS's own voice and dictation (the app's pid), the
/// capture companion recording a meeting, the watcher itself, and any process one of those is
/// responsible for (the webview's microphone, recorded in WebKit's media process).
public struct MicActivityFilter: Equatable {
    public var pids: Set<Int32>
    /// Matched against a process's bundle id AND its family, so excluding `com.richos.app`
    /// also excludes any `com.richos.app.helper`.
    public var bundleIds: Set<String>

    public init(pids: Set<Int32> = [], bundleIds: Set<String> = []) {
        self.pids = pids
        self.bundleIds = bundleIds
    }

    public func exclusionReason(_ p: AudioProcess) -> String? {
        // The system screen recorder can open audio input without anyone joining a call.
        if p.bundleId == "com.apple.screencapture" || p.bundleId == "com.apple.screencaptureui" { return "screen_recording" }
        if pids.contains(p.pid) { return "richos_audio" }
        if let owner = p.responsiblePid, pids.contains(owner) { return "richos_audio" }
        if let id = p.bundleId, bundleIds.contains(id) { return "richos_audio" }
        if let fam = p.family, bundleIds.contains(fam) { return "richos_audio" }
        return nil
    }

    public func excludes(_ p: AudioProcess) -> Bool { exclusionReason(p) != nil }
}

public enum MicActivityChange: Equatable {
    /// The process began running input (or was already running it at the first reading).
    case started(AudioProcess)
    /// The process released its call audio. `exited` is true when it left Core Audio's process list
    /// altogether (quit or crashed).
    case stopped(AudioProcess, exited: Bool)
}

/// Turns successive full readings of Core Audio's process list into started/stopped changes.
/// A reading is the whole list each time, so a missed callback can never leave the state wrong for
/// longer than the next reading: there is no inference from the ABSENCE of a callback.
public struct MicActivityTracker {
    public let filter: MicActivityFilter
    /// Processes that opened input and whose call audio has not ended, by PID.
    public private(set) var active: [Int32: AudioProcess] = [:]
    private var chromeJoinStarted: [Int32: Int64] = [:]

    /// A live Chrome Zoom join reopened its input six seconds after first opening it, while
    /// playback stayed open. Follow playback only during that initial input reset. Chrome uses
    /// one audio process across tabs, so playback cannot tell when an established call ends.
    private static let chromeJoinWindowMs: Int64 = 8_000

    public init(filter: MicActivityFilter) { self.filter = filter }

    /// WebKit reuses the same service bundle IDs across unrelated host apps. Its
    /// responsible process is the only safe way to associate its input and output.
    private func isWebKit(_ process: AudioProcess) -> Bool {
        process.family?.hasPrefix("com.apple.WebKit.") == true
    }

    private func audioFamily(_ process: AudioProcess) -> String? {
        isWebKit(process) ? nil : process.family
    }

    public mutating func update(_ reading: [AudioProcess], at ms: Int64,
                                skipped: (AudioProcess, String) -> Void = { _, _ in }) -> [MicActivityChange] {
        var now: [Int32: AudioProcess] = [:]
        var present = Set<Int32>()
        let external = reading.filter { process in
            guard let reason = filter.exclusionReason(process) else { return true }
            if process.runningInput { skipped(process, reason) }
            return false
        }
        let output = external.filter(\.runningOutput)
        let outputPids = Set(output.map(\.pid))
        let webKitOutputOwners = Set(output.filter(isWebKit).compactMap(\.responsiblePid))
        let outputFamilies = Set(output.compactMap(audioFamily))
        for p in external {
            present.insert(p.pid)
            let isChrome = p.family == "com.google.Chrome"
            if p.runningInput {
                // Input alone is also used by dictation and recording apps. Require
                // associated playback at admission, then follow input for call end.
                // A launcher can be responsible for several unrelated processes.
                // Only use responsibility to join WebKit with its host or its siblings.
                let webKitHostPlayback = isWebKit(p) && p.responsiblePid.map {
                    outputPids.contains($0) || webKitOutputOwners.contains($0)
                } == true
                guard active[p.pid] != nil || p.runningOutput
                    || webKitOutputOwners.contains(p.pid) || webKitHostPlayback
                    || audioFamily(p).map(outputFamilies.contains) == true
                else {
                    skipped(p, "input_without_playback")
                    continue
                }
                now[p.pid] = p
                if isChrome, active[p.pid] == nil {
                    chromeJoinStarted[p.pid] = ms
                } else if isChrome, active[p.pid]?.runningInput == false {
                    chromeJoinStarted.removeValue(forKey: p.pid)
                }
            } else if isChrome, p.runningOutput, let began = chromeJoinStarted[p.pid],
                      ms - began < Self.chromeJoinWindowMs {
                now[p.pid] = p
            }
        }
        chromeJoinStarted = chromeJoinStarted.filter { pid, began in
            now[pid] != nil && ms - began < Self.chromeJoinWindowMs
        }
        var changes: [MicActivityChange] = []
        // Stopped first, in pid order, so the output is deterministic.
        for pid in active.keys.sorted() where now[pid] == nil {
            changes.append(.stopped(active[pid]!, exited: !present.contains(pid)))
        }
        for pid in now.keys.sorted() where active[pid] == nil {
            changes.append(.started(now[pid]!))
        }
        active = now
        return changes
    }

    /// One JSON line for a change. `app` is the display name of the process's app when the caller
    /// could find one (e.g. "zoom.us", "Google Chrome"), else null.
    public static func line(_ change: MicActivityChange, at ms: Int64, app: String?) -> JSON {
        let p: AudioProcess
        var fields: [(String, JSON)] = [("type", .string("input"))]
        switch change {
        case .started(let s):
            p = s
            fields.append(("state", .string("started")))
        case .stopped(let s, let exited):
            p = s
            fields.append(("state", .string("stopped")))
            fields.append(("exited", .bool(exited)))
        }
        fields += [
            ("at", .int(Int(ms))),
            ("pid", .int(Int(p.pid))),
            ("bundleId", p.bundleId.map(JSON.string) ?? .null),
            ("family", p.family.map(JSON.string) ?? .null),
            ("app", app.map(JSON.string) ?? .null),
        ]
        return .object(fields)
    }
}
