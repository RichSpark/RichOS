// glance-browser-check.swift — read a stitched PNG of a long page back with Vision and say whether the
// page is all there, once, in order. Built and run on the host by glance-browser-scroll-walk.sh.
//
//   glance-browser-check <png>[+<png>...] <expected.txt> [whole|partial|tail|head] [start=<screenshot.png>]
//
// Several PNGs joined by + are the parts of one capture, read as one picture with each part under
// the one before it: every line once, in order, across the joins. `tail` is a capture started from the
// middle of the page: it must reach the last entry and must not hold the first. `head` is a capture
// scrolled up by hand from the middle: it must hold the first entry. With
// start=<screenshot.png>, a screenshot of the page taken right before the capture, it must also begin
// where the page was: its first entry is the first one read from the screenshot, or the one before it
// (cut by the selection's edge on screen, so not read there). A capture that begins further down the
// page has lost what was on screen when it started. With `head` and start=, the picture must reach
// down to the last entry read from the screenshot (or the one before it).
//
// expected.txt lists, in page order, the start of lines that appear exactly once on the page (for
// glance-browser-article.html: its title, "Paragraph 1." to "Paragraph 60." and the footer's first
// words; for another page, its row names). A text line read from the PNG counts for an entry when it
// is the entry or starts with it followed by a space, so "Paragraph 1." never counts for
// "Paragraph 12." and "round-11" never for "round-11.1". The PNG is read in overlapping bands of its
// full width, so no line is lost at a band's edge, and each entry is placed at its height. An entry
// seen at two heights is a repeat; an entry missing between the first and the last found is a gap;
// entries out of height order mean a misplaced view. `whole` (the default) also requires the first
// and the last entry. Prints what it read and one PASS or FAIL line. EXIT STATUS: 0 only on PASS.
import CoreGraphics
import Foundation
import ImageIO
import Vision

let args = CommandLine.arguments
func load(_ path: Substring) -> CGImage? {
    guard let source = CGImageSourceCreateWithURL(URL(fileURLWithPath: String(path)) as CFURL, nil) else { return nil }
    return CGImageSourceCreateImageAtIndex(source, 0, nil)
}
/// The parts one under the other, as wide as the widest.
func joined(_ parts: [CGImage]) -> CGImage? {
    guard parts.count > 1 else { return parts.first }
    let width = parts.map(\.width).max() ?? 0
    let height = parts.map(\.height).reduce(0, +)
    guard let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                                  space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                  bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue) else { return nil }
    var top = height
    for part in parts {
        top -= part.height
        context.draw(part, in: CGRect(x: 0, y: top, width: part.width, height: part.height))
    }
    return context.makeImage()
}
let parts = args.count > 1 ? args[1].split(separator: "+").compactMap(load) : []
guard args.count > 2, parts.count == args[1].split(separator: "+").count, let image = joined(parts),
      let list = try? String(contentsOfFile: args[2], encoding: .utf8) else {
    print("FAIL usage: glance-browser-check <png>[+<png>...] <expected.txt> [whole|partial|tail]"); exit(1)
}
let expected = list.split(separator: "\n").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
let tail = args.dropFirst(3).contains("tail")
let head = args.dropFirst(3).contains("head")
let whole = !args.dropFirst(3).contains("partial") && !tail && !head
if parts.count > 1 { print("parts " + parts.map { "\($0.width) × \($0.height)" }.joined(separator: " + ")) }
func plain(_ text: String) -> String {
    String(text.map { "lI|".contains($0) ? "1" : $0 == "O" ? "0" : $0 })
}
/// Where each expected entry was read in `image`, by its index in the list: the heights it was read at.
func read(_ image: CGImage) -> [Int: [Int]] {
let (width, height) = (image.width, image.height)
let band = min(height, max(700, width))
let overlap = min(band / 3, 240)
var found: [Int: [Int]] = [:]
var top = 0
while true {
    let rows = min(band, height - top)
    guard let crop = image.cropping(to: CGRect(x: 0, y: top, width: width, height: rows)) else { break }
    let request = VNRecognizeTextRequest()
    request.recognitionLevel = .accurate
    request.usesLanguageCorrection = false
    try? VNImageRequestHandler(cgImage: crop).perform([request])
    for observation in request.results ?? [] {
        guard let text = observation.topCandidates(1).first?.string.trimmingCharacters(in: .whitespaces) else { continue }
        // Vision's box is normalized with its origin at the bottom left of the band.
        let y = top + Int((1 - observation.boundingBox.midY) * Double(rows))
        // Text recognition reads a 1 after a dot as l or I now and then ("round-100.l"), or adds a stray
        // l after it ("round-100.1l"): such look-alikes count as the number they stand for, and a stray
        // one at the end of a line is dropped.
        var trimmed = Substring(text)
        while let last = trimmed.last, "lI|".contains(last), trimmed.dropLast().last?.isNumber == true, trimmed.count > 1,
              trimmed.dropLast().hasSuffix(".1") || trimmed.dropLast().last == "1" { trimmed = trimmed.dropLast() }
        let read = plain(String(trimmed))
        for (index, entry) in expected.enumerated() where read == plain(entry) || read.hasPrefix(plain(entry) + " ") {
            // The same line read again from the next band lies within a few pixels.
            if !(found[index] ?? []).contains(where: { abs($0 - y) <= 14 }) { found[index, default: []].append(y) }
        }
    }
    if top + rows >= height { break }
    top += band - overlap
}
return found
}
var found = read(image)
// An entry not read between two that were is read once more, in a band of its own around where it must
// be: now and then a line is not recognized in one band and is in another.
for index in (found.keys.min() ?? 0)...(found.keys.max() ?? 0) where found[index] == nil {
    guard let above = (0..<index).reversed().first(where: { found[$0] != nil }),
          let below = ((index + 1)..<expected.count).first(where: { found[$0] != nil }),
          let from = found[above]?.max(), let to = found[below]?.min(), to > from else { continue }
    let top = max(0, from - 60)
    let rows = min(image.height, to + 60) - top
    guard let crop = image.cropping(to: CGRect(x: 0, y: top, width: image.width, height: rows)) else { continue }
    if let places = read(crop)[index] { found[index] = places.map { $0 + top } }
}
let (width, height) = (image.width, image.height)
let indices = found.keys.sorted()
print("image \(width) × \(height) px; read \(indices.count) of \(expected.count) entries: "
      + indices.map { expected[$0] }.joined(separator: " | "))
