import AppKit
import XCTest
@testable import RichFilesCore

final class GlanceViewfinderTests: XCTestCase {
    /// The menu bar item is the app icon's viewfinder: the cross and the four corner brackets
    /// inked, the space between them clear, centered, as a template.
    func testMenuBarImageIsTheAppIconViewfinderAsATemplate() throws {
        let image = GlanceViewfinder.templateImage()
        XCTAssertTrue(image.isTemplate, "macOS tints a template for a light or dark menu bar")
        XCTAssertEqual(image.size, NSSize(width: 18, height: 18))

        // 18 points at 2x, as the menu bar draws it on a Retina display: 8 units of the drawing per pixel.
        let size = 36
        let rep = try XCTUnwrap(NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: size, pixelsHigh: size,
                                                 bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                                                 colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0))
        rep.size = image.size
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
        image.draw(in: NSRect(origin: .zero, size: image.size))
        NSGraphicsContext.restoreGraphicsState()
        let data = try XCTUnwrap(rep.bitmapData)
        let alpha = { (x: Int, y: Int) in Int(data[y * rep.bytesPerRow + x * 4 + 3]) }

        for (x, y, part) in [(18, 18, "the cross's center"), (18, 11, "the cross's upper arm"),
                             (5, 3, "the top left corner"), (3, 5, "the top left corner"),
                             (30, 3, "the top right corner"), (5, 32, "the bottom left corner"),
                             (32, 30, "the bottom right corner")] {
            XCTAssertEqual(alpha(x, y), 255, "\(part) at (\(x), \(y)) is inked")
        }
        for (x, y) in [(14, 4), (18, 4), (4, 18), (1, 18), (34, 18)] {
            XCTAssertEqual(alpha(x, y), 0, "(\(x), \(y)), between or beyond the pieces, is clear")
        }
        for column in [true, false] {
            let ink = (0..<size * size).filter { alpha($0 % size, $0 / size) > 0 }.map { column ? $0 % size : $0 / size }
            let near = try XCTUnwrap(ink.min())
            let far = size - 1 - (try XCTUnwrap(ink.max()))
            XCTAssertEqual(near, 2, "the ink starts 1 point in")
            XCTAssertEqual(far, 2, "and ends 1 point in")
        }
    }
}
