import XCTest
@testable import RichDesktopCore

final class DockLayoutTests: XCTestCase {
    let a = UUID(), b = UUID(), c = UUID()
    let safe = CGRect(x: 0, y: 24, width: 1280, height: 700)
    var first: DockLayout { DockLayout(frame: CGRect(x: 120, y: 100, width: 700, height: 300), tree: .window(a)) }

    func pair() throws -> DockLayout {
        try XCTUnwrap(first.joining(b, size: CGSize(width: 500, height: 200), at: [], side: .right, inside: safe))
    }

    func testGrowThenSlideWithoutFillingAndRespectFinalSurvivor() throws {
        let g = try pair()
        XCTAssertEqual(g.frame, CGRect(x: 80, y: 100, width: 1200, height: 300))
        XCTAssertEqual(g.removing(a)?.frame, CGRect(x: 780, y: 100, width: 500, height: 300))
        XCTAssertEqual(g.removing(b)?.frame, CGRect(x: 80, y: 100, width: 700, height: 300))
        XCTAssertNil(first.removing(a))
        XCTAssertNil(g.joining(a, size: safe.size, at: [], side: .above, inside: safe))
    }

    func testNestedDropAndRemovalRoundTrip() throws {
        let g = try pair()
        XCTAssertEqual(g.spans(at: a, side: .below), [[false], []])
        XCTAssertEqual(g.spans(at: a, side: .right), [[false]])
        let nested = try XCTUnwrap(g.joining(c, size: CGSize(width: 240, height: 180), at: [false], side: .below, inside: safe))
        XCTAssertEqual(nested.plan()?.frames[c], CGRect(x: 80, y: 400, width: 700, height: 180))
        XCTAssertEqual(nested.plan()?.frames[b]?.height, 480)
        XCTAssertEqual(nested.removing(c), g)
        XCTAssertEqual(try JSONDecoder().decode(DockLayout.self, from: JSONEncoder().encode(nested)), nested)
    }

    func testShareSlackAndRejectImpossibleFit() throws {
        let m = [a: CGSize(width: 600, height: 120), b: CGSize(width: 300, height: 120)]
        let box = CGRect(x: -1500, y: 40, width: 1050, height: 400)
        let g = try XCTUnwrap(first.joining(b, size: CGSize(width: 500, height: 200), at: [], side: .left, inside: box, limits: m))
        XCTAssertEqual(g.plan(limits: m)?.frames[a]?.width, 650)
        XCTAssertEqual(g.plan(limits: m)?.frames[b]?.width, 400)
        XCTAssertNil(first.joining(b, size: box.size, at: [], side: .left, inside: box.insetBy(dx: 100, dy: 0), limits: m))
    }

    func testDividerClampsAndRoundsOnlyOnce() throws {
        let g = try pair(), limits = [a: CGSize(width: 480, height: 120)]
        let clamped = g.dividing([], at: .zero, limits: limits)
        XCTAssertEqual(clamped?.plan()?.frames[a]?.width, 480)
        let moved = try XCTUnwrap(g.dividing([], at: CGPoint(x: 701.6, y: 0), scale: 2)?.plan(scale: 2))
        XCTAssertEqual(moved.frames[a]?.maxX, 701.5)
        XCTAssertEqual(moved.frames[a]?.maxX, moved.frames[b]?.minX)
        XCTAssertEqual(moved.frames[b]?.maxX, g.frame.maxX)
    }
}
