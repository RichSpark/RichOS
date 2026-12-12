import AppKit
import ApplicationServices
import XCTest
@testable import RichDesktopApp

final class DesktopResizeDragTests: XCTestCase {
    private let window = CGRect(x: 290, y: 145, width: 930, height: 580)
    private let display = CGRect(x: 0, y: 25, width: 1680, height: 960)

    func testFrontResizeBorderWinsOverBackgroundContent() {
        let front = WindowOrderEntry(number: 1, process: 10, frame: window)
        let back = WindowOrderEntry(number: 2, process: 20, frame: CGRect(x: 600, y: 100, width: 900, height: 700))
        let stack = [front, back]
        XCTAssertEqual(DesktopResizeDrag.window(at: CGPoint(x: window.maxX + 3, y: window.midY), in: stack), front)
        XCTAssertEqual(DesktopResizeDrag.window(at: CGPoint(x: window.maxX + 6, y: window.midY), in: stack), front)
        XCTAssertEqual(DesktopResizeDrag.window(at: CGPoint(x: window.maxX + 13, y: window.midY), in: stack), back)
    }

    func testAnExposedBackgroundEdgeOutsideTheFrontBandKeepsItsWindow() {
        let front = WindowOrderEntry(number: 1, process: 10, frame: window)
        let back = WindowOrderEntry(number: 2, process: 20,
                                    frame: CGRect(x: window.minX - 10, y: 74, width: 800, height: 710))
        let point = CGPoint(x: back.frame.minX + 3, y: window.midY)
        XCTAssertEqual(DesktopResizeDrag.window(at: point, in: [front, back]), back)
        XCTAssertEqual(DesktopResizeDrag.window(at: point, in: [back, front]), back)
    }

    func testExposedBackgroundEdgeTakesPrecedenceOverOutsideBand() {
        let front = WindowOrderEntry(number: 1, process: 10, frame: window)
        let back = WindowOrderEntry(number: 2, process: 20,
                                    frame: CGRect(x: window.minX - 10, y: 74, width: 800, height: 710))
        let point = CGPoint(x: window.minX - 5, y: window.midY)
        XCTAssertEqual(DesktopResizeDrag.window(at: point, in: [front, back]), back)
    }

    func testExposedMailEdgeWinsOverChromeOutsideHitArea() {
        let mail = WindowOrderEntry(number: 1, process: 20, frame: window)
        let chrome = WindowOrderEntry(number: 2, process: 10,
                                      frame: CGRect(x: 210, y: 100, width: window.maxX - 220, height: 700))
        for inset in [CGFloat(1), 4, 8] {
            let point = CGPoint(x: window.maxX - inset, y: window.midY)
            XCTAssertEqual(DesktopResizeDrag.window(at: point, in: [chrome, mail]), mail)
        }
        let chromeEdge = CGPoint(x: chrome.frame.maxX - 1, y: window.midY)
        XCTAssertEqual(DesktopResizeDrag.window(at: chromeEdge, in: [chrome, mail]), chrome)
    }

    func testAdjacentWindowsKeepTheirOwnResizeEdges() {
        let left = WindowOrderEntry(number: 1, process: 10, frame: window)
        let right = WindowOrderEntry(number: 2, process: 20,
                                     frame: CGRect(x: window.maxX, y: window.minY, width: 420, height: window.height))
        let stack = [left, right]
        XCTAssertEqual(DesktopResizeDrag.window(at: CGPoint(x: window.maxX - 2, y: window.midY), in: stack), left)
        XCTAssertEqual(DesktopResizeDrag.window(at: CGPoint(x: window.maxX + 2, y: window.midY), in: stack), right)
    }

