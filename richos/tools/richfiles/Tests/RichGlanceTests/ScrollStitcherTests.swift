import CoreGraphics
import CoreText
import RichFilesCore
import XCTest
@testable import RichGlance

final class ScrollStitcherTests: XCTestCase {
    func testVerticalCaptureDoesNotRepeatOverlap() throws {
        let document = fixture(width: 120, height: 280)
        var sut = ScrollStitcher()
        XCTAssertEqual(sut.append(crop(document, x: 0, y: 0, w: 120, h: 140)), .initial)
        XCTAssertEqual(sut.append(crop(document, x: 0, y: 57, w: 120, h: 140)), .moved(dx: 0, dy: 57))
        XCTAssertEqual(sut.append(crop(document, x: 0, y: 140, w: 120, h: 140)), .moved(dx: 0, dy: 83))
        try check(sut, against: document)
    }

    func testHorizontalCaptureCanScrollBackPastTheStart() throws {
        let document = fixture(width: 257, height: 120)
        var sut = ScrollStitcher()
        XCTAssertEqual(sut.append(crop(document, x: 70, y: 0, w: 130, h: 120)), .initial)
        XCTAssertEqual(sut.append(crop(document, x: 127, y: 0, w: 130, h: 120)), .moved(dx: 57, dy: 0))
        XCTAssertEqual(sut.append(crop(document, x: 70, y: 0, w: 130, h: 120)), .moved(dx: -57, dy: 0))
        XCTAssertEqual(sut.append(crop(document, x: 0, y: 0, w: 130, h: 120)), .moved(dx: -70, dy: 0))
        try check(sut, against: document)
    }

    func testBothDirectionsCoverTheFullGridAfterAlternatingSweeps() throws {
        let document = fixture(width: 185, height: 176)
        var sut = ScrollStitcher()
        for (x, y) in [(0, 0), (65, 0), (65, 56), (0, 56)] {
            _ = sut.append(crop(document, x: x, y: y, w: 120, h: 120))
        }
        try check(sut, against: document)
    }

    func testDiagonalPanLeavesUnvisitedCornersTransparent() throws {
        let document = fixture(width: 174, height: 166)
        var sut = ScrollStitcher()
        XCTAssertEqual(sut.append(crop(document, x: 0, y: 0, w: 120, h: 120)), .initial)
        XCTAssertEqual(sut.append(crop(document, x: 54, y: 46, w: 120, h: 120)), .moved(dx: 54, dy: 46))
        XCTAssertNil(sut.image(requireComplete: true))
        let actual = try XCTUnwrap(sut.image())
        XCTAssertEqual(actual.width, 174)
        XCTAssertEqual(actual.height, 166)
        XCTAssertEqual(pixels(crop(actual, x: 0, y: 0, w: 120, h: 120)),
                       pixels(crop(document, x: 0, y: 0, w: 120, h: 120)))
        XCTAssertEqual(pixels(crop(actual, x: 54, y: 46, w: 120, h: 120)),
                       pixels(crop(document, x: 54, y: 46, w: 120, h: 120)))
        XCTAssertTrue(pixels(crop(actual, x: 120, y: 0, w: 54, h: 46)).allSatisfy { $0 == 0 })
    }

    func testShortEdgeStepOnWideTableIsStillRegistered() throws {
        let width = 1091
        let height = 362
        var values: [UInt32] = []
        for y in 0..<height {
            let row = y / 31
            for x in 0..<width {
                let column = x / 137
                if y % 31 == 30 || x % 137 == 136 {
                    values.append(0xffff_ffff)
                } else {
                    let r = UInt32((row * 17 + column * 31 + 157) % 125 + 120)
                    let g = UInt32((row * 53 + column * 11 + 83) % 125 + 120)
                    let b = UInt32((row * 71 + column * 91 + 117) % 125 + 120)
                    values.append(0xff00_0000 | r << 16 | g << 8 | b)
                }
            }
        }
        let document = image(width: width, height: height, pixels: values)
        var sut = ScrollStitcher()
        XCTAssertEqual(sut.append(crop(document, x: 0, y: 0, w: 576, h: height)), .initial)
        for x in [162, 324, 486] {
            XCTAssertEqual(sut.append(crop(document, x: x, y: 0, w: 576, h: height)), .moved(dx: 162, dy: 0))
        }
        XCTAssertEqual(sut.append(crop(document, x: 515, y: 0, w: 576, h: height)), .moved(dx: 29, dy: 0))
        try check(sut, against: document)
    }

    func testDuplicateAndUnrelatedFramesAddNothing() throws {
        let document = fixture(width: 156, height: 220)
        let first = crop(document, x: 0, y: 0, w: 156, h: 120)
        var sut = ScrollStitcher()
        XCTAssertEqual(sut.append(first), .initial)
        XCTAssertEqual(sut.append(first), .unchanged)
        XCTAssertEqual(sut.append(fixture(width: 156, height: 120, salt: 111)), .unmatched)
        XCTAssertTrue(pixels(try XCTUnwrap(sut.image())) == pixels(first), "an unplaced view adds nothing")
        let next = crop(document, x: 0, y: 61, w: 156, h: 120)
        XCTAssertEqual(sut.append(next), .moved(dx: 0, dy: 61))
        try check(sut, against: crop(document, x: 0, y: 0, w: 156, h: 181))
    }

    func testAShortSelectionScrolledByHandWithThePointerInTheMiddleIsStitched() throws {
        // 240 points tall with the pointer in the middle: the 130 points on either side of it are every row.
        let document = fixture(width: 200, height: 384)
        func view(_ y: Int) -> CGImage { crop(document, x: 0, y: y, w: 200, h: 240) }
        var sut = ScrollStitcher()
        XCTAssertEqual(sut.append(view(0), pointer: -10..<250), .initial)
        for y in [48, 96, 144] {
            XCTAssertEqual(sut.append(view(y), pointer: -10..<250), .moved(dx: 0, dy: 48))
        }
        try check(sut, against: document)
    }

    func testManualCaptureResumesAfterReturningToAnOverlappingView() throws {
        let document = fixture(width: 200, height: 1_300)
        func view(_ y: Int) -> CGImage { crop(document, x: 0, y: y, w: 200, h: 400) }
        var sut = ScrollStitcher()
        XCTAssertEqual(sut.append(view(0)), .initial)
        XCTAssertEqual(sut.append(view(100)), .moved(dx: 0, dy: 100))
        XCTAssertEqual(sut.append(view(200)), .moved(dx: 0, dy: 100))
        for y in [560, 660, 760, 860] {
            XCTAssertEqual(sut.append(view(y)), .unmatched)
            XCTAssertEqual(sut.image()?.height, 600, "what was stitched before stays")
        }
        XCTAssertEqual(sut.append(view(360)), .moved(dx: 0, dy: 160))
        XCTAssertEqual(sut.append(view(460), final: true), .moved(dx: 0, dy: 100))
        try check(sut, against: crop(document, x: 0, y: 0, w: 200, h: 860))
    }

    @MainActor
    func testSizeLimitKeepsTheImageStitchedSoFar() async throws {
        let width = 72
        let limit = 32_000
        let document = fixture(width: width, height: limit + 2_000)
        func view(_ y: Int) -> CGImage { crop(document, x: 0, y: y, w: width, h: 4_000) }
        let assembly = ScrollAssembly(dimensionLimit: limit)
        let initial = await assembly.append(view(0))
        XCTAssertEqual(initial.update, .initial)
        for y in stride(from: 2_000, through: limit - 4_000, by: 2_000) {
            let progress = await assembly.append(view(y))
            XCTAssertEqual(progress.update, .moved(dx: 0, dy: 2_000))
        }
        let beyond = view(limit - 2_000)
        let capped = await assembly.append(beyond)
        XCTAssertEqual(capped.update, .limit)
        XCTAssertEqual(capped.size, CGSize(width: width, height: limit))
        let changed = withBox(beyond, x: 28, y: 71, w: 3, h: 7)
        let capped2 = await assembly.append(changed)
        XCTAssertEqual(capped2.update, .limit)
        let restored = await assembly.append(view(limit - 4_000))
        XCTAssertEqual(restored.update, .unchanged)
        let (result, reason) = await assembly.finish(stoppingFor: .sizeLimit, requireComplete: true)
        XCTAssertEqual(reason, .sizeLimit)
        // The picture keeps every view placed before the limit; the next part begins after them.
        let actual = try XCTUnwrap(result)
        XCTAssertEqual(actual.height, limit)
        XCTAssertTrue(pixels(actual) == pixels(crop(document, x: 0, y: 0, w: width, h: limit)))
        let next = await assembly.takeContinuation()
        XCTAssertNotNil(next)
    }

    func testBlankMarginsUnderAPlainLineAcrossTheTopArePage() throws {
        // A browser's page area: a plain line along its top that never moves, and a page column with
        // blank margins either side. The margins are page, never side bars to leave out.
        let page = textPage(width: 400, height: 1_400)
        func view(_ y: Int) -> CGImage {
            let context = CGContext(data: nil, width: 700, height: 300, bitsPerComponent: 8, bytesPerRow: 0,
                                    space: colorSpace, bitmapInfo: bitmap.rawValue)!
            context.setFillColor(CGColor(red: 1, green: 1, blue: 1, alpha: 1))
            context.fill(CGRect(x: 0, y: 0, width: 700, height: 300))
            context.draw(crop(page, x: 0, y: y, w: 400, h: 300), in: CGRect(x: 150, y: 0, width: 400, height: 300))
            context.setFillColor(CGColor(red: 0.6, green: 0.6, blue: 0.6, alpha: 1))
            context.fill(CGRect(x: 0, y: 299, width: 700, height: 1))
            return context.makeImage()!
        }
        var sut = ScrollStitcher()
        XCTAssertEqual(sut.append(view(0)), .initial)
        for y in stride(from: 80, through: 640, by: 80) { XCTAssertEqual(sut.append(view(y)), .moved(dx: 0, dy: 80)) }
        XCTAssertFalse(sut.stillParts.contains("on the left"), "\(sut.stillParts)")
        XCTAssertFalse(sut.stillParts.contains("on the right"), "\(sut.stillParts)")
        XCTAssertEqual(try XCTUnwrap(sut.image(page: true)).width, 700)
    }

    func testAListWhoseRowsDifferOnlyInANumberIsStitchedAtTheStepAutoScrollSent() throws {
        // The CEO's page of design rounds: rows of one height whose words are the same but for the
        // round's number, scrolled by itself in steps a little shorter than a row.
        let page = numberedRows(width: 600, rows: 40, pitch: 116)
        let viewport = 500
        func view(_ y: Int) -> CGImage { crop(page, x: 0, y: y, w: 600, h: viewport) }
        var sut = ScrollStitcher()
        XCTAssertEqual(sut.append(view(0)), .initial)
        var y = 0
        while y + viewport < page.height {
            let next = min(page.height - viewport, y + 110)
            XCTAssertEqual(sut.append(view(next), resampling: true, expected: (dx: 0, dy: next - y)), .moved(dx: 0, dy: next - y),
                           "step to y=\(next)")
            y = next
        }
        try check(sut, against: page)
        // By hand, with no step known, a close call between rows is never placed one row off.
        var hand = ScrollStitcher()
        XCTAssertEqual(hand.append(view(0)), .initial)
        y = 0
        for next in stride(from: 116, through: page.height - viewport, by: 116) {
            let update = hand.append(view(next))
            XCTAssertTrue(update == .moved(dx: 0, dy: next - y) || update == .unmatched, "step to y=\(next): \(update)")
            if update != .unmatched { y = next }
        }
    }

