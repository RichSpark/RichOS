import XCTest
@testable import RichDesktopCore

final class DockDropTests: XCTestCase {
    let a = UUID(), b = UUID(), c = UUID(), d = UUID()
    let safe = CGRect(x: 0, y: 25, width: 1920, height: 1000)
    let frame = CGRect(x: 100, y: 90, width: 660, height: 540)

    func testDesktopDockPadsAre44PointSquaresInThe14PointInset() {
        let target = CGRect(x: 400, y: 110, width: 720, height: 510)
        let drop = DockDrop(source: a, layout: .init(), frames: [a: frame, b: target], safe: safe, scale: 2)
        let pads = drop.offers(for: b).compactMap(\.pad)
        XCTAssertEqual(pads.count, 4)
        XCTAssertTrue(pads.allSatisfy {
            $0.size == CGSize(width: 44, height: 44) && target.insetBy(dx: 14, dy: 14).contains($0)
        })
        XCTAssertFalse(pads.contains { $0.contains(CGPoint(x: target.midX, y: target.midY)) })
    }

    func testUndoAllowsAnOverhangingWindowOnlyWhileItsTitleIsReachable() throws {
        let source = CGRect(x: -30, y: 100, width: 450, height: 400)
        let drop = DockDrop(source: a, layout: .init(), frames: [a: source, b: frame], safe: safe, scale: 2)
        let joined = try XCTUnwrap(drop.offers(for: b).first { $0.side == .right }?.change)
        XCTAssertEqual(joined.original[a], source)
        XCTAssertTrue(joined.canRestore(on: safe))
        XCTAssertTrue(joined.canRestore(on: safe.offsetBy(dx: 340, dy: 0)))
        XCTAssertFalse(joined.canRestore(on: safe.offsetBy(dx: 341, dy: 0)))
        XCTAssertFalse(joined.canRestore(on: safe.offsetBy(dx: 0, dy: 66)))
    }

    func testLastSurvivorUsesItsCurrentLooseSizeButASwapKeepsThePairSizes() throws {
        let drop = DockDrop(source: a, layout: .init(), frames: [a: frame, b: frame], safe: safe, scale: 2)
        let pair = try XCTUnwrap(drop.offers(for: b).first { $0.side == .right }?.change)
        let linked = DockDrop(source: a, layout: pair.after, frames: pair.result, safe: safe, scale: 2)
        let swap = try XCTUnwrap(linked.offers(for: b).first { $0.side == .left }?.change)
        XCTAssertEqual(swap.after.looseSizes, pair.after.looseSizes)

        let pulled = try XCTUnwrap(linked.detached(at: frame))
        XCTAssertTrue(pulled.after.looseSizes.isEmpty)
        var resized = frame
        resized.size.width += 150
        let loose = DockDrop(source: b, layout: pulled.after, frames: [b: resized, c: frame], safe: safe, scale: 2)
        let joined = try XCTUnwrap(loose.offers(for: c).first { $0.side == .right }?.change)
        XCTAssertEqual(joined.result[b]?.width, resized.width)
        XCTAssertEqual(joined.after.looseSizes[b], resized.size)
    }

    func testNestedJoinPicturesRoomForGrowingFullHeightPeer() throws {
        let area = CGRect(x: 0, y: 25, width: 1280, height: 709)
        let pair = DockLayout(frame: CGRect(x: 95, y: 125, width: 1080, height: 490),
                              tree: .split(horizontal: true, share: 652.0 / 1080, first: .window(a), second: .window(b)))
        var frames = try XCTUnwrap(pair.plan()?.frames)
        frames[c] = CGRect(x: 505, y: 190, width: 708, height: 480)
        var pdf = DockSizing()
        pdf.observe(CGSize(width: 708, height: 351), requested: CGSize(width: 652, height: 351))
        let drop = DockDrop(source: c, layout: DockArrangement(groups: [d: pair]), frames: frames,
                            safe: area, scale: 1, sizing: [c: pdf])
        let choice = drop.offers(for: a).first { $0.side == .below && $0.span == [a] }
        let after = try XCTUnwrap(choice?.change?.result)
        XCTAssertEqual(after[b]?.height, 708)
        XCTAssertEqual(after[c]?.width, 708)
        XCTAssertEqual(after[c]?.maxY, after[b]?.maxY)
        XCTAssertEqual(after[a]?.maxY, after[c]?.minY)
        XCTAssertEqual(after[a]?.maxX, after[b]?.minX)
    }

