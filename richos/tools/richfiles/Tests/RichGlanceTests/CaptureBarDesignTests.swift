import AppKit
import XCTest
@testable import RichGlance

/// The capture bar against round 94 (`design/mockups/rounds/round-94` in richos-hq). The expected
/// positions are the mockup's own, read from its page in Chromium at 1440 × 900
/// (`getBoundingClientRect()` of `#capbar` in "Region: aiming", light theme), in points from the
/// bar's top left corner.
@MainActor
final class CaptureBarDesignTests: XCTestCase {
    private func frames(_ view: NSView) -> [(String, CGRect)] {
        view.layoutSubtreeIfNeeded()
        return view.subviews.filter { !$0.isHidden }.sorted { $0.frame.minX < $1.frame.minX }.compactMap { piece in
            let frame = piece.frame
            switch piece {
            case let button as CaptureBarButton: return (button.title + (button.badge.map { " [\($0)]" } ?? ""), frame)
            case let badge as CaptureKeyBadge: return ("[\(badge.key)]", frame)
            case is CaptureBarRule: return ("|", frame)
            case is CaptureBarGroup: return ("group", frame)
            default: return nil
            }
        }
    }

    private func assertFrames(_ actual: [(String, CGRect)], _ expected: [(String, CGFloat, CGFloat, CGFloat, CGFloat)],
                              file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertEqual(actual.map(\.0), expected.map(\.0), file: file, line: line)
        for ((name, frame), (_, x, y, width, height)) in zip(actual, expected) {
            // Within a pixel: the app puts every edge on a device pixel (1× with no window), the browser on 1/64 px.
            XCTAssertEqual(frame.minX, x, accuracy: 1, "\(name) x", file: file, line: line)
            XCTAssertEqual(frame.minY, y, accuracy: 1, "\(name) y", file: file, line: line)
            XCTAssertEqual(frame.width, width, accuracy: 1, "\(name) width", file: file, line: line)
            XCTAssertEqual(frame.height, height, accuracy: 1, "\(name) height", file: file, line: line)
        }
    }

    func testCaptureBarIsRound94sBar() {
        let bar = CaptureControls()
        bar.update(mode: .region, delay: 0, includesPointer: false)
        let size = bar.fittingSize
        XCTAssertEqual(size.height, 52)
        XCTAssertEqual(size.width, 1064.70, accuracy: 1)
        bar.frame = CGRect(origin: .zero, size: size)
        assertFrames(frames(bar), [
            ("group", 9, 7, 323.80, 38), ("[space]", 340.80, 14, 58.44, 24), ("|", 407.23, 12, 1, 28),
            ("group", 416.23, 7, 283.98, 38), ("[T]", 708.22, 14, 26, 24), ("Pointer", 742.22, 7, 137.44, 38),
            ("[P]", 887.66, 14, 26, 24), ("|", 921.66, 12, 1, 28), ("Cancel [esc]", 930.66, 7, 125.05, 38),
        ])
        let groups = bar.subviews.compactMap { $0 as? CaptureBarGroup }
        let target = frames(groups[0]).map { ($0.0, $0.1.offsetBy(dx: 9, dy: 7)) }
        assertFrames(target, [("Region", 12, 10, 101.86, 32), ("Window", 115.86, 10, 108.66, 32),
                              ("Display", 226.52, 10, 103.28, 32)])
        let delay = frames(groups[1]).map { ($0.0, $0.1.offsetBy(dx: 416.23, dy: 7)) }
        assertFrames(delay, [("None", 480.70, 10, 64.27, 32), ("3 s", 546.97, 10, 46.30, 32),
                             ("5 s", 595.27, 10, 46.17, 32), ("10 s", 643.44, 10, 53.78, 32)])
    }

    func testCaptureBarShowsTheSelectionAndDropsTheStepBackKeysOnceATargetIsReady() {
        let bar = CaptureControls()
        bar.update(mode: .window, delay: 5, includesPointer: true)
        bar.frame = CGRect(origin: .zero, size: bar.fittingSize)
        bar.layoutSubtreeIfNeeded()
        let buttons = bar.subviews.compactMap { $0 as? CaptureBarGroup }.flatMap { $0.subviews.compactMap { $0 as? CaptureBarButton } }
        XCTAssertEqual(buttons.filter(\.selected).map(\.title), ["Window", "5 s"])
        let pointer = bar.subviews.compactMap { $0 as? CaptureBarButton }.first { $0.title == "Pointer" }
        XCTAssertEqual(pointer?.state, "On")
        XCTAssertEqual(pointer?.selected, true)
        let wide = bar.fittingSize.width
        bar.targetReady = true
        bar.frame = CGRect(origin: .zero, size: bar.fittingSize)
        XCTAssertEqual(frames(bar).map(\.0), ["group", "[space]", "|", "group", "[T]", "Pointer", "|", "Cancel"])
        XCTAssertEqual(wide - bar.fittingSize.width, 34 + 48.06, accuracy: 1)
    }