    func testSharedEdgeCanBeGrabbedAcrossTheFullGap() {
        let left = WindowOrderEntry(number: 1, process: 10, frame: window)
        let right = WindowOrderEntry(number: 2, process: 20,
                                     frame: CGRect(x: window.maxX + 8, y: window.minY, width: 420, height: window.height))
        let backdrop = WindowOrderEntry(number: 3, process: 30, frame: display)
        for offset in 0...8 {
            let point = CGPoint(x: window.maxX + CGFloat(offset), y: window.midY)
            let grab = ConnectedWindowLine.grab(at: point, in: [left, right, backdrop], on: display) { $0 != backdrop }
            XCTAssertEqual(grab?.row, offset <= 4 ? left : right)
            XCTAssertEqual(grab?.edge, offset <= 4 ? .right : .left)
            XCTAssertNil(ConnectedWindowLine.grab(at: point, in: [backdrop, left, right], on: display) { $0 != backdrop })
            XCTAssertNil(ConnectedWindowLine.grab(at: point, in: [left, right, backdrop], on: display) { $0 == left })
        }
    }

    func testHorizontalSharedEdgeUsesOneAxisEvenNearTheCorner() {
        let upper = WindowOrderEntry(number: 1, process: 10, frame: window)
        let lower = WindowOrderEntry(number: 2, process: 20,
                                     frame: CGRect(x: window.minX, y: window.maxY + 8, width: window.width, height: 250))
        let point = CGPoint(x: window.minX + 2, y: window.maxY + 2)
        let grab = ConnectedWindowLine.grab(at: point, in: [upper, lower], on: display) { _ in true }
        XCTAssertEqual(grab?.edge, .bottom)
        var drag = DesktopResizeDrag(frame: window, at: point, sharedEdge: grab?.edge)
        XCTAssertEqual(drag.frame(from: window, by: CGPoint(x: 20, y: -30), inside: display),
                       CGRect(x: window.minX, y: window.minY, width: window.width, height: window.height - 30))
    }

    func testSideDragsPreserveHeightAndOppositeEdge() {
        var right = DesktopResizeDrag(frame: window, at: CGPoint(x: window.maxX + 2, y: window.midY))
        XCTAssertEqual(right.frame(from: window, by: CGPoint(x: -120, y: 36), inside: display),
                       CGRect(x: 290, y: 145, width: 810, height: 580))
        var left = DesktopResizeDrag(frame: window, at: CGPoint(x: window.minX + 2, y: window.midY))
        XCTAssertEqual(left.frame(from: window, by: CGPoint(x: 120, y: -36), inside: display),
                       CGRect(x: 410, y: 145, width: 810, height: 580))
    }

    func testTopEdgePreservesWidthAndBottomEdge() {
        var top = DesktopResizeDrag(frame: window, at: CGPoint(x: window.midX, y: window.minY))
        XCTAssertEqual(top.frame(from: window, by: CGPoint(x: 40, y: 100), inside: display),
                       CGRect(x: 290, y: 245, width: 930, height: 480))
    }

    func testInteriorLocksToInitialDragDirection() {
        var drag = DesktopResizeDrag(frame: window, at: CGPoint(x: window.maxX - 100, y: window.midY))
        _ = drag.frame(from: window, by: CGPoint(x: -10, y: 2), inside: display)
        XCTAssertEqual(drag.frame(from: window, by: CGPoint(x: -65, y: 110), inside: display),
                       CGRect(x: 290, y: 145, width: 865, height: 580))
    }

    func testCornerStillChangesBothAxes() {
        var drag = DesktopResizeDrag(frame: window, at: CGPoint(x: window.maxX - 2, y: window.maxY - 2))
        XCTAssertEqual(drag.frame(from: window, by: CGPoint(x: -800, y: -78), inside: display),
                       CGRect(x: 290, y: 145, width: 130, height: 502))
    }

