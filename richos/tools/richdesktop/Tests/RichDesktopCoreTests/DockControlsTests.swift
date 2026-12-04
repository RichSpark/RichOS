import XCTest
@testable import RichDesktopCore

final class DockControlsTests: XCTestCase {
    func testSameAppCaptionsUseDocumentsAndDistinguishEvenIdenticalNames() {
        let windows = [("Browser", "Long page title"), ("Editor", "One\n draft"),
                       ("Editor", "Two"), ("Editor", "Two"), ("Editor", "Two")]
        XCTAssertEqual(dockCaptions(windows, moving: 3),
                       ["Browser", "One draft", "1 · Two", "Moving · Two", "2 · Two"])
        XCTAssertEqual(dockCaptions([("Editor", ""), ("Editor", " ")], moving: 0),
                       ["Moving · Editor", "Editor"])
    }

    func testPictureIncludesSmallTargetsAndBothOuterEdges() {
        let screen = CGRect(x: -1280, y: 0, width: 1280, height: 800)
        let marker = CGRect(x: -605, y: 425, width: 1, height: 1)
        let cue = dockPictureBounds(anchor: marker, shapes: [], display: screen)
        XCTAssertTrue(cue.contains(marker.insetBy(dx: -150, dy: -35)))
        XCTAssertLessThan(cue.width * cue.height, screen.width * screen.height)
        let shapes = [CGRect(x: -1279, y: 25, width: 590, height: 431),
                      CGRect(x: -689, y: 25, width: 550, height: 431),
                      CGRect(x: -78, y: 673, width: 76, height: 54)]
        for count in 1...shapes.count {
            let visible = Array(shapes.prefix(count))
            let picture = dockPictureBounds(anchor: marker, shapes: visible, display: screen)
            XCTAssertTrue(screen.contains(picture))
            XCTAssertTrue(visible.allSatisfy { picture.contains($0) })
        }
    }

    func testCroppedPictureStartsBelowMenuAndEndsAboveDock() {
        let safe = CGRect(x: 0, y: 25, width: 1280, height: 707)
        let target = CGRect(x: 60, y: 65, width: 590, height: 431)
        let source = CGRect(x: 650, y: 65, width: 550, height: 431)
        let bounds = dockPictureBounds(anchor: target, shapes: [source], display: safe)
        XCTAssertEqual(bounds.minY, 25)
        XCTAssertTrue(bounds.contains(target.union(source)))
        let tall = dockPictureBounds(anchor: target, shapes: [source.insetBy(dx: 0, dy: -225)], display: safe)
        XCTAssertEqual(tall.maxY, safe.maxY)
    }

    func testCaptionCanEscapeAnIntersectionOfTwoRows() throws {
        let safe = CGRect(x: 0, y: 0, width: 500, height: 300)
        let pads = [CGRect(x: 200, y: 0, width: 60, height: 300),
                    CGRect(x: 0, y: 100, width: 500, height: 60)]
        let result = try XCTUnwrap(dockCaption(size: CGSize(width: 150, height: 36),
            near: CGPoint(x: 250, y: 145), inside: safe, avoiding: pads))
        XCTAssertEqual(result, CGRect(x: 265, y: 165, width: 150, height: 36))
    }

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
