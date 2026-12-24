import AppKit
import XCTest
@testable import RichGlance

/// Both capture bars against round 119 (`design/mockups/rounds/round-119` in richos-hq), whose capture
/// bar keeps round 94's look. The expected positions are the mockup's own, read from its page in
/// Chromium at 1440 × 900 (`getBoundingClientRect()` of `#capbar` while aiming and of `#actbar` in the
/// state "ready", light theme), in points from each bar's top left corner.
@MainActor
final class CaptureBarDesignTests: XCTestCase {
    private func name(_ piece: NSView) -> String? {
        switch piece {
        case let button as CaptureBarButton: return button.title + (button.badge.map { " [\($0)]" } ?? "")
        case let button as CaptureActionButton: return button.title + (button.gold ? " (gold)" : "")
        case let chip as CaptureBarChip: return "\(chip.label) \(chip.value)"
        case let badge as CaptureKeyBadge: return "[\(badge.key)]"
        case is CaptureBarRule: return "|"
        case is CaptureBarGroup: return "group"
        default: return nil
        }
    }

    private func frames(_ view: NSView) -> [(String, CGRect)] {
        view.layoutSubtreeIfNeeded()
        return view.subviews.filter { !$0.isHidden }
            .sorted { ($0.frame.minY, $0.frame.minX) < ($1.frame.minY, $1.frame.minX) }
            .compactMap { piece in name(piece).map { ($0, piece.frame) } }
    }

    private func assertFrames(_ actual: [(String, CGRect)], _ expected: [(String, CGFloat, CGFloat, CGFloat, CGFloat)],
                              file: StaticString = #filePath, line: UInt = #line) {
        let expected = expected.sorted { ($0.2, $0.1) < ($1.2, $1.1) }
        XCTAssertEqual(actual.map(\.0), expected.map(\.0), file: file, line: line)
        for ((name, frame), (_, x, y, width, height)) in zip(actual, expected) {
            // Within a pixel: the app puts every edge on a device pixel (1× with no window), the browser on 1/64 px.
            XCTAssertEqual(frame.minX, x, accuracy: 1, "\(name) x", file: file, line: line)
            XCTAssertEqual(frame.minY, y, accuracy: 1, "\(name) y", file: file, line: line)
            XCTAssertEqual(frame.width, width, accuracy: 1, "\(name) width", file: file, line: line)
            XCTAssertEqual(frame.height, height, accuracy: 1, "\(name) height", file: file, line: line)
        }
    }

    func testCaptureBarIsTheDesignedBar() {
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
        let groups = bar.subviews.compactMap { $0 as? CaptureBarGroup }.sorted { $0.frame.minX < $1.frame.minX }
        let target = frames(groups[0]).map { ($0.0, $0.1.offsetBy(dx: 9, dy: 7)) }
        assertFrames(target, [("Region", 12, 10, 101.86, 32), ("Window", 115.86, 10, 108.66, 32),
                              ("Display", 226.52, 10, 103.28, 32)])
        let delay = frames(groups[1]).map { ($0.0, $0.1.offsetBy(dx: 416.23, dy: 7)) }
        assertFrames(delay, [("None", 480.70, 10, 64.27, 32), ("3 s", 546.97, 10, 46.30, 32),
                             ("5 s", 595.27, 10, 46.17, 32), ("10 s", 643.44, 10, 53.78, 32)])
    }

    func testCaptureBarShowsTheChoicesAndReportsClicks() {
        let bar = CaptureControls()
        bar.update(mode: .window, delay: 5, includesPointer: true)
        bar.frame = CGRect(origin: .zero, size: bar.fittingSize)
        bar.layoutSubtreeIfNeeded()
        let grouped = bar.subviews.compactMap { $0 as? CaptureBarGroup }.flatMap { $0.subviews.compactMap { $0 as? CaptureBarButton } }
        let buttons = grouped + bar.subviews.compactMap { $0 as? CaptureBarButton }
        XCTAssertEqual(grouped.filter(\.selected).map(\.title), ["Window", "5 s"])
        XCTAssertEqual(buttons.first { $0.title == "Pointer" }?.state, "On")
        var picked: [String] = []
        bar.modeChanged = { picked.append($0.title) }
        bar.delayChanged = { picked.append("\($0)") }
        bar.pointerChanged = { picked.append("pointer \($0)") }
        bar.canceled = { picked.append("cancel") }
        for title in ["Display", "10 s", "Pointer", "Cancel"] { buttons.first { $0.title == title }?.pressed?() }
        XCTAssertEqual(picked, ["Display", "10", "pointer false", "cancel"])
    }

