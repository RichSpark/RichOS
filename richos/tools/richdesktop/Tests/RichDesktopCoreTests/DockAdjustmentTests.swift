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
