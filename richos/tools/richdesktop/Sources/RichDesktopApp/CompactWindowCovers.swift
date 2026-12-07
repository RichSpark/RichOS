import AppKit
import CoreImage
import OSLog
import ScreenCaptureKit

@MainActor
final class CompactWindowCovers {
    static let permissionOfferedKey = "OfferedCompactWindowScreenRecording"
    static let permissionExplanation = "Screen Recording is needed to get rid of a small imperfection macOS leaves at the bottom right edge of the screen."

    private struct Key: Hashable {
        let display: CGDirectDisplayID
        let left: Bool
    }

    private struct Region: Equatable {
        let display: DisplayCoordinates
        let frame: CGRect
        var windows: Set<CGWindowID>
    }

    private let trace = Logger(subsystem: "app.richos.richdesktop", category: "compact-window")
    private var regions: [Key: Region] = [:]
    private var covers: [Key: Cover] = [:]
    private var retryAfter: TimeInterval = 0

    func update(_ parked: [WindowOrderEntry], displays: [DisplayCoordinates]) {
        var next: [Key: Region] = [:]
        if !parked.isEmpty, CGPreflightScreenCaptureAccess() {
            let visible = Dictionary(uniqueKeysWithValues: WindowAccessibility.order().map { ($0.number, $0) })
            for window in parked where visible[window.number] == window {
                for display in displays {
                    let strip = window.frame.intersection(display.nativeFrame)
                    guard !strip.isEmpty, strip.width <= 1 else { continue }
                    let key = Key(display: display.id, left: strip.midX < display.nativeFrame.midX)
                    // Leave room for the system shadow around the visible strip.
                    let frame = strip.insetBy(dx: -72, dy: -40).integral.intersection(display.nativeFrame)
                    let prior = next[key]
                    next[key] = Region(display: display, frame: prior?.frame.union(frame) ?? frame,
                                       windows: (prior?.windows ?? []).union([window.number]))
                }
            }
        }
        let changed = regions != next
        if changed {
            close()
            regions = next
            retryAfter = 0
        }
        guard !regions.isEmpty, covers.count != regions.count, ProcessInfo.processInfo.systemUptime >= retryAfter else { return }
        for (key, region) in regions where covers[key] == nil {
            covers[key] = Cover(region: region)
        }
        let coveredWindows = Set(covers.values.compactMap { CGWindowID(exactly: $0.panel.windowNumber) })
        guard coveredWindows.count == covers.count else {
            close()
            retryAfter = ProcessInfo.processInfo.systemUptime + 2
            return
        }
        let parkedWindows = regions.values.reduce(into: Set<CGWindowID>()) { $0.formUnion($1.windows) }
        for (key, cover) in covers where cover.task == nil {
            cover.start(excluding: coveredWindows.union(parkedWindows)) { [weak self, weak cover] in
                guard let self, let cover, self.covers[key] === cover else { return }
                self.trace.notice("Live compact-window edge cover ended; retaining the verified parking position")
                // Restart the set together so an old filter cannot see a replacement panel.
                self.close()
                self.retryAfter = ProcessInfo.processInfo.systemUptime + 2
            }
        }
    }

    private func close() {
        for cover in covers.values { cover.close() }
        covers.removeAll()
    }

    @MainActor
    private final class Cover {
        let panel: NSPanel
        let picture: NSImageView
        let region: Region
        var task: Task<Void, Never>?

        init(region: Region) {
            self.region = region
            let frame = region.display.appKitRect(fromNative: region.frame)
            panel = NSPanel(contentRect: frame, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
            panel.level = .statusBar
            panel.isOpaque = false
            panel.backgroundColor = .clear
            panel.hasShadow = false
            panel.hidesOnDeactivate = false
            panel.ignoresMouseEvents = true
            panel.isReleasedWhenClosed = false
            panel.collectionBehavior = [.managed, .ignoresCycle, .fullScreenNone]
            panel.animationBehavior = .none
            picture = NSImageView(frame: CGRect(origin: .zero, size: frame.size))
            picture.imageScaling = .scaleAxesIndependently
            panel.contentView = picture
            // The transparent panel must have a WindowServer number before finding exclusions.
            panel.orderFrontRegardless()
        }

        func start(excluding identifiers: Set<CGWindowID>, ended: @escaping @MainActor () -> Void) {
            let region = region
            task = Task { [weak self] in
                let output = CompactCoverFrames()
                defer {
                    if !Task.isCancelled { ended() }
                }
                do {
                    let content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: false)
                    guard !Task.isCancelled, let display = content.displays.first(where: { $0.displayID == region.display.id }) else { return }
                    let excluded = content.windows.filter { identifiers.contains($0.windowID) }
                    guard Set(excluded.map(\.windowID)) == identifiers else { return }
                    let filter = SCContentFilter(display: display, excludingWindows: excluded)
                    let configuration = SCStreamConfiguration()
                    configuration.sourceRect = region.frame.offsetBy(dx: -region.display.nativeFrame.minX,
                                                                      dy: -region.display.nativeFrame.minY)
                    configuration.width = Int(region.frame.width * region.display.scale)
                    configuration.height = Int(region.frame.height * region.display.scale)
                    configuration.minimumFrameInterval = CMTime(value: 1, timescale: 60)
                    configuration.queueDepth = 3
                    configuration.pixelFormat = kCVPixelFormatType_32BGRA
                    configuration.showsCursor = false
                    configuration.capturesAudio = false
                    let stream = SCStream(filter: filter, configuration: configuration, delegate: output)
                    try stream.addStreamOutput(output, type: .screen, sampleHandlerQueue: output.queue)
                    try await stream.startCapture()
                    let timeout = Task {
                        try await Task.sleep(for: .seconds(3))
                        output.continuation.finish()
                    }
                    for await image in output.frames {
                        guard !Task.isCancelled, let self else { break }
                        timeout.cancel()
                        self.picture.image = NSImage(cgImage: image, size: region.frame.size)
                    }
                    timeout.cancel()
                    try? await stream.stopCapture()
                } catch {
                    // Native parking remains usable if ScreenCaptureKit cannot start or is revoked.
                }
            }
        }

        func close() {
            task?.cancel()
            task = nil
            panel.close()
        }
    }
}

private final class CompactCoverFrames: NSObject, SCStreamOutput, SCStreamDelegate {
    let queue = DispatchQueue(label: "app.richos.richdesktop.compact-cover")
    let frames: AsyncStream<CGImage>
    let continuation: AsyncStream<CGImage>.Continuation
    private let context = CIContext(options: [.cacheIntermediates: false])

    override init() {
        (frames, continuation) = AsyncStream.makeStream(bufferingPolicy: .bufferingNewest(1))
        super.init()
    }

    func stream(_ stream: SCStream, didOutputSampleBuffer buffer: CMSampleBuffer, of type: SCStreamOutputType) {
        guard type == .screen, let pixels = buffer.imageBuffer,
              let metadata = CMSampleBufferGetSampleAttachmentsArray(buffer, createIfNecessary: false) as? [[SCStreamFrameInfo: Any]],
              metadata.first?[.status] as? Int == SCFrameStatus.complete.rawValue else { return }
        let frame = CIImage(cvPixelBuffer: pixels)
        guard let image = context.createCGImage(frame, from: frame.extent) else { return }
        continuation.yield(image)
    }

    func stream(_ stream: SCStream, didStopWithError error: any Error) {
        continuation.finish()
    }
}
