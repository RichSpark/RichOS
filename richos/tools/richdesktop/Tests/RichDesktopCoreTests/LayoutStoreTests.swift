import XCTest
@testable import RichDesktopCore

final class LayoutStoreTests: XCTestCase {
    func testDesktopKeepsTheReopenableKindEvenBeforeBookmarkCapture() throws {
        let pdf = URL(fileURLWithPath: "/Documents/Example.pdf")
        let page = try XCTUnwrap(URL(string: "https://example.org/reference"))
        let sources = [WindowSource.reference(for: "viewer", document: pdf),
                       WindowSource.reference(for: "browser", document: page),
                       WindowSource.reference(for: "editor", document: nil),
                       WindowSource.reference(for: "editor", document: URL(string: "custom:opaque"))]
        let saved = try JSONDecoder().decode([WindowSource].self, from: JSONEncoder().encode(sources))
        XCTAssertEqual(saved.map(\.kind), [.document, .web, .application, .application])
        XCTAssertEqual(saved.map(\.url), [pdf, page, nil, nil])
    }

    func testSuiteRecallRequiresExactOwnerSnapshotButIgnoresObjectKeyOrder() {
        func source(_ json: String, owner: String = "files") -> WindowSource {
            WindowSource(kind: .richFiles, bundleIdentifier: owner, suiteState: Data(json.utf8))
        }
        let saved = source(#"{"session":"one","shelf":[1,2]}"#)
        XCTAssertTrue(saved.matchesSuiteSnapshot(source(#"{"shelf":[1,2],"session":"one"}"#)))
        XCTAssertFalse(saved.matchesSuiteSnapshot(source(#"{"session":"two","shelf":[1,2]}"#)))
        XCTAssertFalse(saved.matchesSuiteSnapshot(source(#"{"session":"one","shelf":[2,1]}"#)))
        XCTAssertFalse(saved.matchesSuiteSnapshot(source(#"{"session":"one","shelf":[1,2]}"#, owner: "other")))
        for invalid in ["", "{}", "[]", "broken"] {
            XCTAssertFalse(source(invalid).matchesSuiteSnapshot(source(invalid)))
        }
    }

    private var folder: URL!
    private var store: WorkspaceStore { WorkspaceStore(file: folder.appendingPathComponent("Workspaces.json")) }

    override func setUp() {
        folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    }

    override func tearDown() { try? FileManager.default.removeItem(at: folder) }

    private func framing() -> DesktopFraming {
        let source = WindowSource(kind: .application, bundleIdentifier: "app.fixture")
        let size = CGSize(width: 450, height: 520)
        let a = WorkspaceWindow(label: "A", source: source, nativeSize: size)
        let b = WorkspaceWindow(label: "B", source: source, nativeSize: size)
        let group = DockLayout(frame: CGRect(x: -1200, y: 50, width: 900, height: 520),
                               tree: .split(horizontal: true, share: 0.5, first: .window(a.id), second: .window(b.id)))
        let links = DockArrangement(groups: [UUID(): group], looseSizes: [a.id: size, b.id: size])
        let frames = links.frames(scale: 2)
        let layout = SavedLayout(area: CGRect(x: -1440, y: 25, width: 1440, height: 800), scale: 2,
                                 primary: b.id, arrangement: links)
        let view = SavedView(name: "Morning", placements: [b,a].map {
            WindowPlacement(windowID: $0.id, frame: frames[$0.id]!, source: source)
        }, layout: layout)
        return DesktopFraming(windows: [a,b], view: view)
    }

    func testReconnectUpdatesOnlyTheChosenDesktopSnapshotAndKeepsItsLinks() throws {
        let first = framing(), other = framing()
        var library = WorkspaceLibrary()
        library.desktopViews = [first, other]
        XCTAssertEqual(library.destinations.map(\.id), [first.id, other.id])
        XCTAssertTrue(library.workspaces.isEmpty)
        let attachment = WorkspaceWindow.Attachment(process: 44, launched: Date(timeIntervalSince1970: 120), number: 10)
        XCTAssertTrue(library.updateMembers(in: first.id) { workspace in
            workspace.windows[0].attachment = attachment
            return true
        })
        XCTAssertFalse(library.updateMembers(in: UUID()) { _ in XCTFail("unknown owner"); return true })
        try store.save(library)
        let restored = try store.load()
        XCTAssertEqual(restored.desktopViews?.first?.windows.first?.attachment, attachment)
        XCTAssertEqual(restored.desktopViews?.first?.view, first.view)
        XCTAssertEqual(restored.desktopViews?.last, other)
        XCTAssertTrue(restored.workspaces.isEmpty)
    }

    func testLastCompatibleBytesSurviveExactlyAndVersionNeverRegresses() throws {
        let old = try store.save(WorkspaceLibrary(savedPlaces: [.init(name: "Desk", kind: .desktop)]))
        XCTAssertEqual(old.version, 1)
        XCTAssertFalse(FileManager.default.fileExists(atPath: store.backup.path))
        let bytes = try Data(contentsOf: store.file)
        var changed = old
        changed.desktopViews = [framing(), framing()]
        let upgraded = try store.save(changed, replacing: old)
        XCTAssertEqual(upgraded.version, 2)
        XCTAssertEqual(try store.load(), upgraded)
        XCTAssertEqual(try Data(contentsOf: store.backup), bytes)
        XCTAssertEqual(try store.save(old).version, 2)
        XCTAssertEqual(try Data(contentsOf: store.backup), bytes)
    }

    func testFirstSavedLayoutUsesTheCurrentVersionWithoutAMigrationBackup() throws {
        var library = WorkspaceLibrary()
        library.desktopViews = [framing()]
        let saved = try store.save(library, replacing: WorkspaceLibrary())
        XCTAssertEqual(saved.version, WorkspaceLibrary.currentVersion)
        XCTAssertEqual(try store.load(), saved)
        XCTAssertFalse(FileManager.default.fileExists(atPath: store.backup.path))
    }

    func testBadBackupAndStaleWriterLeaveGoodBytesAndAllowRetry() throws {
        let old = try store.save(WorkspaceLibrary())
        let bytes = try Data(contentsOf: store.file)
        var changed = old
        changed.desktopViews = [framing()]
        try Data("other".utf8).write(to: store.backup)
        XCTAssertThrowsError(try store.save(changed))
        XCTAssertEqual(try Data(contentsOf: store.file), bytes)
        try bytes.write(to: store.backup)
        let saved = try store.save(changed, replacing: old)
        XCTAssertThrowsError(try store.save(old, replacing: old))
        XCTAssertEqual(try store.load(), saved)
    }

    func testRejectIncompatibleAndUnknownFieldsEvenWhenSavingOverThem() throws {
        try store.save(WorkspaceLibrary())
        for text in ["broken", #"{"version":999,"workspaces":[]}"#,
                     #"{"version":1,"workspaces":[],"desktopViews":[]}"#,
                     #"{"version":1,"workspaces":[],"future":{"keep":1}}"#] {
            let bytes = Data(text.utf8)
            try bytes.write(to: store.file)
            XCTAssertThrowsError(try store.load())
            XCTAssertThrowsError(try store.save(WorkspaceLibrary()))
            XCTAssertEqual(try Data(contentsOf: store.file), bytes)
        }
    }

    func testRejectDuplicateIdentityAndSplitThatDisagreesWithSavedPicture() throws {
        let old = try store.save(WorkspaceLibrary())
        var changed = old
        var bad = framing()
        changed.desktopViews = [bad, bad]
        XCTAssertThrowsError(try store.save(changed))
        bad.view.placements[0].frame.origin.x += 3
        changed.desktopViews = [bad]
        XCTAssertThrowsError(try store.save(changed))
        XCTAssertEqual(try store.load(), old)
        XCTAssertFalse(FileManager.default.fileExists(atPath: store.backup.path))
    }
}