    func testLastNativeMoveUsesOriginalGrabOffsetAndBackingPixels() {
        let initial = CGRect(x: 735, y: 225, width: 460, height: 390)
        let start = CGPoint(x: 835, y: 236)
        let final = DockMotion.endpoint(from: start, to: CGPoint(x: 629, y: 330), original: initial, scale: 1)
        XCTAssertEqual(final, CGRect(x: 529, y: 319, width: 460, height: 390))
        let retina = DockMotion.endpoint(from: start, to: CGPoint(x: -10.6, y: 330.4), original: initial, scale: 2)
        XCTAssertEqual(retina, CGRect(x: -110.5, y: 319.5, width: 460, height: 390))
    }

    func testCoalescedNativeMovementStillRequiresThePressedTitleAndDirection() {
        let start = CGPoint(x: 845, y: 180)
        let original = CGRect(x: 670, y: 170, width: 550, height: 371)
        let point = CGPoint(x: 594, y: 280)
        var motion = DockMotion()
        let actual = CGRect(x: 445, y: 270, width: 550, height: 371)
        XCTAssertTrue(motion.follows(from: start, to: point, original: original, now: actual, safe: safe))
        XCTAssertFalse(motion.follows(from: start, to: point, original: original, now: actual.offsetBy(dx: 0, dy: -80), safe: safe))
        XCTAssertFalse(motion.follows(from: start, to: start, original: original, now: original.offsetBy(dx: 5, dy: 0), safe: safe))
    }

    func testOneMagneticAxisNeedsVerifiedMotionAndTheSameTitle() {
        let original = CGRect(x: 670, y: 170, width: 550, height: 371)
        let start = CGPoint(x: 845, y: 180)
        var motion = DockMotion()
        func tracks(_ pointer: CGPoint, _ x: CGFloat, _ y: CGFloat) -> Bool {
            motion.follows(from: start, to: pointer, original: original,
                           now: CGRect(origin: CGPoint(x: x, y: y), size: original.size), safe: safe)
        }
        let end = CGPoint(x: 712, y: 301.5)
        XCTAssertFalse(tracks(end, 617, 291))
        XCTAssertTrue(tracks(CGPoint(x: 836, y: 189), 661, 179))
        XCTAssertTrue(tracks(CGPoint(x: 778, y: 240), 669, 230))
        XCTAssertTrue(tracks(end, 617, 291))
        XCTAssertTrue(tracks(end, 617, 291))
        XCTAssertFalse(tracks(end, 650, 291))
        XCTAssertFalse(tracks(CGPoint(x: 711, y: 302), 705, 292))
        XCTAssertFalse(tracks(CGPoint(x: 610, y: 303), 617, 293))
    }

    func testLongDragWithNativeAttractionMustStillReachTheTitle() {
        let original = CGRect(x: 1740, y: 190, width: 750, height: 480)
        let actual = CGRect(x: 996, y: 435, width: 750, height: 480)
        let start = CGPoint(x: 1830, y: 197), end = CGPoint(x: 1129, y: 442)
        var motion = DockMotion()
        XCTAssertTrue(motion.follows(from: start, to: end, original: original, now: actual, safe: safe))
        XCTAssertFalse(motion.follows(from: start, to: end, original: original,
                                     now: actual.offsetBy(dx: 0, dy: -80), safe: safe))
    }

