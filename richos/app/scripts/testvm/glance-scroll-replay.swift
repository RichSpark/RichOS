// glance-scroll-replay.swift — replay the views a debug RichGlance kept during a scrolling capture
// (RichGlanceScrollingFramesForTesting; glance-browser-scroll-walk.sh GLANCE_KEEP_FRAMES=1) through the
// stitcher on the host, to see where a real page goes wrong. Built together with ScrollStitcher.swift:
//
//   xcrun swiftc -O -o replay richos/tools/richfiles/Sources/RichGlance/ScrollStitcher.swift \
//       richos/app/scripts/testvm/glance-scroll-replay.swift
//   replay <frames-folder> <out-prefix>
//
// The views are appended in the order of their numbers (0001-part1-….png, each named with what the app
// made of it). Prints what the stitcher makes of each view now, then the parts that stood still, and writes
// <out-prefix>-page.png (the page only) and <out-prefix>-everything.png. EXIT STATUS: 0 when it wrote
// a picture.
import CoreGraphics
import Foundation
import ImageIO

@main
struct Replay {
    static func main() {
        let args = CommandLine.arguments
        guard args.count == 3 else { print("usage: replay <frames-folder> <out-prefix>"); exit(2) }
        let folder = URL(fileURLWithPath: args[1])
        let names = ((try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? []).filter { $0.hasSuffix(".png") }.sorted()
        var stitcher = ScrollStitcher()
        for name in names {
            guard let source = CGImageSourceCreateWithURL(folder.appendingPathComponent(name) as CFURL, nil),
                  let image = CGImageSourceCreateImageAtIndex(source, 0, nil) else { continue }
            let update = stitcher.append(image)
            print("\(name) -> \(update) size \(Int(stitcher.size.width)) × \(Int(stitcher.size.height))")
        }
        print("still parts: \(stitcher.stillParts)")
        func write(_ image: CGImage?, _ path: String) -> Bool {
            guard let image, let destination = CGImageDestinationCreateWithURL(URL(fileURLWithPath: path) as CFURL,
                                                                                "public.png" as CFString, 1, nil) else { return false }
            CGImageDestinationAddImage(destination, image, nil)
            return CGImageDestinationFinalize(destination)
        }
        let page = write(stitcher.image(page: true), args[2] + "-page.png")
        let everything = write(stitcher.image(), args[2] + "-everything.png")
        print("wrote page=\(page) everything=\(everything)")
        exit(page || everything ? 0 : 1)
    }
}
