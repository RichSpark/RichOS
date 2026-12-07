import AppKit
import ScreenCaptureKit

@MainActor
final class CompactWindowCovers {
    static let permissionOfferedKey = "OfferedCompactWindowScreenRecording"
    static let permissionExplanation = "Screen Recording is needed to get rid of a small imperfection macOS leaves at the bottom right edge of the screen."

    private struct Key: Hashable {
        let window: CGWindowID
        let display: CGDirectDisplayID
    }

    private struct Region: Equatable {
        let display: DisplayCoordinates
        let frame: CGRect
        let desktopPicture: URL?
        let darkAppearance: Bool
    }

    private var covers: [Key: Cover] = [:]

    func update(_ parked: [WindowOrderEntry], displays: [DisplayCoordinates]) {
        guard #available(macOS 14, *), !parked.isEmpty, CGPreflightScreenCaptureAccess() else {
            removeAll()
            return
        }
        let order = WindowAccessibility.order()
        let indices = Dictionary(uniqueKeysWithValues: order.enumerated().map { ($0.element.number, $0.offset) })
        let dark = NSApp.effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
        var next: [Key: Region] = [:]
        for display in displays {
            let strips = parked.compactMap { window -> (CGWindowID, CGRect)? in
                guard let index = indices[window.number], order[index] == window else { return nil }
                let strip = window.frame.intersection(display.nativeFrame)
                guard !strip.isEmpty, strip.width <= 1 else { return nil }
                return (window.number, strip)
            }
            guard !strips.isEmpty else { continue }
            let screen = NSScreen.screens.first { DisplayCoordinates(screen: $0)?.id == display.id }
            let picture = screen.flatMap { NSWorkspace.shared.desktopImageURL(for: $0) }
            for (window, strip) in strips {
                // Include the shadow surrounding the system's visible strip.
                let frame = strip.insetBy(dx: -72, dy: -40).integral.intersection(display.nativeFrame)
                next[Key(window: window, display: display.id)] =
                    Region(display: display, frame: frame, desktopPicture: picture, darkAppearance: dark)
            }
        }
        for (key, cover) in covers where next[key] != cover.region {
            cover.close()
            covers.removeValue(forKey: key)
        }
        for (key, region) in next {
            let cover = covers[key] ?? Cover(region: region)
            covers[key] = cover
            if let panel = cover.panel, let target = indices[key.window] {
                if target == 0 || order[target - 1].number != CGWindowID(exactly: panel.windowNumber) {
                    panel.order(.above, relativeTo: Int(key.window))
                }
            }
            cover.captureIfDue(above: key.window)
        }
    }

    func removeAll() {
        for cover in covers.values { cover.close() }
        covers.removeAll()
    }

    @MainActor
    private final class Cover {
        let region: Region
        private(set) var panel: NSPanel?
        private var captureTask: Task<Void, Never>?
        private var nextCaptureAt: TimeInterval = 0

        init(region: Region) {
            self.region = region
        }

        @available(macOS 14, *)
        func captureIfDue(above window: CGWindowID) {
            guard captureTask == nil, ProcessInfo.processInfo.systemUptime >= nextCaptureAt else { return }
            // Dynamic pictures can change their pixels while keeping the same URL.
            nextCaptureAt = ProcessInfo.processInfo.systemUptime + 5
            captureTask = Task { [weak self] in
                guard let self else { return }
                defer { self.captureTask = nil }
                let region = self.region
                guard let content = try? await SCShareableContent.excludingDesktopWindows(true, onScreenWindowsOnly: true),
                      let display = content.displays.first(where: { $0.displayID == region.display.id }),
                      !Task.isCancelled else { return }
                let filter = SCContentFilter(display: display, excludingWindows: content.windows)
                if #available(macOS 14.2, *) { filter.includeMenuBar = false }
                let configuration = SCStreamConfiguration()
                configuration.sourceRect = region.frame.offsetBy(dx: -region.display.nativeFrame.minX,
                                                                  dy: -region.display.nativeFrame.minY)
                configuration.width = Int(region.frame.width * region.display.scale)
                configuration.height = Int(region.frame.height * region.display.scale)
                configuration.showsCursor = false
                guard let image = try? await SCScreenshotManager.captureImage(contentFilter: filter, configuration: configuration),
                      !Task.isCancelled, WindowAccessibility.row(window) != nil else { return }
                self.nextCaptureAt = ProcessInfo.processInfo.systemUptime + 15
                self.show(image, above: window)
            }
        }

        private func show(_ image: CGImage, above window: CGWindowID) {
            let contents = NSImage(cgImage: image, size: region.frame.size)
            if let picture = panel?.contentView as? NSImageView {
                picture.image = contents
                return
            }
            let frame = region.display.appKitRect(fromNative: region.frame)
            let panel = NSPanel(contentRect: frame, styleMask: [.borderless, .nonactivatingPanel],
                                backing: .buffered, defer: false)
            panel.level = .normal
            panel.hasShadow = false
            panel.hidesOnDeactivate = false
            panel.ignoresMouseEvents = true
            panel.isReleasedWhenClosed = false
            panel.collectionBehavior = [.managed, .ignoresCycle, .fullScreenNone]
            panel.animationBehavior = .none
            let picture = NSImageView(frame: CGRect(origin: .zero, size: frame.size))
            picture.image = contents
            picture.imageScaling = .scaleAxesIndependently
            panel.contentView = picture
            panel.order(.above, relativeTo: Int(window))
            self.panel = panel
        }

        func close() {
            captureTask?.cancel()
            panel?.close()
        }
    }
}