    func testAfterCaptureBarIsTheDesignedBar() {
        let bar = CaptureActionBar()
        bar.configure(startsOn: .copy, copiesText: false, delay: 0, pointer: false)
        bar.describe(size: "1066 × 194 px", origin: "Northwind")
        XCTAssertEqual(bar.sentence, "Return copies 1066 × 194 px and takes you back to Northwind.")
        let size = bar.fittingSize
        XCTAssertEqual(size.width, 1113.38, accuracy: 1)
        XCTAssertEqual(size.height, 96)
        bar.frame = CGRect(origin: .zero, size: size)
        assertFrames(frames(bar), [
            ("Starts on Copy Image", 613.02, 9, 208.19, 32), ("Delay None", 829.20, 9, 139.73, 32),
            ("Pointer Off", 976.94, 9, 127.44, 32),
            ("Copy Image (gold)", 9, 49, 154.83, 38), ("Open in Editor", 169.83, 49, 172.41, 38),
            ("Save PNG…", 348.23, 49, 169.08, 38), ("Pin to Screen", 523.31, 49, 165.27, 38),
            ("Scrolling Capture…", 694.58, 49, 211.70, 38), ("Back", 993.72, 49, 110.66, 38),
            ("|", 986.72, 54, 1, 28), ("[space]", 918.28, 56, 58.44, 24),
        ])
    }

    func testSpaceWalksTheGoldAndNothingMoves() {
        let bar = CaptureActionBar()
        bar.configure(startsOn: .copy, copiesText: false, delay: 5, pointer: false)
        bar.describe(size: "1066 × 194 px", origin: "Northwind")
        bar.frame = CGRect(origin: .zero, size: bar.fittingSize)
        let before = frames(bar).map(\.1)
        var said: [String] = []
        for _ in 0..<5 {
            bar.walk(by: 1)
            said.append(bar.sentence)
            XCTAssertEqual(frames(bar).map(\.1), before, "a button moved while Space walked")
        }
        XCTAssertEqual(said, ["Return opens 1066 × 194 px in the editor after 5 s.",
                              "Return saves 1066 × 194 px as a PNG file after 5 s.",
                              "Return pins 1066 × 194 px to the screen, right where it is after 5 s.",
                              "Return shows the four ways to scroll this area.",
                              "Return copies 1066 × 194 px after 5 s and takes you back to Northwind."])
        bar.walk(by: -1)
        XCTAssertEqual(bar.gold, .scroll)
        bar.configure(startsOn: .editor, copiesText: false, delay: 0, pointer: false)
        XCTAssertEqual(bar.gold, .edit, "Starts on puts the gold on its button")
        bar.walk(by: 1)
        bar.startOver()
        XCTAssertEqual(bar.gold, .edit, "the next target starts on the remembered button")
        bar.configure(startsOn: .copy, copiesText: true, delay: 0, pointer: false)
        bar.frame = CGRect(origin: .zero, size: bar.fittingSize)
        XCTAssertEqual(frames(bar).map(\.0), ["Copy Text (gold)", "Adjust Area"])
    }

