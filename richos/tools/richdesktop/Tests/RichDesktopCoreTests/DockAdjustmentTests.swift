import XCTest
@testable import RichDesktopCore

final class DockAdjustmentTests: XCTestCase {
    let a = UUID(), b = UUID()
    let safe = CGRect(x: 0, y: 25, width: 1280, height: 700)
    var pair: DockLayout {
        DockLayout(frame: CGRect(x: 60, y: 80, width: 900, height: 520),
                   tree: .split(horizontal: true, share: 0.5, first: .window(a), second: .window(b)))
    }

    func testMakeRoomForBothSizesDuringDropAndRepair() {
        let original = CGRect(x: 505, y: 190, width: 708, height: 480)
        let released = CGRect(x: -99, y: 463, width: 708, height: 480)
        let proposed = CGRect(x: 65, y: 383, width: 620, height: 342)
        for (from, to) in [(released, proposed), (proposed, original)] {
            let point = from.roomToResize(to: to, inside: safe)
            XCTAssertTrue(safe.contains(CGRect(origin: point, size: from.size)))
            XCTAssertTrue(safe.contains(CGRect(origin: point, size: to.size)))
        }
        XCTAssertEqual(proposed.roomToResize(to: original, inside: safe), original.origin)
        let refused = CGRect(x: 95, y: 254, width: 708, height: 351)
        let guest = CGRect(x: 0, y: 25, width: 1280, height: 709)
        XCTAssertEqual(refused.roomToResize(to: original, inside: guest), original.origin)
        XCTAssertLessThan(released.roomToResize(to: proposed, inside: guest).y + released.height, guest.maxY)
    }

    func testPartialShrinkAtRightEdgeLeavesRoomForRefusalAndRepair() {
        let display = CGRect(x: 0, y: 25, width: 1280, height: 709)
        let released = CGRect(x: 618, y: 253, width: 750, height: 448)
        let target = CGRect(x: 636, y: 135, width: 644, height: 250)
        let point = released.roomToResize(to: target, inside: display)
        for size in [released.size, CGSize(width: 720, height: 448), target.size] {
            XCTAssertTrue(display.contains(CGRect(origin: point, size: size)))
        }
        let alreadyInside = released.offsetBy(dx: -200, dy: 0)
        XCTAssertEqual(alreadyInside.roomToResize(to: target, inside: display), alreadyInside.origin)
    }

    func testOversizedWindowShrinksBeforeItMoves() {
        let tall = CGRect(x: 22, y: 29, width: 420, height: 705)
        let fitted = CGRect(x: 200, y: 25, width: 420, height: 696)
        XCTAssertEqual(tall.roomToResize(to: fitted, inside: safe), tall.origin)
    }

    func testMoveClampsAsOneAndNeverResizes() throws {
        let moved = try XCTUnwrap(pair.translated(by: CGPoint(x: 600, y: -100), inside: safe, scale: 2))
        XCTAssertEqual(moved.frame, CGRect(x: 380, y: 25, width: 900, height: 520))
        XCTAssertEqual(moved.tree, pair.tree)
    }

    func testNativeMixedCornerAndAmbiguousTranslation() throws {
        let old = try XCTUnwrap(pair.plan()?.frames[b])
        let new = CGRect(x: 585, y: 80, width: 375, height: 580)
        let edited = try XCTUnwrap(pair.resizing(b, from: old, to: new, inside: safe, scale: 2))
        XCTAssertEqual(edited.plan()?.frames[b], new)
        XCTAssertEqual(edited.plan()?.frames[a], CGRect(x: 60, y: 80, width: 525, height: 580))
        XCTAssertNil(pair.resizing(b, from: old, to: old.offsetBy(dx: 50, dy: 0), inside: safe, scale: 2))
    }

    func testOuterCorrectionKeepsAnchorAndRejectsExcessMovement() throws {
        let resized = try XCTUnwrap(pair.adjusting(a, side: .left, to: 40, inside: safe))
        let corrected = try XCTUnwrap(resized.settlingResize(from: pair, member: b, observed: CGSize(width: 457, height: 520),
                                                            inside: safe, scale: 1))
        XCTAssertEqual(corrected.frame.maxX, pair.frame.maxX)
        XCTAssertEqual(corrected.plan()?.frames[b]?.width, 457)
        XCTAssertNil(resized.settlingResize(from: pair, member: b, observed: CGSize(width: 440, height: 520),
                                             inside: safe, scale: 1))
    }

    func testRepeatedOuterResizesKeepTheGridLinkedAcrossRoundedSplits() throws {
        var current = DockLayout(frame: CGRect(x: 60, y: 65, width: 1140, height: 623),
                                 tree: .split(horizontal: true, share: 597.0 / 1140, first: .window(a), second: .window(b)))
        var grid = DockSizing()
        grid.observe(CGSize(width: 550, height: 623))
        grid.observe(CGSize(width: 543, height: 623), requested: CGSize(width: 545, height: 623),
                     cell: CGSize(width: 7, height: 14))
        for x: CGFloat in [93,42,111,51,125,65,102,38,115,70] {
            let proposal = try XCTUnwrap(current.adjusting(a, side: .left, to: x, inside: safe))
            current = try XCTUnwrap(proposal.aligned(from: current, sizing: [b: grid], inside: safe, scale: 1))
            let cells = try XCTUnwrap(current.plan()?.frames)
            XCTAssertEqual(cells[a]?.maxX, cells[b]?.minX)
            XCTAssertEqual(cells[b]?.maxX, 1200)
            XCTAssertEqual((try XCTUnwrap(cells[b]?.width) - 550).truncatingRemainder(dividingBy: 7), 0)
            XCTAssertLessThanOrEqual(abs(current.frame.minX - x), 7)
        }
    }

    func testDividerCorrectionAcceptsEitherSideAndRejectsOtherAxis() throws {
        let answer = CGSize(width: 447, height: 520)
        for id in [a,b] {
            let result = try XCTUnwrap(pair.settlingDivider([], member: id, observed: answer, step: nil, inside: safe, scale: 2))
            XCTAssertEqual(result.plan()?.frames[id]?.size, answer)
            XCTAssertEqual(result.frame, pair.frame)
        }
        XCTAssertNil(pair.settlingDivider([], member: b, observed: CGSize(width: 447, height: 516),
                                         step: nil, inside: safe, scale: 2))
    }
}
