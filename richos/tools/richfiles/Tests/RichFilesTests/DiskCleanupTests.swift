import AppKit
import XCTest
@testable import RichFiles

final class DiskCleanupTests: XCTestCase {
    @MainActor
    private final class Wheel {
        let view = CleanupRingView(frame: NSRect(x: 0, y: 0, width: 640, height: 560))
        var levels = 0
        var level: CleanupZoomLevel = .overview
        var clock: UInt64 = 1_000_000_000

        init() {
            view.update(DiskCleanupRing(slices: [], raised: true, dark: true, selected: nil, resetZoom: UUID(),
                available: "", allocation: "", reduceMotion: true, onSelect: { _ in }, onOpen: { _ in },
                onUp: { [weak self] in self?.levels += 1 }, onPreview: { _ in }, onReview: { _ in },
                onZoom: { [weak self] _, level in self?.level = level }, canGoUp: true))
        }

        func pixels(_ delta: Int32, _ phase: CGScrollPhase? = nil, momentum: Int64 = 0, control: Bool = false) throws {
            let event = try XCTUnwrap(CGEvent(scrollWheelEvent2Source: nil, units: .pixel,
                                               wheelCount: 1, wheel1: delta, wheel2: 0, wheel3: 0))
            clock += 16_000_000
            event.timestamp = clock
            event.flags = control ? [.maskControl] : []
            event.setIntegerValueField(.scrollWheelEventIsContinuous, value: 1)
            event.setIntegerValueField(.scrollWheelEventScrollPhase, value: Int64(phase?.rawValue ?? 0))
            event.setIntegerValueField(.scrollWheelEventMomentumPhase, value: momentum)
            view.scrollWheel(with: try XCTUnwrap(NSEvent(cgEvent: event)))
        }
    }

    @MainActor
    func testWheelReturnsOneLevelPerGestureEvenWithMomentum() throws {
        let wheel = Wheel()
        try wheel.pixels(20, .began, control: true)
        try wheel.pixels(0, .ended)
        try wheel.pixels(-30, .began)
        for _ in 0..<20 { try wheel.pixels(-30, .changed) }
        try wheel.pixels(0, .ended)
        XCTAssertEqual(wheel.levels, 0, "A long zoom-out must stop at full view")

        try wheel.pixels(-1, .began)
        try wheel.pixels(-100, .changed)
        try wheel.pixels(-100, .changed)
        XCTAssertEqual(wheel.levels, 0, "A couple of accelerated events must not change folders")
        for _ in 0..<10 { try wheel.pixels(-40, .changed) }
        try wheel.pixels(0, .ended)
        for _ in 0..<12 { try wheel.pixels(-40, momentum: 2) }
        XCTAssertEqual(wheel.levels, 1)

        try wheel.pixels(-60, .began)
        for _ in 0..<5 { try wheel.pixels(-60, .changed) }
        XCTAssertEqual(wheel.levels, 1, "Allow the new folder to settle")
        wheel.clock += 1_000_000_000
        try wheel.pixels(-60, .began)
        for _ in 0..<4 { try wheel.pixels(-60, .changed) }
        XCTAssertEqual(wheel.levels, 2)
    }

    @MainActor
    func testFullViewReturnsOverEmptySpaceAfterFractionalZoom() throws {
        let wheel = Wheel()
        // A single precise pixel must still be able to leave full view.
        try wheel.pixels(1, .began, control: true)
        XCTAssertEqual(wheel.level, .detail)
        try wheel.pixels(51, .changed, control: true)
        XCTAssertEqual(wheel.level, .maximum)
        try wheel.pixels(0, .ended)
        // From 2.7 this would leave 1.0053, visually indistinguishable from full view.
        try wheel.pixels(-52, .began)
        XCTAssertEqual(wheel.level, .overview)
        try wheel.pixels(0, .ended)
        XCTAssertEqual(wheel.levels, 0)
        try wheel.pixels(-60, .began)
        for _ in 0..<4 { try wheel.pixels(-60, .changed) }
        XCTAssertEqual(wheel.levels, 1, "The next gesture must work anywhere in the full chart")
    }

    @MainActor
    func testSlowFractionalWheelNotchesCanReturnWithoutAcceleration() throws {
        let wheel = Wheel()
        for notch in 1...4 {
            let event = try XCTUnwrap(CGEvent(scrollWheelEvent2Source: nil, units: .line,
                                               wheelCount: 1, wheel1: -1, wheel2: 0, wheel3: 0))
            event.timestamp = UInt64(notch) * 800_000_000
            event.flags = []
            event.setDoubleValueField(.scrollWheelEventFixedPtDeltaAxis1, value: -0.1)
            let input = try XCTUnwrap(NSEvent(cgEvent: event))
            XCTAssertFalse(input.hasPreciseScrollingDeltas)
            XCTAssertEqual(input.scrollingDeltaY, -0.1, accuracy: 0.001)
            wheel.view.scrollWheel(with: input)
            XCTAssertEqual(wheel.levels, notch == 4 ? 1 : 0)
        }
    }

    @MainActor
    func testHubFadesBeforeAChartEdgeCanCutOffCapacityDigits() {
        let bounds = CGRect(x: 0, y: 0, width: 600, height: 480)
        func opacity(_ x: CGFloat, _ y: CGFloat) -> CGFloat {
            CleanupRingView.hubLabelOpacity(in: bounds, center: CGPoint(x: x, y: y), width: 220)
        }
        XCTAssertEqual(opacity(300, 240), 1)
        XCTAssertEqual(opacity(122, 240), 0.5)
        XCTAssertEqual(opacity(110, 240), 0)
        XCTAssertEqual(opacity(500, 240), 0)
        XCTAssertEqual(opacity(300, 30), 0)
        XCTAssertEqual(opacity(300, 450), 0)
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
