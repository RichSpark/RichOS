// glance-scroll-replay.swift — replay the views a debug RichGlance kept during a scrolling capture
// (RichGlanceScrollingFramesForTesting; glance-browser-scroll-walk.sh GLANCE_KEEP_FRAMES=1) through the
// stitcher on the host, to see where a real page goes wrong. Built together with ScrollStitcher.swift:
//
//   xcrun swiftc -O -parse-as-library -o replay richos/tools/richfiles/Sources/RichGlance/ScrollStitcher.swift \
//       richos/app/scripts/testvm/glance-scroll-replay.swift
//   replay <frames-folder> <out-prefix> [<picture-limit>]
//
// The views are appended in the order of their numbers (0001-part1-….png), each with what the app gave
// the stitcher, read from its name: the step automatic scrolling sent (-s<dx>,<dy>), the rows under the
// pointer (-p<from>_<to>), -auto (scrolling by itself: the pointer's rows place the view too), -again
// (resampling), -final and -over (Start Over came before it: the picture begins again with this view,
// and what was stitched before it is thrown away, as in the app). A new part number starts the next part where the part before ended, as the
// app does; <picture-limit> is the longest side of a picture (the app's
// RichGlanceScrollingPictureLimitForTesting, when the capture set one). Prints what the stitcher makes of
// each view now, then the parts that stood still, and writes <out-prefix>-page.png (the page only) and
// <out-prefix>-everything.png, or <out-prefix>-partN-page.png and -partN-everything.png for a capture in
// parts. EXIT STATUS: 0 when it wrote every picture.
import CoreGraphics
import Foundation
import ImageIO

@main
struct Replay {
    static func main() {
        let args = CommandLine.arguments
        guard args.count == 3 || args.count == 4 else { print("usage: replay <frames-folder> <out-prefix> [<picture-limit>]"); exit(2) }
        let folder = URL(fileURLWithPath: args[1])
        let limit = args.count == 4 ? Int(args[3]) ?? ScrollStitcher.dimensionLimit : ScrollStitcher.dimensionLimit
        let names = ((try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? []).filter { $0.hasSuffix(".png") }.sorted()
        let partsInAll = Set(names.compactMap { part(of: $0) }).count
        var stitcher = ScrollStitcher(dimensionLimit: limit)
        var current = names.first.flatMap { part(of: $0) } ?? 1
        var wroteAll = true
        for name in names {
            guard let source = CGImageSourceCreateWithURL(folder.appendingPathComponent(name) as CFURL, nil),
                  let image = CGImageSourceCreateImageAtIndex(source, 0, nil) else { continue }
            if let number = part(of: name), number != current {
                wroteAll = write(stitcher, args[2] + "-part\(current)") && wroteAll
                stitcher = stitcher.continuation.map { ScrollStitcher(continuing: $0, dimensionLimit: limit) }
                    ?? ScrollStitcher(dimensionLimit: limit)
                current = number
            }
            if name.contains("-over") { stitcher = ScrollStitcher(dimensionLimit: limit) }
            let sent = pair(in: name, tag: "s").map { (dx: $0.0, dy: $0.1) }
            let rows = pair(in: name, tag: "p").map { $0.0..<$0.1 }
            let update = stitcher.append(image, final: name.contains("-final"), resampling: name.contains("-again"),
                                         expected: sent, pointer: rows, placing: !name.contains("-auto"))
            print("\(name) -> \(update) size \(Int(stitcher.size.width)) × \(Int(stitcher.size.height))")
        }
        print("still parts: \(stitcher.stillParts)")
        wroteAll = write(stitcher, partsInAll > 1 ? args[2] + "-part\(current)" : args[2]) && wroteAll
        exit(wroteAll ? 0 : 1)
    }

    static func part(of name: String) -> Int? {
        guard let range = name.range(of: "-part[0-9]+-", options: .regularExpression) else { return nil }
        return Int(name[range].dropFirst(5).dropLast())
    }

    /// The two numbers after "-<tag>" in a view's name, as in -s0,-120 or -p297_557.
    static func pair(in name: String, tag: String) -> (Int, Int)? {
        guard let range = name.range(of: "-" + tag + "-?[0-9]+[,_]-?[0-9]+", options: .regularExpression) else { return nil }
        let numbers = name[range].dropFirst(1 + tag.count).split(whereSeparator: { $0 == "," || $0 == "_" }).compactMap { Int($0) }
        return numbers.count == 2 ? (numbers[0], numbers[1]) : nil
    }

    static func write(_ stitcher: ScrollStitcher, _ prefix: String) -> Bool {
        func save(_ image: CGImage?, _ path: String) -> Bool {
            guard let image, let destination = CGImageDestinationCreateWithURL(URL(fileURLWithPath: path) as CFURL,
                                                                                "public.png" as CFString, 1, nil) else { return false }
            CGImageDestinationAddImage(destination, image, nil)
            return CGImageDestinationFinalize(destination)
        }
        let page = save(stitcher.image(page: true), prefix + "-page.png")
        let everything = save(stitcher.image(), prefix + "-everything.png")
        print("wrote \(prefix): page=\(page) everything=\(everything)")
        return page && everything
    }
}