    private func canvas(mode: CaptureMode) throws -> CaptureCanvas {
        let context = try XCTUnwrap(CGContext(data: nil, width: 1440, height: 900, bitsPerComponent: 8, bytesPerRow: 0,
                                              space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                              bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        let canvas = CaptureCanvas(image: try XCTUnwrap(context.makeImage()), frame: CGRect(x: 0, y: 0, width: 1440, height: 900),
                                   pointer: CGPoint(x: 700, y: 400))
        canvas.scroll = { _ in }
        canvas.configure(mode: mode, active: true, delay: 0, pointer: false, action: .copy, origin: "Tracker")
        return canvas
    }

    private func key(_ code: UInt16, _ characters: String, _ flags: NSEvent.ModifierFlags = []) throws -> NSEvent {
        try XCTUnwrap(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: flags, timestamp: 0, windowNumber: 0,
                                       context: nil, characters: characters, charactersIgnoringModifiers: characters,
                                       isARepeat: false, keyCode: code))
    }

    func testTheCaptureBarIsOnScreenOnlyWhileAiming() throws {
        let canvas = try canvas(mode: .window)
        let controls = try XCTUnwrap(canvas.subviews.first { $0 is CaptureControls })
        let actions = try XCTUnwrap(canvas.subviews.first { $0 is CaptureActionBar })
        canvas.updateTarget(CGRect(x: 420, y: 100, width: 600, height: 300), description: "1200 × 600 px", locked: false)
        XCTAssertFalse(controls.isHidden)
        XCTAssertTrue(actions.isHidden)
        canvas.updateTarget(CGRect(x: 420, y: 100, width: 600, height: 300), description: "1200 × 600 px", locked: true)
        XCTAssertTrue(controls.isHidden, "the capture bar leaves once a window is chosen")
        XCTAssertFalse(actions.isHidden)
        XCTAssertEqual(actions.frame.minY, 414, accuracy: 1, "14 pt under the window")
        XCTAssertEqual(actions.frame.midX, 720, accuracy: 1, "centered under the window")
    }

    func testEveryKeyDoesWhatItsBadgeSays() throws {
        let aiming = try canvas(mode: .region)
        var did: [String] = []
        aiming.changeMode = { did.append("mode \($0.title)") }
        aiming.changeDelay = { did.append("delay \($0)") }
        aiming.changePointer = { did.append("pointer \($0)") }
        aiming.escape = { did.append("escape") }
        // Aiming: Space the target, T the delay, P the pointer, Esc leaves.
        for (code, characters) in [(UInt16(49), " "), (17, "t"), (35, "p"), (53, "\u{1b}")] {
            XCTAssertTrue(aiming.handleKey(try key(code, characters)), characters)
        }
        XCTAssertEqual(did, ["mode Window", "delay 3", "pointer true", "escape"])

        // A chosen window: Space walks the gold, Return runs it, the letters run their own buttons.
        let window = try canvas(mode: .window)
        window.updateTarget(CGRect(x: 420, y: 100, width: 600, height: 300), description: "1200 × 600 px", locked: true)
        let bar = try XCTUnwrap(window.subviews.first { $0 is CaptureActionBar } as? CaptureActionBar)
        var ran: [String] = []
        window.copy = { ran.append("copy") }
        window.edit = { ran.append("edit") }
        window.save = { ran.append("save") }
        window.pin = { ran.append("pin") }
        window.changeMode = { ran.append("mode \($0.title)") }
        window.changeDelay = { ran.append("delay \($0)") }
        window.escape = { ran.append("escape") }
        XCTAssertTrue(window.handleKey(try key(49, " ")))
        XCTAssertEqual(bar.gold, .edit)
        XCTAssertTrue(window.handleKey(try key(49, " ")))
        XCTAssertEqual(bar.gold, .save)
        XCTAssertTrue(window.handleKey(try key(49, " ", .shift)))
        XCTAssertEqual(bar.gold, .edit)
        XCTAssertTrue(window.handleKey(try key(36, "\r")))
        // Each badged key moves the gold to its own button, so Return then runs that button again.
        for (code, characters, flags, gold) in [(UInt16(8), "c", NSEvent.ModifierFlags(), CaptureAction.copy), (14, "e", [], .edit),
                                                (1, "s", .command, .save), (35, "p", [], .pin)] {
            XCTAssertTrue(window.handleKey(try key(code, characters, flags)), characters)
            XCTAssertEqual(bar.gold, gold, characters)
            XCTAssertTrue(window.handleKey(try key(36, "\r")))
        }
        for (code, characters) in [(UInt16(17), "t"), (53, "\u{1b}")] {
            XCTAssertTrue(window.handleKey(try key(code, characters)), characters)
        }
        XCTAssertEqual(ran, ["edit", "copy", "copy", "edit", "edit", "save", "save", "pin", "pin", "delay 3", "escape"])
    }

    func testBothBarsFitADisplayNarrowerThanThey() throws {
        let context = try XCTUnwrap(CGContext(data: nil, width: 1024, height: 768, bitsPerComponent: 8, bytesPerRow: 0,
                                              space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                              bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        let canvas = CaptureCanvas(image: try XCTUnwrap(context.makeImage()), frame: CGRect(x: 0, y: 0, width: 1024, height: 768),
                                   pointer: CGPoint(x: 500, y: 300))
        canvas.scroll = { _ in }
        canvas.configure(mode: .window, active: true, delay: 0, pointer: false, action: .copy, origin: "Tracker")
        let controls = try XCTUnwrap(canvas.subviews.first { $0 is CaptureControls })
        canvas.updateTarget(CGRect(x: 100, y: 100, width: 600, height: 300), description: "1200 × 600 px", locked: false)
        XCTAssertGreaterThanOrEqual(controls.frame.minX, 8)
        XCTAssertLessThanOrEqual(controls.frame.maxX, 1016)
        XCTAssertEqual(controls.bounds.width, controls.fittingSize.width, accuracy: 0.5, "drawn at its own size, scaled")
        canvas.updateTarget(CGRect(x: 100, y: 100, width: 600, height: 300), description: "1200 × 600 px", locked: true)
        let actions = try XCTUnwrap(canvas.subviews.first { $0 is CaptureActionBar })
        XCTAssertGreaterThanOrEqual(actions.frame.minX, 8)
        XCTAssertLessThanOrEqual(actions.frame.maxX, 1016, "Back and its esc badge stay on the display")
        XCTAssertEqual(actions.bounds.width, actions.fittingSize.width, accuracy: 0.5)
        let back = try XCTUnwrap(actions.subviews.compactMap { $0 as? CaptureActionButton }.first { $0.title == "Back" })
        XCTAssertLessThanOrEqual(back.frame.maxX, actions.bounds.width - 9 + 0.5, "Back sits inside the bar")
    }

    func testResizingARegionKeepsTheGoldAndSpaceWaitsForTheRelease() throws {
        let canvas = try canvas(mode: .region)
        let bar = try XCTUnwrap(canvas.subviews.first { $0 is CaptureActionBar } as? CaptureActionBar)
        func mouse(_ type: NSEvent.EventType, _ x: CGFloat, _ y: CGFloat) throws -> NSEvent {
            // No window: window coordinates are the canvas's, with y from the bottom.
            try XCTUnwrap(NSEvent.mouseEvent(with: type, location: CGPoint(x: x, y: canvas.bounds.height - y), modifierFlags: [],
                                             timestamp: 0, windowNumber: 0, context: nil, eventNumber: 0, clickCount: 1, pressure: 1))
        }
        canvas.mouseDown(with: try mouse(.leftMouseDown, 200, 200))
        canvas.mouseDragged(with: try mouse(.leftMouseDragged, 600, 500))
        canvas.mouseUp(with: try mouse(.leftMouseUp, 600, 500))
        XCTAssertTrue(canvas.ready)
        XCTAssertTrue(canvas.handleKey(try key(49, " ")))
        XCTAssertTrue(canvas.handleKey(try key(49, " ")))
        XCTAssertEqual(bar.gold, .save)
        // Drag the bottom right corner across the left edge: the box is empty for a moment.
        canvas.mouseDown(with: try mouse(.leftMouseDown, 600, 500))
        canvas.mouseDragged(with: try mouse(.leftMouseDragged, 200, 500))
        XCTAssertTrue(bar.isHidden, "the bar is hidden while the box is dragged")
        _ = canvas.handleKey(try key(49, " "))
        canvas.mouseDragged(with: try mouse(.leftMouseDragged, 100, 450))
        canvas.mouseUp(with: try mouse(.leftMouseUp, 100, 450))
        XCTAssertTrue(canvas.ready)
        XCTAssertFalse(bar.isHidden)
        XCTAssertEqual(bar.gold, .save, "resizing keeps the button Space chose, and Space waited for the release")
    }

    func testLateCrosshairRestoreChecksCurrentPointerAndCaptureState() throws {
        let region = try canvas(mode: .region)
        let dialog = CGRect(x: 590, y: 148, width: 260, height: 308)
        region.authenticationFrames = [dialog]
        let edge = CGPoint(x: dialog.maxX - 2, y: dialog.maxY - 60)
        XCTAssertTrue(region.needsAuthenticationCrosshair(at: edge))
        XCTAssertFalse(region.needsAuthenticationCrosshair(at: CGPoint(x: dialog.maxX, y: edge.y)))

        for mode: CaptureMode in [.window, .display] {
            region.configure(mode: mode, active: true, delay: 0, pointer: false, action: .copy, origin: "")
            XCTAssertFalse(region.needsAuthenticationCrosshair(at: edge))
        }
        region.configure(mode: .region, active: false, delay: 0, pointer: false, action: .copy, origin: "")
        XCTAssertFalse(region.needsAuthenticationCrosshair(at: edge))
        region.configure(mode: .region, active: true, delay: 0, pointer: false, action: .copy, origin: "")
        region.prefillRepeat(CGSize(width: 80, height: 60))
        XCTAssertFalse(region.needsAuthenticationCrosshair(at: edge))
    }

    func testLiveDialogHintsReplaceDimensionsOnlyWhileChoosing() throws {
        let dialog = CGRect(x: 590, y: 148, width: 260, height: 308)
        let region = try canvas(mode: .region)
        region.authenticationFrames = [dialog]
        let instruction = "Press Shift-Return to set a corner"
        let font = NSFont.monospacedDigitSystemFont(ofSize: 16, weight: .semibold)
        let width = (instruction as NSString).size(withAttributes: [.font: font]).width + 8
        for _ in 0..<2 {
            XCTAssertEqual(region.guideText, instruction)
            XCTAssertGreaterThanOrEqual(region.lensAndReadout.label.width, width)
            XCTAssertFalse(region.lensAndReadout.label.intersects(dialog))
            XCTAssertTrue(region.handleKey(try key(46, "m")))
        }
        XCTAssertTrue(region.handleKey(try key(36, "\r", .shift)))
        XCTAssertEqual(region.guideText, instruction)
        XCTAssertTrue(region.handleKey(try key(124, "")))
        XCTAssertTrue(region.handleKey(try key(125, "")))
        XCTAssertTrue(region.handleKey(try key(36, "\r", .shift)))
        XCTAssertEqual(region.guideText, "1 × 1 px")

        let window = try canvas(mode: .window)
        window.authenticationFrames = [dialog]
        window.updateTarget(dialog, description: "260 × 308 px", locked: false)
        XCTAssertEqual(window.guideText, "Press Return to capture")
        var choices = 0
        window.chooseTarget = { _ in choices += 1 }
        XCTAssertTrue(window.handleKey(try key(36, "\r")))
        XCTAssertEqual(choices, 1)
        window.updateTarget(dialog, description: "260 × 308 px", locked: true)
        XCTAssertEqual(window.guideText, "260 × 308 px")
        window.updateTarget(CGRect(x: 50, y: 50, width: 260, height: 308), description: "260 × 308 px", locked: false)
        XCTAssertEqual(window.guideText, "260 × 308 px")
    }

    func testAuthenticationDialogCannotHideWindowOutlineOrLens() throws {
        let canvas = try canvas(mode: .region)
        let dialog = CGRect(x: 590, y: 148, width: 260, height: 308)
        canvas.authenticationFrames = [dialog]
        let outline = canvas.targetOutline(dialog)
        XCTAssertTrue(outline.contains(dialog.insetBy(dx: -1, dy: -1)))
        XCTAssertFalse(canvas.lensAndReadout.lens.intersects(dialog))
        XCTAssertFalse(canvas.lensAndReadout.label.intersects(dialog))
        XCTAssertTrue(canvas.bounds.contains(canvas.lensAndReadout.lens))
    }

    func testTheAfterCaptureBarNeverCoversTheLensOrTheSize() throws {
        func mouse(_ canvas: CaptureCanvas, _ type: NSEvent.EventType, _ x: CGFloat, _ y: CGFloat) throws -> NSEvent {
            try XCTUnwrap(NSEvent.mouseEvent(with: type, location: CGPoint(x: x, y: canvas.bounds.height - y), modifierFlags: [],
                                             timestamp: 0, windowNumber: 0, context: nil, eventNumber: 0, clickCount: 1, pressure: 1))
        }
        // The review's two drags first (rv-20261130T165301Z-7adc3a6b-e791#3), then a sweep across the display.
        var drags: [(CGFloat, CGFloat, CGFloat, CGFloat)] = [(420, 740, 850, 830), (100, 100, 1300, 600)]
        for x0 in stride(from: CGFloat(20), to: 1440, by: 140) {
            for y0 in stride(from: CGFloat(20), to: 900, by: 110) {
                for (dx, dy) in [(CGFloat(430), CGFloat(90)), (-300, 200), (120, -60), (900, 500)] {
                    drags.append((x0, y0, min(1430, max(10, x0 + dx)), min(890, max(10, y0 + dy))))
                }
            }
        }
        var checked = 0
        for (x0, y0, x1, y1) in drags where abs(x1 - x0) > 4 && abs(y1 - y0) > 4 {
            for lens in [true, false] {
                let canvas = try canvas(mode: .region)
                canvas.mouseDown(with: try mouse(canvas, .leftMouseDown, x0, y0))
                canvas.mouseDragged(with: try mouse(canvas, .leftMouseDragged, x1, y1))
                canvas.mouseUp(with: try mouse(canvas, .leftMouseUp, x1, y1))
                if !lens { XCTAssertTrue(canvas.handleKey(try key(46, "m"))) }
                let bar = try XCTUnwrap(canvas.subviews.first { $0 is CaptureActionBar })
                guard canvas.ready, !bar.isHidden else { continue }
                checked += 1
                let placed = canvas.lensAndReadout
                let drag = "drag (\(x0), \(y0)) to (\(x1), \(y1)), lens \(lens)"
                if lens { XCTAssertFalse(placed.lens.intersects(bar.frame), "the bar covers the lens: \(drag)") }
                XCTAssertFalse(placed.label.intersects(bar.frame), "the bar covers the size: \(drag)")
                XCTAssertTrue(canvas.bounds.contains(placed.label), "the size is on the display: \(drag)")
            }
        }
        XCTAssertGreaterThan(checked, 200)
    }

    func testTheBarKeepsRoomForTheLongestSentence() {
        let bar = CaptureActionBar()
        bar.configure(startsOn: .editor, copiesText: false, delay: 10, pointer: false)
        bar.describe(size: "1066 × 194 px", origin: "Microsoft Remote Desktop")
        let width = bar.fittingSize.width
        bar.frame = CGRect(origin: .zero, size: bar.fittingSize)
        bar.layoutSubtreeIfNeeded()
        let chips = bar.subviews.compactMap { $0 as? CaptureBarChip }
        let room = (chips.map(\.frame.minX).min() ?? 0) - 8 - 22 - 15
        for step in [1, 1, 1, 1, 1] {
            bar.walk(by: step)
            XCTAssertEqual(bar.fittingSize.width, width, "the bar keeps its width while the gold walks")
            XCTAssertLessThanOrEqual(CaptureBarType.width(bar.sentence, CaptureBarType.regular), room + 0.5, bar.sentence)
        }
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
            for (name, text, ground) in [("ink on the bar", p.ink, p.floating), ("muted labels", p.muted, p.floating),
                                         ("words on gold", p.onSignal, p.signal), ("ink on hover", p.ink, p.hover),
                                         ("muted on hover", p.muted, p.hover)] {
                XCTAssertGreaterThanOrEqual(ratio(text, ground), 4.5, "\(theme): \(name)")
            }
            for (name, mark, ground) in [("control border and divider", p.control, p.floating),
                                         ("gold button and focus ring", p.signal, p.floating), ("bar edge", p.border, p.floating)] {
                XCTAssertGreaterThanOrEqual(ratio(mark, ground), 3, "\(theme): \(name)")
            }
        }
    }
}

@MainActor
final class CaptureWindowTests: XCTestCase {
    private func surface(_ id: CGWindowID, _ layer: Int, owner: String? = nil, width: CGFloat = 400) -> CaptureFrame.WindowSurface {
        let rect = CGRect(x: -200, y: 120, width: width, height: 180)
        let target = CaptureFrame.WindowTarget(id: id, frame: rect, pid: 42, name: nil, bundleID: owner)
        return .init(target: target, layer: layer, hasTitle: false)
    }

    func testWindowsRemainInFrontToBackOrderAcrossLevels() {
        // WindowServer can order authentication above numerically higher windows.
        let windows = [surface(1, 1000, owner: "com.apple.SecurityAgent"),
                       surface(2, 1000, owner: "com.apple.LocalAuthentication.UIAgent"),
                       surface(3, 1601), surface(4, 8),
                       surface(5, 3), surface(6, 3), surface(7, 0), surface(8, 0, width: 23),
                       surface(9, 25), surface(10, 2006, owner: "com.apple.dock")]
        XCTAssertEqual(CaptureFrame.selectable(windows, pins: [6]).map(\.id), [1, 2, 3, 4, 5, 6, 7, 9])
    }

    func testFloatingInspectorKeepsItsAppActiveWithoutChangingPinsOrDocuments() {
        let windows = [surface(1, 3), surface(2, 3), surface(3, 0)]
        let targets = CaptureFrame.selectable(windows, pins: [2])
        XCTAssertEqual(targets.map(\.mayHideOnDeactivate), [true, false, false])
    }

    func testFreezeQuickAccessBeforeKeyLossAndKeepItInItsDocument() {
        let panel = surface(1, 3)
        let document = CaptureFrame.WindowSurface(target: surface(2, 0).target, layer: 0, hasTitle: true)
        func frozen(_ rows: [CaptureFrame.WindowSurface], pins: Set<CGWindowID> = []) -> Set<CGWindowID> {
            let targets = CaptureFrame.selectable(rows, pins: pins)
            let scene = CaptureFrame.windowScene(rows, targets: targets, menuOwner: nil, screens: [], pointer: .zero)
            return Set(scene.groups.filter { $0.value.hasTransient }.keys)
        }
        XCTAssertEqual(frozen([panel]), [1])
        XCTAssertEqual(frozen([panel, document]), [1, 2])
        XCTAssertEqual(frozen([surface(3, 1000), surface(4, 8)]), [3, 4])
        XCTAssertTrue(frozen([document]).isEmpty)
        XCTAssertTrue(frozen([panel], pins: [1]).isEmpty)
    }

    func testFrozenWindowCropsOnlyVisiblePixelsAcrossDisplays() throws {
        func display(_ x: CGFloat, _ scale: Int, _ color: CGColor) throws -> CaptureFrame.DisplayImage {
            let context = try XCTUnwrap(CGContext(data: nil, width: 100 * scale, height: 80 * scale,
                                                  bitsPerComponent: 8, bytesPerRow: 0,
                                                  space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
            context.setFillColor(color)
            context.fill(CGRect(x: 0, y: 0, width: context.width, height: context.height))
            return .init(frame: CGRect(x: x, y: 10, width: 100, height: 80), image: try XCTUnwrap(context.makeImage()))
        }
        let displays = try [display(-100, 1, NSColor.red.cgColor), display(0, 2, NSColor.blue.cgColor)]
        let inside = CGRect(x: 10, y: 20, width: 30, height: 18)
        let panel = try XCTUnwrap(CaptureFrame.frozenWindow(in: inside, displays: displays, scale: 2))
        XCTAssertEqual(panel.frame, inside)
        XCTAssertEqual(panel.image.width, 60)
        XCTAssertEqual(panel.image.height, 36)
        let across = CGRect(x: -20, y: 5, width: 50, height: 25)
        let clipped = try XCTUnwrap(CaptureFrame.frozenWindow(in: across, displays: displays, scale: 2))
        XCTAssertEqual(clipped.frame, CGRect(x: -20, y: 10, width: 50, height: 20))
        XCTAssertEqual(clipped.image.width, 100)
        XCTAssertEqual(clipped.image.height, 40)
        let bitmap = NSBitmapImageRep(cgImage: clipped.image)
        XCTAssertGreaterThan(try XCTUnwrap(bitmap.colorAt(x: 2, y: 10)).redComponent, 0.95)
        XCTAssertGreaterThan(try XCTUnwrap(bitmap.colorAt(x: 98, y: 10)).blueComponent, 0.95)
        XCTAssertNil(CaptureFrame.frozenWindow(in: inside.offsetBy(dx: 200, dy: 0), displays: displays, scale: 2))
    }

    func testTitledToolsCanShareSystemLevels() {
        let levels = [20, 101, 103, 200]
        let windows = levels.map { level in
            let item = surface(CGWindowID(level), level, owner: "test.inspector")
            return CaptureFrame.WindowSurface(target: item.target, layer: level, hasTitle: true)
        }
        XCTAssertEqual(CaptureFrame.selectable(windows, pins: []).map(\.id), [20, 101, 103, 200])
    }

    func testMenuAndHelpSurfacesStayOutOfTheWindowPicker() {
        let excluded: [CGWindowLevelKey] = [.desktopWindow, .desktopIconWindow, .dockWindow, .mainMenuWindow,
                                            .popUpMenuWindow, .helpWindow, .cursorWindow]
        let levels = excluded.map { Int(CGWindowLevelForKey($0)) } + [Int(CGWindowLevelForKey(.overlayWindow)) + 1]
        let windows = levels.enumerated().map { surface(CGWindowID($0.offset + 1), $0.element) }
        XCTAssertTrue(CaptureFrame.selectable(windows, pins: []).isEmpty)
    }

    func testOnlyNotificationWindowsPresentBeforeCaptureAreEligible() {
        let owner = "com.apple.UserNotificationCenter"
        let prompts = CaptureFrame.Notifications(existing: [4])
        let windows = [surface(5, 8, owner: owner), surface(4, 8, owner: owner), surface(6, 8)]
        XCTAssertEqual(CaptureFrame.selectable(windows, pins: [], notifications: prompts).map(\.id), [4, 6])
        XCTAssertFalse(prompts.excludes(4, owner: owner))
        XCTAssertTrue(prompts.excludes(5, owner: owner))
        XCTAssertFalse(prompts.excludes(5, owner: "another.app"))
        XCTAssertFalse(prompts.pauses(visible: [4]))
        XCTAssertTrue(prompts.pauses(visible: [4, 5]))
        XCTAssertTrue(prompts.pauses(visible: []), "activation may precede publication of the window")
        XCTAssertTrue(CaptureFrame.Notifications(existing: []).pauses(visible: [4]))
    }

    func testMenuBarItemsAreNotFloatingPanels() {
        let bar = surface(1, 24)
        let item = surface(2, 25, width: 30)
        XCTAssertTrue(CaptureFrame.selectable([item, bar], pins: []).isEmpty)
    }

    func testCaptureLevelClearsDialogsAndFloatingPanels() {
        let level = CaptureController.overlayLevel.rawValue
        for layer in [3, 8, 1000, 1500, 1800] {
            XCTAssertGreaterThan(level, layer)
        }
        XCTAssertLessThan(level, Int(CGWindowLevelForKey(.cursorWindow)))
    }
}