    func testRightEdgeSnapsToAnOverlappingCurrentNeighbor() {
        let source = WindowOrderEntry(number: 1, process: 10, frame: window)
        let neighbor = WindowOrderEntry(number: 2, process: 20,
                                        frame: CGRect(x: 1280, y: 280, width: 300, height: 420))
        let lower = WindowOrderEntry(number: 3, process: 30,
                                     frame: CGRect(x: 1300, y: 730, width: 300, height: 200))
        var drag = DesktopResizeDrag(frame: window, at: CGPoint(x: window.maxX - 2, y: window.midY))
        let proposed = drag.frame(from: window, by: CGPoint(x: 54, y: 40), inside: display)
        let stack = [source, lower, neighbor]
        XCTAssertEqual(drag.aligned(proposed, of: source, beside: stack, inside: display, isCurrent: { _ in true }),
                       CGRect(x: 290, y: 145, width: 990, height: 580))
        XCTAssertEqual(drag.aligned(proposed, of: source, beside: stack, inside: display, isCurrent: { $0 != neighbor }),
                       proposed)
        let pastEdge = drag.frame(from: window, by: CGPoint(x: 80, y: 0), inside: display)
        XCTAssertEqual(drag.aligned(pastEdge, of: source, beside: stack, inside: display, isCurrent: { _ in true }),
                       pastEdge)
    }

    func testSnapHasTenPointEntryAndFourteenPointExit() {
        let source = WindowOrderEntry(number: 1, process: 10, frame: window)
        let neighbor = WindowOrderEntry(number: 2, process: 20,
                                        frame: CGRect(x: 1280, y: 280, width: 300, height: 420))
        let stack = [source, neighbor]
        var drag = DesktopResizeDrag(frame: window, at: CGPoint(x: window.maxX, y: window.midY))
        for (offset, expected) in [(CGFloat(49), 1269.0), (50, 1280), (74, 1280), (75, 1295)] {
            let proposed = drag.frame(from: window, by: CGPoint(x: offset, y: 0), inside: display)
            XCTAssertEqual(drag.aligned(proposed, of: source, beside: stack, inside: display, isCurrent: { _ in true }).maxX,
                           expected)
        }
    }

    func testMovedWindowSnapsOnBothAxesAndLetsGo() {
        let peer = WindowOrderEntry(number: 2, process: 20, frame: CGRect(x: 500, y: 250, width: 240, height: 180))
        let start = CGRect(x: 744, y: 255, width: 200, height: 160)
        var magnet = WindowMagnet()
        let placed = magnet.moving(start, beside: [peer], inside: display, screen: display)
        XCTAssertEqual(placed.origin, CGPoint(x: 740, y: 250))
        XCTAssertEqual(magnet.snaps.map(\.kind), [.flush, .line])
        let free = start.offsetBy(dx: 11, dy: 30)
        XCTAssertEqual(magnet.moving(free, beside: [peer], inside: display, screen: display), free)
    }

    func testExistingSnapHoldsAgainstANearerTargetUntilPulledPastFourteenPoints() {
        let peer = WindowOrderEntry(number: 2, process: 20, frame: CGRect(x: 600, y: 37, width: 400, height: 400))
        var magnet = WindowMagnet()
        for (rawTop, expectedTop) in [(27.0, 25.0), (33.0, 25.0), (39.0, 25.0), (40.0, 37.0)] {
            let raw = CGRect(x: 180, y: rawTop, width: 420, height: 500)
            XCTAssertEqual(magnet.moving(raw, beside: [peer], inside: display, screen: display).minY, expectedTop)
        }
    }

    func testNearPeerCanSupplyAMatchingHeight() {
        let peer = WindowOrderEntry(number: 2, process: 20, frame: CGRect(x: 500, y: 200, width: 200, height: 180))
        let frame = CGRect(x: 750, y: 220, width: 200, height: 184)
        var magnet = WindowMagnet()
        let matched = magnet.resizing(frame, edges: [.bottom], beside: [peer], inside: display, screen: display) { _, _ in true }
        XCTAssertEqual(matched.height, 180)
        XCTAssertEqual(magnet.snaps.first?.kind, .size)
        XCTAssertEqual(magnet.snaps.first?.guides(in: matched).count, 2)
    }