var failures: [String] = []
for (index, places) in found.sorted(by: { $0.key < $1.key }) where places.count > 1 {
    failures.append("\"\(expected[index])\" appears \(places.count) times at y \(places.sorted())")
}
if let first = indices.first, let last = indices.last {
    let missing = (first...last).filter { found[$0] == nil }.map { expected[$0] }
    if !missing.isEmpty { failures.append("missing \(missing)") }
    let heights = indices.compactMap { found[$0]?.min() }
    if heights != heights.sorted() { failures.append("entries out of order") }
    if whole || head, first != 0 { failures.append("starts at \"\(expected[first])\", expected \"\(expected[0])\"") }
    if whole || tail, last != expected.count - 1 { failures.append("ends at \"\(expected[last])\", expected \"\(expected[expected.count - 1])\"") }
    if tail, first == 0 { failures.append("holds \"\(expected[0])\", but the capture started from the middle of the page") }
    if let start = args.dropFirst(3).first(where: { $0.hasPrefix("start=") }) {
        // The page's heading can also be the window's title: it counts only with the entry after it.
        let shown = load(start.dropFirst(6)).map(read) ?? [:]
        let onScreen = shown.keys.filter { $0 != 0 || shown[1] != nil }.min()
        if head, let lowest = shown.keys.max() {
            // Scrolled up from the middle: the picture reaches down to what was on screen then.
            print("the page before the capture ended with \"\(expected[lowest])\"")
            if last < lowest - 1 { failures.append("ends at \"\(expected[last])\", but \"\(expected[lowest])\" was on screen when the capture began") }
        } else if let onScreen {
            print("the page before the capture began with \"\(expected[onScreen])\"")
            if first > onScreen { failures.append("starts at \"\(expected[first])\", but \"\(expected[onScreen])\" was on screen when the capture began") }
            if first < onScreen - 1 { failures.append("starts at \"\(expected[first])\", above \"\(expected[onScreen])\", where the page was when the capture began") }
        } else {
            failures.append("nothing read from the screenshot taken before the capture")
        }
    }
} else {
    failures.append("nothing read")
}
if failures.isEmpty {
    print("PASS \(indices.count) entries, each once, in order\(whole ? ", first to last" : tail ? ", to the last" : head ? ", from the first" : "")")
} else {
    print("FAIL " + failures.joined(separator: "; "))
    exit(1)
}