    func testNativeWindowCanStopAtPhysicalBottomWithDockVisible() {
        let original = CGRect(x: 460, y: 190, width: 750, height: 480)
        let area = CGRect(x: 0, y: 25, width: 1280, height: 709)
        let display = CGRect(x: 0, y: 0, width: 1280, height: 800)
        var motion = DockMotion()
        XCTAssertTrue(motion.follows(from: .zero, to: CGPoint(x: 24, y: 130), original: original,
                                    now: original.offsetBy(dx: 24, dy: 130), safe: area, display: display))
        XCTAssertTrue(motion.follows(from: .zero, to: CGPoint(x: 28, y: 187), original: original,
                                    now: original.offsetBy(dx: 28, dy: 130), safe: area, display: display))
    }

    func testFreeAxisCatchesUpAtPhysicalBottomAfterThePointerStops() {
        let display = CGRect(x: 0, y: 0, width: 1280, height: 800)
        let safe = CGRect(x: 0, y: 25, width: 1280, height: 709)
        let original = CGRect(x: 440, y: 175, width: 810, height: 520)
        let start = CGPoint(x: 530, y: 182), end = CGPoint(x: 414, y: 357.5)
        var motion = DockMotion()
        func tracks(_ pointer: CGPoint, x: CGFloat, y: CGFloat) -> Bool {
            motion.follows(from: start, to: pointer, original: original,
                           now: CGRect(origin: CGPoint(x: x, y: y), size: original.size),
                           safe: safe, display: display)
        }
        XCTAssertFalse(tracks(end, x: 324, y: 280))
        XCTAssertTrue(tracks(CGPoint(x: 480, y: 252), x: 390, y: 245))
        XCTAssertTrue(tracks(end, x: 332, y: 280))
        XCTAssertTrue(tracks(end, x: 324, y: 280))
        XCTAssertFalse(tracks(end, x: 326, y: 280))
    }

    func testFreeAxisCanFinishAtTheSameInsetDockEdge() {
        let safe = CGRect(x: 0, y: 25, width: 2560, height: 1330)
        let original = CGRect(x: 1810, y: 785, width: 510, height: 460)
        let start = CGPoint(x: 2054.8, y: 796)
        var motion = DockMotion()
        func follows(_ x: CGFloat, _ y: CGFloat, _ left: CGFloat, _ top: CGFloat) -> Bool {
            motion.follows(from: start, to: CGPoint(x: x, y: y), original: original,
                           now: CGRect(x: left, y: top, width: 510, height: 460), safe: safe)
        }
        XCTAssertFalse(follows(814, 1030, 569, 894))
        XCTAssertTrue(follows(1500, 900, 1255, 889))
        XCTAssertTrue(follows(1469, 906, 1224, 894))
        XCTAssertTrue(follows(845, 1024, 600, 894))
        XCTAssertTrue(follows(814, 1030, 600, 894))
        XCTAssertTrue(follows(814, 1030, 569, 894))
        XCTAssertFalse(follows(814, 1030, 571, 894))
        XCTAssertFalse(follows(814, 1030, 569, 893))
    }

    func testTitleCanContinueBehindDockAfterVerifiedResistance() {
        let original = CGRect(x: 1810, y: 785, width: 510, height: 460)
        let area = CGRect(x: 0, y: 25, width: 2560, height: 1330)
        let screen = CGRect(x: 0, y: 0, width: 2560, height: 1440)
        var motion = DockMotion()
        func follows(_ px: CGFloat, _ py: CGFloat, _ x: CGFloat, _ y: CGFloat) -> Bool {
            motion.follows(from: CGPoint(x: 2055, y: 796), to: CGPoint(x: px, y: py), original: original,
                           now: CGRect(origin: CGPoint(x: x, y: y), size: original.size), safe: area, display: screen)
        }
        XCTAssertFalse(follows(814, 1030, 569, 976))
        XCTAssertTrue(follows(1465, 907, 1220, 894))
        XCTAssertTrue(follows(1217, 954, 972, 894))
        XCTAssertTrue(follows(1186, 960, 941, 899))
        XCTAssertFalse(follows(1155, 966, 915, 911))
        XCTAssertTrue(follows(1155, 966, 910, 911))
        XCTAssertTrue(follows(814, 1030, 569, 976))
        XCTAssertTrue(follows(814, 1030, 569, 976))
        XCTAssertFalse(follows(814, 1030, 569, 977))
    }

