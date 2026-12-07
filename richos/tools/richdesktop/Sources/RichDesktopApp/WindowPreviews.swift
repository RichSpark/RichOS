import AppKit
import CoreImage
import ScreenCaptureKit

enum WindowPreviews {
    static func read(_ targets: [UUID: NativeWindow], limit: Duration = .milliseconds(600)) async -> [UUID: CGImage] {
        guard CGPreflightScreenCaptureAccess(), !targets.isEmpty else { return [:] }
        let (events, continuation) = AsyncStream.makeStream(of: (UUID, CGImage).self)
        let capture = Task {
            defer { continuation.finish() }
            guard let content = try? await SCShareableContent.excludingDesktopWindows(true, onScreenWindowsOnly: true) else { return }
            for (id, target) in targets {
                guard !Task.isCancelled, CGPreflightScreenCaptureAccess() else { return }
                let matches = content.windows.filter { candidate in
                    candidate.isOnScreen && candidate.windowID == target.identity.number
                        && candidate.owningApplication?.processID == target.identity.process
                        && candidate.frame == target.frame && candidate.title == target.title
                }
                guard matches.count == 1, let window = matches.first, let image = try? await snapshot(window),
                      !Task.isCancelled, target.isCurrent(in: WindowAccessibility.order()) else { continue }
                continuation.yield((id, image))
            }
        }
        let timeout = Task {
            try? await Task.sleep(for: limit)
            continuation.finish()
            capture.cancel()
        }
        var results: [UUID: CGImage] = [:]
        await withTaskCancellationHandler {
            for await (id, image) in events { results[id] = image }
        } onCancel: {
            continuation.finish()
            capture.cancel()
        }
        timeout.cancel()
        return !Task.isCancelled && CGPreflightScreenCaptureAccess() ? results : [:]
    }

    static func minimized(_ targets: [MinimizedWindow]) async -> [UUID: CGImage] {
        guard CGPreflightScreenCaptureAccess(), !targets.isEmpty,
              let content = try? await SCShareableContent.excludingDesktopWindows(true, onScreenWindowsOnly: false)
        else { return [:] }
        var result: [UUID: CGImage] = [:]
        for target in targets {
            guard !Task.isCancelled, CGPreflightScreenCaptureAccess() else { return [:] }
            guard let number = target.number, let frame = target.frame,
                  let window = content.windows.first(where: {
                      $0.windowID == number && $0.owningApplication?.processID == target.application.processIdentifier &&
                          $0.frame == frame && $0.title == target.title
                  }), let image = try? await snapshot(window),
                  WindowAccessibility.value(target.element, kAXMinimizedAttribute) as? Bool == true else { continue }
            result[target.id] = image
        }
        return result
    }

    private static func snapshot(_ window: SCWindow) async throws -> CGImage? {
        let filter = SCContentFilter(desktopIndependentWindow: window)
        let size = window.frame.size
        guard size.width >= 24, size.height >= 24 else { return nil }
        let scale = min(1, 560 / max(size.width, size.height))
        let config = SCStreamConfiguration()
        config.width = Int(size.width * scale)
        config.height = Int(size.height * scale)
        config.showsCursor = false
        config.capturesAudio = false
        if #available(macOS 14.2, *) { config.includeChildWindows = false }
        let image: CGImage?
        if #available(macOS 14, *) {
            config.ignoreShadowsSingleWindow = true
            config.ignoreGlobalClipSingleWindow = true
            image = try await SCScreenshotManager.captureImage(contentFilter: filter, configuration: config)
        } else {
            let output = FirstWindowFrame()
            let stream = SCStream(filter: filter, configuration: config, delegate: output)
            try stream.addStreamOutput(output, type: .screen, sampleHandlerQueue: output.queue)
            try await stream.startCapture()
            let frames = output.frames
            let wait = Task {
                try? await Task.sleep(for: .milliseconds(350))
                output.continuation.finish()
            }
            var iterator = frames.makeAsyncIterator()
            image = await iterator.next()
            wait.cancel()
            try? await stream.stopCapture()
        }
        guard let image, hasVisibleContent(image) else { return nil }
        return image
    }

    private static func hasVisibleContent(_ image: CGImage) -> Bool {
        guard let context = CGContext(data: nil, width: 12, height: 12, bitsPerComponent: 8, bytesPerRow: 48,
                                      space: CGColorSpaceCreateDeviceRGB(),
                                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return false }
        context.draw(image, in: CGRect(x: 0, y: 0, width: 12, height: 12))
        guard let data = context.data?.assumingMemoryBound(to: UInt8.self) else { return false }
        return stride(from: 0, to: 576, by: 4).contains { offset in
            data[offset + 3] > 20 && max(data[offset], data[offset + 1], data[offset + 2]) > 15
        }
    }
}

private final class FirstWindowFrame: NSObject, SCStreamOutput, SCStreamDelegate {
    let queue = DispatchQueue(label: "app.richos.richdesktop.first-window-frame")
    let frames: AsyncStream<CGImage>
    let continuation: AsyncStream<CGImage>.Continuation
    private var delivered = false

    override init() {
        (frames, continuation) = AsyncStream.makeStream(bufferingPolicy: .bufferingNewest(1))
        super.init()
    }

    func stream(_ stream: SCStream, didOutputSampleBuffer buffer: CMSampleBuffer, of type: SCStreamOutputType) {
        guard !delivered, type == .screen, let pixels = buffer.imageBuffer,
              let metadata = CMSampleBufferGetSampleAttachmentsArray(buffer, createIfNecessary: false) as? [[SCStreamFrameInfo: Any]],
              metadata.first?[.status] as? Int == SCFrameStatus.complete.rawValue else { return }
        let frame = CIImage(cvPixelBuffer: pixels)
        guard let image = CIContext().createCGImage(frame, from: frame.extent) else { return }
        delivered = true
        continuation.yield(image)
        continuation.finish()
    }

    func stream(_ stream: SCStream, didStopWithError error: any Error) { continuation.finish() }
}
