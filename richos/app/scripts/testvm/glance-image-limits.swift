// glance-image-limits.swift — how tall a RichGlance scrolling capture can be before something in macOS
// stops it, measured where it runs. Built on the host by glance-browser-scroll-walk.sh (GLANCE_LIMITS=1)
// and run in the guest.
//
//   glance-image-limits <width> <height> [<height> ...]
//
// For each height, a picture <width> pixels wide is made the way the stitcher makes its result (one
// 32-bit buffer handed to CGImage), then put through every place the picture goes: a PNG written with
// ImageIO (Save PNG… and Copy Image), the pasteboard written and read back as PNG (Copy Image), and a
// part of it drawn by NSImage into a window-sized bitmap (the result preview and the editor). Prints one
// line a height: each step's outcome and seconds, the PNG's size and the process's peak memory. A step
// that fails says so; nothing is retried.
import AppKit
import ImageIO
import UniformTypeIdentifiers

func peakMB() -> Double {
    var usage = rusage()
    getrusage(RUSAGE_SELF, &usage)
    return Double(usage.ru_maxrss) / 1_048_576  // bytes on macOS
}

func timed<T>(_ work: () -> T) -> (T, Double) {
    let start = Date()
    let value = work()
    return (value, Date().timeIntervalSince(start))
}

let args = CommandLine.arguments.dropFirst().compactMap { Int($0) }
guard args.count >= 2 else { print("usage: glance-image-limits <width> <height> [<height> ...]"); exit(2) }
let width = args[0]
let space = CGColorSpace(name: CGColorSpace.sRGB)!
let info = CGBitmapInfo(rawValue: CGBitmapInfo.byteOrder32Little.rawValue | CGImageAlphaInfo.premultipliedFirst.rawValue)
for height in args.dropFirst() {
    autoreleasepool {
        var line = "\(width) × \(height) px (\(width * height / 1_000_000) M px):"
        let (made, makeSeconds) = timed { () -> CGImage? in
            var data = Data(count: width * height * 4)
            data.withUnsafeMutableBytes { raw in
                let pixels = raw.bindMemory(to: UInt32.self)
                for y in 0..<height {
                    let value: UInt32 = 0xff00_0000 | UInt32((y * 2654435761) & 0x00ff_ffff)
                    for x in stride(from: 0, to: width, by: 1) { pixels[y * width + x] = x % 97 == 0 ? 0xff00_0000 : value }
                }
            }
            guard let provider = CGDataProvider(data: data as CFData) else { return nil }
            return CGImage(width: width, height: height, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: width * 4,
                           space: space, bitmapInfo: info, provider: provider, decode: nil, shouldInterpolate: false,
                           intent: .defaultIntent)
        }
        guard let image = made else { print(line + " CGImage FAILED"); return }
        line += String(format: " image %.1fs", makeSeconds)
        let url = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("glance-limit-\(height).png")
        let (written, pngSeconds) = timed { () -> Bool in
            guard let destination = CGImageDestinationCreateWithURL(url as CFURL, UTType.png.identifier as CFString, 1, nil) else { return false }
            CGImageDestinationAddImage(destination, image, nil)
            return CGImageDestinationFinalize(destination)
        }
        let size = (try? FileManager.default.attributesOfItem(atPath: url.path)[.size] as? Int) ?? 0
        line += String(format: " · PNG %@ %.1fs %d MB", written ? "ok" : "FAILED", pngSeconds, size / 1_048_576)
        let (pasted, pasteSeconds) = timed { () -> Bool in
            guard let png = try? Data(contentsOf: url) else { return false }
            let board = NSPasteboard.general
            board.clearContents()
            guard board.setData(png, forType: .png), let back = board.data(forType: .png),
                  let source = CGImageSourceCreateWithData(back as CFData, nil),
                  let read = CGImageSourceCreateImageAtIndex(source, 0, nil) else { return false }
            return read.width == width && read.height == height
        }
        line += String(format: " · pasteboard %@ %.1fs", pasted ? "ok" : "FAILED", pasteSeconds)
        let (drawn, drawSeconds) = timed { () -> Bool in
            guard let view = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: 1600, pixelsHigh: 1000, bitsPerSample: 8,
                                              samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB,
                                              bytesPerRow: 0, bitsPerPixel: 0),
                  let context = NSGraphicsContext(bitmapImageRep: view) else { return false }
            NSGraphicsContext.saveGraphicsState()
            NSGraphicsContext.current = context
            let picture = NSImage(cgImage: image, size: NSSize(width: width, height: height))
            // The bottom of the picture at full size, as the editor shows a long capture scrolled down.
            picture.draw(in: NSRect(x: 0, y: 0, width: 1600, height: 1000),
                         from: NSRect(x: 0, y: 0, width: min(1600, width), height: 1000), operation: .copy, fraction: 1)
            NSGraphicsContext.restoreGraphicsState()
            return view.colorAt(x: 10, y: 10) != nil
        }
        line += String(format: " · draw %@ %.1fs · peak %.0f MB", drawn ? "ok" : "FAILED", drawSeconds, peakMB())
        try? FileManager.default.removeItem(at: url)
        print(line)
    }
}
