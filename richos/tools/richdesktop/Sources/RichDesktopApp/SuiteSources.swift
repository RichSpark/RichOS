import AppKit
import Darwin
import RichDesktopCore

@MainActor
enum SuiteSources {
    static func capture(_ window: NativeWindow, includingShelf: Bool) async -> WindowSource? {
        guard let identifier = window.application.bundleIdentifier,
              let location = window.application.bundleURL?.standardizedFileURL else { return nil }
        switch identifier {
        case "app.richos.richfiles":
            guard location == richFiles, let data = await richFilesRequest(
                .init(operation: .capture, windowNumber: Int(window.identity.number), includeShelf: includingShelf)
            )?.session else { return nil }
            return WindowSource(kind: .richFiles, bundleIdentifier: identifier, suiteState: data)
        case "com.richos.app":
            guard location == richOS, let payload = await chat(.init(action: "desktop_snapshot"), pid: window.identity.process),
                  payload.windowNumber == window.identity.number, let state = payload.state,
                  let data = try? JSONEncoder().encode(state) else { return nil }
            return WindowSource(kind: .richOS, bundleIdentifier: identifier, suiteState: data)
        default:
            return nil
        }
    }

    /// Keep RichFiles' encoded reference identity and the rest of its session intact.
    /// Only the selected Shelf rows change in the payload sent back to its owner.
    static func shelfReferences(_ source: WindowSource) -> [(index: Int, url: URL)] {
        guard let payload = shelfPayload(source), let entries = payload["shelf"] as? [[String: Any]] else { return [] }
        return entries.enumerated().compactMap { index, entry in
            guard let raw = entry["url"] as? String, let url = URL(string: raw), url.isFileURL else { return nil }
            return (index, url)
        }
    }

    static func selectingShelf(_ indices: Set<Int>, in source: WindowSource) -> WindowSource {
        guard var payload = shelfPayload(source), let entries = payload["shelf"] as? [[String: Any]] else { return source }
        payload["shelf"] = entries.enumerated().compactMap { indices.contains($0.offset) ? $0.element : nil }
        var updated = source
        updated.suiteState = (try? JSONSerialization.data(withJSONObject: payload, options: [.sortedKeys])) ?? source.suiteState
        return updated
    }

    private static func shelfPayload(_ source: WindowSource) -> [String: Any]? {
        guard source.kind == .richFiles, let bytes = source.suiteState else { return nil }
        return (try? JSONSerialization.jsonObject(with: bytes)) as? [String: Any]
    }

    static func restore(_ member: UUID, source: WindowSource, display: CGRect, explicitChat: Bool = false) async -> SourceRestore.Outcome {
        guard let session = source.suiteState else { return .needsWindow }
        let identifier: String
        let number: UInt32?
        let bundle: URL
        switch source.kind {
        case .richFiles:
            identifier = "app.richos.richfiles"
            bundle = richFiles
            guard let result = await richFilesRequest(.init(operation: .restore, member: member, session: session)),
                  result.accepted else { return .failed }
            number = result.windowNumber.flatMap(UInt32.init(exactly:))
        case .richOS:
            identifier = "com.richos.app"
            bundle = richOS
            guard let state = try? JSONDecoder().decode(ChatState.self, from: session),
                  let app = await application(identifier, bundle: bundle),
                  let result = await chat(.init(action: "desktop_restore", state: state, explicit: explicitChat), pid: app.processIdentifier)
            else { return .failed }
            if result.needsConfirmation == true { return .needsChat }
            guard result.accepted == true else { return .failed }
            number = result.windowNumber
        default:
            return .needsWindow
        }
        guard let number, !Task.isCancelled,
              let app = NSRunningApplication.runningApplications(withBundleIdentifier: identifier)
                .first(where: { $0.bundleURL?.standardizedFileURL == bundle }) else { return .openedInApp }
        let pid = app.processIdentifier
        let deadline = ContinuousClock.now + .seconds(1)
        while !Task.isCancelled, ContinuousClock.now < deadline {
            let visible = await Task.detached { WindowAccessibility.snapshot(on: display) }.value
            if let exact = visible.first(where: { $0.identity.process == pid && $0.identity.number == number }) {
                return .linked(exact)
            }
            try? await Task.sleep(for: .milliseconds(100))
        }
        return .openedInApp
    }

    private static var richFiles: URL {
        Bundle.main.bundleURL.standardizedFileURL.deletingLastPathComponent().appendingPathComponent("RichFiles.app")
    }

    private static var richOS: URL {
        Bundle.main.bundleURL.standardizedFileURL.deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
    }