    func testTheRowLitUnderThePointerIsNeverInThePicture() throws {
        // Scrolled by hand with the pointer resting on the list: the row under it lights up (a white
        // ground and a gold outline) and a different row lights up in every view.
        // The view is as tall as Safari's page area in the test VM.
        let page = numberedRows(width: 600, rows: 40, pitch: 116)
        let (viewport, pointer) = (855, 427)
        func view(_ y: Int) -> CGImage {
            let plain = crop(page, x: 0, y: y, w: 600, h: viewport)
            let context = CGContext(data: nil, width: 600, height: viewport, bitsPerComponent: 8, bytesPerRow: 0,
                                    space: colorSpace, bitmapInfo: bitmap.rawValue)!
            context.draw(plain, in: CGRect(x: 0, y: 0, width: 600, height: viewport))
            let top = (y + pointer) / 116 * 116 - y
            let lit = CGRect(x: 12, y: CGFloat(viewport - top - 116), width: 576, height: 116)
            context.setFillColor(CGColor(red: 1, green: 1, blue: 1, alpha: 0.6))
            context.fill(lit)
            context.setStrokeColor(CGColor(red: 0.42, green: 0.31, blue: 0.06, alpha: 1))
            context.setLineWidth(2)
            context.stroke(lit.insetBy(dx: 1, dy: 1))
            return context.makeImage()!
        }
        let rows = (pointer - 130)..<(pointer + 130)
        var sut = ScrollStitcher()
        XCTAssertEqual(sut.append(view(0), pointer: rows), .initial)
        var y = 0
        for next in stride(from: 120, through: page.height - viewport, by: 120) {
            let update = sut.append(view(next), pointer: rows)
            XCTAssertTrue(update == .moved(dx: 0, dy: next - y) || update == .unmatched, "step to y=\(next): \(update)")
            if update != .unmatched { y = next }
        }
        let actual = try XCTUnwrap(sut.image())
        let expected = crop(page, x: 0, y: 0, w: 600, h: y + viewport)
        XCTAssertEqual(actual.height, expected.height)
        let bad = (0..<min(actual.height, expected.height)).filter { wrong(actual, expected, x: 0, y: $0, w: 600, h: 1) > 0 }
        XCTAssertEqual(bad.count, 0, "rows with wrong pixels: \(bad.first ?? -1)…\(bad.last ?? -1), stitched to y=\(y), still \(sut.stillParts), first row \(bad.first.map { wrong(actual, expected, x: 0, y: $0, w: 600, h: 1) } ?? 0) px")
    }

    func testASheetThatFillsThePictureOnItsWayRightGoesOnSideways() {
        // Down and Right ends there rather than offer a part 2: no later picture could hold the rows below
        // beside the columns before (ScrollingCapture's .wide ending).
        let document = fixture(width: 400, height: 100)
        var sut = ScrollStitcher(dimensionLimit: 250)
        XCTAssertEqual(sut.append(crop(document, x: 0, y: 0, w: 120, h: 100)), .initial)
        var reached = false
        for x in stride(from: 40, through: 280, by: 40) where !reached {
            reached = sut.append(crop(document, x: x, y: 0, w: 120, h: 100)) == .limit
        }
        XCTAssertTrue(reached)
        XCTAssertEqual(sut.continuation?.sideways, true)
    }

    func testTheLimitIsTheMeasuredCeiling() {
        // glance-image-limits.swift in the test VM: 2880 × 160,000 px saved, copied and drew; 240,000 px
        // failed to copy.
        XCTAssertEqual(ScrollStitcher.measuredDimensionLimit, 160_000)
        XCTAssertEqual(ScrollStitcher.pixelLimit, 2_880 * 160_000)
    }

    @MainActor
    func testAPageLongerThanThePictureContinuesAsPartTwoWithNothingTwiceAndNothingMissing() async throws {
        // A sticky header over a page longer than the limit, scrolled down by itself as the capture does:
        // part 1 ends at the limit, part 2 continues from the view left on screen.
        let page = textPage(width: 400, height: 3_000)
        let (viewport, header, limit) = (500, 48, 1_800)
        func view(_ y: Int) -> CGImage { withHeader(crop(page, x: 0, y: y, w: 400, h: viewport), rows: header) }
        let first = ScrollAssembly(dimensionLimit: limit)
        var y = 0
        _ = await first.append(view(0))
        var stopped = false
        while y + viewport < page.height {
            let next = min(page.height - viewport, y + 140)
            let update = await first.append(view(next)).update
            y = next
            if update == .limit { stopped = true; break }
            XCTAssertNotEqual(update, .unmatched)
        }
        XCTAssertTrue(stopped, "the page reached the limit")
        let (one, _) = await first.finish(stoppingFor: .sizeLimit, requireComplete: true)
        let (pageOne, stillOne) = await first.takePage()
        let taken = await first.takeContinuation()
        let continuation = try XCTUnwrap(taken)
        XCTAssertEqual(stillOne, ["at the top"])
        let partOne = try XCTUnwrap(pageOne)
        let wholeOne = try XCTUnwrap(one)
        XCTAssertLessThanOrEqual(wholeOne.height, limit)

        // Part 2 starts on the view left on screen when part 1 stopped, then runs to the end.
        let second = ScrollAssembly(continuing: continuation, dimensionLimit: limit)
        let resumed = await second.append(view(y)).update
        XCTAssertNotEqual(resumed, .unmatched)
        while y + viewport < page.height {
            let next = min(page.height - viewport, y + 140)
            let update = await second.append(view(next)).update
            XCTAssertEqual(update, .moved(dx: 0, dy: next - y))
            y = next
        }
        let (two, _) = await second.finish(stoppingFor: nil, requireComplete: true)
        let (pageTwo, _) = await second.takePage()
        let partTwo = try XCTUnwrap(pageTwo)
        let wholeTwo = try XCTUnwrap(two)
        // The page only: part 1 then part 2 is the page below the header, every row once.
        XCTAssertEqual(partOne.height + partTwo.height, page.height - header)
        XCTAssertTrue(pixels(partOne) == pixels(crop(page, x: 0, y: header, w: 400, h: partOne.height)))
        XCTAssertTrue(pixels(partTwo) == pixels(crop(page, x: 0, y: header + partOne.height, w: 400, h: partTwo.height)))
        // Everything selected: each part has the header once, at its top.
        XCTAssertEqual(wholeTwo.height, partTwo.height + header)
        XCTAssertTrue(pixels(crop(wholeTwo, x: 0, y: 0, w: 400, h: header))
                      == pixels(crop(view(0), x: 0, y: 0, w: 400, h: header)))
        XCTAssertTrue(pixels(crop(wholeTwo, x: 0, y: header, w: 400, h: partTwo.height)) == pixels(partTwo))
    }

    func testScrollingUpByHandUntilThePictureFillsGoesOnUpwardAsPartTwo() throws {
        // Started low on a long page and scrolled up by hand (review rv-20261130T210730Z-8db51aa5-8c0f
        // #2): part 2 holds what is above part 1, nothing twice and nothing missing.
        let page = fixture(width: 200, height: 960)
        func view(_ y: Int) -> CGImage { crop(page, x: 0, y: y, w: 200, h: 240) }
        var first = ScrollStitcher(dimensionLimit: 420)
        XCTAssertEqual(first.append(view(480)), .initial)
        for y in [420, 360, 300] { XCTAssertEqual(first.append(view(y)), .moved(dx: 0, dy: -60)) }
        XCTAssertEqual(first.append(view(240)), .limit)
        let partOne = try XCTUnwrap(first.image(page: true) ?? first.image())
        XCTAssertEqual(partOne.height, 420)
        XCTAssertTrue(pixels(partOne) == pixels(crop(page, x: 0, y: 300, w: 200, h: 420)))
        let next = try XCTUnwrap(first.continuation)
        XCTAssertTrue(next.backward)
        XCTAssertFalse(next.sideways)
        XCTAssertNil(first.nextRows(96, page: true), "the rows that come next are above the part, not under it")

        var second = ScrollStitcher(continuing: next, dimensionLimit: 420)
        XCTAssertEqual(second.append(view(300)), .unchanged)
        XCTAssertTrue(second.addsNothing, "nothing above part 1 yet")
        // Back down into part 1, then up past its top: part 1's rows are in part 2 never.
        XCTAssertEqual(second.append(view(360)), .moved(dx: 0, dy: 60))
        XCTAssertTrue(second.addsNothing)
        XCTAssertEqual(second.append(view(300)), .moved(dx: 0, dy: -60))
        for y in [240, 180, 120, 60, 0] { XCTAssertEqual(second.append(view(y)), .moved(dx: 0, dy: -60)) }
        XCTAssertFalse(second.addsNothing)
        let partTwo = try XCTUnwrap(second.image())
        XCTAssertEqual(partTwo.height, 300)
        XCTAssertEqual(Int(second.size.height), 300)
        XCTAssertTrue(pixels(partTwo) == pixels(crop(page, x: 0, y: 0, w: 200, h: 300)))
    }

    func testScrollingUpUnderAHeaderGoesOnUpwardWithTheHeaderOnceInEachPart() throws {
        let page = textPage(width: 400, height: 2_400)
        let (viewport, header) = (500, 48)
        func view(_ y: Int) -> CGImage { withHeader(crop(page, x: 0, y: y, w: 400, h: viewport), rows: header) }
        var first = ScrollStitcher(dimensionLimit: 1_200)
        var y = 1_900
        XCTAssertEqual(first.append(view(y)), .initial)
        var update = ScrollStitcher.Update.initial
        while y > 0, update != .limit {
            y -= 140
            update = first.append(view(y))
            XCTAssertTrue(update == .limit || update == .moved(dx: 0, dy: -140), "\(update) at \(y)")
        }
        XCTAssertEqual(update, .limit)
        let pageOne = try XCTUnwrap(first.image(page: true))
        var second = ScrollStitcher(continuing: try XCTUnwrap(first.continuation), dimensionLimit: 2_000)
        // The view left on screen when part 1 stopped (the one that did not fit), then up to the top.
        XCTAssertNotEqual(second.append(view(y)), .unmatched)
        while y > 0 {
            let next = max(0, y - 140)
            XCTAssertEqual(second.append(view(next)), .moved(dx: 0, dy: next - y))
            y = next
        }
        let pageTwo = try XCTUnwrap(second.image(page: true))
        let wholeTwo = try XCTUnwrap(second.image())
        // The page only: part 2 then part 1 is the page from below the header at its top to where the
        // capture began, every row once.
        XCTAssertEqual(pageOne.height + pageTwo.height, 1_900 + viewport - header)
        XCTAssertTrue(pixels(pageTwo) == pixels(crop(page, x: 0, y: header, w: 400, h: pageTwo.height)))
        XCTAssertTrue(pixels(pageOne) == pixels(crop(page, x: 0, y: header + pageTwo.height, w: 400, h: pageOne.height)))
        // Everything selected: the header once, at the top.
        XCTAssertEqual(wholeTwo.height, pageTwo.height + header)
        XCTAssertTrue(pixels(crop(wholeTwo, x: 0, y: header, w: 400, h: pageTwo.height)) == pixels(pageTwo))
    }

