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

    func testRightEdgeSnapsOnlyToAnOverlappingCurrentNeighbor() {
        let source = WindowOrderEntry(number: 1, process: 10, frame: window)
        let neighbor = WindowOrderEntry(number: 2, process: 20,
                                        frame: CGRect(x: 1280, y: 280, width: 300, height: 420))
        let lower = WindowOrderEntry(number: 3, process: 30,
                                     frame: CGRect(x: 1275, y: 730, width: 300, height: 200))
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
