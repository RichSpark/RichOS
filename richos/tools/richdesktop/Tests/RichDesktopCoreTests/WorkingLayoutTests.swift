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

    func testCopyOfIncompleteVisitKeepsAbsentBranchAndOriginalOrder() throws {
        let full = try sample()
        let saved = SavedView(name: "Work", placements: full.placements, layout: full.layout)
        let all: Set<UUID> = [a, b, c]
        XCTAssertEqual(WorkingLayout.retained(saved, selection: all, available: [a, c], edited: false), full)
        XCTAssertNil(WorkingLayout.retained(saved, selection: all, available: all, edited: false))
        XCTAssertNil(WorkingLayout.retained(saved, selection: all, available: [a, c], edited: true))
        XCTAssertNil(WorkingLayout.retained(saved, selection: [a, c], available: [a], edited: false))
    }

    func testReconnectedAndAddedMembersKeepExistingDraftAndIgnoreOutsiders() throws {
        let saved = try sample()
        let draft = try XCTUnwrap(saved.fit([a, b], in: small, scale: 2, limits: [:], zoom: true))
        let extra = UUID()
        let available = saved.placements + [WindowPlacement(windowID: extra, frame: small)] + saved.placements
        let resumed = draft.including(available)
        XCTAssertEqual(resumed.placements.map(\.windowID), [a, b, c, extra])
        XCTAssertEqual(resumed.layout, draft.layout)
        let live = try XCTUnwrap(resumed.fit([a, b, c], in: small, scale: 2, limits: [:], zoom: false))
        XCTAssertEqual(Set(live.placements.map(\.windowID)), [a, b, c])
        XCTAssertNil(live.layout.arrangement.group(of: c))
        XCTAssertEqual(live.layout.arrangement.group(of: a), group)
    }

    func testAddingAnOverlappingReferenceMovesOnlyThatDocumentWhenThereIsRoom() throws {
        let row = CGRect(x: 10, y: 30, width: 600, height: 400)
        let split = DockTree.split(horizontal: true, share: 0.625, first: .window(a), second: .window(b))
        let links = DockArrangement(groups: [group: DockLayout(frame: row, tree: split)])
        let pair = links.frames(scale: 2).map { WindowPlacement(windowID: $0.key, frame: $0.value) }
        let draft = try XCTUnwrap(WorkingLayout.capture(pair, primary: a, links: links, area: small, scale: 2))
        let peer = WindowPlacement(windowID: c, frame: CGRect(x: 460, y: 50, width: 300, height: 250))
        let live = try XCTUnwrap(draft.including([peer]).fit([a, b, c], in: small, scale: 2, limits: [:], zoom: false))
        XCTAssertEqual(live.layout.arrangement.groups[group], links.groups[group])
        XCTAssertEqual(Array(live.placements.prefix(2)), pair)
        XCTAssertEqual(live.placements.last?.frame, peer.frame.offsetBy(dx: 150, dy: 0))
        XCTAssertFalse(live.overlaps)
    }

    func testSweepCentersLooseDocumentsWithoutReflowForMarginalGrowth() throws {
        let stack = [WindowPlacement(windowID: a, frame: CGRect(x: 10, y: 90, width: 750, height: 550)),
                     WindowPlacement(windowID: b, frame: CGRect(x: 800, y: 90, width: 780, height: 410))]
        let saved = try XCTUnwrap(WorkingLayout.capture(stack, primary: a, links: .init(), area: wide, scale: 2))
        let visit = try XCTUnwrap(saved.fit([a,b], in: wide, scale: 2, limits: [:], zoom: true))
        XCTAssertEqual(visit.placements.map { $0.frame.size }, stack.map { $0.frame.size })
        XCTAssertEqual(visit.placements[1].frame.minX - visit.placements[0].frame.maxX, 40)
        XCTAssertEqual(visit.placements[0].frame.midY, wide.midY)
        let larger = try XCTUnwrap(saved.fit([a], in: wide, scale: 2, limits: [:], zoom: true))
        XCTAssertGreaterThan(larger.placements[0].frame.width, stack[0].frame.width)
    }

    func testDesktopSweepExpandsTallThreeWindowColumnToWideWorkingArea() throws {
        let desktop = CGRect(x: 0, y: 25, width: 1920, height: 1000)
        let work = CGRect(x: 0, y: 69, width: 1920, height: 956)
        let outsider = UUID()
        let stack = [
            WindowPlacement(windowID: outsider, frame: CGRect(x: 0, y: 25, width: 1208, height: 1000)),
            WindowPlacement(windowID: a, frame: CGRect(x: 1208, y: 25, width: 712, height: 430)),
            WindowPlacement(windowID: b, frame: CGRect(x: 1208, y: 455, width: 96, height: 96)),
            WindowPlacement(windowID: c, frame: CGRect(x: 1518, y: 455, width: 402, height: 570)),
        ]
        let desk = try XCTUnwrap(WorkingLayout.capture(stack, primary: outsider, links: .init(), area: desktop, scale: 2))
        let focus = try XCTUnwrap(desk.expandingDesktopSelection([a, b, c], in: work, scale: 2))
        let frames = Dictionary(uniqueKeysWithValues: focus.placements.map { ($0.windowID, $0.frame) })
        XCTAssertEqual(focus.placements.map(\.windowID), [a, b, c])
        let top = try XCTUnwrap(frames[a])
        let lowerLeft = try XCTUnwrap(frames[b])
        let lowerRight = try XCTUnwrap(frames[c])
        XCTAssertEqual(top.width, work.width - 16)
        XCTAssertEqual(top.minY, work.minY + 8)
        XCTAssertEqual(lowerLeft.minY, top.maxY + 8)
        XCTAssertEqual(lowerRight.minY, lowerLeft.minY)
        XCTAssertEqual(lowerLeft.maxX, lowerRight.minX - 8)
        XCTAssertEqual(lowerRight.maxX, work.maxX - 8)
        XCTAssertEqual(lowerLeft.maxY, work.maxY - 8)
        XCTAssertEqual(desk.placements, stack)
        XCTAssertTrue(desk.layout.arrangement.groups.isEmpty)
    }

    func testManualAdditionKeepsTheExactFramesOfAFullSweep() throws {
        let area = CGRect(x: 0, y: 32, width: 1920, height: 960)
        let stack = [
            WindowPlacement(windowID: a, frame: CGRect(x: 0, y: 32, width: 800, height: 960)),
            WindowPlacement(windowID: b, frame: CGRect(x: 800, y: 32, width: 1120, height: 540)),
            WindowPlacement(windowID: c, frame: CGRect(x: 800, y: 572, width: 1120, height: 420))
        ]
        let addition = WindowPlacement(windowID: UUID(), frame: CGRect(x: 150, y: 180, width: 520, height: 320))
        let visit = try XCTUnwrap(WorkingLayout.addingLooseWindow(addition, to: stack, links: .init(), area: area, scale: 1))
        XCTAssertEqual(visit.placements, [addition] + stack)
        XCTAssertEqual(visit.layout.primary, addition.windowID)
    }

    func testManualAdditionFitsAnOversizedWindowWithoutChangingOtherFrames() throws {
        let stack = [WindowPlacement(windowID: a, frame: CGRect(x: 10, y: 30, width: 420, height: 450))]
        let heightOnly = WindowPlacement(windowID: b, frame: CGRect(x: 200, y: 35, width: 530, height: 620))
        let fitHeight = try XCTUnwrap(WorkingLayout.addingLooseWindow(heightOnly, to: stack, links: .init(),
                                                                     area: small, scale: 1))
        XCTAssertEqual(fitHeight.placements, [
            WindowPlacement(windowID: b, frame: CGRect(x: 200, y: 30, width: 530, height: 600))
        ] + stack)

        let widthOnly = WindowPlacement(windowID: c, frame: CGRect(x: 0, y: 180, width: 920, height: 300))
        let fitWidth = try XCTUnwrap(WorkingLayout.addingLooseWindow(widthOnly, to: stack, links: .init(),
                                                                    area: small, scale: 1))
        XCTAssertEqual(fitWidth.placements, [
            WindowPlacement(windowID: c, frame: CGRect(x: 10, y: 180, width: 900, height: 300))
        ] + stack)
    }

    func testDesktopSweepKeepsAHorizontalPairAndOverlapsByTheMissingWidth() throws {
        let area = CGRect(x: 0, y: 25, width: 1280, height: 720)
        let windows = [
            WindowPlacement(windowID: a, frame: CGRect(x: 30, y: 90, width: 60, height: 60)),
            WindowPlacement(windowID: b, frame: CGRect(x: 95, y: 90, width: 60, height: 60)),
        ]
        let desk = try XCTUnwrap(WorkingLayout.capture(windows, primary: a, links: .init(), area: area, scale: 1))
        let expanded = try XCTUnwrap(desk.expandingDesktopSelection([a, b], in: area, scale: 1))
        XCTAssertEqual(expanded.placements.map { $0.frame.width }, [628, 628])
        let original = Dictionary(uniqueKeysWithValues: windows.map { ($0.windowID, $0.frame) })
        let native = CGSize(width: 700, height: 704)
        let minimum = CGSize(width: 700, height: 1)
        let first = try XCTUnwrap(expanded.correctingSizeRefusal(a, observed: native, original: original,
                                                                 limits: [a: minimum]))
        XCTAssertEqual(first.result[b]?.width, 628)
        let second = try XCTUnwrap(expanded.correctingSizeRefusal(b, observed: native, original: original,
                                                                 limits: [a: minimum, b: minimum]))
        XCTAssertTrue(second.after.groups.isEmpty)
        let left = try XCTUnwrap(second.result[a])
        let right = try XCTUnwrap(second.result[b])
        XCTAssertEqual(left, CGRect(x: 8, y: 33, width: 700, height: 704))
        XCTAssertEqual(right, CGRect(x: 572, y: 33, width: 700, height: 704))
        XCTAssertEqual(left.intersection(right).width, 136)
    }

    func testDesktopSweepUsesWidestGapAndFollowsAChangedArrangement() throws {
        let target = CGRect(x: 0, y: 0, width: 1000, height: 800)
        let left = CGRect(x: 100, y: 100, width: 100, height: 100)
        let right = CGRect(x: 500, y: 300, width: 100, height: 100)
        func swept(_ second: CGRect) throws -> [CGRect] {
            let snapshot = try XCTUnwrap(WorkingLayout.capture([
                WindowPlacement(windowID: a, frame: left), WindowPlacement(windowID: b, frame: second)
            ], primary: a, links: .init(), area: target, scale: 1))
            let expanded = try XCTUnwrap(snapshot.expandingDesktopSelection([a, b], in: target, scale: 1))
            return expanded.placements.map(\.frame)
        }
        let sideBySide = try swept(right)
        XCTAssertEqual(sideBySide[0].maxX + 8, sideBySide[1].minX)
        XCTAssertEqual(sideBySide[0].minY, sideBySide[1].minY)
        let aboveAndBelow = try swept(right.offsetBy(dx: -390, dy: 0))
        XCTAssertEqual(aboveAndBelow[0].maxY + 8, aboveAndBelow[1].minY)
        XCTAssertEqual(aboveAndBelow[0].minX, aboveAndBelow[1].minX)
        let overlap = try swept(left.offsetBy(dx: 10, dy: 40))
        XCTAssertEqual(overlap[0].maxY + 8, overlap[1].minY)
    }

    func testDesktopResweepKeepsTheResizedTopShareWhenTheLowerWindowsHitTheirMinimum() throws {
        let area = CGRect(x: 0, y: 25, width: 1920, height: 970)
        func sweep(top: CGRect, left: CGRect, right: CGRect) throws -> [UUID: CGRect] {
            let pictured = [WindowPlacement(windowID: a, frame: top), WindowPlacement(windowID: b, frame: left),
                            WindowPlacement(windowID: c, frame: right)]
            let desktop = try XCTUnwrap(WorkingLayout.capture(pictured, primary: b, links: .init(), area: area, scale: 1))
            let visit = try XCTUnwrap(desktop.expandingDesktopSelection([a, b, c], in: area, scale: 1))
            let original = Dictionary(uniqueKeysWithValues: pictured.map { ($0.windowID, $0.frame) })
            let lowerMinimum = CGSize(width: 1, height: 619)
            return try XCTUnwrap(visit.refitting(original, limits: [b: lowerMinimum, c: lowerMinimum])).result
        }
        let first = try sweep(top: CGRect(x: 1320, y: 550, width: 540, height: 156),
                              left: CGRect(x: 1320, y: 725, width: 247, height: 235),
                              right: CGRect(x: 1594, y: 725, width: 266, height: 235))
        let second = try sweep(top: CGRect(x: 1320, y: 321, width: 540, height: 385),
                               left: CGRect(x: 1320, y: 849, width: 247, height: 111),
                               right: CGRect(x: 1594, y: 849, width: 266, height: 111))
        let top = try XCTUnwrap(second[a])
        let lowerLeft = try XCTUnwrap(second[b])
        let lowerRight = try XCTUnwrap(second[c])
        XCTAssertEqual(first[a]?.height, 381)
        XCTAssertEqual(top.height, 678)
        XCTAssertEqual(lowerLeft.height, 619)
        XCTAssertEqual(lowerRight.height, 619)
        XCTAssertEqual(lowerLeft.maxX + 8, lowerRight.minX)
        XCTAssertEqual(lowerLeft.maxY, area.maxY - 8)
        XCTAssertEqual(lowerRight.maxY, area.maxY - 8)
        XCTAssertGreaterThan(lowerLeft.maxY, top.maxY)
    }

    func testRecallYieldsToolbarInsteadOfShrinkingThePicturedWindow() throws {
        let safe = CGRect(x: 0, y: 25, width: 1440, height: 850)
        let reserved = CGRect(x: 0, y: 69, width: 1440, height: 806)
        let pictured = CGRect(x: 40, y: 30, width: 900, height: 600)
        let clear = CGRect(x: 40, y: 90, width: 900, height: 600)
        let saved = try XCTUnwrap(WorkingLayout.capture(
            [WindowPlacement(windowID: a, frame: pictured), WindowPlacement(windowID: b, frame: clear)],
            primary: a, links: .init(), area: safe, scale: 2))
        let covered = saved.fitForVisit([a], safe: safe, reserved: reserved, scale: 2, zoom: false)
        XCTAssertTrue(covered.yieldsControls)
        XCTAssertEqual(try XCTUnwrap(covered.plan).placements.first?.frame, pictured)

        // An omitted window in the toolbar strip must not hide available controls.
        let unobstructed = saved.fitForVisit([b], safe: safe, reserved: reserved, scale: 2, zoom: false)
        XCTAssertFalse(unobstructed.yieldsControls)
        XCTAssertEqual(try XCTUnwrap(unobstructed.plan).placements.first?.frame, clear)
    }

    func testOverlappingRecallUsesTheInsetWhenItFitsBothDocuments() throws {
        let safe = CGRect(x: 0, y: 25, width: 1280, height: 750)
        let reserved = CGRect(x: 0, y: 69, width: 1280, height: 706)
        let stack = [
            WindowPlacement(windowID: a, frame: CGRect(x: 0, y: 30, width: 900, height: 500)),
            WindowPlacement(windowID: b, frame: CGRect(x: 680, y: 300, width: 405, height: 360))
        ]
        let saved = try XCTUnwrap(WorkingLayout.capture(stack, primary: a, links: .init(), area: safe, scale: 2))
        let visit = saved.fitForVisit([a, b], safe: safe, reserved: reserved, scale: 2, zoom: false)
        let live = try XCTUnwrap(visit.plan)
        XCTAssertFalse(visit.yieldsControls)
        XCTAssertEqual(live.placements.map(\.windowID), [a, b])
        XCTAssertTrue(live.previewOnly.isEmpty)
        XCTAssertTrue(live.placements.allSatisfy { reserved.contains($0.frame) })
        let files = try XCTUnwrap(live.placements.first?.frame)
        let editor = try XCTUnwrap(live.placements.last?.frame)
        XCTAssertTrue(files.intersection(editor).isEmpty)
        XCTAssertGreaterThanOrEqual(files.width, 720)
        XCTAssertGreaterThanOrEqual(files.height, 420)
    }

    func testSavedDesktopRecallPreservesDeliberatelyOverlappingFrames() throws {
        let safe = CGRect(x: 0, y: 25, width: 1920, height: 970)
        let reserved = CGRect(x: 0, y: 69, width: 1920, height: 926)
        let stack = [
            WindowPlacement(windowID: b, frame: CGRect(x: 923, y: 33, width: 913, height: 954)),
            WindowPlacement(windowID: a, frame: CGRect(x: 8, y: 33, width: 983, height: 954))
        ]
        let saved = try XCTUnwrap(WorkingLayout.capture(stack, primary: a, links: .init(), area: safe, scale: 1))
        let restored = saved.fitForVisit([a, b], safe: safe, reserved: reserved, scale: 1, zoom: false,
                                        preserveSavedFrames: true)
        let plan = try XCTUnwrap(restored.plan)
        XCTAssertEqual(plan.placements, stack)
        XCTAssertEqual(plan.layout.primary, a)
        XCTAssertTrue(restored.yieldsControls)
    }

    func testControlsDoNotShrinkAnAlreadyClearFramingOnEveryReturn() throws {
        let saved = try sample()
        let inset = wide.insetBy(dx: 0, dy: 44)
        let actual = try XCTUnwrap(saved.fit([a, b, c], in: inset, scale: 2, limits: [:], zoom: false))
        XCTAssertEqual(actual.placements, saved.placements)
        XCTAssertEqual(actual.layout.arrangement, saved.layout.arrangement)
    }

    func testSuspendingPreservesTheActualStackAndFillButSavingKeepsNormalBounds() throws {
        var links = try sample().layout.arrangement
        let normal = try XCTUnwrap(links.groups[group]?.frame)
        links.filledFrom[group] = normal
        links.groups[group]?.frame = wide
        let frames = links.frames(scale: 2)
        let stack = [b, c, a].map { WindowPlacement(windowID: $0, frame: frames[$0]!) }
        let visit = try XCTUnwrap(WorkingLayout.suspended(stack, links: links, area: wide, scale: 2))
        XCTAssertEqual(visit.layout.primary, b)
        XCTAssertEqual(visit.layout.arrangement, links)
        XCTAssertEqual(visit.placements, stack)
        XCTAssertNil(WorkingLayout.suspended(Array(stack.dropFirst()), links: links, area: wide, scale: 2))
        let saved = try XCTUnwrap(WorkingLayout.capture(stack, primary: b, links: links, area: wide, scale: 2))
        XCTAssertEqual(saved.layout.arrangement.groups[group]?.frame, normal)
        XCTAssertTrue(saved.layout.arrangement.filledFrom.isEmpty)
    }

    func testCanvasOffsetMovesSplitAndLeavesTogetherOnLeftDisplay() throws {
        var visit = try sample()
        let before = visit
        visit.translateCanvas(by: wide.origin)
        XCTAssertEqual(visit.layout.area, wide)
        let frames = visit.layout.arrangement.frames(scale: 2)
        for item in before.placements {
            XCTAssertEqual(frames[item.windowID], item.frame.offsetBy(dx: wide.minX, dy: wide.minY))
        }
        for item in visit.placements { XCTAssertEqual(frames[item.windowID], item.frame) }
    }

    func testCanvasUndoRestoresNativeSizeButKeepsNewReferencesAndLaterSaves() {
        let source = WindowSource(kind: .application, bundleIdentifier: "example")
        let member = WorkspaceWindow(id: a, label: "Original", source: source, nativeSize: small.size)
        let before = Workspace(name: "Work", windows: [member], items: [.window(id: a, frame: small)])
        var current = before
        current.name = "Renamed"
        current.windows[0].nativeSize = wide.size
        current.windows[0].label = "Reconnected"
        current.windows.append(WorkspaceWindow(id: b, label: "New", source: source, nativeSize: wide.size))
        current.items = [.window(id: b, frame: wide)]
        current.savedViews = [SavedView(name: "Later", placements: [WindowPlacement(windowID: b, frame: wide)])]
        let restored = current.restoringCanvas(before)
        XCTAssertEqual(restored.liveCanvasMembers, [a])
        XCTAssertEqual(restored.name, "Renamed")
        XCTAssertEqual(restored.windows.map(\.label), ["Reconnected", "New"])
        XCTAssertEqual(restored.savedViews, current.savedViews)
    }

    func testFirstSplitKeepsUnrelatedLivePositionsAcrossArrangeAndRecall() throws {
        let source = WindowSource(kind: .application, bundleIdentifier: "example")
        let size = CGSize(width: 300, height: 240)
        let members = [a, b, c].map { WorkspaceWindow(id: $0, label: "Document", source: source, nativeSize: size) }
        let loose = CGRect(origin: CGPoint(x: 70, y: 580), size: size)
        let workspace = Workspace(name: "Work", windows: members, items: [
            .window(id: a, frame: loose.offsetBy(dx: 0, dy: -450)),
            .window(id: b, frame: loose.offsetBy(dx: 600, dy: -450)),
            .window(id: c, frame: loose)
        ])
        let first = CGRect(origin: CGPoint(x: -1500, y: 90), size: size)
        let second = first.offsetBy(dx: 300, dy: 0)
        let tree = DockTree.split(horizontal: true, share: 0.5, first: .window(a), second: .window(b))
        let links = DockArrangement(groups: [group: DockLayout(frame: first.union(second), tree: tree)])
        let join = DockChange(name: "Dock", before: .init(), after: links,
                              original: [a: first, b: second], result: [a: first, b: second])
        let live = loose.offsetBy(dx: wide.minX - 10, dy: wide.minY + 32)
        let result = CanvasArrangement.applying(join, to: workspace, origin: wide.origin, scale: 1, live: [c: live])
        let local = try XCTUnwrap(CanvasGeometry.members(in: result.items).first { $0.id == c })
        XCTAssertEqual(local.frame.offsetBy(dx: wide.minX, dy: wide.minY), live)
        XCTAssertEqual(result.restoringCanvas(workspace), workspace)
    }

    func testArrangeUsesOneOuterCornerAndOneAnchorForPreviewAndCommit() throws {
        let left = CGRect(x: 100, y: 50, width: 400, height: 300)
        let right = CGRect(x: 500, y: 50, width: 200, height: 300)
        let unit = left.union(right)
        let tree = DockTree.split(horizontal: true, share: 2.0 / 3, first: .window(a), second: .window(b))
        var workspace = Workspace(name: "Edit", windows: [], items: [
            .window(id: a, frame: left), .window(id: b, frame: right)
        ])
        workspace.arrangement = DockArrangement(groups: [group: DockLayout(frame: unit, tree: tree)])
        for drag in [CGVector(dx: -120, dy: 0), CGVector(dx: 0, dy: -60)] {
            let first = CanvasGeometry.scaled(left, in: unit, by: drag, minimumScale: 0.12)
            let second = CanvasGeometry.scaled(right, in: unit, by: drag, minimumScale: 0.12)
            XCTAssertEqual(first.origin, unit.origin)
            XCTAssertEqual(first.maxX, second.minX)
            XCTAssertEqual(first.union(second).size, CGSize(width: 480, height: 240))
            var edit = CanvasArrangement(workspace)
            edit.resize(b, to: second.size)
            XCTAssertEqual(edit.workspace.arrangement?.frames(scale: 1), [a: first, b: second])
            edit.undo()
            XCTAssertEqual(edit.workspace, workspace)
        }
    }

    func testWorkspaceJoinMovesOnlyOneLeafAndArrangeTreatsThePairAsAUnit() throws {
        let named = UUID()
        let left = CGRect(x: 10, y: 30, width: 300, height: 320)
        let right = left.offsetBy(dx: 300, dy: 0)
        let bystander = left.offsetBy(dx: 0, dy: 360)
        let prior = right.offsetBy(dx: 120, dy: 180)
        let workspace = Workspace(name: "Research", windows: [], items: [
            .group(id: named, name: "Keep me", frame: left.union(bystander), items: [
                .window(id: a, frame: left), .window(id: c, frame: bystander)
            ]), .window(id: b, frame: prior)
        ])
        let tree = DockTree.split(horizontal: true, share: 0.5, first: .window(a), second: .window(b))
        let links = DockArrangement(groups: [group: DockLayout(frame: left.union(right), tree: tree)])
        var join = DockChange(name: "Dock", before: .init(), after: links, original: [a: left, b: prior], result: [a: left, b: right])
        join.join = .init(moving: b, target: a)
        let result = CanvasArrangement.applying(join, to: workspace, origin: .zero, scale: 1)
        let members = CanvasGeometry.members(in: result.items)
        XCTAssertEqual(members.first { $0.id == b }?.groups, [named])
        XCTAssertEqual(members.first { $0.id == c }?.frame, bystander)
        var edit = CanvasArrangement(result)
        edit.moveWindow(b, into: nil, by: CGVector(dx: 50, dy: 0))
        XCTAssertEqual(edit.workspace.arrangement?.groups[group]?.frame, left.union(right).offsetBy(dx: 50, dy: 0))
        XCTAssertEqual(CanvasGeometry.members(in: edit.workspace.items).first { $0.id == b }?.groups, [named])
        edit.resize(a, to: CGSize(width: 240, height: 200))
        XCTAssertEqual(edit.workspace.arrangement?.groups[group]?.frame.size, CGSize(width: 480, height: 200))
        XCTAssertEqual(Set(edit.workspace.liveCanvasMembers), [a, b])
        let removed = try XCTUnwrap(CanvasArrangement.removingMember(a, from: edit.workspace, scale: 1))
        XCTAssertNil(removed.arrangement)
        let kept = CanvasGeometry.members(in: edit.workspace.items).filter { $0.id != a }
        XCTAssertEqual(CanvasGeometry.members(in: removed.items), kept)
        XCTAssertNil(CanvasArrangement.removingMember(a, from: removed, scale: 1))
        XCTAssertEqual(edit.workspace.arrangement?.groups[group]?.tree, tree)
        edit.undo()
        edit.undo()
        XCTAssertEqual(edit.workspace, result)
        edit.remove([a])
        XCTAssertNil(edit.workspace.arrangement)
        XCTAssertEqual(edit.workspace.items.flatMap(\.windowIDs), [c])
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

    func testOneMeasuredMinimumFitsOnlyTheAffectedPairAndLeavesTheParentAlone() throws {
        let saved = try sample()
        let visit = try XCTUnwrap(saved.fit([a, c], in: small, scale: 1, limits: [:], zoom: true))
        let frames = visit.layout.arrangement.frames(scale: 1)
        var size = try XCTUnwrap(frames[a]?.size)
        size.width += 45
        let adjusted = try XCTUnwrap(visit.accommodating(a, observed: size, original: frames))
        XCTAssertEqual(adjusted.result[a]?.size, size)
        XCTAssertEqual(adjusted.result[a]?.maxX, adjusted.result[c]?.minX)
        XCTAssertEqual(adjusted.after.frames(scale: 1), adjusted.result)
        XCTAssertEqual(visit.layout.arrangement.frames(scale: 1), frames)
        XCTAssertNil(visit.accommodating(a, observed: CGSize(width: 1200, height: 400), original: frames))
    }

    func testSmallerDisplayFitsBothMeasuredWidthsWithoutChangingSavedShares() throws {
        let area = CGRect(x: 0, y: 25, width: 1280, height: 840)
        let frame = CGRect(x: 55, y: 125, width: 790, height: 263)
        let tree = DockTree.split(horizontal: true, share: 0.5, first: .window(a), second: .window(b))
        let links = DockArrangement(groups: [group: DockLayout(frame: frame, tree: tree)])
        let original = links.frames(scale: 1)
        let stack = [a, b].map { WindowPlacement(windowID: $0, frame: original[$0]!) }
        let visit = try XCTUnwrap(WorkingLayout.capture(stack, primary: a, links: links, area: area, scale: 1))
        let first = try XCTUnwrap(visit.accommodating(a, observed: CGSize(width: 500, height: 263), original: original))
        XCTAssertEqual(first.result[b]?.width, 290)
        let limits = [a: CGSize(width: 500, height: 1)]
        let second = try XCTUnwrap(visit.accommodating(b, observed: CGSize(width: 620, height: 310),
                                                     original: original, limits: limits))
        XCTAssertEqual(second.result[a], CGRect(x: 55, y: 125, width: 500, height: 310))
        XCTAssertEqual(second.result[b], CGRect(x: 555, y: 125, width: 620, height: 310))
        XCTAssertEqual(second.after.frames(scale: 1), second.result)
        XCTAssertEqual(visit.layout.arrangement, links)
        XCTAssertNil(visit.accommodating(b, observed: CGSize(width: 800, height: 310), original: original, limits: limits))
    }

    func testRefitCanLearnWidthThenHeightWithoutRepeatingARefusal() throws {
        let width = (a, CGSize(width: 390, height: 448), CGSize(width: 574, height: 448))
        let height = (a, CGSize(width: 1280, height: 200), CGSize(width: 1280, height: 248))
        let other = (b, CGSize(width: 400, height: 263), CGSize(width: 720, height: 448))
        let limits = try XCTUnwrap(WorkingLayout.measuredLimits([width, other, height]))
        XCTAssertEqual(limits[a], CGSize(width: 574, height: 248))
        XCTAssertEqual(limits[b], other.2)
        XCTAssertNil(WorkingLayout.measuredLimits([width, other, width]))
        XCTAssertNil(WorkingLayout.measuredLimits([height, width, height]))
    }

    func testRecallSeparatesOnlyWhenActualNeighborsCannotShareTheWidth() throws {
        let area = CGRect(x: 0, y: 25, width: 2560, height: 1320)
        let pair = DockLayout(frame: CGRect(x: 110, y: 115, width: 1580, height: 525),
                              tree: .split(horizontal: true, share: 780 / 1580, first: .window(a), second: .window(b)))
        let links = DockArrangement(groups: [group: pair])
        let original = links.frames(scale: 1)
        let stack = [a, b].map { WindowPlacement(windowID: $0, frame: original[$0]!) }
        let saved = try XCTUnwrap(WorkingLayout.capture(stack, primary: a, links: links, area: area, scale: 1))
        let limits = [a: CGSize(width: 574, height: 263), b: CGSize(width: 720, height: 448)]
        for width: CGFloat in [1280, 1294, 1600] {
            let smaller = CGRect(x: 0, y: 69, width: width, height: 806)
            let visit = try XCTUnwrap(saved.fit([a, b], in: smaller, scale: 1, limits: [:], zoom: false))
            XCTAssertTrue(visit.scaledDown)
            let adapted = try XCTUnwrap(visit.refitting(original, limits: limits))
            XCTAssertEqual(adapted.after.groups[group] != nil, width >= 1294)
            let first = try XCTUnwrap(adapted.result[a]), second = try XCTUnwrap(adapted.result[b])
            XCTAssertTrue(smaller.contains(first) && smaller.contains(second))
            XCTAssertTrue(first.intersection(second).isEmpty)
            XCTAssertGreaterThanOrEqual(first.width, 574)
            XCTAssertGreaterThanOrEqual(second.width, 720)
            XCTAssertGreaterThanOrEqual(second.height, 448)
        }
        XCTAssertEqual(saved.layout.arrangement, links)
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

    func testWideReferenceFitsAboveThreeNarrowDocumentsWithoutCoveringAny() throws {
        let ids = [a, b, c, UUID()]
        let stack = ids.enumerated().map { index, id in
            WindowPlacement(windowID: id, frame: small.offsetBy(dx: CGFloat(index), dy: CGFloat(index)))
        }
        let saved = try XCTUnwrap(WorkingLayout.capture(stack, primary: b, links: .init(), area: small, scale: 1))
        let limits = Dictionary(uniqueKeysWithValues: ids.map {
            ($0, $0 == a ? CGSize(width: 800, height: 200) : CGSize(width: 280, height: 380))
        })
        let live = try XCTUnwrap(saved.fit(Set(ids), in: small, scale: 1, limits: limits, zoom: true))
        XCTAssertFalse(live.overlaps)
        XCTAssertTrue(live.previewOnly.isEmpty)
        for item in live.placements {
            XCTAssertTrue(small.contains(item.frame))
            XCTAssertGreaterThanOrEqual(item.frame.width, limits[item.windowID]!.width)
            XCTAssertGreaterThanOrEqual(item.frame.height, limits[item.windowID]!.height)
            for other in live.placements where other.windowID != item.windowID {
                XCTAssertTrue(item.frame.intersection(other.frame).isEmpty)
            }
        }
    }

    func testFourDocumentsKeepOnlyTheUnavoidableOverlap() throws {
        let d = UUID()
        let area = CGRect(x: 0, y: 69, width: 1280, height: 825)
        let placements = [a, b, c, d].enumerated().map { index, id in
            WindowPlacement(windowID: id, frame: CGRect(x: (index % 2) * 500, y: (index / 2) * 270,
                                                       width: 400, height: 240))
        }
        let saved = try XCTUnwrap(WorkingLayout.capture(placements, primary: b, links: DockArrangement(),
                                                       area: CGRect(x: 0, y: 0, width: 1600, height: 1000), scale: 1))
        let limits = [a: CGSize(width: 574, height: 263), b: CGSize(width: 720, height: 448),
                      c: CGSize(width: 708, height: 200), d: CGSize(width: 240, height: 150)]
        let pair = DockLayout(frame: area, tree: .split(horizontal: true, share: 0.5, first: .window(a), second: .window(b)))
        XCTAssertNil(pair.plan(limits: limits, scale: 1), "A real split cannot use the overlap allowance")
        let visit = try XCTUnwrap(saved.fit([a, b, c, d], in: area, scale: 1, limits: limits, zoom: false))
        XCTAssertTrue(visit.overlaps)
        XCTAssertTrue(visit.layout.arrangement.groups.isEmpty)
        let frames = visit.placements.map(\.frame)
        XCTAssertEqual(frames.count, 4)
        for i in frames.indices {
            XCTAssertTrue(area.contains(frames[i]))
            for j in 0..<i {
                let overlap = frames[i].intersection(frames[j])
                if i == 1 && j == 0 { XCTAssertEqual(overlap.width, 14) }
                else { XCTAssertTrue(overlap.isEmpty) }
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