    func testNativeConstraintRequiresPriorMotionAndRejectsAnIndependentMove() {
        let original = CGRect(x: 340, y: 120, width: 750, height: 480)
        let area = CGRect(x: 0, y: 25, width: 1280, height: 709)
        var trace = DockMotion()
        func follows(_ dx: CGFloat, _ dy: CGFloat, _ x: CGFloat, _ y: CGFloat) -> Bool {
            trace.follows(from: .zero, to: CGPoint(x: dx, y: dy), original: original,
                          now: CGRect(origin: CGPoint(x: x, y: y), size: original.size), safe: area)
        }
        XCTAssertFalse(follows(199, 203, 491, 253))
        XCTAssertTrue(follows(131, 133, 471, 253))
        XCTAssertTrue(follows(151, 153, 491, 253))
        XCTAssertTrue(follows(199, 203, 539, 253))
        XCTAssertTrue(follows(199, 203, 539, 253))
        XCTAssertFalse(follows(199, 203, 544, 253))
        XCTAssertFalse(follows(203, 207, 800, 120))
    }

    func testCoalescedTravelPastTwoHeldEdgesKeepsTheExactCancelClaim() {
        let original = CGRect(x: 340, y: 120, width: 750, height: 480)
        let area = CGRect(x: 0, y: 25, width: 1280, height: 709)
        let start = CGPoint(x: 430, y: 127)
        var motion = DockMotion()
        func follows(_ x: CGFloat, _ y: CGFloat, _ left: CGFloat) -> Bool {
            motion.follows(from: start, to: CGPoint(x: x, y: y), original: original,
                           now: CGRect(x: left, y: 253, width: 750, height: 480), safe: area)
        }
        XCTAssertFalse(follows(629, 330, 491))
        XCTAssertTrue(follows(561, 260, 471))
        XCTAssertTrue(follows(629, 330, 491))
        XCTAssertTrue(follows(629, 330, 491))
        XCTAssertFalse(follows(629, 330, 497))
        XCTAssertFalse(follows(634, 335, 480))
    }

    func testFillKeepsLocalFootprintAndReturnsTheEditedShare() throws {
        let id = UUID()
        let pair = DockLayout(frame: frame, tree: .split(horizontal: true, share: 0.5, first: .window(a), second: .window(b)))
        let start = DockArrangement(groups: [id: pair])
        let first = DockDrop(source: a, layout: start, frames: start.frames(scale: 1), safe: safe, scale: 1)
        var full = try XCTUnwrap(first.togglingFill(id)?.after)
        XCTAssertEqual(full.filledFrom[id], frame)
        XCTAssertEqual(full.groups[id]?.frame.height, safe.height - 26)
        XCTAssertEqual(full.groups[id]?.frame.maxY, safe.maxY)
        full.groups[id] = full.groups[id]?.dividing([], at: CGPoint(x: safe.width * 0.6, y: 0))
        let back = DockDrop(source: b, layout: full, frames: full.frames(scale: 1), safe: safe, scale: 1)
        let normal = try XCTUnwrap(back.togglingFill(id)?.after)
        XCTAssertTrue(normal.filledFrom.isEmpty)
        XCTAssertEqual(normal.groups[id]?.frame, frame)
        XCTAssertEqual(normal.frames(scale: 1)[a]?.width, frame.width * 0.6)
    }

    func testAttractedTopBorderRequiresEstablishedMotionAndExactHorizontalGrab() {
        let start = CGPoint(x: 979, y: 197), end = CGPoint(x: 421, y: 510)
        let original = CGRect(x: 505, y: 190, width: 708, height: 480)
        let snapped = CGRect(x: -53, y: 516, width: 708, height: 480)
        var motion = DockMotion()
        func tracks(_ point: CGPoint, _ frame: CGRect) -> Bool {
            motion.follows(from: start, to: point, original: original, now: frame, safe: safe)
        }
        XCTAssertFalse(tracks(end, snapped))
        XCTAssertTrue(tracks(CGPoint(x: 500, y: 460), CGRect(x: 26, y: 453, width: 708, height: 480)))
        XCTAssertFalse(tracks(end, snapped.offsetBy(dx: 10, dy: 0)))
        XCTAssertTrue(tracks(end, snapped))
        XCTAssertTrue(tracks(end, snapped))
        XCTAssertFalse(tracks(end, snapped.offsetBy(dx: 0, dy: 1)))
    }

