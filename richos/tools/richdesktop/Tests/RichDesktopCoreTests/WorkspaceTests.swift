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

    func testCoveredLabelIsAnIndependentVisibleSweepTarget() throws {
        let front = UUID(), covered = UUID()
        let frame = CGRect(x: 10, y: 10, width: 240, height: 120)
        let canvas = CanvasGeometry.members(in: [.window(id: front, frame: frame), .window(id: covered, frame: frame)])
        let labels = CanvasGeometry.coveredLabels(for: canvas, within: CGRect(x: 0, y: 0, width: 300, height: 200))
        let label = try XCTUnwrap(labels[covered])
        XCTAssertEqual(label.coveringWindow, front)
        let targets = labels.mapValues(\.frame)
        XCTAssertNil(labels[front])
        XCTAssertEqual(CanvasGeometry.sweep(label.frame.insetBy(dx: 4, dy: 4), members: canvas, labels: targets), [covered])
        XCTAssertEqual(CanvasGeometry.sweep(frame, members: canvas, labels: targets), [front, covered])
    }

    func testCoveredTitleGetsATagEvenWhenTheRightSideOfTheWindowIsExposed() throws {
        let front = UUID(), behind = UUID()
        let frontFrame = CGRect(x: 10, y: 10, width: 120, height: 100)
        let rearFrame = CGRect(x: 100, y: 10, width: 260, height: 120)
        let canvas = CanvasGeometry.members(in: [
            .window(id: front, frame: frontFrame),
            .window(id: behind, frame: rearFrame),
        ])
        let frontTitle = CanvasGeometry.titleFrame(in: frontFrame)
        let labels = CanvasGeometry.coveredLabels(for: canvas, within: CGRect(x: 0, y: 0, width: 500, height: 240),
                                                   titleWidths: [front: 48, behind: 86],
                                                   tagWidth: { _, _ in 275 })
        let tag = try XCTUnwrap(labels[behind])
        XCTAssertEqual(tag.frame.width, 275)
        XCTAssertEqual(tag.coveringWindow, front)
        XCTAssertTrue(tag.frame.intersects(frontFrame))
        XCTAssertFalse(tag.frame.intersects(CGRect(origin: frontTitle.origin, size: CGSize(width: 48, height: frontTitle.height))))
        XCTAssertNil(labels[front])
    }

    func testCoveredTagLeavesRoomForTheVisibleIconCaptionAndPreviewTag() throws {
        let front = UUID(), behind = UUID()
        let frontFrame = CGRect(x: 20, y: 12, width: 260, height: 120)
        let rearFrame = CGRect(x: 102, y: 88, width: 210, height: 110)
        let members = CanvasGeometry.members(in: [
            .window(id: front, frame: frontFrame),
            .window(id: behind, frame: rearFrame),
        ])
        let canvas = CGRect(x: 0, y: 0, width: 510, height: 250)
        let occupied = [
            CGRect(x: 25, y: 93, width: 250, height: 18),
            CGRect(x: 20, y: 12, width: 120, height: 31),
        ]
        let labels = CanvasGeometry.coveredLabels(for: members, within: canvas,
                                                   visibleLabelFrames: [front: occupied])
        let tag = try XCTUnwrap(labels[behind])
        XCTAssertEqual(tag.coveringWindow, front)
        XCTAssertTrue(canvas.contains(tag.frame))
        XCTAssertTrue(occupied.allSatisfy { !$0.intersects(tag.frame) })
        XCTAssertTrue(CanvasGeometry.sweep(tag.frame.insetBy(dx: 4, dy: 4), members: members,
                                           labels: labels.mapValues(\.frame)).contains(behind))
    }

    func testCenteredIconCaptionsCoveredInTheMiddleReceiveSeparateTags() throws {
        let richOS = UUID(), notes = UUID(), draft = UUID(), calculator = UUID()
        let frame = CGRect(x: 444, y: 358, width: 737, height: 503)
        let members = CanvasGeometry.members(in: [
            .window(id: richOS, frame: frame),
            .window(id: notes, frame: CGRect(x: 257, y: 192, width: 403, height: 317)),
            .window(id: draft, frame: CGRect(x: 688, y: 192, width: 519, height: 302)),
            .window(id: calculator, frame: CGRect(x: 1264, y: 221, width: 143, height: 252)),
        ])
        let richOSTitle = CGRect(x: 787, y: 630, width: 51, height: 18)
        let footprints = [
            richOS: [richOSTitle],
            notes: [CGRect(x: 427, y: 372, width: 63, height: 18)],
            draft: [CGRect(x: 919, y: 364, width: 57, height: 18)],
            calculator: [CGRect(x: 1300, y: 368, width: 70, height: 18)],
        ]
        let canvas = CGRect(x: 22, y: 82, width: 1636, height: 861)
        let tags = CanvasGeometry.coveredLabels(for: members, within: canvas, visibleLabelFrames: footprints)
        let notesTag = try XCTUnwrap(tags[notes])
        let draftTag = try XCTUnwrap(tags[draft])
        XCTAssertEqual(Set(tags.keys), [notes, draft])
        XCTAssertEqual(notesTag.coveringWindow, richOS)
        XCTAssertEqual(draftTag.coveringWindow, richOS)
        XCTAssertFalse(notesTag.frame.intersects(draftTag.frame))
        for (id, tag) in [(notes, notesTag), (draft, draftTag)] {
            XCTAssertTrue(canvas.contains(tag.frame))
            XCTAssertTrue(frame.intersects(tag.frame))
            XCTAssertFalse(tag.frame.intersects(richOSTitle))
            XCTAssertEqual(CanvasGeometry.sweep(tag.frame.insetBy(dx: 4, dy: 4), members: members,
                                                labels: tags.mapValues(\.frame)), [id])
        }
    }

    func testSmallUncoveredCardGetsAStandaloneName() throws {
        let note = UUID()
        let members = CanvasGeometry.members(in: [
            .window(id: note, frame: CGRect(x: 30, y: 30, width: 45, height: 36)),
        ])
        let tags = CanvasGeometry.coveredLabels(for: members, within: CGRect(x: 0, y: 0, width: 300, height: 200),
                                               titlesNeedingTags: [note], tagWidth: { _, _ in 130 })
        let tag = try XCTUnwrap(tags[note])
        XCTAssertNil(tag.coveringWindow)
        XCTAssertEqual(tag.frame.width, 130)
    }

    func testFocusRoundsTheTargetOriginWithoutChangingNativeSize() throws {
        let native = CGRect(x: 173.5, y: 105.5, width: 720, height: 420)
        let candidate = WindowPlacement(windowID: UUID(), frame: native)
        let layout = FocusLayout.place([candidate], in: CGRect(x: 0, y: 24, width: 1280, height: 700))
        let frame = try XCTUnwrap(layout.live.first?.frame)
        XCTAssertEqual(frame, CGRect(x: 174, y: 106, width: 720, height: 420))
    }

    func testIsolatedAndMixedGroupFramingsPreserveTheExpectedCoordinates() throws {
        let first = UUID(), second = UUID(), loose = UUID()
        let local = CGRect(x: 10, y: 20, width: 200, height: 100)
        let children: [CanvasItem] = [.window(id: first, frame: local), .window(id: second, frame: local.offsetBy(dx: 220, dy: 0))]
        let group = CanvasItem.group(id: UUID(), name: "Reference", frame: CGRect(x: 450, y: 350, width: 120, height: 40), items: children)
        let outside = CanvasItem.window(id: loose, frame: CGRect(x: 20, y: 400, width: 220, height: 60))
        XCTAssertEqual(CanvasGeometry.framing([first], in: [group, outside]), [children[0]])
        XCTAssertEqual(CanvasGeometry.framing([first, second, loose], in: [group, outside]), [group, outside])
        let mixed = CanvasGeometry.framing([second, loose], in: [group, outside])
        XCTAssertEqual(mixed.map(\.id), [second, loose])
        XCTAssertEqual(mixed[0].frame, CanvasGeometry.members(in: [group]).last?.frame)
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

    func testArrangementHandoffPreservesUnsavedEditsAndUndo() throws {
        let item = UUID()
        let frame = CGRect(x: 30, y: 30, width: 200, height: 120)
        let original = Workspace(name: "Desk", windows: [], items: [.window(id: item, frame: frame)])
        var edit = CanvasArrangement(original)
        edit.move([item], by: CGVector(dx: 100, dy: -20))
        var restored = try JSONDecoder().decode(CanvasArrangement.self, from: JSONEncoder().encode(edit))
        XCTAssertNotEqual(restored.workspace, original)
        XCTAssertEqual(restored.workspace, edit.workspace)
        XCTAssertTrue(restored.canUndo)
        restored.undo()
        XCTAssertEqual(restored.workspace, original)
    }

    func testArrangeCanUndoAndUngroupWithoutChangingTheOriginal() throws {
        let first = UUID(), second = UUID()
        let frame = CGRect(x: 30, y: 30, width: 200, height: 120)
        let children: [CanvasItem] = [.window(id: first, frame: frame), .window(id: second, frame: frame.offsetBy(dx: 260, dy: 0))]
        let original = Workspace(name: "Desk", windows: [], items: children)
        var edit = CanvasArrangement(original)
        let id = try XCTUnwrap(edit.group([first, second], named: "Both"))
        XCTAssertEqual(edit.workspace.items.first?.frame.width, 230)
        let grouped = edit.workspace
        edit.rename(id, to: "Moved")
        edit.undo()
        XCTAssertEqual(edit.workspace, grouped)
        edit.ungroup(id)
        XCTAssertEqual(edit.workspace, original)
        edit.undo()
        let before = CanvasGeometry.members(in: grouped.items)
        let moved = try XCTUnwrap(before.first { $0.id == second })
        let destination = moved.frame.offsetBy(dx: 105, dy: 28)
        edit.moveWindow(second, into: nil, by: CGVector(dx: 105, dy: 28))
        XCTAssertEqual(edit.workspace.items.first?.id, second)
        XCTAssertEqual(edit.workspace.items.first?.frame, destination)
        XCTAssertEqual(CanvasGeometry.members(in: edit.workspace.items).first { $0.id == first },
                       before.first { $0.id == first })
        edit.moveWindow(second, into: id, by: CGVector(dx: -105, dy: -28))
        XCTAssertEqual(CanvasGeometry.members(in: edit.workspace.items).sorted { $0.id.uuidString < $1.id.uuidString },
                       before.sorted { $0.id.uuidString < $1.id.uuidString })
        edit.undo()
        XCTAssertEqual(edit.workspace.items.first?.frame, destination)
        edit.undo()
        XCTAssertEqual(edit.workspace, grouped)
        edit.undo()
        XCTAssertEqual(edit.workspace, original)
        XCTAssertFalse(edit.canUndo)
    }

    func testOpeningCanvasCannotSplitOneWheelBurstOrHandOffItsTail() {
        var wheel = WheelNavigation()
        XCTAssertEqual(wheel.scroll(2, units: .lines, phase: .direct, at: 1, deliveredAt: 1), .up)
        XCTAssertNil(wheel.scroll(2, units: .lines, phase: .direct, at: 1.04, deliveredAt: 1.4))
        XCTAssertEqual(wheel.handoff(at: 1.5), .waitingForQuiet)
        XCTAssertEqual(wheel.handoff(at: 1.639), .waitingForQuiet)
        XCTAssertEqual(wheel.handoff(at: 1.641), .ready)
        XCTAssertEqual(wheel.scroll(2, units: .lines, phase: .direct, at: 1.7, deliveredAt: 1.7), .up)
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