    func testPageBesideAnOverlayScrollBarThumbIsThePageAsCaptured() throws {
        // An overlay thumb a little inside the right edge, with page on both sides of it (review
        // rv-20261130T174227Z-948176a6-be93 #2): the columns beside the thumb, mostly plain with a mark
        // now and then, are the page, never the first view's last row continued down the picture.
        let (width, height, viewport) = (300, 720, 240)
        var body = pixels(fixture(width: width, height: height))
        for y in 0..<height {
            for x in 294..<300 where y % 11 != 0 { body[y * width + x] = 0xfffa_fafa }
        }
        var sut = ScrollStitcher()
        for y in stride(from: 0, through: 480, by: 48) {
            var frame = Array(body[(y * width)..<((y + viewport) * width)])
            if y != 0 {
                for row in (y / 6)..<(y / 6 + 35) {
                    for x in 288..<294 { frame[row * width + x] = 0xff77_7777 }
                }
            }
            XCTAssertEqual(sut.append(image(width: width, height: viewport, pixels: frame)), y == 0 ? .initial : .moved(dx: 0, dy: 48))
        }
        _ = sut.append(image(width: width, height: viewport, pixels: Array(body[(480 * width)...])), final: true)
        let full = try XCTUnwrap(sut.image())
        let page = try XCTUnwrap(full.cropping(to: try XCTUnwrap(sut.pageRect(in: full))))
        XCTAssertEqual(page.width, width)
        let actual = pixels(page)
        var wrong = 0
        for row in viewport..<height {
            for x in 294..<300 where actual[row * width + x] != body[row * width + x] { wrong += 1 }
        }
        XCTAssertEqual(wrong, 0, "page beside the thumb in the default export")
    }

    func testPageBesideAnOverlayThumbOnAPlainGroundStaysInThePageOnly() throws {
        // Review rv-20261130T222435Z-258ba650-fa78 #4: the thumb floats over the page's plain ground a
        // little inside the edge, and rules of the page run under it to the edge. Nothing is cut off the
        // page only, nothing is said to be left out, and no piece of the thumb is in the picture.
        let (width, height, viewport) = (300, 720, 240)
        var body = pixels(fixture(width: width, height: height))
        for y in 0..<height {
            for x in 280..<300 where y % 11 != 0 { body[y * width + x] = 0xfffa_fafa }
        }
        var sut = ScrollStitcher()
        for y in stride(from: 0, through: 480, by: 48) {
            var frame = Array(body[(y * width)..<((y + viewport) * width)])
            if y != 0 {
                for row in (y / 6)..<(y / 6 + 35) {
                    for x in 288..<294 { frame[row * width + x] = 0xff77_7777 }
                }
            }
            XCTAssertEqual(sut.append(image(width: width, height: viewport, pixels: frame)), y == 0 ? .initial : .moved(dx: 0, dy: 48))
        }
        let pageOnly = try XCTUnwrap(sut.image(page: true))
        XCTAssertEqual(pageOnly.width, width)
        XCTAssertEqual(sut.stillParts, [])
        let only = pixels(pageOnly)
        var wrong = 0
        for row in 0..<height {
            for x in 294..<300 where only[row * width + x] != body[row * width + x] { wrong += 1 }
        }
        XCTAssertEqual(wrong, 0, "page beside the thumb, in the page only")
        XCTAssertFalse(only.contains(0xff77_7777), "a piece of the thumb in the page only")
    }

    func testAPictureThatFinishesLoadingAheadOfThePointerWhileThePageStandsStillIsInThePicture() throws {
        // Scrolled by hand with the pointer on the page (review rv-20261130T222435Z-258ba650-fa78 #3): a
        // block below the pointer changes while the page stands still, and the capture ends there.
        let (width, height, viewport) = (300, 1_600, 800)
        let page = pixels(fixture(width: width, height: height))
        let pointer = 300..<420
        var sut = ScrollStitcher()
        for y in stride(from: 0, through: 400, by: 80) {
            let frame = Array(page[(y * width)..<((y + viewport) * width)])
            XCTAssertEqual(sut.append(image(width: width, height: viewport, pixels: frame), pointer: pointer),
                           y == 0 ? .initial : .moved(dx: 0, dy: 80))
        }
        var loaded = Array(page[(400 * width)..<((400 + viewport) * width)])
        for row in 600..<700 {
            for x in 40..<260 { loaded[row * width + x] = 0xff20_60a0 }
        }
        XCTAssertEqual(sut.append(image(width: width, height: viewport, pixels: loaded), pointer: pointer), .unchanged)
        XCTAssertEqual(sut.append(image(width: width, height: viewport, pixels: loaded), final: true, pointer: pointer), .unchanged)
        let actual = pixels(try XCTUnwrap(sut.image()))
        let shown = pixels(image(width: width, height: viewport, pixels: loaded))
        var stale = 0
        for row in 600..<700 {
            for x in 40..<260 where actual[(400 + row) * width + x] != shown[row * width + x] { stale += 1 }
        }
        XCTAssertEqual(stale, 0, "pixels of the block as it was before it changed")
    }

    func testARowLeftLitAfterThePageTookItPastThePointerIsNotInThePicture() throws {
        // Chrome leaves a row lit until the pointer moves: scrolled by hand, the lit row is one the page
        // has already taken past the pointer, outside the rows around it. Every row of the picture comes
        // from a view in which it had not reached the pointer yet.
        let (width, height, viewport, step) = (300, 2_400, 800, 80)
        let page = pixels(fixture(width: width, height: height))
        let pointer = 400..<520
        var sut = ScrollStitcher()
        for y in stride(from: 0, through: height - viewport, by: step) {
            var frame = Array(page[(y * width)..<((y + viewport) * width)])
            for row in 200..<300 {
                for x in 20..<280 { frame[row * width + x] = 0xffff_ffff }
            }
            XCTAssertEqual(sut.append(image(width: width, height: viewport, pixels: frame), pointer: pointer),
                           y == 0 ? .initial : .moved(dx: 0, dy: step))
        }
        let actual = pixels(try XCTUnwrap(sut.image()))
        XCTAssertEqual(actual.count, page.count)
        var wrong = 0
        for index in (300 * width)..<page.count where actual[index] != page[index] { wrong += 1 }
        XCTAssertEqual(wrong, 0, "pixels of the lit row in the picture below the lit row of the first view")
    }

    func testManualScrollByOneRepeatingRowUsesTheExactOverlap() throws {
        let (width, period, height) = (300, 128, 640)
        let tile = pixels(fixture(width: width, height: period))
        var page = (0..<((height + period) * width)).map { tile[$0 % tile.count] }
        for entry in 0...5 {
            for y in (entry * period + 40)..<(entry * period + 52) {
                for x in 20..<68 {
                    let bit = ((entry + 1) >> ((x - 20) / 12)) & 1
                    page[y * width + x] = bit == 0 ? 0xff00_0000 : 0xffff_ffff
                }
            }
        }
        func view(_ y: Int) -> CGImage {
            var shown = Array(page[(y * width)..<((y + height) * width)])
            if y > 0 { shown.replaceSubrange(0..<width, with: repeatElement(0xffd9_d9d9, count: width)) }
            return image(width: width, height: height, pixels: shown)
        }
        var sut = ScrollStitcher()
        XCTAssertEqual(sut.append(view(0)), .initial)
        XCTAssertEqual(sut.append(view(period)), .moved(dx: 0, dy: period))
        let picture = try XCTUnwrap(sut.image(page: true))
        XCTAssertEqual(picture.width, width)
        XCTAssertEqual(picture.height, height + period)
        XCTAssertTrue(pixels(picture).elementsEqual(page), "every repeated row keeps its own identifier")
    }