    func testTitleHeldBelowANeighborStillReachesItsLowerPad() {
        let original = CGRect(x: 1810, y: 785, width: 510, height: 460)
        let start = CGPoint(x: 2055, y: 796)
        let neighbor = CGRect(x: 890, y: 115, width: 800, height: 525)
        let end = CGPoint(x: 1290, y: 598)
        let held = CGRect(x: 1045, y: 641, width: 510, height: 460)
        let area = CGRect(x: 0, y: 25, width: 2560, height: 1330)
        var motion = DockMotion()
        func tracks(_ point: CGPoint, _ frame: CGRect, _ above: CGRect?) -> Bool {
            motion.follows(from: start, to: point, original: original, now: frame, safe: area, above: above)
        }
        XCTAssertFalse(tracks(end, held, neighbor))
        XCTAssertTrue(tracks(CGPoint(x: 1530, y: 660), held.offsetBy(dx: 240, dy: 8), nil))
        XCTAssertFalse(tracks(end, held, nil))
        XCTAssertFalse(tracks(end, held, neighbor.offsetBy(dx: 0, dy: -20)))
        XCTAssertFalse(tracks(end, held.offsetBy(dx: 3, dy: 0), neighbor))
        XCTAssertTrue(tracks(end, held, neighbor))
        XCTAssertTrue(tracks(end, held, neighbor))
        XCTAssertFalse(tracks(end, held.offsetBy(dx: 0, dy: -1), neighbor))
    }

    func testWarnOnlyForAnUntriedShrink() {
        var facts = DockSizing()
        facts.observe(CGSize(width: 708, height: 480))
        XCTAssertTrue(facts.width.untriedShrink(652, from: 708))
        XCTAssertFalse(facts.width.untriedShrink(735, from: 708))
        facts.observe(CGSize(width: 630, height: 480))
        XCTAssertFalse(facts.width.untriedShrink(652, from: 708))
    }

    func testRefusedShrinkCanBorrowFromANeighborOnACrowdedDisplay() throws {
        let area = CGRect(x: 0, y: 25, width: 1280, height: 709)
        let frames = [a: CGRect(x: 60, y: 65, width: 708, height: 450),
                      b: CGRect(x: 670, y: 170, width: 585, height: 371)]
        func picture(_ facts: [UUID: DockSizing]) throws -> DockChange {
            let drop = DockDrop(source: b, layout: DockArrangement(), frames: frames, safe: area, scale: 1, sizing: facts)
            return try XCTUnwrap(drop.offers(for: a).first { $0.side == .right }?.change)
        }
        let unknown = try XCTUnwrap(picture([:]).result[a]?.size)
        XCTAssertLessThan(unknown.width, 708)
        var facts = DockSizing()
        facts.observe(CGSize(width: 708, height: 450), requested: unknown)
        let adjusted = try picture([a: facts])
        XCTAssertEqual(adjusted.result[a]?.width, 708)
        XCTAssertEqual(adjusted.result[b]?.minX, 708)
        XCTAssertEqual(adjusted.result[b]?.maxX, 1280)
    }

