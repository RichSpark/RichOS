import AppKit
import XCTest
@testable import RichFiles

final class DiskCleanupTests: XCTestCase {
    @MainActor
    func testWheelReturnsOneLevelPerGestureEvenWithMomentum() throws {
        let view = CleanupRingView(frame: NSRect(x: 0, y: 0, width: 640, height: 560))
        var levels = 0
        view.update(DiskCleanupRing(slices: [], raised: true, dark: true, selected: nil, resetZoom: UUID(),
            available: "17.8 GB", allocation: "", reduceMotion: true, onSelect: { _ in }, onOpen: { _ in },
            onUp: { levels += 1 }, onPreview: { _ in }, onReview: { _ in }, onZoom: { _, _ in }, canGoUp: true))

        var clock: UInt64 = 1_000_000_000
        func send(_ delta: Int32, phase: CGScrollPhase? = nil, momentum: Int64 = 0) throws {
            let event = try XCTUnwrap(CGEvent(scrollWheelEvent2Source: nil, units: .pixel,
                                               wheelCount: 1, wheel1: delta, wheel2: 0, wheel3: 0))
            clock += 16_000_000
            event.timestamp = clock
            event.flags = [.maskControl]
            event.setIntegerValueField(.scrollWheelEventIsContinuous, value: 1)
            event.setIntegerValueField(.scrollWheelEventScrollPhase, value: Int64(phase?.rawValue ?? 0))
            event.setIntegerValueField(.scrollWheelEventMomentumPhase, value: momentum)
            view.scrollWheel(with: try XCTUnwrap(NSEvent(cgEvent: event)))
        }

        try send(20, phase: .began)
        try send(0, phase: .ended)
        try send(-30, phase: .began)
        for _ in 0..<20 { try send(-30, phase: .changed) }
        try send(0, phase: .ended)
        XCTAssertEqual(levels, 0, "A long zoom-out must stop at full view")

        try send(-1, phase: .began)
        try send(-100, phase: .changed)
        try send(-100, phase: .changed)
        XCTAssertEqual(levels, 0, "A couple of accelerated events must not change folders")
        for _ in 0..<10 { try send(-40, phase: .changed) }
        try send(0, phase: .ended)
        for _ in 0..<12 { try send(-40, momentum: 2) }
        XCTAssertEqual(levels, 1)

        try send(-60, phase: .began)
        for _ in 0..<5 { try send(-60, phase: .changed) }
        XCTAssertEqual(levels, 1, "Allow the new folder to settle")
        clock += 1_000_000_000
        try send(-60, phase: .began)
        for _ in 0..<4 { try send(-60, phase: .changed) }
        XCTAssertEqual(levels, 2)
    }

    func testClearedRingShowsObservedAndUnaccountedPartsSideBySide() {
        let change = CleanupSpaceChange(before: 17_800_000_000, after: 25_900_000_000,
                                        deletedAllocated: 9_400_000_000)
        let result = CleanupRingSlice.deletionResult(change)
        XCTAssertEqual(result.map(\.disposition), [.released, .unaccounted])
        XCTAssertEqual(result.map(\.bytes), [8_100_000_000, 1_300_000_000])

        let unchanged = CleanupSpaceChange(before: 17_800_000_000, after: 17_800_000_000,
                                           deletedAllocated: 9_400_000_000)
        XCTAssertEqual(CleanupRingSlice.deletionResult(unchanged).map(\.disposition), [.unaccounted])
        XCTAssertFalse(unchanged.canCountUp)

        let otherActivity = CleanupSpaceChange(before: 17_800_000_000, after: 28_800_000_000,
                                               deletedAllocated: 9_400_000_000)
        XCTAssertEqual(CleanupRingSlice.deletionResult(otherActivity).map(\.bytes), [9_400_000_000])
        XCTAssertEqual(otherActivity.observed, 11_000_000_000)
    }

    func testCapacityLabelUsesInterpolatedBytes() {
        let change = CleanupSpaceChange(before: 17_800_000_000, after: 25_900_000_000,
                                        deletedAllocated: 9_400_000_000)
        var label = CleanupCapacityLabel(bytes: Double(change.before))
        XCTAssertTrue(change.canCountUp)
        XCTAssertEqual(label.displayedBytes, change.before)
        label.animatableData = (Double(change.before) + Double(change.after)) / 2
        XCTAssertEqual(label.displayedBytes, 21_850_000_000)
        label.animatableData = Double(change.after)
        XCTAssertEqual(label.displayedBytes, change.after)
    }
}