    func testManualScrollKeepsNumberedRowsAndTheirLeadingTextAcrossAWindowShadow() throws {
        let (width, height, viewport) = (1000, 1_200, 480)
        let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                                space: colorSpace, bitmapInfo: bitmap.rawValue)!
        context.setFillColor(CGColor(gray: 1, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: width, height: height))
        let font = CTFontCreateWithName("Helvetica" as CFString, 20, nil)
        for entry in 0..<(height / 40) {
            let text = NSAttributedString(string: String(format: "Entry %04d.", entry + 1), attributes: [
                .init(kCTFontAttributeName as String): font
            ])
            context.textPosition = CGPoint(x: 40, y: height - entry * 40 - 28)
            CTLineDraw(CTLineCreateWithAttributedString(text), context)
        }
        let page = context.makeImage()!
        func view(_ y: Int) -> CGImage {
            var shown = pixels(crop(page, x: 0, y: y, w: width, h: viewport))
            for index in ((viewport - 24) * width)..<shown.count {
                let pixel = shown[index]
                let shade: (Int) -> UInt32 = { shift in ((pixel >> shift) & 255) * 9 / 10 }
                shown[index] = 0xff00_0000 | shade(16) << 16 | shade(8) << 8 | shade(0)
            }
            return image(width: width, height: viewport, pixels: shown)
        }
        let sut = scrollDown(height, viewport: viewport, step: 120, view: view)
        let picture = try XCTUnwrap(sut.image(page: true))
        XCTAssertEqual(picture.width, width)
        XCTAssertEqual(picture.height, height)
        XCTAssertEqual(wrong(picture, page, x: 0, y: 0, w: width, h: height - 24), 0)
    }

    func testALastStepTheBrowserCutShortIsPlacedWhereThePageReallyWent() throws {
        // Review rv-20261130T232529Z-7e4eaf21-d4ef #1: a selection a few rows tall over rows that repeat,
        // 45 px sent and 10 px moved (the end of the page). One thing in the overlap tells the two apart.
        let (width, height, actual, sent) = (170, 130, 10, 45)
        let tile = pixels(fixture(width: width, height: sent - actual))
        var page = (0..<((height + actual) * width)).map { tile[$0 % tile.count] }
        for y in 80..<84 {
            for x in 20..<32 { page[y * width + x] = 0xffe3_921b }
        }
        func view(_ y: Int) -> CGImage { image(width: width, height: height, pixels: Array(page[(y * width)..<((y + height) * width)])) }
        var sut = ScrollStitcher()
        XCTAssertEqual(sut.append(view(0), pointer: -65..<195, placing: false), .initial)
        XCTAssertEqual(sut.append(view(actual), expected: (dx: 0, dy: sent), pointer: -65..<195, placing: false), .moved(dx: 0, dy: actual))
        XCTAssertEqual(try XCTUnwrap(sut.image()).height, height + actual)
    }

    func testSomethingRepaintingAtTheEndOfThePageIsNotCountedAsSteps() throws {
        // Review rv-20261130T232529Z-7e4eaf21-d4ef #2: the page is at its end and a video in it goes on
        // playing; the sent steps did not happen and the picture stays as tall as the view.
        let (width, height) = (170, 130)
        let base = pixels(fixture(width: width, height: height))
        func frame(_ n: Int) -> CGImage {
            let values = base.enumerated().map { index, value -> UInt32 in
                let (x, y) = (index % width, index / width)
                return x < 12 || x >= 158 || y < 8 || y >= 122
                    ? 0xfff0_f0f0 : 0xff00_0000 | ((value &* UInt32(n * 2 + 1) &+ UInt32(n * 0x81e35)) & 0x00ff_ffff)
            }
            return image(width: width, height: height, pixels: values)
        }
        var sut = ScrollStitcher()
        XCTAssertEqual(sut.append(frame(0), pointer: -65..<195, placing: false), .initial)
        for n in 1...5 {
            XCTAssertEqual(sut.append(frame(n), expected: (dx: 0, dy: 13), pointer: -65..<195, placing: false),
                           .unchanged, "repaint \(n)")
        }
        XCTAssertEqual(try XCTUnwrap(sut.image()).height, height)
    }

    func testARowLitAtTheEdgeOfAShortSelectionLeavesNoHolesInThePicture() throws {
        // A row lit under the pointer near the top of a short selection, then near its bottom (review
        // rv-20261130T174227Z-948176a6-be93 #1): it stays put for a few views and looks like a bar, but
        // once the pointer has moved on those rows move with the page, and are page again.
        let (width, height, viewport) = (300, 720, 240)
        let body = pixels(fixture(width: width, height: height))
        var sut = ScrollStitcher()
        var moves = 0
        for y in stride(from: 0, through: 480, by: 48) {
            var frame = Array(body[(y * width)..<((y + viewport) * width)])
            let atTop = y < 140
            let band = atTop ? 0..<107 : 133..<240
            for row in band {
                let tint: UInt32 = row == band.lowerBound || row == band.upperBound - 1 ? 0xffd9_8e00 : 0xffa2_7935
                for x in 0..<width { frame[row * width + x] = tint }
            }
            if sut.append(image(width: width, height: viewport, pixels: frame), pointer: atTop ? -105..<155 : 85..<345).isMove { moves += 1 }
        }
        XCTAssertEqual(moves, 10)
        let picture = try XCTUnwrap(sut.image())
        XCTAssertEqual(picture.height, height)
        XCTAssertEqual(pixels(picture).filter { $0 == 0 }.count, 0, "places no view gave the picture")
        // The page between the two lit rows is the page.
        let actual = pixels(picture)
        var wrong = 0
        for row in 107..<613 {
            for x in 0..<width where actual[row * width + x] != body[row * width + x] { wrong += 1 }
        }
        XCTAssertEqual(wrong, 0)
    }

    @MainActor
    func testAPartTwoThatFindsNothingBelowSaysThePageEndedThere() async throws {
        let page = fixture(width: 120, height: 900)
        func view(_ y: Int) -> CGImage { crop(page, x: 0, y: y, w: 120, h: 300) }
        let first = ScrollAssembly(dimensionLimit: 1_000)
        _ = await first.append(view(0))
        _ = await first.append(view(200))
        _ = await first.append(view(400))
        _ = await first.append(view(600))
        let again = await first.append(view(600)).update
        XCTAssertEqual(again, .unchanged)
        _ = await first.finish(stoppingFor: .sizeLimit, requireComplete: true)
        let taken = await first.takeContinuation()
        let continuation = try XCTUnwrap(taken)
        let second = ScrollAssembly(continuing: continuation, dimensionLimit: 1_000)
        let same = await second.append(view(600)).update
        XCTAssertEqual(same, .unchanged)
        let (image, _) = await second.finish(stoppingFor: nil, requireComplete: true)
        XCTAssertNil(image)
        let nothing = await second.endedWithNothingBelow
        XCTAssertTrue(nothing)
    }

    @MainActor
    func testInterruptedCaptureOffersWhatWasStitched() async throws {
        let document = fixture(width: 100, height: 250)
        let first = crop(document, x: 0, y: 0, w: 100, h: 120)
        let next = crop(document, x: 0, y: 60, w: 100, h: 120)
        let expected = crop(document, x: 0, y: 0, w: 100, h: 180)
        let assembly = ScrollAssembly()
        for stop in [.timeLimit, .sourceChanged] as [RichFilesDiagnostics.ScrollCaptureFailure] {
            _ = await assembly.append(first)
            _ = await assembly.append(next)
            let (result, reason) = await assembly.finish(stoppingFor: stop, requireComplete: true)
            XCTAssertEqual(reason, stop)
            XCTAssertTrue(pixels(try XCTUnwrap(result)) == pixels(expected))
        }
        _ = await assembly.append(first)
        _ = await assembly.append(next)
        // A highlight that appears in place is shown as the last view had it.
        let highlighted = withBox(next, x: 28, y: 71, w: 3, h: 7)
        _ = await assembly.append(highlighted)
        let (result, reason) = await assembly.finish(stoppingFor: .sourceChanged, requireComplete: true)
        XCTAssertEqual(reason, .sourceChanged)
        XCTAssertTrue(pixels(try XCTUnwrap(result)) == pixels(withBox(expected, x: 28, y: 131, w: 3, h: 7)))
        // Nothing scrolled: the visible area is offered.
        _ = await assembly.append(first)
        let (still, why) = await assembly.finish(stoppingFor: nil, requireComplete: true)
        XCTAssertEqual(why, .noMotion)
        XCTAssertTrue(pixels(try XCTUnwrap(still)) == pixels(first))
    }

    func testAutomaticStepCanResampleBeforeRejectingUnplacedFrame() throws {
        let document = fixture(width: 156, height: 220)
        let first = crop(document, x: 0, y: 0, w: 156, h: 120)
        let unrelated = fixture(width: 156, height: 120, salt: 111)
        var sut = ScrollStitcher()
        XCTAssertEqual(sut.append(first), .initial)
        XCTAssertEqual(sut.append(unrelated, resampling: true), .unmatched)
        XCTAssertNil(sut.issue)
        XCTAssertEqual(sut.append(crop(document, x: 0, y: 61, w: 156, h: 120)), .moved(dx: 0, dy: 61))
        try check(sut, against: crop(document, x: 0, y: 0, w: 156, h: 181))
        XCTAssertEqual(sut.append(unrelated, resampling: true), .unmatched)
        XCTAssertEqual(sut.append(unrelated), .unmatched)
        XCTAssertEqual(sut.issue, .unmatched)
        try check(sut, against: crop(document, x: 0, y: 0, w: 156, h: 181))
    }

    func testFixedHeaderDoesNotStopAutomaticScrollAndAppearsOnce() throws {
        // A sticky site header stays put while the text under it scrolls. Steps are 28% of
        // the viewport, as automatic scrolling sends them.
        let page = textPage(width: 800, height: 2000)
        let viewport = 500
        let step = 140
        var sut = ScrollStitcher()
        XCTAssertEqual(sut.append(withHeader(crop(page, x: 0, y: 0, w: 800, h: viewport), rows: 64)), .initial)
        var y = 0
        while y + viewport < page.height {
            let next = min(page.height - viewport, y + step)
            XCTAssertEqual(sut.append(withHeader(crop(page, x: 0, y: next, w: 800, h: viewport), rows: 64)),
                           .moved(dx: 0, dy: next - y), "step to y=\(next)")
            y = next
        }
        let actual = try XCTUnwrap(sut.image())
        XCTAssertEqual(actual.width, 800)
        XCTAssertEqual(actual.height, page.height)
        // The first view, header included, then the page below it without another header.
        XCTAssertTrue(pixels(crop(actual, x: 0, y: 0, w: 800, h: viewport))
                      == pixels(withHeader(crop(page, x: 0, y: 0, w: 800, h: viewport), rows: 64)))
        XCTAssertTrue(pixels(crop(actual, x: 0, y: viewport, w: 800, h: page.height - viewport))
                      == pixels(crop(page, x: 0, y: viewport, w: 800, h: page.height - viewport)))
    }

    func testHeaderFillingMostOfTheTopHalfDoesNotStopAutomaticScroll() throws {
        // A multirow site header in a short selection: more than two fifths of the view stays put.
        let page = textPage(width: 800, height: 2000)
        for (viewport, header) in [(300, 128), (500, 224)] {
            func view(_ y: Int) -> CGImage { withHeader(crop(page, x: 0, y: y, w: 800, h: viewport), rows: header) }
            let sut = scrollDown(page.height, viewport: viewport, step: viewport * 28 / 100, view: view)
            let actual = try XCTUnwrap(sut.image())
            XCTAssertEqual(actual.height, page.height, "\(header)-pixel header in a \(viewport)-pixel view")
            guard actual.height == page.height else { continue }
            XCTAssertTrue(pixels(crop(actual, x: 0, y: 0, w: 800, h: viewport)) == pixels(view(0)),
                          "the \(header)-pixel header appears once, at the top")
            XCTAssertTrue(pixels(crop(actual, x: 0, y: viewport, w: 800, h: page.height - viewport))
                          == pixels(crop(page, x: 0, y: viewport, w: 800, h: page.height - viewport)),
                          "the page below the first view has no header in it")
        }
    }

    func testBottomBarIsCapturedToTheEndAndAppearsOnceAtTheBottom() throws {
        // A sticky header and a bar fixed to the bottom of the view.
        // Automatic steps, then manual ones: back up, shorter than the bar, and back and forth at the end.
        let page = textPage(width: 800, height: 2000)
        func view(_ y: Int) -> CGImage {
            withBottomBar(withHeader(crop(page, x: 0, y: y, w: 800, h: 500), rows: 64), rows: 56)
        }
        let automatic = scrollDown(page.height, viewport: 500, step: 140, view: view)
        var manual = ScrollStitcher()
        XCTAssertEqual(manual.append(view(0)), .initial)
        var y = 0
        for next in [40, 230, 180, 400, 640, 630, 870, 1100, 1340, 1500, 1440, 1485] {
            XCTAssertEqual(manual.append(view(next)), .moved(dx: 0, dy: next - y), "manual step to y=\(next)")
            y = next
        }
        for (name, sut) in [("automatic", automatic), ("manual", manual)] {
            let actual = try XCTUnwrap(sut.image())
            XCTAssertEqual(actual.height, page.height, name)
            guard actual.height == page.height else { continue }
            XCTAssertTrue(pixels(crop(actual, x: 0, y: 0, w: 800, h: 64)) == pixels(crop(view(0), x: 0, y: 0, w: 800, h: 64)),
                          "\(name): the header appears once, at the top")
            XCTAssertTrue(pixels(crop(actual, x: 0, y: 64, w: 800, h: page.height - 120))
                          == pixels(crop(page, x: 0, y: 64, w: 800, h: page.height - 120)),
                          "\(name): the whole page between them, with no header or bar in it")
            XCTAssertTrue(pixels(crop(actual, x: 0, y: page.height - 56, w: 800, h: 56))
                          == pixels(crop(view(1500), x: 0, y: 444, w: 800, h: 56)),
                          "\(name): the bar appears once, at the bottom")
        }
    }

    func testRightBarIsCapturedToTheEndAndAppearsOnceAtTheRight() throws {
        // A bar fixed to the right of the view while a wide page scrolls to the right.
        let page = fixture(width: 2000, height: 400)
        func view(_ x: Int) -> CGImage { withRightBar(crop(page, x: x, y: 0, w: 600, h: 400), columns: 60) }
        var sut = ScrollStitcher()
        XCTAssertEqual(sut.append(view(0)), .initial)
        var x = 0
        while x + 600 < page.width {
            let next = min(page.width - 600, x + 168)
            XCTAssertEqual(sut.append(view(next)), .moved(dx: next - x, dy: 0), "step to x=\(next)")
            x = next
        }
        let actual = try XCTUnwrap(sut.image())
        XCTAssertEqual(actual.width, page.width)
        guard actual.width == page.width else { return }
        XCTAssertTrue(pixels(crop(actual, x: 0, y: 0, w: page.width - 60, h: 400))
                      == pixels(crop(page, x: 0, y: 0, w: page.width - 60, h: 400)), "the whole page, with no bar in it")
        XCTAssertTrue(pixels(crop(actual, x: page.width - 60, y: 0, w: 60, h: 400))
                      == pixels(crop(view(x), x: 540, y: 0, w: 60, h: 400)), "the bar appears once, at the right")
    }

    func testTallHeaderAndBottomBarInAShortSelectionAreCapturedToTheEnd() throws {
        // A 128-pixel sticky header and an 88-pixel cookie bar leave 84 of 300 rows moving: a 28% step
        // would scroll all of them away. Steps are sized as automatic scrolling sizes them.
        let page = textPage(width: 800, height: 2000)
        func view(_ y: Int) -> CGImage {
            withBottomBar(withHeader(crop(page, x: 0, y: y, w: 800, h: 300), rows: 128), rows: 88)
        }
        var sut = ScrollStitcher()
        XCTAssertEqual(sut.append(view(0)), .initial)
        var y = 0
        while y + 300 < page.height {
            let step = Int(ScrollStitcher.automaticStep(along: 300, moving: sut.movingShare.map { Double($0.height) }).rounded())
            let next = min(page.height - 300, y + step)
            let update = sut.append(view(next))
            XCTAssertEqual(update, .moved(dx: 0, dy: next - y), "step to y=\(next)")
            guard update == .moved(dx: 0, dy: next - y) else { break }
            y = next
        }
        let actual = try XCTUnwrap(sut.image())
        XCTAssertEqual(actual.height, page.height)
        guard actual.height == page.height else { return }
        XCTAssertTrue(pixels(crop(actual, x: 0, y: 0, w: 800, h: 128)) == pixels(crop(view(0), x: 0, y: 0, w: 800, h: 128)),
                      "the header appears once, at the top")
        XCTAssertTrue(pixels(crop(actual, x: 0, y: 128, w: 800, h: page.height - 216))
                      == pixels(crop(page, x: 0, y: 128, w: 800, h: page.height - 216)), "the whole page between them")
        XCTAssertTrue(pixels(crop(actual, x: 0, y: page.height - 88, w: 800, h: 88))
                      == pixels(crop(view(y), x: 0, y: 212, w: 800, h: 88)), "the bar appears once, at the bottom")
    }

    func testWhiteBottomBarWithBlankMarginsLeavesEveryPagePixelInPlace() throws {
        // An ordinary white cookie bar: dark labels, blank margins, with or without a faint divider.
        // Its blank rows look like blank page, so they stayed in the image over the text under them.
        for width in [800, 1200] {
            let page = textPage(width: width, height: 2000)
            for divider in [false, true] {
                func view(_ y: Int) -> CGImage {
                    withWhiteBar(withHeader(crop(page, x: 0, y: y, w: 800, h: 500), rows: 64),
                                 rows: 56, divider: divider)
                }
                var sut = ScrollStitcher()
                XCTAssertEqual(sut.append(view(0)), .initial)
                var y = 0
                while y < 1500 {
                    let step = Int(ScrollStitcher.automaticStep(along: 500, moving: sut.movingShare.map { Double($0.height) }).rounded())
                    let next = min(1500, y + step)
                    let update = sut.append(view(next))
                    XCTAssertEqual(update, .moved(dx: 0, dy: next - y), "width \(width), divider \(divider), step to y=\(next)")
                    guard update == .moved(dx: 0, dy: next - y) else { break }
                    y = next
                }
                let actual = try XCTUnwrap(sut.image())
                XCTAssertEqual(actual.height, 2000)
                guard y == 1500, actual.height == 2000 else { continue }
                XCTAssertEqual(wrong(actual, page, x: 0, y: 64, w: 800, h: 1880), 0,
                               "wrong pixels between the header and the bar, width \(width), divider \(divider)")
                XCTAssertTrue(pixels(crop(actual, x: 0, y: 1944, w: 800, h: 56)) == pixels(crop(view(1500), x: 0, y: 444, w: 800, h: 56)),
                              "the bar appears once, at the bottom")
            }
        }
    }

    func testSidewaysThenDownwardCaptureLeavesNoStripOfABarInThePage() throws {
        // A header and a bottom bar whose labels sit between blank margins, scrolled right, down,
        // left, down and right. The margins stayed in the image as strips across the page.
        let page = textPage(width: 1000, height: 1000)
        func view(_ x: Int, _ y: Int) -> CGImage {
            withBottomBar(withHeader(crop(page, x: x, y: y, w: 600, h: 500), rows: 64), rows: 56)
        }
        var sut = ScrollStitcher()
        XCTAssertEqual(sut.append(view(0, 0)), .initial)
        var last = (x: 0, y: 0)
        for next in [(x: 168, y: 0), (x: 168, y: 140), (x: 0, y: 140), (x: 0, y: 280), (x: 168, y: 280)] {
            XCTAssertEqual(sut.append(view(next.x, next.y)), .moved(dx: next.x - last.x, dy: next.y - last.y), "move to \(next)")
            last = next
        }
        let actual = try XCTUnwrap(sut.image())
        XCTAssertEqual(actual.width, 768)
        XCTAssertEqual(actual.height, 780)
        guard actual.width == 768, actual.height == 780 else { return }
        XCTAssertEqual(wrong(actual, page, x: 0, y: 64, w: 768, h: 660), 0, "wrong pixels between the header and the bar")
    }

    func testFixedHeaderOverAListOfShortNamesDoesNotStopAutomaticScroll() throws {
        // Short file names on a white page change only a few pixels in each row, yet they scroll.
        let width = 800
        let height = 2000
        let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                                space: colorSpace, bitmapInfo: bitmap.rawValue)!
        context.setFillColor(CGColor(gray: 1, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: width, height: height))
        var seed: UInt32 = 7
        for row in 0..<(height / 24) {
            seed = seed &* 1_103_515_245 &+ 12_345
            let line = CTLineCreateWithAttributedString(NSAttributedString(string: String(format: "%08X.txt", seed), attributes: [
                NSAttributedString.Key(kCTFontAttributeName as String): CTFontCreateWithName("Helvetica" as CFString, 13, nil),
                NSAttributedString.Key(kCTForegroundColorAttributeName as String): CGColor(gray: 0.1, alpha: 1)
            ]))
            context.textPosition = CGPoint(x: 20, y: height - 24 - row * 24)
            CTLineDraw(line, context)
        }
        let page = context.makeImage()!
        var sut = ScrollStitcher()
        XCTAssertEqual(sut.append(withHeader(crop(page, x: 0, y: 0, w: width, h: 500), rows: 64)), .initial)
        for y in stride(from: 140, through: height - 500, by: 140) {
            XCTAssertEqual(sut.append(withHeader(crop(page, x: 0, y: y, w: width, h: 500), rows: 64)),
                           .moved(dx: 0, dy: 140), "step to y=\(y)")
        }
        XCTAssertEqual(Int(sut.bounds.height), 500 + (height - 500) / 140 * 140)
    }

    func testRetinaTextStepIsRegisteredWhenSampleRowsMatchTheLinePitch() throws {
        // A 600 × 700 pt viewport at 2x over plain text. Evenly spaced sample rows matched the
        // line pitch here and landed between lines, so these 28% steps were refused.
        let page = textPage(width: 1200, height: 2600, scale: 2)
        for y in [168, 448, 476, 756] {
            var sut = ScrollStitcher()
            XCTAssertEqual(sut.append(crop(page, x: 0, y: y, w: 1200, h: 1400)), .initial)
            XCTAssertEqual(sut.append(crop(page, x: 0, y: y + 392, w: 1200, h: 1400)), .moved(dx: 0, dy: 392),
                           "step from y=\(y)")
        }
    }

    // MARK: - Pixels that do not follow the page never refuse a capture

    func testScrollBarBesideTranslucentHeaderIsLeftOutOfTheWholePage() throws {
        // A see-through sticky header and a scroll bar whose thumb moves less than the page, as in a
        // browser with scroll bars always shown. The capture runs to the end; the scroll bar is not in it.
        let page = textPage(width: 800, height: 2000)
        for opacity in [0.9, 0.8] as [CGFloat] {
            func view(_ y: Int) -> CGImage {
                withScrollBar(withHeader(crop(page, x: 0, y: y, w: 800, h: 500), rows: 64, opacity: opacity),
                              at: y, of: page.height)
            }
            let (sut, reached) = automaticDown(to: 1500, viewport: 500, view: view)
            XCTAssertEqual(reached, 1500, "captured to the end, header \(opacity)")
            XCTAssertEqual(sut.stillParts, ["at the top", "on the right"])
            // The page only: no header, no scroll bar.
            let actual = try XCTUnwrap(sut.image(page: true))
            XCTAssertEqual(actual.height, 1936)
            XCTAssertTrue((752...788).contains(actual.width), "the scroll bar left out: width \(actual.width)")
            guard actual.height == 1936, actual.width >= 752 else { continue }
            XCTAssertEqual(wrong(actual, crop(page, x: 0, y: 64, w: 800, h: 1936), x: 0, y: 0, w: 752, h: 1936), 0,
                           "wrong pixels in the page, header \(opacity)")
            // Everything selected: the header once at the top, the scroll bar of the first view continued.
            let everything = try XCTUnwrap(sut.image())
            XCTAssertEqual(everything.width, 800)
            XCTAssertEqual(everything.height, 2000)
            XCTAssertTrue(pixels(crop(everything, x: 0, y: 0, w: 752, h: 64)) == pixels(crop(view(0), x: 0, y: 0, w: 752, h: 64)),
                          "the header once, at the top")
            XCTAssertEqual(wrong(everything, page, x: 0, y: 64, w: 752, h: 1936), 0)
        }
    }

    func testOverlayScrollBarKeepsThePageOnBothSides() throws {
        let page = fixture(width: 600, height: 1600)
        func view(_ y: Int) -> CGImage {
            let frame = crop(page, x: 0, y: y, w: 600, h: 400)
            return y == 0 ? frame : withBox(frame, x: 589, y: y * 400 / 1600, w: 7, h: 100, gray: 0.45)
        }
        // The last thumb starts beyond the final pair's overlap.
        var sut = scrollDown(1600, viewport: 400, step: 220, view: view)
        let actual = try XCTUnwrap(sut.image(page: true))
        XCTAssertEqual(actual.height, 1600)
        XCTAssertEqual(actual.width, 600)
        guard actual.width == 600, actual.height == 1600 else { return }
        let expected = pixels(page)
        let found = pixels(actual)
        let thumb = pixels(view(1_200))[300 * 600 + 589]
        XCTAssertFalse(found.contains(thumb), "no scrollbar in Page Only, even when it is still visible at Stop")
        XCTAssertFalse(pixels(try XCTUnwrap(sut.image())).contains(thumb), "no scrollbar in Everything")
        for y in 0..<1600 {
            XCTAssertEqual(found[(y * 600 + 596)..<((y + 1) * 600)],
                           expected[(y * 600 + 596)..<((y + 1) * 600)], "page to the right of the thumb, row \(y)")
        }
        XCTAssertEqual(sut.append(crop(page, x: 0, y: 1130, w: 600, h: 400), stationaryOnly: true), .unmatched)
        XCTAssertEqual(sut.append(crop(page, x: 0, y: 1200, w: 600, h: 400), stationaryOnly: true), .unchanged)
        let clean = pixels(try XCTUnwrap(sut.image(requireComplete: true, page: true)))
        XCTAssertEqual(clean[(1200 * 600)...], expected[(1200 * 600)...], "a calm last view supplies the obscured page")
    }

    func testAFadingThumbDoesNotReplacePreviouslyCapturedPagePixels() throws {
        let page = fixture(width: 600, height: 1600)
        func view(_ y: Int) -> CGImage {
            let frame = crop(page, x: 0, y: y, w: 600, h: 400)
            return y == 0 ? frame : withBox(frame, x: 589, y: y / 4, w: 7, h: 100, gray: 0.45)
        }
        var sut = scrollDown(1600, viewport: 400, step: 112, view: view)
        let beforeFade = pixels(try XCTUnwrap(sut.image(page: true)))
        let last = crop(page, x: 0, y: 1200, w: 600, h: 400)
        let fading = withBox(last, x: 589, y: 300, w: 7, h: 100, gray: 0.45, alpha: 0.35)
        XCTAssertEqual(sut.append(fading, stationaryOnly: true), .unchanged)
        XCTAssertTrue(pixels(try XCTUnwrap(sut.image(page: true))) == beforeFade)
        XCTAssertEqual(sut.append(last, stationaryOnly: true), .unchanged)
        XCTAssertTrue(pixels(try XCTUnwrap(sut.image(page: true))) == pixels(page))
    }

    func testHighlightUnderTheRestingPointerDoesNotStopTheCapture() throws {
        // The pointer rests over the page while it scrolls: whatever passes under it is highlighted,
        // a box that stays put. Every step is stitched, and the box is nowhere in the picture. The view
        // is as tall as Safari's page area in the test VM.
        let page = textPage(width: 800, height: 3000)
        let viewport = 855
        for (top, height) in [(380, 100), (320, 220), (700, 56)] {
            func view(_ y: Int) -> CGImage {
                withBox(crop(page, x: 0, y: y, w: 800, h: viewport), x: 300, y: top, w: 200, h: height, gray: 0.9)
            }
            // The capture knows where its pointer rests: the rows within 130 of it.
            let middle = top + height / 2
            let end = page.height - viewport
            let (sut, reached) = automaticDown(to: end, viewport: viewport, view: view, pointer: (middle - 130)..<(middle + 130))
            XCTAssertEqual(reached, end, "captured to the end, box at \(top)")
            let actual = try XCTUnwrap(sut.image())
            XCTAssertEqual(actual.height, page.height)
            guard actual.height == page.height else { continue }
            XCTAssertEqual(wrong(actual, page, x: 0, y: 0, w: 800, h: end + top), 0, "wrong pixels, box at \(top)")
        }
    }

    func testShortPageWithAHighlightIsStitchedAfterStopping() throws {
        for scale in [1, 2] as [CGFloat] {
            let page = textPage(width: 800, height: 550, scale: scale)
            func view(_ y: Int) -> CGImage {
                withBox(crop(page, x: 0, y: y, w: 800, h: 500), x: 300, y: 140, w: 200, h: 220)
            }
            var sut = ScrollStitcher()
            XCTAssertEqual(sut.append(view(0)), .initial)
            XCTAssertEqual(sut.append(view(50)), .moved(dx: 0, dy: 50))
            XCTAssertEqual(sut.append(view(50), final: true), .unchanged)
            let actual = try XCTUnwrap(sut.image())
            XCTAssertEqual(actual.height, 550)
            guard actual.height == 550 else { continue }
            XCTAssertEqual(wrong(actual, page, x: 0, y: 0, w: 800, h: 190), 0)
        }
    }

    func testPageThatChangesWhileItScrollsKeepsItsNewestView() throws {
        // A picture that loads, or a block that appears, after the first view: the image shows it as
        // the last view of that place did.
        let page = textPage(width: 800, height: 2000)
        let loaded = withBox(page, x: 100, y: 220, w: 600, h: 120)
        var sut = ScrollStitcher()
        XCTAssertEqual(sut.append(crop(page, x: 0, y: 0, w: 800, h: 500)), .initial)
        XCTAssertEqual(sut.append(crop(loaded, x: 0, y: 50, w: 800, h: 500)), .moved(dx: 0, dy: 50))
        XCTAssertEqual(sut.append(crop(loaded, x: 0, y: 150, w: 800, h: 500)), .moved(dx: 0, dy: 100))
        try check(sut, against: crop(loaded, x: 0, y: 0, w: 800, h: 650))

        let text = textPage(width: 800, height: 562, scale: 1.5)
        let loading = withBox(text, x: 250, y: 68, w: 300, h: 38, gray: 0.88)
        for shade in [0.1, 0.82] {
            let picture = withBox(text, x: 250, y: 68, w: 300, h: 38, gray: shade)
            func view(_ page: CGImage, _ y: Int) -> CGImage { crop(page, x: 0, y: y, w: 800, h: 500) }
            var placeholder = ScrollStitcher()
            for frame in [view(loading, 0), view(picture, 50), view(picture, 62), view(picture, 62)] { _ = placeholder.append(frame) }
            try check(placeholder, against: picture)
        }
    }

    func testStillViewThatChangesInPlaceShowsTheChange() throws {
        // A badge that updates while the view stands still, at the end of the page.
        let original = withBox(textPage(width: 800, height: 600), x: 250, y: 300, w: 84, h: 24, gray: 0.88)
        let updated = withBox(original, x: 250, y: 300, w: 84, h: 24, gray: 0.78)
        var sut = scrollDown(600, viewport: 500, step: 50) { self.crop(original, x: 0, y: $0, w: 800, h: 500) }
        try check(sut, against: original)
        XCTAssertEqual(sut.append(crop(updated, x: 0, y: 100, w: 800, h: 500), final: true), .unchanged)
        try check(sut, against: updated)
    }

    func testFinalRepaintOfFooterUsesFreshEdgePixels() throws {
        let page = fixture(width: 160, height: 240)
        func view(_ y: Int) -> CGImage {
            withBottomBar(crop(page, x: 0, y: y, w: 160, h: 140), rows: 28)
        }
        var sut = scrollDown(240, viewport: 140, step: 50, view: view)
        let fresh = withBox(view(100), x: 80, y: 130, w: 1, h: 1, gray: 0.7)
        XCTAssertEqual(sut.append(fresh, final: true), .unchanged)
        let result = try XCTUnwrap(sut.image(requireComplete: true))
        XCTAssertEqual(result.height, 240)
        XCTAssertEqual(wrong(result, page, x: 0, y: 0, w: 160, h: 212), 0)
        XCTAssertTrue(pixels(crop(result, x: 0, y: 212, w: 160, h: 28)) ==
                      pixels(crop(fresh, x: 0, y: 112, w: 160, h: 28)))
    }

    func testCookieBarsAreDrawnOnceAndThePageAboveThemIsWhole() throws {
        // An inset bar beside which the page shows, and see-through bars over the page.
        let page = textPage(width: 800, height: 2000)
        let bars: [(name: String, view: (CGImage) -> CGImage, header: Int)] = [
            ("inset bar under a header", { self.withCookieBar(self.withHeader($0, rows: 64), rows: 56, inset: 50) }, 64),
            ("inset bar", { self.withCookieBar($0, rows: 56, inset: 50) }, 0),
            ("80% bar", { self.withCookieBar($0, rows: 56, inset: 0, opacity: 0.8) }, 0),
            ("60% bar", { self.withCookieBar($0, rows: 56, inset: 0, opacity: 0.6) }, 0)
        ]
        for bar in bars {
            let (sut, reached) = automaticDown(to: 1500, viewport: 500) { bar.view(self.crop(page, x: 0, y: $0, w: 800, h: 500)) }
            XCTAssertEqual(reached, 1500, "captured to the end: \(bar.name)")
            let actual = try XCTUnwrap(sut.image())
            XCTAssertEqual(actual.height, 2000, bar.name)
            guard actual.height == 2000 else { continue }
            XCTAssertEqual(wrong(actual, page, x: 0, y: bar.header, w: 800, h: 1944 - bar.header), 0, "wrong pixels: \(bar.name)")
        }
    }

    func testHeaderThatAppearsLaterIsShownOnlyAtTheTop() throws {
        // The page's own top, then a sticky header that appears once the page has scrolled.
        let page = textPage(width: 800, height: 2000)
        func view(_ y: Int) -> CGImage {
            let view = crop(page, x: 0, y: y, w: 800, h: 500)
            return y == 0 ? view : withHeader(view, rows: 64)
        }
        var sut = ScrollStitcher()
        for (y, update) in [(0, ScrollStitcher.Update.initial), (50, .moved(dx: 0, dy: 50)), (150, .moved(dx: 0, dy: 100)),
                            (290, .moved(dx: 0, dy: 140))] {
            XCTAssertEqual(sut.append(view(y)), update, "step to \(y)")
        }
        try check(sut, against: crop(page, x: 0, y: 0, w: 800, h: 790))
    }

    func testBarsThatAppearLateAreDrawnOnceAtTheirEdge() throws {
        let page = textPage(width: 800, height: 2000)
        var sut = ScrollStitcher()
        XCTAssertEqual(sut.append(crop(page, x: 0, y: 0, w: 800, h: 500)), .initial)
        for y in [240, 480, 720] {
            XCTAssertEqual(sut.append(crop(page, x: 0, y: y, w: 800, h: 500)), .moved(dx: 0, dy: 240))
        }
        XCTAssertEqual(sut.append(withBottomBar(withHeader(crop(page, x: 0, y: 760, w: 800, h: 500), rows: 140), rows: 80)),
                       .moved(dx: 0, dy: 40))
        let actual = try XCTUnwrap(sut.image())
        XCTAssertEqual(actual.height, 1260)
        guard actual.height == 1260 else { return }
        XCTAssertEqual(wrong(actual, page, x: 0, y: 0, w: 800, h: 1180), 0, "the page, with no header in it")
    }

    func testStepPastThePageBetweenTheBarsKeepsWhatWasStitched() throws {
        // Under a 128-pixel header and over an 88-pixel bar, 84 rows of a 300-pixel view move. A step of
        // 100 shares no page with the last view: it is not placed, and what came before is kept.
        let page = textPage(width: 800, height: 2000)
        func view(_ y: Int) -> CGImage {
            withBottomBar(withHeader(crop(page, x: 0, y: y, w: 800, h: 300), rows: 128), rows: 88)
        }
        var sut = ScrollStitcher()
        XCTAssertEqual(sut.append(view(0)), .initial)
        XCTAssertEqual(sut.append(view(30)), .moved(dx: 0, dy: 30))
        XCTAssertEqual(sut.append(view(130)), .unmatched)
        XCTAssertEqual(sut.issue, .unmatched)
        XCTAssertEqual(try XCTUnwrap(sut.image()).height, 330)
    }

    func testSideBarBesideAPageThatScrollsDownAppearsOnce() throws {
        // A tool bar down the right of the view, with a button near its foot, while the page scrolls
        // down beside it. Each view shows the whole bar, and the image took the strip under the first
        // view from the bottom of each later one: the button came out again every step. The bar is
        // shown once, beside the view the capture began with, and beside the rest of the page the
        // image has nothing.
        let page = textPage(width: 800, height: 2000)
        func view(_ y: Int) -> CGImage {
            withBox(withRightBar(crop(page, x: 0, y: y, w: 800, h: 500), columns: 72), x: 740, y: 440, w: 48, h: 28)
        }
        let (sut, reached) = automaticDown(to: 1500, viewport: 500, view: view)
        XCTAssertEqual(reached, 1500, "captured to the end")
        let actual = try XCTUnwrap(sut.image())
        XCTAssertEqual(actual.height, 2000)
        guard actual.height == 2000 else { return }
        XCTAssertEqual(wrong(actual, page, x: 0, y: 0, w: 728, h: 2000), 0, "wrong pixels in the page beside the bar")
        XCTAssertTrue(pixels(crop(actual, x: 728, y: 0, w: 72, h: 500)) == pixels(crop(view(0), x: 728, y: 0, w: 72, h: 500)),
                      "the bar, beside the first view")
        let button = pixels(crop(view(0), x: 740, y: 440, w: 1, h: 1))[0]
        XCTAssertEqual(pixels(crop(actual, x: 728, y: 0, w: 72, h: 2000)).filter { $0 == button }.count, 48 * 28, "the button once")
        // Below the first view the bar's last line continues down the picture.
        let lastLine = pixels(crop(view(0), x: 728, y: 499, w: 72, h: 1))
        XCTAssertTrue(pixels(crop(actual, x: 728, y: 500, w: 72, h: 1500)) == Array((0..<1500).map { _ in lastLine }.joined()),
                      "the bar's last line continued below the first view")
        XCTAssertEqual(sut.stillParts, ["on the right"])
        let pageOnly = try XCTUnwrap(sut.image(page: true))
        XCTAssertEqual(pageOnly.width, 728)
        XCTAssertEqual(wrong(pageOnly, page, x: 0, y: 0, w: 728, h: 2000), 0, "the page only")
    }

    func testPlaceSeenOnlyUnderAHeaderStaysEmptyInsideThePage() throws {
        // A manual pan that starts 500 pixels down, goes right, up to the top and back left. In the
        // first 168 columns the rows under the first view's header were never seen clear of it, and
        // page was captured above and below them. The image has nothing there, as where no view went:
        // not a strip of the header.
        let page = textPage(width: 1000, height: 1000)
        func view(_ at: (x: Int, y: Int)) -> CGImage { withHeader(crop(page, x: at.x, y: at.y, w: 600, h: 500), rows: 64) }
        let path = [(0, 500), (168, 500), (168, 360), (168, 220), (168, 80), (168, 0), (0, 0)].map { (x: $0.0, y: $0.1) }
        var sut = ScrollStitcher()
        XCTAssertEqual(sut.append(view(path[0])), .initial)
        for (last, next) in zip(path, path.dropFirst()) {
            XCTAssertEqual(sut.append(view(next)), .moved(dx: next.x - last.x, dy: next.y - last.y), "move to \(next)")
        }
        let partial = try XCTUnwrap(sut.image())
        XCTAssertEqual(partial.width, 768)
        XCTAssertEqual(partial.height, 1000)
        guard partial.width == 768, partial.height == 1000 else { return }
        XCTAssertTrue(pixels(crop(partial, x: 0, y: 500, w: 168, h: 64)).allSatisfy { $0 == 0 }, "nothing where only the header was seen")
        XCTAssertEqual(wrong(partial, page, x: 0, y: 64, w: 768, h: 436), 0, "wrong pixels above it")
        XCTAssertEqual(wrong(partial, page, x: 0, y: 564, w: 768, h: 436), 0, "wrong pixels below it")
        XCTAssertEqual(wrong(partial, page, x: 168, y: 500, w: 600, h: 64), 0, "wrong pixels beside it")
        // One more view, down the left side, shows those rows clear of the header.
        XCTAssertEqual(sut.append(view((x: 0, y: 140))), .moved(dx: 0, dy: 140))
        let actual = try XCTUnwrap(sut.image())
        XCTAssertEqual(wrong(actual, page, x: 0, y: 64, w: 768, h: 936), 0, "wrong pixels under the header")
    }

    /// Automatic downward scrolling to `end`, with steps sized as the capture sizes them, stopping at
    /// the first step that is not stitched, as the capture does. Returns how far it got.
    private func automaticDown(to end: Int, viewport: Int, view: (Int) -> CGImage,
                               pointer: Range<Int>? = nil) -> (ScrollStitcher, reached: Int) {
        var sut = ScrollStitcher()
        XCTAssertEqual(sut.append(view(0), pointer: pointer, placing: false), .initial)
        var y = 0
        while y < end {
            let step = Int(ScrollStitcher.automaticStep(along: Double(viewport), moving: sut.movingShare.map { Double($0.height) }).rounded())
            let next = min(end, y + step)
            guard sut.append(view(next), expected: (dx: 0, dy: next - y), pointer: pointer, placing: false) == .moved(dx: 0, dy: next - y) else { break }
            y = next
        }
        return (sut, y)
    }

    /// Automatic downward scrolling: steps of `step` pixels to the end of a page `height` pixels tall,
    /// each of which must be stitched.
    private func scrollDown(_ height: Int, viewport: Int, step: Int, view: (Int) -> CGImage,
                            file: StaticString = #filePath, line: UInt = #line) -> ScrollStitcher {
        var sut = ScrollStitcher()
        XCTAssertEqual(sut.append(view(0)), .initial, file: file, line: line)
        var y = 0
        while y + viewport < height {
            let next = min(height - viewport, y + step)
            let update = sut.append(view(next))
            XCTAssertEqual(update, .moved(dx: 0, dy: next - y), "step to y=\(next)", file: file, line: line)
            guard update == .moved(dx: 0, dy: next - y) else { break }
            y = next
        }
        return sut
    }

    private func check(_ sut: ScrollStitcher, against expected: CGImage,
                       file: StaticString = #filePath, line: UInt = #line) throws {
        let actual = try XCTUnwrap(sut.image(), file: file, line: line)
        XCTAssertEqual(actual.width, expected.width, file: file, line: line)
        XCTAssertEqual(actual.height, expected.height, file: file, line: line)
        XCTAssertTrue(pixels(actual) == pixels(expected), "Stitched pixels differ from the fixture.", file: file, line: line)
    }

    private let colorSpace = CGColorSpace(name: CGColorSpace.sRGB)!
    private let bitmap = CGBitmapInfo(rawValue: CGBitmapInfo.byteOrder32Little.rawValue
                                     | CGImageAlphaInfo.premultipliedFirst.rawValue)

    private func fixture(width: Int, height: Int, salt: UInt32 = 31337) -> CGImage {
        var state = salt
        var values: [UInt32] = []
        for _ in 0..<(width * height) {
            state ^= state << 13
            state ^= state >> 17
            state ^= state << 5
            values.append(0xff00_0000 | (state & 0x00ff_ffff))
        }
        return image(width: width, height: height, pixels: values)
    }

    private func image(width: Int, height: Int, pixels: [UInt32]) -> CGImage {
        let data = pixels.withUnsafeBytes { Data($0) }
        return CGImage(width: width, height: height, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: width * 4,
                       space: colorSpace, bitmapInfo: bitmap, provider: CGDataProvider(data: data as CFData)!,
                       decode: nil, shouldInterpolate: false, intent: .defaultIntent)!
    }

    /// Dark rendered text on a white page, as on a document or web page.
    private func textPage(width: Int, height: Int, scale: CGFloat = 1) -> CGImage {
        let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                                space: colorSpace, bitmapInfo: bitmap.rawValue)!
        context.setFillColor(CGColor(red: 1, green: 1, blue: 1, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: width, height: height))
        let words = ["the", "quarterly", "report", "shows", "revenue", "growth", "across", "regions", "and", "teams",
                     "with", "margin", "notes", "for", "each", "customer", "segment", "plus", "forecast"]
        var seed: UInt32 = 7
        var text = ""
        for index in 0..<(height * width / 250) {
            seed = seed &* 1_103_515_245 &+ 12_345
            text += words[Int(seed >> 16) % words.count] + (index % 13 == 12 ? ".\n" : " ")
        }
        let attributes: [NSAttributedString.Key: Any] = [
            NSAttributedString.Key(kCTFontAttributeName as String): CTFontCreateWithName("Helvetica" as CFString, 13 * scale, nil),
            NSAttributedString.Key(kCTForegroundColorAttributeName as String): CGColor(red: 0.1, green: 0.1, blue: 0.1, alpha: 1)
        ]
        let setter = CTFramesetterCreateWithAttributedString(NSAttributedString(string: text, attributes: attributes))
        let path = CGPath(rect: CGRect(x: 20 * scale, y: 0, width: CGFloat(width) - 40 * scale, height: CGFloat(height)),
                          transform: nil)
        CTFrameDraw(CTFramesetterCreateFrame(setter, CFRange(location: 0, length: 0), path, nil), context)
        return context.makeImage()!
    }

    /// Rows of one height, each a bold name "round-N", the same sentence and a divider: a list whose
    /// rows differ only in their number.
    private func numberedRows(width: Int, rows: Int, pitch: Int) -> CGImage {
        let height = rows * pitch
        let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                                space: colorSpace, bitmapInfo: bitmap.rawValue)!
        context.setFillColor(CGColor(red: 0.98, green: 0.97, blue: 0.94, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: width, height: height))
        func draw(_ words: String, at y: CGFloat, size: CGFloat, bold: Bool) {
            let line = CTLineCreateWithAttributedString(NSAttributedString(string: words, attributes: [
                NSAttributedString.Key(kCTFontAttributeName as String): CTFontCreateWithName((bold ? "Helvetica-Bold" : "Helvetica") as CFString, size, nil),
                NSAttributedString.Key(kCTForegroundColorAttributeName as String): CGColor(red: 0.1, green: 0.1, blue: 0.1, alpha: 1)
            ]))
            context.textPosition = CGPoint(x: 24, y: y)
            CTLineDraw(line, context)
        }
        for row in 0..<rows {
            let top = CGFloat(height - row * pitch)
            draw("round-6.\(row)", at: top - 30, size: 17, bold: true)
            draw("Six versions each, loro in the brain's shape and size.", at: top - 58, size: 14, bold: false)
            draw("opens round-6.\(row)/index.html", at: top - 86, size: 14, bold: false)
            context.setFillColor(CGColor(red: 0.55, green: 0.52, blue: 0.47, alpha: 1))
            context.fill(CGRect(x: 12, y: top - CGFloat(pitch), width: CGFloat(width - 24), height: 1))
        }
        return context.makeImage()!
    }

    /// A light gray header bar with bold labels and a bottom border over the top rows of a view.
    private func withHeader(_ view: CGImage, rows: Int, opacity: CGFloat = 1) -> CGImage {
        let context = CGContext(data: nil, width: view.width, height: view.height, bitsPerComponent: 8, bytesPerRow: 0,
                                space: colorSpace, bitmapInfo: bitmap.rawValue)!
        context.draw(view, in: CGRect(x: 0, y: 0, width: view.width, height: view.height))
        context.setFillColor(CGColor(red: 0.96, green: 0.96, blue: 0.96, alpha: opacity))
        context.fill(CGRect(x: 0, y: view.height - rows, width: view.width, height: rows))
        context.setFillColor(CGColor(red: 0.8, green: 0.8, blue: 0.8, alpha: 1))
        context.fill(CGRect(x: 0, y: view.height - rows, width: view.width, height: 1))
        let line = CTLineCreateWithAttributedString(NSAttributedString(string: "Home      Products      Pricing      Docs", attributes: [
            NSAttributedString.Key(kCTFontAttributeName as String): CTFontCreateWithName("Helvetica-Bold" as CFString, 12, nil),
            NSAttributedString.Key(kCTForegroundColorAttributeName as String): CGColor(red: 0.2, green: 0.2, blue: 0.2, alpha: 1)
        ]))
        context.textPosition = CGPoint(x: 20, y: CGFloat(view.height - rows) + CGFloat(rows) * 0.35)
        CTLineDraw(line, context)
        return context.makeImage()!
    }

    /// A dark bar with white labels along the bottom rows of a view, as a cookie notice or a toolbar.
    private func withBottomBar(_ view: CGImage, rows: Int) -> CGImage {
        let context = CGContext(data: nil, width: view.width, height: view.height, bitsPerComponent: 8, bytesPerRow: 0,
                                space: colorSpace, bitmapInfo: bitmap.rawValue)!
        context.draw(view, in: CGRect(x: 0, y: 0, width: view.width, height: view.height))
        context.setFillColor(CGColor(red: 0.18, green: 0.49, blue: 0.31, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: view.width, height: rows))
        let line = CTLineCreateWithAttributedString(NSAttributedString(string: "Cookie settings      Accept", attributes: [
            NSAttributedString.Key(kCTFontAttributeName as String): CTFontCreateWithName("Helvetica-Bold" as CFString, 12, nil),
            NSAttributedString.Key(kCTForegroundColorAttributeName as String): CGColor(red: 1, green: 1, blue: 1, alpha: 1)
        ]))
        context.textPosition = CGPoint(x: 20, y: CGFloat(rows) * 0.35)
        CTLineDraw(line, context)
        return context.makeImage()!
    }

    /// A white bar with dark labels along the bottom rows of a view, with a faint line along its top
    /// when `divider`.
    private func withWhiteBar(_ view: CGImage, rows: Int, divider: Bool) -> CGImage {
        let context = CGContext(data: nil, width: view.width, height: view.height, bitsPerComponent: 8, bytesPerRow: 0,
                                space: colorSpace, bitmapInfo: bitmap.rawValue)!
        context.draw(view, in: CGRect(x: 0, y: 0, width: view.width, height: view.height))
        context.setFillColor(CGColor(gray: 1, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: view.width, height: rows))
        if divider {
            context.setFillColor(CGColor(gray: 0.93, alpha: 1))
            context.fill(CGRect(x: 0, y: rows - 1, width: view.width, height: 1))
        }
        let line = CTLineCreateWithAttributedString(NSAttributedString(string: "Cookie settings     Accept", attributes: [
            NSAttributedString.Key(kCTFontAttributeName as String): CTFontCreateWithName("Helvetica" as CFString, 13, nil),
            NSAttributedString.Key(kCTForegroundColorAttributeName as String): CGColor(gray: 0.1, alpha: 1)
        ]))
        context.textPosition = CGPoint(x: 20, y: 20)
        CTLineDraw(line, context)
        return context.makeImage()!
    }

    /// A white bar with dark labels along the bottom rows of a view that stops `inset` pixels short of
    /// each side and lets the page show through unless `opacity` is 1.
    private func withCookieBar(_ view: CGImage, rows: Int, inset: Int, opacity: CGFloat = 1) -> CGImage {
        let context = CGContext(data: nil, width: view.width, height: view.height, bitsPerComponent: 8, bytesPerRow: 0,
                                space: colorSpace, bitmapInfo: bitmap.rawValue)!
        context.draw(view, in: CGRect(x: 0, y: 0, width: view.width, height: view.height))
        context.setFillColor(CGColor(gray: 1, alpha: opacity))
        context.fill(CGRect(x: inset, y: 0, width: view.width - 2 * inset, height: rows))
        let line = CTLineCreateWithAttributedString(NSAttributedString(string: "Cookie settings     Accept", attributes: [
            NSAttributedString.Key(kCTFontAttributeName as String): CTFontCreateWithName("Helvetica" as CFString, 13, nil),
            NSAttributedString.Key(kCTForegroundColorAttributeName as String): CGColor(gray: 0.1, alpha: 1)
        ]))
        context.textPosition = CGPoint(x: inset + 20, y: 20)
        CTLineDraw(line, context)
        return context.makeImage()!
    }

    /// A box over a view, its top-left corner at (`x`, `y`) from the view's top left: blue, or of a `gray`.
    private func withBox(_ view: CGImage, x: Int, y: Int, w: Int, h: Int, gray: CGFloat? = nil, alpha: CGFloat = 1) -> CGImage {
        let context = CGContext(data: nil, width: view.width, height: view.height, bitsPerComponent: 8, bytesPerRow: 0,
                                space: colorSpace, bitmapInfo: bitmap.rawValue)!
        context.draw(view, in: CGRect(x: 0, y: 0, width: view.width, height: view.height))
        context.setFillColor(gray.map { CGColor(gray: $0, alpha: alpha) } ?? CGColor(red: 0.12, green: 0.35, blue: 0.8, alpha: 1))
        context.fill(CGRect(x: x, y: view.height - y - h, width: w, height: h))
        return context.makeImage()!
    }

    /// How many pixels of a part of the stitched image differ from the same part of the page.
    private func wrong(_ actual: CGImage, _ page: CGImage, x: Int, y: Int, w: Int, h: Int) -> Int {
        zip(pixels(crop(actual, x: x, y: y, w: w, h: h)), pixels(crop(page, x: x, y: y, w: w, h: h))).filter { $0 != $1 }.count
    }

    /// A dark bar with white labels down the right columns of a view, as a tool palette.
    private func withRightBar(_ view: CGImage, columns: Int) -> CGImage {
        let context = CGContext(data: nil, width: view.width, height: view.height, bitsPerComponent: 8, bytesPerRow: 0,
                                space: colorSpace, bitmapInfo: bitmap.rawValue)!
        context.draw(view, in: CGRect(x: 0, y: 0, width: view.width, height: view.height))
        context.setFillColor(CGColor(red: 0.18, green: 0.49, blue: 0.31, alpha: 1))
        context.fill(CGRect(x: view.width - columns, y: 0, width: columns, height: view.height))
        for (index, label) in ["Pen", "Text", "Shape", "Color", "Undo"].enumerated() {
            let line = CTLineCreateWithAttributedString(NSAttributedString(string: label, attributes: [
                NSAttributedString.Key(kCTFontAttributeName as String): CTFontCreateWithName("Helvetica-Bold" as CFString, 12, nil),
                NSAttributedString.Key(kCTForegroundColorAttributeName as String): CGColor(red: 1, green: 1, blue: 1, alpha: 1)
            ]))
            context.textPosition = CGPoint(x: CGFloat(view.width - columns + 8), y: CGFloat(view.height - 40 - index * 70))
            CTLineDraw(line, context)
        }
        return context.makeImage()!
    }

    /// A 12-pixel scroll bar down the right edge whose thumb follows the scroll position.
    private func withScrollBar(_ view: CGImage, at position: Int, of length: Int) -> CGImage {
        let context = CGContext(data: nil, width: view.width, height: view.height, bitsPerComponent: 8, bytesPerRow: 0,
                                space: colorSpace, bitmapInfo: bitmap.rawValue)!
        context.draw(view, in: CGRect(x: 0, y: 0, width: view.width, height: view.height))
        context.setFillColor(CGColor(gray: 0.94, alpha: 1))
        context.fill(CGRect(x: view.width - 12, y: 0, width: 12, height: view.height))
        let thumb = view.height * view.height / length
        context.setFillColor(CGColor(gray: 0.55, alpha: 1))
        context.fill(CGRect(x: view.width - 10, y: view.height - position * view.height / length - thumb,
                            width: 8, height: thumb))
        return context.makeImage()!
    }

    private func crop(_ image: CGImage, x: Int, y: Int, w: Int, h: Int) -> CGImage {
        image.cropping(to: CGRect(x: x, y: y, width: w, height: h))!
    }

    private func pixels(_ image: CGImage) -> [UInt32] {
        var bytes = [UInt32](repeating: 0, count: image.width * image.height)
        bytes.withUnsafeMutableBytes { buffer in
            let context = CGContext(data: buffer.baseAddress, width: image.width, height: image.height,
                                    bitsPerComponent: 8, bytesPerRow: image.width * 4, space: colorSpace,
                                    bitmapInfo: bitmap.rawValue)!
            context.setBlendMode(.copy)
            context.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
        }
        return bytes
    }
}
