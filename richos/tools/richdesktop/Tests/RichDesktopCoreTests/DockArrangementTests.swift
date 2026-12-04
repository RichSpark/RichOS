import XCTest
@testable import RichDesktopCore

final class DockArrangementTests: XCTestCase {
    func testReleaseRequiresPresentedCurrentDestination() {
        var preview = DockPreview<String>()
        preview.select("below")
        let first = preview.revision
        XCTAssertNil(preview.release(over: "below"))
        preview.didPresent(first)
        XCTAssertEqual(preview.release(over: "below"), "below")
        XCTAssertNil(preview.release(over: "across"))
        preview.select("across")
        XCTAssertNil(preview.release(over: "across"))
        preview.select(nil)
        preview.select("below")
        preview.didPresent(first)
        XCTAssertNil(preview.release(over: "below"))
        preview.didPresent(preview.revision)
        XCTAssertEqual(preview.release(over: "below"), "below")
    }

    func testUndoOnlyOwnsItsPairAndRejectsNewerMemberMove() throws {
        let a = UUID(), b = UUID(), c = UUID(), d = UUID(), pair = UUID(), other = UUID()
        let rect = CGRect(x: 30, y: 40, width: 900, height: 500)
        let joined = DockArrangement(groups: [pair: DockLayout(frame: rect, tree:
            .split(horizontal: true, share: 0.5, first: .window(a), second: .window(b)))])
        let change = DockChange(name: "Dock", before: DockArrangement(), after: joined,
                                original: [a: rect, b: rect], result: joined.frames(scale: 2))
        var current = joined
        current.groups[other] = DockLayout(frame: rect, tree:
            .split(horizontal: false, share: 0.5, first: .window(c), second: .window(d)))
        var frames = current.frames(scale: 2)
        let restored = try XCTUnwrap(change.reversed(in: current, frames: frames, tolerance: 0.5))
        XCTAssertNil(restored.groups[pair])
        XCTAssertEqual(restored.groups[other], current.groups[other])
        frames[a]?.origin.x += 2
        XCTAssertNil(change.reversed(in: current, frames: frames, tolerance: 0.5))
        frames[a] = nil
        XCTAssertNil(change.reversed(in: current, frames: frames, tolerance: 0.5))
    }
}
