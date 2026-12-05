import XCTest
@testable import RichDesktopCore

final class DockArrangementTests: XCTestCase {
    func testInterleavedWritesNeverOwnTheOtherField() {
        let start = CGRect(x: 10, y: 40, width: 400, height: 300)
        let actual = CGRect(x: 70, y: 80, width: 500, height: 350)
        let safe = CGRect(x: 0, y: 0, width: 1280, height: 800)
        let move = DockFrameWrite.move(actual.origin)
        let resize = DockFrameWrite.resize(CGSize(width: 502, height: 350))
        let moved = move.attributable(from: start, observed: actual, answered: true, tolerance: 1)
        let resized = resize.attributable(from: start, observed: actual, answered: true, tolerance: 1)
        XCTAssertEqual(actual.repairing(from: moved, to: start, inside: safe), CGRect(origin: start.origin, size: actual.size))
        XCTAssertEqual(actual.repairing(from: resized, to: start, inside: safe), CGRect(origin: actual.origin, size: start.size))
        XCTAssertEqual(resize.attributable(from: start, observed: actual, answered: false, tolerance: 1), start)
        XCTAssertEqual(move.attributable(from: start, observed: actual, answered: false, tolerance: 1), moved)
        XCTAssertEqual(DockFrameWrite.move(.zero).attributable(from: start, observed: actual, answered: true, tolerance: 1), start)
    }

    func testExternalMoveRetainsOnlyIntactSplitsAtTheirActualFrames() throws {
        let a = UUID(), b = UUID(), c = UUID(), d = UUID(), id = UUID()
        let left = DockTree.split(horizontal: false, share: 0.6, first: .window(a), second: .window(b))
        let right = DockTree.split(horizontal: false, share: 0.4, first: .window(c), second: .window(d))
        let group = DockLayout(frame: CGRect(x: 40, y: 60, width: 1011, height: 633),
                               tree: .split(horizontal: true, share: 0.5, first: left, second: right))
        var layout = DockArrangement(groups: [id: group])
        let before = layout.frames(scale: 2)
        layout.releaseChangedMember(b, scale: 2)
        XCTAssertTrue(layout.valid)
        XCTAssertNil(layout.group(of: a))
        XCTAssertNil(layout.group(of: b))
        XCTAssertEqual(layout.group(of: c), id)
        XCTAssertEqual(layout.frames(scale: 2), before.filter { $0.key == c || $0.key == d })
    }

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

    func testQueuedDrawAndQueuedReleaseCannotAuthorizePlacement() {
        var preview = DockPreview()
        XCTAssertFalse(preview.observe(visible: true, tick: 0, now: 1))
        XCTAssertFalse(preview.observe(visible: true, tick: 1, now: 3))
        XCTAssertFalse(preview.observe(visible: true, tick: 2, now: 4))
        XCTAssertFalse(preview.observe(visible: false, tick: 5, now: 5))
        XCTAssertFalse(preview.observe(visible: true, tick: 6, now: 6))
        XCTAssertTrue(preview.observe(visible: true, tick: 7, now: 9))
        XCTAssertFalse(preview.displayed(by: 8))
        XCTAssertTrue(preview.displayed(by: 9))
        preview = DockPreview()
        XCTAssertFalse(preview.displayed(by: 10))
    }

    func testBrokenFillReturnsOnlyUnclaimedSurvivorsToTheirLocalPlaces() throws {
        let a = UUID(), b = UUID(), c = UUID(), id = UUID()
        let local = CGRect(x: 90, y: 110, width: 900, height: 600)
        let tree = DockTree.split(horizontal: true, share: 0.5, first: .window(a),
                                   second: .split(horizontal: false, share: 0.6, first: .window(b), second: .window(c)))
        let full = DockLayout(frame: CGRect(x: 0, y: 51, width: 2560, height: 1300), tree: tree)
        let arrangement = DockArrangement(groups: [id: full], filledFrom: [id: local])
        let pair = try XCTUnwrap(arrangement.afterBrokenFill(id, keeping: [b,c], scale: 2))
        XCTAssertEqual(pair.group?.frame, CGRect(x: 540, y: 110, width: 450, height: 600))
        XCTAssertNil(pair.frames[a])
        let single = try XCTUnwrap(arrangement.afterBrokenFill(id, keeping: [a], scale: 2))
        XCTAssertNil(single.group)
        XCTAssertEqual(single.frames, [a: CGRect(x: 90, y: 110, width: 450, height: 600)])
        XCTAssertNil(arrangement.afterBrokenFill(id, keeping: [], scale: 2))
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
