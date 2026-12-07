import AppKit
import RichDesktopCore

@MainActor
enum SourceRestore {
    enum Outcome {
        case linked(NativeWindow, opened: Bool = false)
        case openedInApp
        case missing
        case needsWindow
        case needsChat
        case failed
    }

    static func openApplication(_ source: WindowSource) async -> Outcome {
        guard let app = NSWorkspace.shared.urlForApplication(withBundleIdentifier: source.bundleIdentifier) else {
            return .missing
        }
        let configuration = NSWorkspace.OpenConfiguration()
        configuration.activates = false
        configuration.addsToRecentItems = false
        do {
            _ = try await NSWorkspace.shared.openApplication(at: app, configuration: configuration)
            return .openedInApp
        } catch {
            return .failed
        }
    }

    static func open(_ source: WindowSource, on display: CGRect) async -> Outcome {
        guard let application = NSWorkspace.shared.urlForApplication(withBundleIdentifier: source.bundleIdentifier) else {
            return .missing
        }
        let original: URL
        switch source.kind {
        case .document:
            guard let url = resolveFile(source) else { return .missing }
            original = url
        case .web:
            guard let url = source.url, ["http", "https"].contains(url.scheme?.lowercased() ?? ""), url.host != nil else {
                return .missing
            }
            original = url
        case .application, .richFiles, .richOS:
            return .needsWindow
        }

        let matching = await matches(source, original: original, display: display)
        guard !Task.isCancelled else { return .failed }
        if matching.count == 1, let existing = matching.first { return .linked(existing) }
        if !matching.isEmpty { return .needsWindow }
        let previous = Set(WindowAccessibility.order().map(\.number))
        let configuration = NSWorkspace.OpenConfiguration()
        configuration.activates = false
        configuration.addsToRecentItems = false
        let (outcomes, continuation) = AsyncStream.makeStream(of: Bool.self, bufferingPolicy: .bufferingNewest(1))
        NSWorkspace.shared.open([original], withApplicationAt: application, configuration: configuration) { app, error in
            continuation.yield(app != nil && error == nil)
            continuation.finish()
        }
        let timeout = Task {
            try? await Task.sleep(for: .seconds(3))
            continuation.finish()
        }
        var iterator = outcomes.makeAsyncIterator()
        let opened = await iterator.next() == true
        timeout.cancel()
        guard opened else { return .failed }
        let deadline = ContinuousClock.now + .seconds(2)
        while !Task.isCancelled, ContinuousClock.now < deadline {
            let candidates = await matches(source, original: original, display: display)
            if candidates.count == 1, let result = candidates.first, !previous.contains(result.identity.number) {
                return .linked(result, opened: true)
            }
            if !candidates.isEmpty { return .openedInApp }
            try? await Task.sleep(for: .milliseconds(125))
        }
        return .openedInApp
    }

    private static func matches(_ source: WindowSource, original: URL, display: CGRect) async -> [NativeWindow] {
        await Task.detached {
            WindowAccessibility.snapshot(on: display).filter {
                $0.application.bundleIdentifier == source.bundleIdentifier && $0.document?.standardized == original.standardized
            }
        }.value
    }

    static func resolveFile(_ source: WindowSource) -> URL? {
        let url: URL
        if let bookmark = source.bookmark {
            var stale = false
            guard let tracked = try? URL(resolvingBookmarkData: bookmark, options: [.withoutUI, .withoutMounting],
                                         relativeTo: nil, bookmarkDataIsStale: &stale) else { return nil }
            url = tracked
        } else if let original = source.url {
            url = original
        } else {
            return nil
        }
        guard url.isFileURL, FileManager.default.fileExists(atPath: url.path) else { return nil }
        return url
    }
}
