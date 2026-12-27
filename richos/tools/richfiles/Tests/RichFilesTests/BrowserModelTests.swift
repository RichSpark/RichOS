import AppKit
import Combine
import Foundation
import RichFilesCore
import XCTest
@testable import RichFiles

final class BrowserModelTests: XCTestCase {
    func testBackspaceAndDeleteUseDifferentCommandsInBothPresets() throws {
        func chord(_ code: UInt16, flags: NSEvent.ModifierFlags = []) throws -> BrowserShortcut {
            let characters = code == 51 ? "\u{7f}" : "\u{f728}"
            let event = try XCTUnwrap(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: flags,
                timestamp: 0, windowNumber: 0, context: nil, characters: characters,
                charactersIgnoringModifiers: characters, isARepeat: false, keyCode: code))
            return BrowserShortcut(event: event, modifiers: flags)
        }

        for windows in [true, false] {
            let preset = BrowserShortcut.preset(windows)
            XCTAssertEqual(preset[try chord(51)], .back)
            XCTAssertEqual(preset[try chord(117)], .trash)
            XCTAssertEqual(preset[try chord(51, flags: .command)], .trash)
            XCTAssertEqual(try chord(51, flags: .control), BrowserShortcut("Control+Delete"))
        }
    }

    @MainActor
    func testOpeningFolderShowsFeedbackBeforeSlowResolutionFinishes() async throws {
        let folder = FileManager.default.temporaryDirectory.resolvingSymlinksInPath()
            .appendingPathComponent("RichFilesSlowFolder-\(UUID().uuidString)", isDirectory: true)
        let child = folder.appendingPathComponent("Child", isDirectory: true)
        try FileManager.default.createDirectory(at: child, withIntermediateDirectories: true)
        let match = child.appendingPathComponent("Élan.txt")
        try Data().write(to: match)
        try Data().write(to: child.appendingPathComponent("Else.txt"))
        defer { try? FileManager.default.removeItem(at: folder) }

        let resolving = expectation(description: "folder resolution started")
        let result = DispatchSemaphore(value: 0)
        let model = BrowserModel(start: folder, resolveFolder: { url in
            resolving.fulfill()
            guard result.wait(timeout: .now() + 5) == .success else { throw ListingTimeout() }
            return url
        })
        defer { result.signal() }

        model.openFolder(child)
        await fulfillment(of: [resolving], timeout: 3)
        XCTAssertTrue(model.openingFolder)
        XCTAssertEqual(model.folder.path, folder.standardizedFileURL.path)
        model.selected = [child]
        XCTAssertEqual(model.selected, [child])
        XCTAssertTrue(model.typeToSelect("E", at: 10))
        XCTAssertTrue(model.typeToSelect("l", at: 10.1))
        XCTAssertTrue(model.typeToSelect("a", at: 10.2))
        XCTAssertEqual(model.selected, [child])
        result.signal()
        try await waitForListing(model, at: child)
        XCTAssertEqual(model.folder.path, child.standardizedFileURL.path)
        XCTAssertFalse(model.openingFolder)
        let expected = try FileReference(url: match).identity
        let selected = try model.selected.map { try FileReference(url: $0).identity }
        XCTAssertEqual(selected, [expected])
        XCTAssertEqual(try FileReference(url: XCTUnwrap(model.selection.scrollRequest?.item)).identity, expected)
    }

    @MainActor
    func testTypeSelectionWaitsForTheFirstMatchInTheCompleteSortOrder() throws {
        let temporary = try XCTUnwrap(ProcessInfo.processInfo.environment["TMPDIR"])
        let root = URL(fileURLWithPath: temporary, isDirectory: true)
            .appendingPathComponent("RichFilesSelectionOrder-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: root) }

        let first = root.appendingPathComponent("notes-1.txt")
        let later = root.appendingPathComponent("notes-8.txt")
        try Data().write(to: first)
        try Data().write(to: later)
        let ordered = try [first, later].map(FileEntry.init(url:))
        let report = try DirectoryReader.scan(root) { _ in }
        let model = BrowserModel(start: root)
        XCTAssertTrue(model.busy)
        XCTAssertTrue(model.typeToSelect("n", at: 10))
        model.apply(.init(entries: [ordered[1]]))
        XCTAssertTrue(model.typeToSelect("o", at: 10.1))
        XCTAssertTrue(model.selected.isEmpty, "An early batch cannot decide the first match")

        model.apply(.init(entries: ordered, report: report))
        XCTAssertEqual(model.selected, [ordered[0].id])
        XCTAssertEqual(model.selection.scrollRequest?.item, ordered[0].id)
    }

    /// The CEO's case of 2026-12-27: he downloads to the Desktop while RichFiles shows it.
    @MainActor
    func testAnOpenFolderShowsWhatOtherAppsChangeWithoutARefresh() async throws {
        let root = FileManager.default.temporaryDirectory.resolvingSymlinksInPath()
            .appendingPathComponent("RichFilesWatch-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        for name in ["a.txt", "b.txt"] { try Data().write(to: root.appendingPathComponent(name)) }
        let model = BrowserModel(start: root)
        func until(_ names: [String], line: UInt = #line) async throws {
            let deadline = Date().addingTimeInterval(10)
            while Set(model.entries.map(\.name)) != Set(names) || model.busy {
                guard Date() < deadline else {
                    return XCTFail("shows \(model.entries.map(\.name)), expected \(names)", line: line)
                }
                try await Task.sleep(for: .milliseconds(10))
            }
        }
        try await until(["a.txt", "b.txt"])
        model.selected = Set(model.entries.map(\.url))
        var restarted = false
        let watching = model.$busy.dropFirst().sink { if $0 { restarted = true } }
        defer { watching.cancel() }

        let partial = root.appendingPathComponent("c.png.crdownload")
        try Data("x".utf8).write(to: partial)
        try await until(["a.txt", "b.txt", "c.png.crdownload"])
        try FileManager.default.moveItem(at: partial, to: root.appendingPathComponent("c.png"))
        try await until(["a.txt", "b.txt", "c.png"])
        XCTAssertEqual(Set(model.selected.map(\.lastPathComponent)), ["a.txt", "b.txt"], "the selection stays")
        try FileManager.default.removeItem(at: root.appendingPathComponent("b.txt"))
        try await until(["a.txt", "c.png"])
        XCTAssertEqual(model.selected.map(\.lastPathComponent), ["a.txt"])
        XCTAssertEqual(model.status, "2 items")
        XCTAssertFalse(restarted, "the rows on screen stay until the new listing replaces them")
    }

    func testCustomShortcutsKeepSystemKeysAndOtherActionsAvailable() throws {
        XCTAssertEqual(BrowserShortcut("Ctrl+L").flatMap { BrowserShortcut.preset(true)[$0] }, .address)
        XCTAssertEqual(BrowserShortcut("Command+L").flatMap { BrowserShortcut.preset(false)[$0] }, .address)
        XCTAssertThrowsError(try BrowserShortcut.assign("Command+Q", to: .copyPath, in: [:]))
        XCTAssertThrowsError(try BrowserShortcut.assign("Ctrl+C", to: .copyPath, in: [:]))
        XCTAssertThrowsError(try BrowserShortcut.assign("J", to: .copyPath, in: [:]))
        let mapped = try BrowserShortcut.assign("Shift+Control+j", to: .copyPath, in: [:])
        XCTAssertEqual(mapped[.copyPath]?.label, "Control+Shift+J")
        XCTAssertEqual(try BrowserShortcut.load(JSONEncoder().encode(mapped)), mapped)
        XCTAssertThrowsError(try BrowserShortcut.assign("Ctrl+Shift+J", to: .compareFolders, in: mapped))
    }

    func testFolderRevealChoosesNearestRootAndIncludesOnlyTheNeededHiddenChild() async throws {
        let root = FileManager.default.temporaryDirectory.resolvingSymlinksInPath()
            .appendingPathComponent("RichFilesTree-\(UUID().uuidString)", isDirectory: true)
        let project = root.appendingPathComponent("Project", isDirectory: true)
        let hidden = project.appendingPathComponent(".Private", isDirectory: true)
        let current = hidden.appendingPathComponent("Notes", isDirectory: true)
        try FileManager.default.createDirectory(at: current, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        for child in [".Other", "Visible"] {
            try FileManager.default.createDirectory(at: project.appendingPathComponent(child),
                                                    withIntermediateDirectories: false)
        }

        let reveal = try XCTUnwrap(FolderTreeReveal(folder: current, roots: [root, project]))
        XCTAssertEqual(reveal.root, project.path)
        XCTAssertEqual(reveal.nextChild, [project.path: hidden.lastPathComponent, hidden.path: current.lastPathComponent])
        let children = try await BrowserModel.folderChildren(of: project, revealing: reveal.nextChild[project.path])
        XCTAssertEqual(Set(children.map(\.name)), [".Private", "Visible"])
        let revealed = try XCTUnwrap(children.first { $0.name == hidden.lastPathComponent })
        let next = reveal.nextChild[revealed.url.standardizedFileURL.path]
        XCTAssertEqual(next, current.lastPathComponent)
        let grandchildren = try await BrowserModel.folderChildren(of: revealed.url, revealing: next)
        XCTAssertEqual(grandchildren.map(\.name), [current.lastPathComponent])
        let visible = try await BrowserModel.folderChildren(of: project)
        XCTAssertEqual(visible.map(\.name), ["Visible"])
    }

    @MainActor
    func testHandoffRecognizesOnlyTheExpectedAppAndTicketURL() throws {
        let id = UUID()
        let url = try XCTUnwrap(URL(string: "richfiles-workspace://receive/\(id.uuidString)"))
        XCTAssertEqual(WorkspaceHandoff.ticketID(from: url), id)
        let extra = try XCTUnwrap(URL(string: url.absoluteString + "?extra=true"))
        XCTAssertNil(WorkspaceHandoff.ticketID(from: extra))
    }

    @MainActor
    func testGitHandoffKeepsTheSourceWhenNavigatingInsideItsRepositoryDuringLoad() throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("RichFilesGitHandoff-\(UUID().uuidString)", isDirectory: true)
        let child = directory.appendingPathComponent("Child", isDirectory: true)
        let administration = directory.appendingPathComponent(".git", isDirectory: true)
        for folder in [child, administration] {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        }
        defer { try? FileManager.default.removeItem(at: directory) }

        let git = GitPanelModel()
        let snapshot = GitPanelSnapshot(threadId: "source", chatName: "Recorded chat", capturedAt: Date(),
                                        repository: try FileReference(url: directory),
                                        administration: try FileReference(url: administration),
                                        lands: [], allOnMain: false, commit: nil, path: nil)
        let startingFolder = directory.deletingLastPathComponent()
        git.startSnapshot(snapshot, folder: startingFolder)
        git.follow(startingFolder)
        git.follow(directory)
        XCTAssertEqual(git.snapshot, snapshot)
        XCTAssertEqual(git.scope, .chat)

        git.startSnapshot(snapshot, folder: child)
        git.follow(directory)
        XCTAssertEqual(git.snapshot, snapshot)
        XCTAssertEqual(git.scope, .chat)

        git.follow(directory.deletingLastPathComponent())
        XCTAssertNil(git.snapshot)
        XCTAssertEqual(git.scope, .all)
        git.close()
    }

    @MainActor
    func testGitFocusRefreshKeepsUnavailableComparisonNotice() async throws {
        let git = try XCTUnwrap(GitPanelModel.localGit())
        let root = FileManager.default.temporaryDirectory.resolvingSymlinksInPath()
            .appendingPathComponent("RichFilesGitFocus-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: root) }

        @discardableResult func run(_ arguments: String...) throws -> String {
            let command = Process()
            let output = Pipe()
            command.executableURL = git
            command.currentDirectoryURL = root
            command.environment = ["PATH": "/usr/bin:/bin", "GIT_CONFIG_NOSYSTEM": "1", "GIT_CONFIG_GLOBAL": "/dev/null"]
            command.arguments = arguments
            command.standardOutput = output
            try command.run()
            let data = output.fileHandleForReading.readDataToEndOfFile()
            command.waitUntilExit()
            guard command.terminationStatus == 0 else { throw CocoaError(.fileWriteUnknown) }
            return String(decoding: data, as: UTF8.self).trimmingCharacters(in: .newlines)
        }
        try run("init", "-b", "main")
        try run("-c", "user.name=Example", "-c", "user.email=example@example.test", "commit", "--allow-empty", "-m", "First")
        let tip = try run("rev-parse", "HEAD")
        let repo = try GitRepository(folder: root, git: git)
        let missingPath = "missing.md"

        for commit: String? in [nil, tip] {
            let model = GitPanelModel()
            let snapshot = GitPanelSnapshot(threadId: nil, chatName: "", capturedAt: Date(),
                                            repository: repo.identity, administration: repo.administration,
                                            lands: nil, allOnMain: true, commit: commit, path: missingPath)
            func waitForHistory() async {
                // Published results prove completion. The deadline only stops a hung fixture.
                let finished = expectation(description: "Git history and optional comparison finished")
                let observation = model.objectWillChange.sink { _ in
                    Task { @MainActor in
                        guard !model.loading, model.repository != nil,
                              commit == nil || model.comparison != nil || model.detailMessage != nil else { return }
                        finished.fulfill()
                    }
                }
                finished.assertForOverFulfill = false
                defer { observation.cancel() }
                await fulfillment(of: [finished], timeout: 10)
            }

            model.startSnapshot(snapshot, folder: root)
            await waitForHistory()
            XCTAssertEqual(model.unavailableComparisonPath, missingPath)

            model.refreshOnWindowFocus()
            XCTAssertTrue(model.loading)
            XCTAssertEqual(model.unavailableComparisonPath, missingPath)
            await waitForHistory()
            XCTAssertEqual(model.unavailableComparisonPath, missingPath)
            XCTAssertNil(model.selectedFile)
            model.select(try XCTUnwrap(model.commits.first))
            XCTAssertNil(model.unavailableComparisonPath)
            model.close()
        }
    }

    @MainActor
    func testNamedSplitWorkspaceRestoresBothPanesAndTheActiveTab() async throws {
        let temporary = try XCTUnwrap(ProcessInfo.processInfo.environment["TMPDIR"])
        let root = URL(fileURLWithPath: temporary, isDirectory: true)
            .resolvingSymlinksInPath().appendingPathComponent("RichFilesSplit-\(UUID().uuidString)", isDirectory: true)
        let first = root.appendingPathComponent("First", isDirectory: true)
        let second = root.appendingPathComponent("Second", isDirectory: true)
        for folder in [first, second] {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        }
        defer { try? FileManager.default.removeItem(at: root) }
        let domain = "app.richos.richfiles.tests.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: domain))
        defer { defaults.removePersistentDomain(forName: domain) }

        let window = WindowWorkspace(start: root, defaults: defaults)
        window.toggleSplit()
        window.primary.newTab(first)
        let secondary = try XCTUnwrap(window.secondary)
        secondary.newTab(second)
        window.select(.secondary)
        try await waitForListing(secondary, at: second)
        try window.primary.saveWorkspace(named: "Project", session: XCTUnwrap(window.sessionData()))

        let reopened = WindowWorkspace(start: root, defaults: defaults)
        let saved = try XCTUnwrap(reopened.primary.namedWorkspaces().first)
        XCTAssertTrue(reopened.restoreSession(saved.session))
        XCTAssertTrue(reopened.isSplit)
        XCTAssertEqual(reopened.active, .secondary)
        XCTAssertEqual(reopened.primary.tabs.count, 2)
        XCTAssertEqual(reopened.primary.folder.path, first.path)
        XCTAssertEqual(reopened.activeModel.tabs.count, 2)
        XCTAssertEqual(reopened.activeModel.folder.path, second.path)

        reopened.toggleSplit()
        XCTAssertTrue(reopened.activeModel === reopened.primary)
        reopened.toggleSplit()
        XCTAssertEqual(reopened.secondary?.folder.path, second.path)
        XCTAssertTrue(reopened.restoreSession(try XCTUnwrap(window.primary.sessionData())))
        XCTAssertFalse(reopened.isSplit)
        XCTAssertEqual(reopened.primary.folder.path, first.path)
    }

    @MainActor
    func testRevealingAnItemSelectsItsExactPathAndPreservesBackNavigation() async throws {
        let temporary = try XCTUnwrap(ProcessInfo.processInfo.environment["TMPDIR"])
        let root = URL(fileURLWithPath: temporary, isDirectory: true)
            .resolvingSymlinksInPath().appendingPathComponent("RichFilesReveal-\(UUID().uuidString)", isDirectory: true)
        let output = root.appendingPathComponent("Output", isDirectory: true)
        let photo = output.appendingPathComponent("Launch plan.PNG", isDirectory: false)
        try FileManager.default.createDirectory(at: output, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        try Data("fixture".utf8).write(to: photo)

        let model = BrowserModel(start: root)
        try await waitForListing(model, at: root)
        model.revealFile(photo)
        try await waitForListing(model, at: output)
        XCTAssertEqual(model.selected.map(\.path), [photo.path])
        XCTAssertEqual(model.scrollAnchor?.path, photo.path)
        model.goBack()
        try await waitForListing(model, at: root)
        XCTAssertTrue(model.selected.isEmpty)
    }

    @MainActor
    func testBackAndForwardKeepTheListViewportIndependentOfSelection() async throws {
        let temporary = try XCTUnwrap(ProcessInfo.processInfo.environment["TMPDIR"])
        let root = URL(fileURLWithPath: temporary, isDirectory: true)
            .resolvingSymlinksInPath().appendingPathComponent("RichFilesViewport-\(UUID().uuidString)", isDirectory: true)
        let alpha = root.appendingPathComponent("Alpha", isDirectory: true)
        let beta = root.appendingPathComponent("Beta", isDirectory: true)
        for folder in [alpha, beta] {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        }
        defer { try? FileManager.default.removeItem(at: root) }
        let selected = alpha.appendingPathComponent("Selected.txt")
        let firstInAlpha = alpha.appendingPathComponent("Alpha viewport.txt")
        let firstInBeta = beta.appendingPathComponent("Beta viewport.txt")
        for file in [selected, firstInAlpha, firstInBeta] { try Data().write(to: file) }

        let domain = "app.richos.richfiles.tests.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: domain))
        defer { defaults.removePersistentDomain(forName: domain) }
        let model = BrowserModel(start: alpha, defaults: defaults)
        try await waitForListing(model, at: alpha)
        model.selected = [selected]
        model.scrollAnchor = selected
        model.recordViewport(firstInAlpha, in: alpha, tab: model.currentTabID, mode: .list)
        model.openFolder(beta)
        try await waitForListing(model, at: beta)
        model.recordViewport(firstInBeta, in: beta, tab: model.currentTabID, mode: .list)
        model.recordViewport(firstInAlpha, in: alpha, tab: model.currentTabID, mode: .list)
        model.recordViewport(firstInAlpha, in: beta, tab: model.currentTabID, mode: .gallery)

        model.goBack()
        try await waitForListing(model, at: alpha)
        XCTAssertEqual(model.selected, [selected])
        XCTAssertEqual(model.scrollAnchor, firstInAlpha)
        model.goForward()
        try await waitForListing(model, at: beta)
        XCTAssertTrue(model.selected.isEmpty)
        XCTAssertEqual(model.scrollAnchor, firstInBeta)

        model.scrollAnchor = nil
        model.recordViewport(firstInBeta, in: beta, tab: model.currentTabID, mode: .list)
        model.refresh()
        try await waitForListing(model, at: beta)
        XCTAssertEqual(model.scrollAnchor, firstInBeta)
    }

    @MainActor
    func testCreatedItemStaysSelectedWhenTheMutationRefreshesItsFolder() async throws {
        let temporary = try XCTUnwrap(ProcessInfo.processInfo.environment["TMPDIR"])
        let root = URL(fileURLWithPath: temporary, isDirectory: true).resolvingSymlinksInPath()
            .appendingPathComponent("RichFilesCreateSelection-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: root) }
        let existing = root.appendingPathComponent("Existing.txt")
        try Data("existing".utf8).write(to: existing)

        let model = BrowserModel(start: root)
        try await waitForListing(model, at: root)
        let listed = try XCTUnwrap(model.entries.first)
        model.selected = [listed.id]
        model.refresh()
        try await waitForListing(model, at: root)
        XCTAssertEqual(model.selected, [listed.id])

        for (name, directory) in [("New Folder", true), ("New File.txt", false)] {
            let created = try FileOperations.createItem(in: root, named: name, directory: directory,
                                                        expectedFolder: nil, useAvailableName: true)
            XCTAssertFalse(model.entries.contains { $0.url.path == created.url.path })
            model.selectCreatedItem(created)
            model.refresh()
            try await waitForListing(model, at: root)
            XCTAssertEqual(model.selectedEntries.map(\.name), [name])
            XCTAssertEqual(model.selectedEntries.map(\.identity), [created.identity])
        }

        let created = try FileOperations.createItem(in: root, named: "Replaced.txt", directory: false,
                                                    expectedFolder: nil, useAvailableName: true)
        model.selectCreatedItem(created)
        let parked = root.appendingPathComponent("Original.txt")
        try FileManager.default.moveItem(at: created.url, to: parked)
        try Data("replacement".utf8).write(to: created.url)
        model.refresh()
        try await waitForListing(model, at: root)
        XCTAssertTrue(model.selected.isEmpty)
        XCTAssertTrue(FileManager.default.fileExists(atPath: parked.path))
        XCTAssertEqual(try String(contentsOf: created.url, encoding: .utf8), "replacement")
    }

    @MainActor
    func testTransferRefreshSelectsOnlyMatchingArrivalsInTheReceivingVisit() async throws {
        let temporary = try XCTUnwrap(ProcessInfo.processInfo.environment["TMPDIR"])
        let root = URL(fileURLWithPath: temporary, isDirectory: true).resolvingSymlinksInPath()
            .appendingPathComponent("RichFilesTransferSelection-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: root) }
        let original = try FileOperations.createItem(in: root, named: "Middle.txt", directory: false,
                                                     expectedFolder: nil, useAvailableName: false)
        let receiver = BrowserModel(start: root)
        let otherPane = BrowserModel(start: root)
        for model in [receiver, otherPane] {
            try await waitForListing(model, at: root)
            model.selected = [try XCTUnwrap(model.entries.first?.url)]
        }

        let items = try ["A first.txt", "Z last.txt", "Replaced.txt"].map {
            try FileOperations.createItem(in: root, named: $0, directory: false,
                                          expectedFolder: nil, useAvailableName: false)
        }
        let replaced = try XCTUnwrap(items.last)
        let parked = root.appendingPathComponent("Parked.txt")
        try FileManager.default.moveItem(at: replaced.url, to: parked)
        try Data("different".utf8).write(to: replaced.url)
        let arrival = BrowserTransferArrival(visit: receiver.transferVisit, id: UUID(),
            started: ProcessInfo.processInfo.systemUptime, items: items)
        receiver.refresh(revealing: arrival)
        otherPane.refresh(revealing: arrival)
        try await waitForListing(receiver, at: root)
        try await waitForListing(otherPane, at: root)

        XCTAssertEqual(receiver.selectedEntries.map(\.identity), items.dropLast().map(\.identity))
        XCTAssertEqual(receiver.selection.cursor?.path, items[1].url.path)
        XCTAssertEqual(receiver.selection.rangeAnchor?.path, items[1].url.path)
        XCTAssertEqual(receiver.scrollAnchor?.path, items[1].url.path)
        XCTAssertEqual(receiver.selection.scrollRequest?.item.path, items[1].url.path)
        XCTAssertEqual(otherPane.selectedEntries.map(\.identity), [original.identity])

        receiver.newTab(root)
        try await waitForListing(receiver, at: root)
        receiver.refresh(revealing: arrival)
        try await waitForListing(receiver, at: root)
        XCTAssertTrue(receiver.selected.isEmpty)
    }

    @MainActor
    func testRefreshAndSessionDoNotSelectAnItemThatReusedTheSamePath() async throws {
        let root = FileManager.default.temporaryDirectory.resolvingSymlinksInPath()
            .appendingPathComponent("RichFilesSelectionIdentity-\(UUID().uuidString)", isDirectory: true)
        let file = root.appendingPathComponent("Selected.txt")
        let parked = root.appendingPathComponent("Original.txt")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: root) }
        try Data("old".utf8).write(to: file)

        let model = BrowserModel(start: root)
        try await waitForListing(model, at: root)
        model.selected = [try XCTUnwrap(model.entries.first?.id)]
        let session = try XCTUnwrap(model.sessionData())
        try FileManager.default.moveItem(at: file, to: parked)
        try Data("new".utf8).write(to: file)

        model.refresh()
        try await waitForListing(model, at: root)
        XCTAssertTrue(model.selected.isEmpty)
        XCTAssertEqual(Set(model.entries.map(\.name)), ["Selected.txt", "Original.txt"])
        XCTAssertTrue(model.restoreSession(session))
        try await waitForListing(model, at: root)
        XCTAssertTrue(model.selected.isEmpty)
        XCTAssertEqual(try String(contentsOf: parked, encoding: .utf8), "old")
        XCTAssertEqual(try String(contentsOf: file, encoding: .utf8), "new")
    }

    @MainActor
    func testMultipleListingBatchesKeepEveryFileInNaturalOrder() async throws {
        let temporary = try XCTUnwrap(ProcessInfo.processInfo.environment["TMPDIR"])
        let root = URL(fileURLWithPath: temporary, isDirectory: true)
            .appendingPathComponent("RichFilesBatched-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: root) }
        let expected = (1...385).map { "Photo\($0).PNG" }
        for name in expected.reversed() {
            try Data().write(to: root.appendingPathComponent(name))
        }

        let domain = "app.richos.richfiles.tests.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: domain))
        defer { defaults.removePersistentDomain(forName: domain) }
        let model = BrowserModel(start: root, defaults: defaults)
        try await waitForListing(model, at: root)
        XCTAssertEqual(model.entries.map(\.name), expected)
    }

    @MainActor
    func testTypeGroupingPersistsAndOlderViewPreferencesStillDecode() throws {
        let legacy = Data(#"{"mode":"List","column":"name","ascending":false,"foldersFirst":true,"iconSize":112}"#.utf8)
        var preferences = try JSONDecoder().decode(ViewPreferences.self, from: legacy)
        XCTAssertEqual(preferences.fileSort, FileSort(ascending: false))
        preferences.fileSort.groupByType = true
        let reopened = try JSONDecoder().decode(ViewPreferences.self, from: JSONEncoder().encode(preferences))
        XCTAssertEqual(reopened.fileSort, FileSort(ascending: false, groupByType: true))
    }

    @MainActor
    func testChangesFromTwoBrowsersPreserveEachOthersPreferences() throws {
        let temporary = try XCTUnwrap(ProcessInfo.processInfo.environment["TMPDIR"])
        let root = URL(fileURLWithPath: temporary, isDirectory: true)
            .appendingPathComponent("RichFilesPreferences-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: root) }
        let domain = "app.richos.richfiles.tests.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: domain))
        defer { defaults.removePersistentDomain(forName: domain) }
        let first = BrowserModel(start: root, defaults: defaults)
        let second = BrowserModel(start: root, defaults: defaults)

        first.viewMode = .details
        first.detailsLayout = Data("custom columns".utf8)
        first.addFavorite(root.appendingPathComponent("First"))
        second.iconSize = 96
        second.showHidden = true
        second.addFavorite(root.appendingPathComponent("Second"))

        let reopened = BrowserModel(start: root, defaults: defaults)
        XCTAssertEqual(reopened.viewMode, .details)
        XCTAssertEqual(reopened.detailsLayout, Data("custom columns".utf8))
        XCTAssertEqual(reopened.iconSize, 96)
        XCTAssertTrue(reopened.showHidden)
        XCTAssertEqual(reopened.favorites.map(\.lastPathComponent), ["First", "Second"])
    }

    @MainActor
    func testListDefaultNavigationSearchAndPreferences() async throws {
        let temporary = try XCTUnwrap(ProcessInfo.processInfo.environment["TMPDIR"])
        let root = URL(fileURLWithPath: temporary, isDirectory: true)
            .resolvingSymlinksInPath()
            .appendingPathComponent("RichFilesBrowser-\(UUID().uuidString)", isDirectory: true)
        let projects = root.appendingPathComponent("Projects", isDirectory: true)
        try FileManager.default.createDirectory(at: projects, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        for url in [
            root.appendingPathComponent("Report.TXT"),
            projects.appendingPathComponent("Photo.PNG"),
            projects.appendingPathComponent(".hidden.png"),
            projects.appendingPathComponent("Notes.md")
        ] {
            try Data("synthetic browser fixture".utf8).write(to: url)
        }

        let domain = "app.richos.richfiles.tests.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: domain))
        defer { defaults.removePersistentDomain(forName: domain) }
        let model = BrowserModel(start: root, defaults: defaults)
        let firstTab = model.currentTabID
        try await waitForListing(model, at: root)
        XCTAssertEqual(model.viewMode, .list)
        XCTAssertFalse(model.showHidden)
        XCTAssertEqual(Set(model.entries.map(\.name)), ["Projects", "Report.TXT"])
        let report = try XCTUnwrap(model.entries.first { $0.name == "Report.TXT" })
        model.selected = [report.id]
        model.scrollAnchor = report.id

        let suggestions = try await BrowserModel.addressSuggestions("Pro", relativeTo: root)
        XCTAssertEqual(suggestions.map(\.path), [projects.path])
        let children = try await BrowserModel.folderChildren(of: root)
        XCTAssertEqual(children.map(\.name), ["Projects"])
        model.openAddress("Projects")
        try await waitForListing(model, at: projects)
        XCTAssertTrue(model.canGoBack)
        XCTAssertTrue(model.selected.isEmpty)
        XCTAssertEqual(Set(model.entries.map(\.name)), ["Notes.md", "Photo.PNG"])
        let photo = try XCTUnwrap(model.entries.first { $0.name == "Photo.PNG" })
        model.selected = [photo.id]

        model.goBack()
        try await waitForListing(model, at: root)
        XCTAssertTrue(model.canGoForward)
        XCTAssertEqual(model.selected, [report.id])
        XCTAssertEqual(model.scrollAnchor, report.id)
        model.goForward()
        try await waitForListing(model, at: projects)
        XCTAssertEqual(model.selected, [photo.id])

        model.newTab(root)
        let searchTab = model.currentTabID
        XCTAssertNotEqual(searchTab, firstTab)
        XCTAssertEqual(model.tabs.count, 2)
        try await waitForListing(model, at: root)
        XCTAssertFalse(model.canGoBack)
        model.searchRecursively = false
        model.searchText = "*.png"
        model.submitSearch()
        try await waitForListing(model, at: root)
        XCTAssertTrue(model.searchActive)
        XCTAssertTrue(model.entries.isEmpty)
        model.searchRecursively = true
        try await waitForListing(model, at: root)
        XCTAssertEqual(model.entries.map(\.name), ["Photo.PNG"])
        model.showHidden = true
        try await waitForListing(model, at: root)
        XCTAssertEqual(Set(model.entries.map(\.name)), [".hidden.png", "Photo.PNG"])
        model.searchContent = true
        model.searchText = "synthetic browser fixture"
        model.submitSearch()
        try await waitForListing(model, at: root)
        XCTAssertEqual(Set(model.entries.map(\.name)), ["Notes.md", "Report.TXT"])
        XCTAssertEqual(model.scanReport?.contentCoverage?.searchedFiles, 2)
        XCTAssertEqual(model.scanReport?.contentCoverage?.skippedItems, 2)

        model.submitSearch(BrowserModel.SearchState(text: "*.png"), in: projects)
        try await waitForListing(model, at: projects)
        XCTAssertFalse(model.searchContent)
        XCTAssertEqual(Set(model.entries.map(\.name)), [".hidden.png", "Photo.PNG"])
        model.goBack()
        try await waitForListing(model, at: root)
        XCTAssertTrue(model.searchContent)
        XCTAssertEqual(Set(model.entries.map(\.name)), ["Notes.md", "Report.TXT"])

        model.switchTab(firstTab)
        try await waitForListing(model, at: projects)
        XCTAssertEqual(model.selected, [photo.id])
        XCTAssertFalse(model.searchActive)
        XCTAssertFalse(model.searchContent)
        let commonDetails = Data("global columns".utf8)
        let projectDetails = Data("project columns".utf8)
        model.detailsLayout = commonDetails
        model.setFolderViewOverride(true)
        model.detailsLayout = projectDetails
        model.viewMode = .icons
        model.iconSize = 96
        model.addFavorite(projects)

        model.switchTab(searchTab)
        try await waitForListing(model, at: root)
        XCTAssertEqual(model.viewMode, .list)
        XCTAssertEqual(model.detailsLayout, commonDetails)
        XCTAssertTrue(model.searchActive)
        XCTAssertTrue(model.searchContent)
        XCTAssertEqual(model.searchText, "synthetic browser fixture")
        XCTAssertEqual(Set(model.entries.map(\.name)), ["Notes.md", "Report.TXT"])

        try model.saveWorkspace(named: "  Project Documents  ")
        XCTAssertThrowsError(try model.saveWorkspace(named: "project documents"))
        let restored = BrowserModel(start: projects, defaults: defaults)
        let savedWorkspace = try XCTUnwrap(restored.namedWorkspaces().first)
        XCTAssertEqual(savedWorkspace.name, "Project Documents")
        XCTAssertTrue(restored.restoreSession(savedWorkspace.session))
        try await waitForListing(restored, at: root)
        XCTAssertEqual(restored.tabs.map { $0.folder.path }, [projects.path, root.path])
        XCTAssertEqual(restored.currentTabID, restored.tabs.last?.id)
        XCTAssertTrue(restored.searchContent)
        XCTAssertEqual(restored.searchText, "synthetic browser fixture")
        XCTAssertEqual(Set(restored.entries.map(\.name)), ["Notes.md", "Report.TXT"])
        restored.switchTab(try XCTUnwrap(restored.tabs.first?.id))
        try await waitForListing(restored, at: projects)
        XCTAssertEqual(restored.selected, [photo.id])
        XCTAssertTrue(restored.canGoBack)
        XCTAssertFalse(restored.restoreSession(Data("corrupt session".utf8)))
        restored.removeWorkspace(savedWorkspace.id)
        XCTAssertTrue(model.namedWorkspaces().isEmpty)

        model.closeTab(searchTab)
        try await waitForListing(model, at: projects)
        XCTAssertEqual(model.tabs.count, 1)
        XCTAssertEqual(model.currentTabID, firstTab)
        XCTAssertEqual(model.viewMode, .icons)

        let reopened = BrowserModel(start: projects, defaults: defaults)
        try await waitForListing(reopened, at: projects)
        XCTAssertTrue(reopened.remembersFolderView)
        XCTAssertEqual(reopened.detailsLayout, projectDetails)
        XCTAssertEqual(reopened.viewMode, .icons)
        XCTAssertEqual(reopened.iconSize, 96)
        XCTAssertTrue(reopened.showHidden)
        XCTAssertEqual(reopened.favorites.map(\.path), [projects.path])
        reopened.goUp()
        try await waitForListing(reopened, at: root)
        XCTAssertFalse(reopened.remembersFolderView)
        XCTAssertEqual(reopened.viewMode, .list)
    }

    @MainActor
    private func waitForListing(
        _ model: BrowserModel,
        at folder: URL,
        file: StaticString = #filePath,
        line: UInt = #line
    ) async throws {
        func complete() -> Bool {
            model.folder.path == folder.path && !model.busy && model.scanReport != nil
        }
        if complete() { return }

        // A published scan report proves completion. The deadline only stops a hung fixture.
        let finished = expectation(description: "Listing finished for \(folder.lastPathComponent)")
        var reached = false
        let observation = model.objectWillChange.sink { _ in
            Task { @MainActor in
                guard !reached, complete() else { return }
                reached = true
                finished.fulfill()
            }
        }
        defer { observation.cancel() }
        await fulfillment(of: [finished], timeout: 10)
        guard reached else {
            XCTFail("Listing did not finish. Browser status was \(model.status).", file: file, line: line)
            throw ListingTimeout()
        }
    }

    private struct ListingTimeout: Error {}
}