    func testCaptureBarClicksReportTheirChoices() {
        let bar = CaptureControls()
        var picked: [String] = []
        bar.modeChanged = { picked.append($0.title) }
        bar.delayChanged = { picked.append("\($0)") }
        bar.pointerChanged = { picked.append("pointer \($0)") }
        bar.canceled = { picked.append("cancel") }
        let groups = bar.subviews.compactMap { $0 as? CaptureBarGroup }
        let buttons = groups.flatMap { $0.subviews.compactMap { $0 as? CaptureBarButton } }
            + bar.subviews.compactMap { $0 as? CaptureBarButton }
        for title in ["Display", "10 s", "Pointer", "Cancel"] { buttons.first { $0.title == title }?.pressed?() }
        XCTAssertEqual(picked, ["Display", "10", "pointer true", "cancel"])
    }

    func testEveryBadgedKeyDoesWhatItsBadgeSays() throws {
        let context = try XCTUnwrap(CGContext(data: nil, width: 64, height: 40, bitsPerComponent: 8, bytesPerRow: 0,
                                              space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                              bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        let canvas = CaptureCanvas(image: try XCTUnwrap(context.makeImage()), frame: CGRect(x: 0, y: 0, width: 64, height: 40),
                                   pointer: .zero)
        canvas.configure(mode: .region, active: true, delay: 0, pointer: false, action: .copy, origin: "Tracker")
        var did: [String] = []
        canvas.changeMode = { did.append("mode \($0.title)") }
        canvas.changeDelay = { did.append("delay \($0)") }
        canvas.changePointer = { did.append("pointer \($0)") }
        canvas.escape = { did.append("escape") }
        func key(_ code: UInt16, _ characters: String) throws -> NSEvent {
            try XCTUnwrap(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0, windowNumber: 0,
                                           context: nil, characters: characters, charactersIgnoringModifiers: characters,
                                           isARepeat: false, keyCode: code))
        }
        for (code, characters) in [(UInt16(49), " "), (17, "t"), (35, "p"), (53, "\u{1b}")] {
            XCTAssertTrue(canvas.handleKey(try key(code, characters)), characters)
        }
        XCTAssertEqual(did, ["mode Window", "delay 3", "pointer true", "escape"])
    }

    func testBarColorsHoldAAInBothThemes() {
        func luminance(_ color: NSColor) -> Double {
            let rgb = color.usingColorSpace(.sRGB)!
            func channel(_ value: CGFloat) -> Double {
                let v = Double(value)
                return v <= 0.04045 ? v / 12.92 : pow((v + 0.055) / 1.055, 2.4)
            }
            return 0.2126 * channel(rgb.redComponent) + 0.7152 * channel(rgb.greenComponent) + 0.0722 * channel(rgb.blueComponent)
        }
        func ratio(_ a: NSColor, _ b: NSColor) -> Double {
            let (x, y) = (luminance(a), luminance(b))
            return (max(x, y) + 0.05) / (min(x, y) + 0.05)
        }
        for dark in [false, true] {
            let p = CaptureBarPalette(dark: dark)
            let theme = dark ? "dark" : "light"
            for (name, text, ground) in [("ink on the bar", p.ink, p.floating), ("Delay label", p.muted, p.floating),
                                         ("words on gold", p.onSignal, p.signal), ("ink on hover", p.ink, p.hover)] {
                XCTAssertGreaterThanOrEqual(ratio(text, ground), 4.5, "\(theme): \(name)")
            }
            for (name, mark, ground) in [("control border", p.control, p.floating), ("gold on the bar", p.signal, p.floating),
                                         ("bar edge", p.border, p.floating)] {
                XCTAssertGreaterThanOrEqual(ratio(mark, ground), 3, "\(theme): \(name)")
            }
        }
    }
}