    func testConnectedLineFollowsAcrossBothLowerWindowsAndStopsAtTheFirstMinimum() {
        let mail = WindowOrderEntry(number: 1, process: 10, frame: CGRect(x: 20, y: 60, width: 820, height: 230))
        let calendar = WindowOrderEntry(number: 2, process: 20, frame: CGRect(x: 20, y: 298, width: 410, height: 260))
        let photos = WindowOrderEntry(number: 3, process: 30, frame: CGRect(x: 438, y: 298, width: 402, height: 260))
        let line = ConnectedWindowLine(source: calendar, edge: .top, peers: [photos, mail], tolerance: 0)
        XCTAssertEqual(line.members.map(\.row.number), [calendar.number, mail.number, photos.number])
        let (delta, stopped) = line.limit(70) { number in
            CGSize(width: 96, height: number == calendar.number ? 240 : 96)
        }
        XCTAssertEqual(delta, 20)
        XCTAssertEqual(stopped?.row, calendar)
        let after = line.members.map { $0.edge.resize($0.row.frame, by: delta) }
        XCTAssertEqual(after[0].minY - after[1].maxY, 8)
        XCTAssertEqual(after[2].minY, after[0].minY)
        XCTAssertEqual(after[0].maxY, calendar.frame.maxY)
    }

    func testNativeMinimumAtOrBelowIconFloorCanStillTriggerCompaction() {
        let window = WindowOrderEntry(number: 1, process: 10, frame: CGRect(x: 100, y: 100, width: 300, height: 240))
        let right = ConnectedWindowLine(source: window, edge: .right, peers: [], tolerance: 0)
        let bottom = ConnectedWindowLine(source: window, edge: .bottom, peers: [], tolerance: 0)
        let plan = WindowEdgeResizePlan(source: window, lines: [right, bottom])
        let minimums = [window.number: CGSize(width: 101, height: 96)]
        let holding = plan.frames(toward: CGRect(x: 100, y: 100, width: 90, height: 86),
                                  minimums: minimums, canCompact: true, compact: [])
        XCTAssertTrue(holding.wantsCompact.isEmpty)
        XCTAssertEqual(holding.frames[window.number]?.size, CGSize(width: 101, height: 96))

        let deepWidth = plan.frames(toward: CGRect(x: 100, y: 100, width: 30, height: 96),
                                    minimums: minimums, canCompact: true, compact: [])
        XCTAssertEqual(deepWidth.wantsCompact, [window.number])
        XCTAssertEqual(deepWidth.frames[window.number]?.size, CGSize(width: 96, height: 96))

        let deepHeight = plan.frames(toward: CGRect(x: 100, y: 100, width: 101, height: 20),
                                     minimums: minimums, canCompact: true, compact: [])
        XCTAssertEqual(deepHeight.wantsCompact, [window.number])
        XCTAssertEqual(deepHeight.frames[window.number]?.size, CGSize(width: 101, height: 96))
    }

    func testIconFloorKeepsOppositeEdgeWhileClampingDisplaySize() {
        let frame = CGRect(x: 450, y: 380, width: 30, height: 20)
        let icon = WindowEdgeResizePlan.iconFrame(frame, along: [.left, .top])
        XCTAssertEqual(icon, CGRect(x: 384, y: 304, width: 96, height: 96))
        XCTAssertEqual(WindowEdgeResizePlan.iconFrame(frame, along: [.right, .bottom]),
                       CGRect(x: 450, y: 380, width: 96, height: 96))
    }

    @MainActor
    func testCompactGeometryUsesNearestDisplayEdgeAndKeepsTileWhole() {
        let left = CGRect(x: 0, y: 0, width: 1920, height: 1080)
        let right = CGRect(x: 2000, y: 75, width: 800, height: 600)
        XCTAssertEqual(DesktopGestures.displayIndex(for: CGPoint(x: 1924, y: 360), in: [left, right]), 0)
        XCTAssertEqual(DesktopGestures.displayIndex(for: CGPoint(x: 1999, y: 360), in: [left, right]), 1)
        XCTAssertEqual(DesktopGestures.displayIndex(for: CGPoint(x: 1960, y: 360), in: [left, right], keeping: 1), 1)
        XCTAssertEqual(DesktopGestures.tileFrame(CGRect(x: 1919, y: 1065, width: 4, height: 5), in: left).size,
                       CGSize(width: 96, height: 96))
        let clamped = DesktopGestures.tileFrame(CGRect(x: 1900, y: 640, width: 175, height: 150), in: right)
        XCTAssertTrue(right.contains(clamped))
        XCTAssertEqual(clamped.size, CGSize(width: 175, height: 150))
    }

