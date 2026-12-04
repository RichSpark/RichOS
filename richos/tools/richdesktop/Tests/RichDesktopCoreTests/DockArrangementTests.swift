import XCTest
@testable import RichDesktopCore

final class DockArrangementTests: XCTestCase {
    func testRepairPreservesLaterMovesAndResizesIndependently() {
        let safe = CGRect(x: 0, y: 25, width: 1280, height: 700)
        let original = CGRect(x: 70, y: 80, width: 550, height: 380)
        let applied = CGRect(x: 350, y: 160, width: 620, height: 490)
        XCTAssertEqual(applied.repairing(from: applied, to: original, inside: safe), original)
        let moved = applied.offsetBy(dx: 35, dy: 24)
        XCTAssertEqual(moved.repairing(from: applied, to: original, inside: safe),
                       CGRect(origin: moved.origin, size: original.size))
        let resized = CGRect(origin: applied.origin, size: CGSize(width: 600, height: 470))
        XCTAssertEqual(resized.repairing(from: applied, to: original, inside: safe),
                       CGRect(origin: original.origin, size: resized.size))
        let changed = CGRect(origin: moved.origin, size: resized.size)
        XCTAssertNil(changed.repairing(from: applied, to: original, inside: safe))
        XCTAssertNil(applied.repairing(from: applied, to: original.offsetBy(dx: 1500, dy: 0), inside: safe))
    }

    func testIndividualPixelToleranceCannotBreakASharedEdge() throws {
        let a = UUID(), b = UUID()
        let pair = DockLayout(frame: CGRect(x: 40, y: 50, width: 800, height: 400),
                              tree: .split(horizontal: true, share: 0.5, first: .window(a), second: .window(b)))
        var frames = try XCTUnwrap(pair.plan(scale: 2)?.frames)
        XCTAssertTrue(pair.matches(frames, scale: 2))
        frames[b]?.origin.x += 0.5
        XCTAssertFalse(pair.matches(frames, scale: 2))
        frames[a]?.origin.x += 0.5
        XCTAssertTrue(pair.matches(frames, scale: 2))
        frames[b]?.origin.x -= 1
        XCTAssertFalse(pair.matches(frames, scale: 2))
        frames[b] = nil
        XCTAssertFalse(pair.matches(frames, scale: 2))
    }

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

    func testBackToSizeRetiresOnlyThisFillAndItsAdjustments() throws {
        let a = UUID(), b = UUID(), group = UUID(), other = UUID()
        let normal = DockLayout(frame: CGRect(x: 50, y: 60, width: 850, height: 480),
                                tree: .split(horizontal: true, share: 0.5, first: .window(a), second: .window(b)))
        let local = DockArrangement(groups: [group: normal])
        var filled = local
        filled.filledFrom[group] = normal.frame
        filled.groups[group]?.frame = CGRect(x: 0, y: 25, width: 1280, height: 700)
        var changed = filled
        changed.groups[group] = try XCTUnwrap(filled.groups[group]?.dividing([], at: CGPoint(x: 750, y: 0)))
        func entry(_ name: String, _ before: DockArrangement, _ after: DockArrangement) -> DockChange {
            DockChange(name: name, before: before, after: after, original: [:], result: [:])
        }
        var history = DockHistory()
        let join = entry("Join", DockArrangement(), local)
        let otherEdit = entry("Move", DockArrangement(), DockArrangement(groups: [other: normal]))
        history.record(join)
        history.record(entry("Fill", local, filled))
        history.record(otherEdit)
        history.record(entry("Divide", filled, changed))
        history.record(entry("Restore", changed, changed.resting()), returningFromFill: group)
        XCTAssertEqual(history.last, otherEdit)
        history.consume(join)
        XCTAssertEqual(history.last, otherEdit)
        history.consume(otherEdit)
        XCTAssertEqual(history.last, join)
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
