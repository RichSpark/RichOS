import XCTest
import RichDesktopCore

final class DockCancelTests: XCTestCase {
    func testDelayedApproachCannotClaimKeys() {
        var input = DockCancel()
        input.pointer(1)
        input.pointer(nil)
        XCTAssertFalse(input.engage(1))
        input.pointer(2)
        XCTAssertFalse(input.engage(1))
        XCTAssertEqual(input.escape(down: true, repeating: false), .pass)
        XCTAssertTrue(input.engage(2))
        XCTAssertEqual(input.escape(down: true, repeating: true), .pass)
        XCTAssertEqual(input.escape(down: false, repeating: false), .pass)
        input.pointer(nil)
        XCTAssertEqual(input.escape(down: true, repeating: false), .pass)
    }

    func testHeldThroughReleaseAndFollowingPress() {
        var input = DockCancel()
        input.pointer(1)
        XCTAssertTrue(input.engage(1))
        XCTAssertEqual(input.escape(down: true, repeating: false), .cancel)
        input.pointer(nil)
        input.finish()
        input.pointer(2)
        XCTAssertFalse(input.engage(2))
        XCTAssertEqual(input.escape(down: true, repeating: true), .consume)
        XCTAssertEqual(input.escape(down: false, repeating: false), .consume)
        XCTAssertEqual(input.escape(down: false, repeating: false), .pass)
        XCTAssertTrue(input.engage(2))
    }

    func testMissedReleaseCannotSwallowNextEscape() {
        var input = DockCancel()
        input.pointer(1)
        XCTAssertTrue(input.engage(1))
        XCTAssertEqual(input.escape(down: true, repeating: false), .cancel)
        input.finish()
        XCTAssertEqual(input.escape(down: true, repeating: false), .pass)
        XCTAssertEqual(input.escape(down: false, repeating: false), .pass)
        XCTAssertFalse(input.held)
    }
}