    func testTopEdgeSnapsToWindowAboveWithBottomAnchored() {
        let source = WindowOrderEntry(number: 1, process: 10, frame: window)
        let above = WindowOrderEntry(number: 2, process: 20,
                                     frame: CGRect(x: 400, y: 40, width: 360, height: 70))
        var drag = DesktopResizeDrag(frame: window, at: CGPoint(x: window.midX, y: window.minY + 2))
        let proposed = drag.frame(from: window, by: CGPoint(x: 70, y: -29), inside: display)
        XCTAssertEqual(drag.aligned(proposed, of: source, beside: [source, above], inside: display, isCurrent: { _ in true }),
                       CGRect(x: 290, y: 110, width: 930, height: 615))
    }
}

final class RestoredDesktopWindowsTests: XCTestCase {
    func testOnlyACompleteMatchingParkedStackCanSkipDiscovery() throws {
        // XCTest need not be registered as an application with LaunchServices.
        final class Owner: NSRunningApplication, @unchecked Sendable {
            override var launchDate: Date? { Date(timeIntervalSince1970: 123) }
            override var isTerminated: Bool { false }
            override var isHidden: Bool { false }
        }
        let app = Owner()
        let owner = getpid()
        let launch = try XCTUnwrap(app.windowLaunchDate)
        func window(_ number: CGWindowID) -> NativeWindow {
            NativeWindow(identity: WindowIdentity(process: owner, launched: launch, number: number),
                         application: app, element: AXUIElementCreateApplication(owner),
                         title: "", document: nil, frame: CGRect(x: 120, y: 120, width: 900, height: 610))
        }
        let a = window(4), b = window(8)
        let left = CGRect(x: -899, y: 943, width: 900, height: 610)
        let right = CGRect(x: 1919, y: 943, width: 900, height: 610)
        let first = WindowOrderEntry(number: 8, process: owner, frame: right)
        let second = WindowOrderEntry(number: 4, process: owner, frame: left)
        func match(_ rows: [WindowOrderEntry]) -> [NativeWindow]? {
            WindowAccessibility.parkedStack(rows, windows: [a, b], frames: [a.identity: left, b.identity: right])
        }
        let ordered = try XCTUnwrap(match([first, second]))
        XCTAssertEqual(ordered.map(\.identity), [b.identity, a.identity])
        XCTAssertEqual(ordered.map(\.frame), [right, left])
        XCTAssertNotEqual(ordered[0].frame, b.frame)
        XCTAssertNil(match([first]))
        XCTAssertNil(match([first, first]))
        XCTAssertNil(match([first, second, WindowOrderEntry(number: 7, process: owner, frame: left)]))
        XCTAssertNil(match([first, WindowOrderEntry(number: 4, process: owner + 1, frame: left)]))
        XCTAssertNil(match([first, WindowOrderEntry(number: 4, process: owner, frame: a.frame)]))
    }

    func testSweepCanFollowAnAppOnlyAlongItsParkedEdge() {
        let display = CGRect(x: 0, y: 0, width: 1920, height: 1080)
        let parked = CGRect(x: -959, y: 943, width: 960, height: 610)
        let shifted = CGRect(x: -959, y: 900, width: 960, height: 580)
        func accepts(_ frame: CGRect, displays: [CGRect] = []) -> Bool {
            NativeFocus.remainsParked(frame, from: parked, on: display, displays: [display] + displays)
        }
        XCTAssertTrue(accepts(shifted))
        XCTAssertFalse(accepts(shifted.offsetBy(dx: 1, dy: 0)))
        XCTAssertFalse(accepts(shifted.offsetBy(dx: -1, dy: 0)))
        XCTAssertFalse(accepts(shifted.offsetBy(dx: 0, dy: 200)))
        XCTAssertFalse(accepts(shifted.offsetBy(dx: 2878, dy: 0)))
        XCTAssertFalse(accepts(shifted, displays: [display.offsetBy(dx: -1920, dy: 0)]))
    }