    private static func application(_ id: String, bundle: URL) async -> NSRunningApplication? {
        if let existing = NSRunningApplication.runningApplications(withBundleIdentifier: id)
            .first(where: { $0.bundleURL?.standardizedFileURL == bundle && $0.isFinishedLaunching }) { return existing }
        guard Bundle(url: bundle)?.bundleIdentifier == id else { return nil }
        let config = NSWorkspace.OpenConfiguration()
        config.activates = false
        config.addsToRecentItems = false
        let (events, continuation) = AsyncStream.makeStream(of: NSRunningApplication.self, bufferingPolicy: .bufferingNewest(1))
        NSWorkspace.shared.openApplication(at: bundle, configuration: config) { app, _ in
            if let app { continuation.yield(app) }
            continuation.finish()
        }
        let timeout = Task {
            try? await Task.sleep(for: .seconds(3))
            continuation.finish()
        }
        var iterator = events.makeAsyncIterator()
        let app = await iterator.next()
        timeout.cancel()
        return app
    }

    private static func richFilesRequest(_ request: SuiteWindowRequest.Request) async -> SuiteWindowRequest.Reply? {
        guard let app = await application("app.richos.richfiles", bundle: richFiles),
              !Task.isCancelled, (try? SuiteWindowRequest.start(request)) != nil else { return nil }
        defer { SuiteWindowRequest.finish(request) }
        let started = ContinuousClock.now + .seconds(1)
        while !app.isFinishedLaunching, !Task.isCancelled, ContinuousClock.now < started {
            try? await Task.sleep(for: .milliseconds(80))
        }
        guard app.isFinishedLaunching, !Task.isCancelled else { return nil }
        DistributedNotificationCenter.default().postNotificationName(SuiteWindowRequest.notice, object: richFiles.path,
            userInfo: ["request": request.id.uuidString, "sender": NSNumber(value: getpid())], deliverImmediately: true)
        while !Task.isCancelled, request.until > Date() {
            if let reply = SuiteWindowRequest.reply(for: request) { return reply }
            try? await Task.sleep(for: .milliseconds(80))
        }
        return nil
    }

    private struct ChatState: Codable {
        let thread: String
        let output: String?
        let startMs: Int?
    }

    /// Returning to a layout must keep the conversation identity. The user
    /// can move within its Output while the view is open.
    static func sameConversation(_ saved: WindowSource, _ live: WindowSource?) -> Bool {
        guard saved.kind == .richOS, let live, live.kind == .richOS,
              saved.bundleIdentifier == live.bundleIdentifier,
              let original = saved.suiteState, let current = live.suiteState,
              let expected = try? JSONDecoder().decode(ChatState.self, from: original),
              let actual = try? JSONDecoder().decode(ChatState.self, from: current) else { return false }
        return !expected.thread.isEmpty && actual.thread == expected.thread
    }

    private struct ChatRequest: Encodable {
        let action: String
        var state: ChatState? = nil
        var explicit: Bool? = nil
    }

    private struct ChatReply: Decodable {
        let accepted: Bool?
        let needsConfirmation: Bool?
        let windowNumber: UInt32?
        let state: ChatState?
    }

    private static func chat(_ request: ChatRequest, pid: pid_t) async -> ChatReply? {
        let count = confstr(_CS_DARWIN_USER_TEMP_DIR, nil, 0)
        guard count > 1, let bytes = try? JSONEncoder().encode(request) else { return nil }
        var directory = [CChar](repeating: 0, count: count)
        guard confstr(_CS_DARWIN_USER_TEMP_DIR, &directory, count) == count else { return nil }
        let base = FileManager.default.string(withFileSystemRepresentation: directory, length: count - 1)
        let path = URL(fileURLWithPath: base, isDirectory: true).appendingPathComponent("richglance-chat/\(pid).sock").path
        return await Task.detached {
            let fd = socket(AF_UNIX, SOCK_STREAM, 0)
            guard fd >= 0 else { return nil }
            let link = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
            defer { try? link.close() }
            var ignore: Int32 = 1
            var bound = timeval(tv_sec: 4, tv_usec: 0)
            _ = setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &ignore, socklen_t(MemoryLayout<Int32>.size))
            _ = setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, &bound, socklen_t(MemoryLayout<timeval>.size))
            _ = setsockopt(fd, SOL_SOCKET, SO_SNDTIMEO, &bound, socklen_t(MemoryLayout<timeval>.size))
            var address = sockaddr_un()
            address.sun_family = sa_family_t(AF_UNIX)
            address.sun_len = UInt8(MemoryLayout<sockaddr_un>.size)
            let name = Array(path.utf8CString)
            guard name.count <= MemoryLayout.size(ofValue: address.sun_path) else { return nil }
            withUnsafeMutableBytes(of: &address.sun_path) { target in
                name.withUnsafeBytes { target.copyBytes(from: $0) }
            }
            let length = socklen_t(address.sun_len)
            let connected = withUnsafePointer(to: &address) { pointer in
                pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                    connect(fd, $0, length)
                }
            }
            guard connected == 0 else { return nil }
            do {
                try link.write(contentsOf: bytes + Data([10]))
                var incoming = Data()
                while incoming.count < 16_384 {
                    guard let chunk = try link.read(upToCount: 4_096), !chunk.isEmpty else { break }
                    incoming.append(chunk)
                    if incoming.last == 10 { return try JSONDecoder().decode(ChatReply.self, from: incoming) }
                }
            } catch {}
            return nil
        }.value
    }
}
