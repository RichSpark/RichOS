import XCTest
@testable import RichDesktopCore

final class DockControlsTests: XCTestCase {
    func testCaptionYieldsToBothNestedPadsAndStaysOnScreen() throws {
        let pads = [CGRect(x: 475, y: 40, width: 84, height: 56), CGRect(x: 475, y: 103, width: 84, height: 56)]
        let size = CGSize(width: 210, height: 36)
        let point = CGPoint(x: 517, y: 98)
        let label = try XCTUnwrap(dockCaption(size: size, near: point, inside: safe, avoiding: pads))
        XCTAssertTrue(safe.contains(label))
        XCTAssertFalse(pads.contains { $0.intersects(label) })
        XCTAssertNil(dockCaption(size: size, near: point, inside: label, avoiding: [label]))
    }

    let safe = CGRect(x: 0, y: 25, width: 1280, height: 710)
    let group = DockLayout(frame: CGRect(x: 100, y: 120, width: 900, height: 500),
                           tree: .split(horizontal: true, share: 0.5, first: .window(UUID()),
                                        second: .split(horizontal: false, share: 0.5,
                                                       first: .window(UUID()), second: .window(UUID()))))

    func testCoverCutsRealHoleAndMovesHandle() throws {
        let note = CGRect(x: 551, y: 60, width: 250, height: 220)
        let seams = group.seams(avoiding: [note], scale: 2)
        XCTAssertFalse(seams.contains { $0.frame.intersects(note) })
        XCTAssertFalse(seams.contains { $0.frame.contains(CGPoint(x: 550, y: 200)) })
        XCTAssertTrue(seams.contains { $0.frame.contains(CGPoint(x: 550, y: 350)) })
        let handle = try XCTUnwrap(group.handle(inside: safe, avoiding: [note]))
        XCTAssertFalse(handle.intersects(note))
        XCTAssertFalse(handle.intersects(group.frame))
    }

    func testNoTitleInterceptionWhenFlush() throws {
        var g = group
        g.frame.origin.y = safe.minY
        let handle = try XCTUnwrap(g.handle(inside: safe, avoiding: []))
        XCTAssertTrue(safe.contains(handle))
        XCTAssertFalse(handle.intersects(g.frame))
        g.frame = safe
        XCTAssertNil(g.handle(inside: safe, avoiding: []))
    }

    func testAmbiguousCrossingWaitsForDirection() {
        let seams = group.seams(avoiding: [], scale: 1)
        let p = CGPoint(x: 553.5, y: 370)
        XCTAssertNil(DockLayout.seam(at: p, movingTo: p, among: seams))
        XCTAssertEqual(DockLayout.seam(at: p, movingTo: CGPoint(x: 560, y: 371), among: seams)?.path, [])
        XCTAssertEqual(DockLayout.seam(at: p, movingTo: CGPoint(x: 554, y: 375), among: seams)?.path, [true])
    }
}
