import Darwin
import Foundation

enum DesktopTiming {
    enum Operation: String, Codable {
        case canvasLink, windowImport, windowImportRetry
        case desktopPreview, desktopResizeSnap, sweepFeedback, sweepTransition, sweepFromParking, sweepPlacement, sweepReveal, desktopHandoff, wheelSettle, desktopReopen
        case dockInput, dockSource, dockApproach, dockPreview, dockRelease, dockPlacement, dockReturn
        case settingsRead, settingsWrite, settingsApply, commandReveal, updateRestart
    }
    enum Outcome: String, Codable { case complete, issues, unavailable, interrupted, canceled }

    enum CompactReason: String, Codable {
        case exactRecord, missingRecord, changedRecord, runningWindow
        case appReopened, unconfirmedFrame
        case liveTile, waitingForSibling, noEligibleMatch, stateChanged, noCandidate
    }

    struct Span {
        let id: UUID
        let start: TimeInterval

        init(id: UUID = UUID(), start: TimeInterval = ProcessInfo.processInfo.systemUptime) {
            self.id = id
            self.start = start
        }
    }

    private struct Sample: Encodable {
        let id: UUID
        let atMS: Int
        let build: String
        let operation: Operation
        let outcome: Outcome
        let workerMS: Int
        let total: Int
        let confirmed: Int
        let compactReason: CompactReason?
    }

    private static let queue = DispatchQueue(label: "app.richos.richdesktop.diagnostics", qos: .utility)
    private static let maximumBytes: off_t = 128 * 1024
    private static let build = String((Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? "development")
        .filter { $0.isASCII && ($0.isLetter || $0.isNumber || ".-+".contains($0)) }.prefix(40))

    static func record(_ operation: Operation, span: Span, outcome: Outcome, total: Int = 0, confirmed: Int = 0,
                       compactReason: CompactReason? = nil, flush: Bool = false) {
        let sample = Sample(id: span.id, atMS: Int(Date().timeIntervalSince1970 * 1_000), build: build,
                            operation: operation, outcome: outcome,
                            workerMS: Int(max(0, ProcessInfo.processInfo.systemUptime - span.start) * 1_000),
                            total: total, confirmed: confirmed, compactReason: compactReason)
        if flush { try? append(sample) }
        else { queue.async { try? append(sample) } }
    }

    private static func append(_ sample: Sample) throws {
        let folder = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Logs/RichOS", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let fd = open(folder.appendingPathComponent("richdesktop-timing.jsonl").path,
                      O_WRONLY | O_CREAT | O_APPEND | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC, 0o600)
        guard fd >= 0 else { return }
        let handle = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        defer { try? handle.close() }
        var info = stat()
        guard flock(fd, LOCK_EX | LOCK_NB) == 0, fstat(fd, &info) == 0,
              info.st_mode & S_IFMT == S_IFREG, info.st_uid == getuid(),
              info.st_mode & 0o077 == 0, info.st_nlink == 1 else { return }
        var bytes = try JSONEncoder().encode(sample)
        bytes.append(10)
        if info.st_size > maximumBytes - off_t(bytes.count), ftruncate(fd, 0) != 0 { return }
        try handle.write(contentsOf: bytes)
    }
}
