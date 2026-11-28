import CoreGraphics
import Foundation
import XCTest
@testable import RichDesktopCore

final class WorkspaceTests: XCTestCase {
    func testSweepTouchesOnlyExposedMembersAndKeepsNestedIdentity() {
        let first = UUID(), covered = UUID(), group = UUID(), child = UUID()
        let canvas = CanvasGeometry.members(in: [
            .window(id: first, frame: CGRect(x: 10, y: 10, width: 200, height: 160)),
            .window(id: covered, frame: CGRect(x: 40, y: 40, width: 100, height: 80)),
            .group(id: group, name: "References", frame: CGRect(x: 250, y: 100, width: 80, height: 50), items: [
                .window(id: child, frame: CGRect(x: 0, y: 0, width: 640, height: 400)),
            ]),
        ])
        XCTAssertEqual(CanvasGeometry.sweep(CGRect(x: 100, y: 80, width: 180, height: 70), members: canvas), [first, child])
        XCTAssertEqual(canvas.last?.groups, [group])
        XCTAssertEqual(canvas.last?.frame, CGRect(x: 250, y: 100, width: 80, height: 50))
        XCTAssertEqual(CanvasGeometry.sweep(.zero, members: canvas), [])
    }

    func testFocusRetainsNativeSizeAndExposesAnotherTitleStripWhenThereIsRoom() {
        let chat = UUID(), browser = UUID()
        let candidates = [
            WindowPlacement(windowID: chat, frame: CGRect(x: 0, y: 0, width: 1024, height: 700)),
            WindowPlacement(windowID: browser, frame: CGRect(x: 700, y: 40, width: 720, height: 420)),
        ]
        let roomy = FocusLayout.place(candidates, in: CGRect(x: 0, y: 0, width: 1512, height: 900))
        XCTAssertEqual(roomy.live.map(\.windowID), [chat, browser])
        XCTAssertEqual(roomy.live.map(\.frame.size), candidates.map(\.frame.size))

        let tight = FocusLayout.place(candidates, in: CGRect(x: 0, y: 0, width: 1024, height: 700))
        XCTAssertEqual(tight.live.map(\.windowID), [chat])
        XCTAssertEqual(tight.previews, [browser])
    }

    func testFreeSpinCommitsOnceAndReversesWithoutWaitingForQuiet() {
        var wheel = WheelNavigation()
        XCTAssertEqual(wheel.scroll(-2, units: .lines, phase: .direct, at: 1), .down)
        for index in 1...24 {
            XCTAssertNil(wheel.scroll(-1, units: .lines, phase: .direct, at: 1 + Double(index) * 0.1))
        }
        XCTAssertEqual(wheel.handoff(at: 3.45), .waitingForQuiet)
        XCTAssertEqual(wheel.scroll(2, units: .lines, phase: .direct, at: 3.5), .up)
        XCTAssertNil(wheel.scroll(1, units: .lines, phase: .direct, at: 3.6))
        XCTAssertEqual(wheel.handoff(at: 3.9), .ready)
        XCTAssertEqual(wheel.scroll(24, units: .points, phase: .direct, at: 4), .up)
    }

    func testLongCoastKeepsPreviewUntilQuietAndTrackpadMomentumCannotStep() {
        var wheel = WheelNavigation()
        XCTAssertEqual(wheel.scroll(26, units: .points, phase: .direct, at: 1), .up)
        for index in 1...32 {
            XCTAssertNil(wheel.scroll(20, units: .points, phase: .momentum, at: 1 + Double(index) * 0.1))
        }
        XCTAssertEqual(wheel.handoff(at: 4.23), .showPreview)
        XCTAssertNil(wheel.scroll(0, units: .points, phase: .momentumEnded, at: 4.24))
        XCTAssertEqual(wheel.handoff(at: 4.24), .ready)
    }

    func testAtomicSaveRoundTripRetainsExactMembershipAndRejectsUnknownVersion() throws {
        let base = try XCTUnwrap(ProcessInfo.processInfo.environment["TMPDIR"]).appending("/RichDesktopStore-\(UUID())")
        let directory = URL(fileURLWithPath: base, isDirectory: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = WorkspaceStore(file: directory.appendingPathComponent("workspaces.json"))
        XCTAssertEqual(try store.load(), WorkspaceLibrary())
        let member = WorkspaceWindow(label: "Specs", source: WindowSource(kind: .application, bundleIdentifier: "app.fixture.docs"), nativeSize: CGSize(width: 720, height: 520))
        let frame = CGRect(x: 2, y: 10, width: 720, height: 520)
        let saved = SavedView(name: "Review", placements: [WindowPlacement(windowID: member.id, frame: frame)])
        let workspace = Workspace(name: "Design", windows: [member], items: [.window(id: member.id, frame: frame)], savedViews: [saved])
        let library = WorkspaceLibrary(workspaces: [workspace])
        try store.save(library)
        XCTAssertEqual(try store.load(), library)
        XCTAssertEqual(workspace.savedMatches(selection: [member.id]), [saved])

        var unsupported = library
        unsupported.version = 999
        XCTAssertThrowsError(try store.save(unsupported))
        XCTAssertEqual(try store.load(), library)
    }
}