    func testTransferOwnsBothPairsAndKeepsLastSurvivor() throws {
        let first = UUID(), other = UUID()
        func pair(_ a: UUID, _ b: UUID, _ x: CGFloat) -> DockLayout {
            DockLayout(frame: CGRect(x: x, y: 100, width: 1100, height: 600),
                       tree: .split(horizontal: true, share: 0.5, first: .window(a), second: .window(b)))
        }
        let before = DockArrangement(groups: [first: pair(a,b,100), other: pair(c,d,600)])
        let frames = before.frames(scale: 2)
        let drop = DockDrop(source: b, layout: before, frames: frames, safe: safe, scale: 2)
        let pads = drop.offers(for: c).filter { $0.side == .below }
        XCTAssertEqual(pads.map(\.span), [[c], [c,d]])
        XCTAssertLessThan(try XCTUnwrap(pads.first?.pad).midY, try XCTUnwrap(pads.last?.pad).midY)
        let change = try XCTUnwrap(pads.last?.change)
        XCTAssertEqual(change.groups, [first, other])
        XCTAssertEqual(change.result[a], frames[a])
        XCTAssertNil(change.after.group(of: a))
        XCTAssertEqual(change.after.group(of: b), other)
        XCTAssertEqual(change.reversed(in: change.after, frames: change.result, tolerance: 0), before)
    }

    func testBlockedPadsStillExplainAndMenuMatches() throws {
        let drop = DockDrop(source: b, layout: DockArrangement(), frames: [a: frame, b: frame],
                            safe: safe, scale: 1, limits: [b: safe.size])
        let pads = drop.offers(for: a)
        XCTAssertEqual(pads.count, 4)
        XCTAssertTrue(pads.allSatisfy { $0.change == nil && $0.pad?.contains(CGPoint(x: frame.midX, y: frame.midY)) == false })
        XCTAssertEqual(pads.map(\.change), drop.offers(for: a, menu: true).map(\.change))
    }

    func testRefusalChangesNextPreviewAndKeepsTheAnchor() throws {
        var facts = DockSizing()
        facts.observe(CGSize(width: 732, height: 539), requested: CGSize(width: 735, height: 540))
        let moving = CGRect(x: 840, y: 100, width: 735, height: 371)
        let drop = DockDrop(source: b, layout: DockArrangement(), frames: [a: frame, b: moving],
                            safe: safe, scale: 1, sizing: [b: facts])
        let right = try XCTUnwrap(drop.offers(for: a).first { $0.side == .right }?.change)
        XCTAssertEqual(right.result[a], CGRect(x: 100, y: 90, width: 660, height: 539))
        XCTAssertEqual(right.result[b], CGRect(x: 760, y: 90, width: 732, height: 539))
        XCTAssertEqual(drop.offers(for: a, menu: true).first { $0.side == .right }?.change, right)
    }

    func testCancelTracksMaximumTravelAfterFirstEscapeIncludingRelease() {
        for linked in [false, true] {
            for distance in [0, 10, 29, 30, 100] {
                var pull = DockPull(at: .zero, linked: linked)
                let esc = CGPoint(x: 120, y: 50)
                pull.move(to: esc)
                pull.cancel(at: esc)
                pull.move(to: CGPoint(x: 120 + distance, y: 50))
                pull.cancel(at: esc)
                pull.move(to: esc)
                XCTAssertTrue(pull.canceled)
                XCTAssertEqual(pull.restore, linked || distance < 30)
            }
        }
    }
    func testDockMotionKeepsAnEstablishedGrabWhenNativeSnappingShiftsItsTopEdge() {
        let start = CGPoint(x: 1160, y: 138)
        let edge = CGPoint(x: 985, y: 635)
        let original = CGRect(x: 800, y: 125, width: 470, height: 308)
        let snapped = CGRect(x: 621, y: 636, width: 470, height: 308)
        let safe = CGRect(x: 0, y: 25, width: 1920, height: 970)
        var motion = DockMotion()
        func tracks(_ pointer: CGPoint, _ frame: CGRect) -> Bool {
            motion.follows(from: start, to: pointer, original: original, now: frame, safe: safe)
        }
        XCTAssertFalse(tracks(edge, snapped))
        XCTAssertTrue(tracks(CGPoint(x: 1050, y: 450), original.offsetBy(dx: -110, dy: 312)))
        XCTAssertTrue(tracks(edge, snapped))
        XCTAssertTrue(tracks(edge, snapped))
        XCTAssertFalse(tracks(edge, snapped.offsetBy(dx: 0, dy: 1)))
    }

}
