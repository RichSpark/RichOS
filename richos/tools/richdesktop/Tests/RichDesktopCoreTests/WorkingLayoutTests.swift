import XCTest
@testable import RichDesktopCore

final class WorkingLayoutTests: XCTestCase {
    let a = UUID(), b = UUID(), c = UUID(), group = UUID()
    let wide = CGRect(x: -1600, y: 25, width: 1600, height: 1000)
    let small = CGRect(x: 10, y: 30, width: 900, height: 600)

    func sample() throws -> WorkingLayout {
        let tree = DockTree.split(horizontal: true, share: 0.4, first: .window(a),
                                   second: .split(horizontal: false, share: 0.6, first: .window(b), second: .window(c)))
        let links = DockArrangement(groups: [group: DockLayout(frame: wide, tree: tree)],
                                    filledFrom: [group: wide.insetBy(dx: 200, dy: 100)])
        let stack = [c, a, b].map { WindowPlacement(windowID: $0, frame: links.frames(scale: 2)[$0]!) }
        return try XCTUnwrap(WorkingLayout.capture(stack, primary: b, links: links, area: wide, scale: 2))
    }

    func testReturnBoundsStackKeyAndIndependentPruning() throws {
        let saved = try sample()
        XCTAssertEqual(saved.layout.arrangement.groups[group]?.frame, wide.insetBy(dx: 200, dy: 100))
        XCTAssertEqual(saved.placements.map(\.windowID), [c, a, b])
        XCTAssertEqual(saved.layout.primary, b)
        let pair = try XCTUnwrap(saved.fit([a, c], in: small, scale: 1, limits: [:], zoom: true))
        XCTAssertEqual(pair.layout.primary, c)
        XCTAssertEqual(pair.layout.arrangement.groups[group]?.tree.members, [a, c])
        XCTAssertEqual(pair.placements[1].frame.maxX, pair.placements[0].frame.minX)
        XCTAssertEqual(saved.layout.arrangement.groups[group]?.tree.members, [a, b, c])
        XCTAssertEqual(saved.fit([a, b, c], in: wide, scale: 2, limits: [:], zoom: false), saved)
    }

    func testClampBecomesTheLiveDividerOnlyForThisVisit() throws {
        let saved = try sample()
        let visit = try XCTUnwrap(saved.fit([a, b, c], in: small, scale: 2,
                                            limits: [a: CGSize(width: 475, height: 200)], zoom: false))
        let frames = visit.layout.arrangement.frames(scale: 2)
        XCTAssertEqual(frames[a]?.width, 475)
        for item in visit.placements { XCTAssertEqual(frames[item.windowID], item.frame) }
        XCTAssertEqual(saved.layout.arrangement.frames(scale: 2)[a]?.width, 480)
    }

    func testIndependentReferencesFitWithoutInventingLinks() throws {
        let stack = [a, b, c].map { WindowPlacement(windowID: $0, frame: small) }
        let saved = try XCTUnwrap(WorkingLayout.capture(stack, primary: b, links: .init(), area: small, scale: 1))
        let fitted = try XCTUnwrap(saved.fit([a, b, c], in: small, scale: 1, limits: [:], zoom: true))
        XCTAssertTrue(fitted.layout.arrangement.groups.isEmpty)
        XCTAssertFalse(fitted.overlaps)
        for x in fitted.placements {
            XCTAssertTrue(small.contains(x.frame))
            for y in fitted.placements where x.windowID != y.windowID {
                XCTAssertTrue(x.frame.intersection(y.frame).isEmpty)
            }
        }
    }

    func testImpossibleSizesPreservePrimaryAndReportPreviewOnly() throws {
        let limits = [a: CGSize(width: 700, height: 520), b: CGSize(width: 650, height: 500),
                      c: CGSize(width: 1000, height: 900)]
        let visit = try XCTUnwrap(sample().fit([a, b, c], in: small, scale: 1, limits: limits, zoom: true))
        XCTAssertEqual(visit.previewOnly, [c])
        XCTAssertTrue(visit.overlaps)
        XCTAssertEqual(visit.layout.primary, b)
        XCTAssertTrue(visit.layout.arrangement.groups.isEmpty)
        let key = try XCTUnwrap(visit.placements.first { $0.windowID == b })
        XCTAssertGreaterThanOrEqual(key.frame.width, 650)
        XCTAssertTrue(small.contains(key.frame))
    }
}