    func testSweepRecoversOnlyTheExactWindowFromTheOtherDisplay() {
        let app = NSRunningApplication.current
        let owner = app.processIdentifier
        let launched = Date(timeIntervalSince1970: 123)
        let element = AXUIElementCreateApplication(owner)
        let original = CGRect(x: 290, y: 145, width: 930, height: 580)
        let otherDisplay = CGRect(x: 1920, y: 0, width: 1280, height: 800)
        let neighborFrame = CGRect(x: 2200, y: 90, width: 490, height: 380)
        let mail = NativeWindow(identity: WindowIdentity(process: owner, launched: launched, number: 4),
                                application: app, element: element, title: "Mail", document: nil, frame: original)
        let neighbor = NativeWindow(identity: WindowIdentity(process: owner, launched: launched, number: 8),
                                    application: app, element: element, title: "Dictionary", document: nil,
                                    frame: neighborFrame)
        XCTAssertFalse(original.intersects(otherDisplay))
        XCTAssertTrue(neighborFrame.intersects(otherDisplay))

        let restored = WindowOrderEntry(number: 4, process: owner, frame: original)
        let recovered = WindowAccessibility.restoredWindows([mail], addingTo: [neighbor],
                                                            lookup: { $0 == 4 ? restored : nil },
                                                            readFrame: { _ in original })
        XCTAssertEqual(recovered.map(\.identity), [neighbor.identity, mail.identity])
        XCTAssertEqual(recovered.last?.frame, original)

        let mismatched = WindowAccessibility.restoredWindows([mail], addingTo: [neighbor],
                                                             lookup: { _ in restored },
                                                             readFrame: { _ in neighborFrame })
        XCTAssertEqual(mismatched.map(\.identity), [neighbor.identity])
    }
}

final class SweepMotionTests: XCTestCase {
    func testProjectionKeepsMovingWhileWaitingForWindows() {
        let samples = [0.0, 0.1, 0.25, 0.44, 0.65, 0.92, 1.2].map(SweepMotion.progress)
        XCTAssertEqual(samples.first, 0)
        for (previous, next) in zip(samples, samples.dropFirst()) {
            XCTAssertGreaterThan(next, previous)
            XCTAssertLessThan(next, 1)
        }
        XCTAssertGreaterThan(SweepMotion.progress(elapsed: 0.44), 0.9)
        XCTAssertEqual(SweepMotion.progress(elapsed: 0.21), 0.875, accuracy: 0.0001)
        // A slow response must still leave visible travel at handoff.
        XCTAssertGreaterThan((1 - SweepMotion.progress(elapsed: 1.6)) * 1600, 16)
    }
}

final class SweepOpeningTests: XCTestCase {
    private let bounds = CGRect(x: 0, y: 0, width: 1000, height: 800)
    private let a = UUID(), b = UUID()
    private let left = CGRect(x: 0, y: 0, width: 490, height: 800)
    private let right = CGRect(x: 510, y: 0, width: 490, height: 800)

    func testRevealOnlyExpandsInsideEachVerifiedWindow() throws {
        let current = [a: left.offsetBy(dx: 36, dy: -20), b: right.insetBy(dx: 8, dy: 8)]
        let plan = try XCTUnwrap(SweepOpening.plan(from: current, to: [a: left, b: right], in: bounds))
        XCTAssertEqual(plan.count, 2)
        XCTAssertEqual(plan.first { $0.end == left }?.start, CGRect(x: 36, y: 0, width: 454, height: 780))
        XCTAssertEqual(plan.first { $0.end == right }?.start, current[b])
    }

    func testFallbackOnMissingChangedOverlappingAndOffscreenWindows() {
        let current = [a: left.offsetBy(dx: 10, dy: 0), b: right]
        for frames in [[a: left], [a: left, UUID(): right], [a: left, b: right.offsetBy(dx: -30, dy: 0)],
                       [a: left, b: right.offsetBy(dx: 4, dy: 0)], [a: right, b: left], current] {
            XCTAssertNil(SweepOpening.plan(from: current, to: frames, in: bounds))
        }
    }
}
