import AppKit
import SwiftUI
import XCTest
@testable import RichFiles
@testable import RichFilesCore

/// The CEO's crash of 2026-12-21: cut a screenshot on the Desktop, paste it in the "RichOS ideas" tab, then
/// Refresh (or come back to that tab). The List view's columns differ in width, so a lazy stack placed the
/// ones it had not built at estimated positions, and the scroll back to a partly shown column never settled.
final class BrowserLayoutLoopTests: XCTestCase {
    /// Names drawn as wide as those in the reported folder (within 3 px), in date-created order.
    static let ideas = [
        "f0 nnnnnnnnnnnnnnnnnn.png", "f1 nn.svg", "f2 nnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnii.png",
        "f3 nnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnni.png",
        "f4 nnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnni.png", "f5 nnnnnnnnnnnnnnnnnnnnnnnn.png",
        "f6 nnnnnnnnnnnnnnnnnnnnnnnnni.png", "f7 nnnnnnnnnnnnnnnnnnnnnnnnnnnnn.png", "f8 nnnnnnnnnnnni.png",
        "f9 nnnnnnnnnnnnnnn.png", "f10 ni.svg", "f11 nnnnnnnnnnnnnnnn.png", "f12 nnnnnnnnnnnnnnnnnnnnnnnnnnnii.png",
        "f13 nnnnnnnnnnnnnnnnnnnnnnnnnnni.png", "f14 nnnnnnnnnnnnnnnnnnnnnnnnnnni.png",
        "f15 nnnnnnnnnnnnnnnnnnnnnnnnnnnii.png", "f16 nnnnnnnnnnnnnnnnnnnnnnnnnnnii.png",
        "f17 nnnnnnnnnnnnnnnnnnnnnnnnnnnn.png", "f18 nnnnnnnnnnnnnnnnnnnnnnnnnnnni.png",
        "f19 nnnnnnnnnnnnnnnnnnnnnnnnnnnni.png", "f20 nnnnnnnnnnnnnnnnnnnnnnnnnnnii.png",
        "f21 nnnnnnnnnnnnnnnnnnnnnnnnnnnni.png", "f22 nnnnnnnnnnnnnnnnnnnnnnnnnnnn.png",
        "f23 nnnnnnnnnnnnnnnnnnnnnnnnnnni.png", "f24 nnnnnnnnnnnnnnnnnnnnnnnnnnnnii.mov",
        "f25 nnnnnnnnnnnnnnnnnnnnnnnn.mov", "f26 nnnnnnnnnnnnnnnni.mov", "f27 nnnnnnnnnnnnnnnnnnnnnnnnnnnni.png",
        "f28 nnnnn.svg", "f29 nnnni.svg", "f30 nnnnn.svg", "f31 nnnnnnn.svg", "f32 nnnnnnn.svg",
        "f33 nnnnnnnnnnnnnnnnnnn.md", "f34 .webp", "f35 nnnnnnnnnnnnnnnnnnnnnnnnnnn.png",
        "f36 nnnnnnnnnnnnnnnnnnnnnnnnnnni.png", "f37 nnnnnnnnnnnnnnnnnnnnnnnnnnni.png",
        "f38 nnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnni.png", "f39 nnnnnnnnnnnnnnnnnnnnnnnnnnni.png",
        "f40 nnnnnnnnnnnnnnnnnnnni.png", "f41 nnnnnnnnnnnnni.png",
        "f42 nnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnni.jpg",
        "f43 nnnnnnnnnnnnnnnnnnnnnnnnnnni.png",
        "f44 nnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnni.jpg",
        "f45 nnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnni.jpg",
        "f46 nnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnni.jpg",
        "f47 nnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnni.png",
        "f48 nnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnni.png", "f49 nnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnni.png",
        "f50 nnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnii.png",
        "f51 nnnnnnnnnnnnnnnnnnnnnnnnnnni.png", "f52 nnnnnnnnnnnnnnnnnnnnnnnnnnni.png",
        "f53 nnnnnnnnnnnnnnnnnnnnnnnnnnnn.png", "f54 nnnnnnnnnnnnnnnnnnnnnnnnnnn.png", "f55 nnnnni.png",
        "f56 nnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnni.md", "f57 nnnnnii.mp3",
        "f58 nnnnnnnnnnnnnnnnnnnnnnnnnnni.md", "f59 nnnnnnnnnnnnnnnnnnnnnnnnnn.png",
        "f60 nnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnn.mov", "f61 nnnnnnnnnnnnnnnnnnnnnnnnnnnnnn.mov",
        "f62 nnnnnnnnnnnnnnnnnnnnnn.png", "f63 nnnnnnnnnnnnnnnnnnnnnnnnnnnni.png", "f64 nnnnnnnnnnnnnnnnnnnnni.png",
        "f65 nnnnnnnnnnnnnnni.png", "f66 nnnnnnnnnnnnnnnn.png", "f67 nnnnnnnnnnnnnnnnnnnnnnn.png",
        "f68 nnnnnnnnnnnnnnnnnnnnnnni.png", "f69 nnnnnnnnnnnnnnnnnnnnnnni.png"
    ]

    func testListBuildsTheColumnsThatReachIntoTheRange() {
        // 57 + 43 px of row chrome: four 100 px columns at 6, 118, 230 and 342.
        let layout = ListColumnLayout(names: ["a", "b", "c", "d"], rows: 1, measure: { _ in 57 })
        XCTAssertEqual(layout.starts, [6, 118, 230, 342])
        XCTAssertEqual(layout.columns(from: -50, to: 100), 0..<1)
        XCTAssertEqual(layout.columns(from: 110, to: 240), 1..<3)
        XCTAssertEqual(layout.columns(from: 0, to: 10_000), 0..<4)
        XCTAssertEqual(layout.columns(from: 500, to: 900), 0..<0)
    }

    func testListBuildsTheVisibleColumnsAfterAWidthOnlyResize() {
        // A 1440 pt window's primary pane (1171 pt) halved by Split View (583 pt) at the same offset.
        let layout = ListColumnLayout(names: (0..<500).map { "Project screenshot with notes \($0).png" },
                                      rows: 26, measure: { _ in 307 })
        let offset: CGFloat = 4000
        let step = ListColumnLayout.step(scrolledBy: offset)
        for viewport: CGFloat in [1171, 583, 1600] {
            let visible = layout.columns(from: offset, to: offset + viewport)
            let built = layout.builtColumns(step: step, viewport: viewport)
            XCTAssertFalse(visible.isEmpty)
            XCTAssertEqual(visible.clamped(to: built), visible, "viewport \(viewport): visible \(visible), built \(built)")
        }
    }

    @MainActor
    func testListColumnsKeepTheirPlacesAfterCutPasteAndRefresh() throws {
        let temporary = try XCTUnwrap(ProcessInfo.processInfo.environment["TMPDIR"])
        let root = URL(fileURLWithPath: temporary, isDirectory: true).resolvingSymlinksInPath()
            .appendingPathComponent("RichFilesListPlaces-\(UUID().uuidString)", isDirectory: true)
        let desktop = root.appendingPathComponent("Desktop", isDirectory: true)
        let ideas = desktop.appendingPathComponent("RichOS ideas", isDirectory: true)
        try FileManager.default.createDirectory(at: ideas, withIntermediateDirectories: true)
        let suite = "richfiles-list-places-\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        let board = NSPasteboard.withUniqueName()
        defer {
            board.releaseGlobally()
            defaults.removePersistentDomain(forName: suite)
            try? FileManager.default.removeItem(at: root)
        }
        defaults.set(Data(#"{"global":{"groupByType":false,"mode":"List","ascending":true,"foldersFirst":true,"column":"created","iconSize":112},"folders":{},"favorites":[],"showHidden":true}"#.utf8),
                     forKey: "browser-preferences-v1")
        for name in Self.ideas { try Data("x".utf8).write(to: ideas.appendingPathComponent(name)) }
        let screenshot = desktop.appendingPathComponent("RichGlance Capture 2026-12-21 at 11.43.18 AM.png")
        try Data("png".utf8).write(to: screenshot)
        let support = root.appendingPathComponent("Support", isDirectory: true)
        try FileManager.default.createDirectory(at: support, withIntermediateDirectories: false,
                                                attributes: [.posixPermissions: 0o700])

        let workspace = WindowWorkspace(start: desktop, defaults: defaults)
        let actions = BrowserActions(pasteboard: board, recoveryURL: support.appendingPathComponent("Recovery.json"))
        let model = workspace.primary
        let content = GitBrowserSplit(git: workspace.git, accessibilityHidden: false) {
            GeometryReader { geometry in
                BrowserWindowLayout(sidebarWidth: 264, paneRatio: 0.5) {
                    BrowserView(model: model, workspace: workspace, side: .primary, windowSize: geometry.size,
                                actions: actions, shelfID: nil, acceptsKeyboard: { true }, sessionChanged: {})
                    BrowserPaneDivider(name: "Sidebar divider", resize: { _ in })
                        .layoutValue(key: BrowserLayoutKey.self, value: .sidebarDivider)
                }
                .coordinateSpace(name: "richfiles-window")
            }
        }.modifier(BrowserAppearance(setsWindowAppearance: false))
        // Never ordered on screen: the window only lays out.
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 1440, height: 728),
                              styleMask: [.titled, .resizable, .closable], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = NSHostingView(rootView: content)
        defer { window.close() }

        func turn() {
            window.updateConstraintsIfNeeded()
            window.layoutIfNeeded()
            window.displayIfNeeded()
            RunLoop.main.run(until: Date().addingTimeInterval(0.005))
        }
        func pump(_ what: String, until done: () -> Bool) throws {
            let deadline = Date().addingTimeInterval(10)
            while !done() {
                turn()
                if Date() > deadline { XCTFail("timed out: \(what)"); throw CancellationError() }
            }
            for _ in 0..<40 { turn() }
        }
        func list() throws -> NSScrollView {
            var stack: [NSView] = window.contentView.map { [$0] } ?? []
            while let view = stack.popLast() {
                if view is PaneScrollBridge.Bridge, let scroll = view.enclosingScrollView { return scroll }
                stack.append(contentsOf: view.subviews)
            }
            return try XCTUnwrap(nil as NSScrollView?, "no List scroll view")
        }
        /// The names of the rows drawn inside the List's visible area. Every drawn row has its own
        /// highlight view, which knows the row's file; a column that is only a placeholder has none, so a
        /// moved file whose column is scrolled away or left unbuilt is not in this set.
        func visibleNames() throws -> Set<String> {
            let scroll = try list()
            let shown = scroll.contentView.bounds
            var names = Set<String>()
            var stack: [NSView] = [scroll.contentView]
            while let view = stack.popLast() {
                stack.append(contentsOf: view.subviews)
                guard String(reflecting: type(of: view)).hasSuffix("RowHighlight.Highlight"), !view.isHiddenOrHasHiddenAncestor,
                      let url = Mirror(reflecting: view).children.first(where: { $0.label == "url" })?.value as? URL
                else { continue }
                let overlap = view.convert(view.bounds, to: scroll.contentView).intersection(shown)
                if overlap.width > 0, overlap.height > 0 { names.insert(url.lastPathComponent) }
            }
            return names
        }
        let moved = screenshot.lastPathComponent
        var widths: [String: CGFloat] = [:]
        var movedShown: [String: Bool] = [:]
        func record(_ moment: String) throws {
            let width = try list().documentView?.frame.width ?? 0
            widths[moment] = width
            let shown = try visibleNames()
            movedShown[moment] = shown.contains(moved)
            NSLog("LOOPTEST \(moment) document=\(width) offset=\(try list().contentView.bounds.minX) "
                  + "viewport=\(try list().contentView.bounds.width) visible-rows=\(shown.count) "
                  + "moved-file-visible=\(movedShown[moment] ?? false)")
        }

        try pump("Desktop") { !model.busy && model.entries.count == 2 }
        let desktopTab = model.currentTabID
        model.newTab(ideas)
        try pump("RichOS ideas") { !model.busy && model.entries.count == Self.ideas.count }
        try record("ideas opened")
        let ideasTab = model.currentTabID
        model.switchTab(desktopTab)
        try pump("Desktop again") { !model.busy && model.entries.count == 2 }
        model.selected = [try XCTUnwrap(model.entries.first { $0.url.lastPathComponent == screenshot.lastPathComponent }).url]
        XCTAssertTrue(workspace.perform(.cut))
        model.switchTab(ideasTab)
        try pump("RichOS ideas again") { !model.busy && model.entries.count == Self.ideas.count }
        XCTAssertTrue(workspace.perform(.paste))
        try pump("paste") { !actions.busy && !model.busy && model.entries.count == Self.ideas.count + 1 }
        try record("pasted")
        for press in 1...2 {
            XCTAssertTrue(workspace.perform(.refresh))
            try pump("Refresh \(press)") { !model.busy && model.entries.count == Self.ideas.count + 1 }
            try record("refresh \(press)")
        }
        model.switchTab(desktopTab)
        try pump("Desktop last") { !model.busy && model.entries.count == 1 }
        model.switchTab(ideasTab)
        try pump("RichOS ideas last") { !model.busy && model.entries.count == Self.ideas.count + 1 }
        try record("tab again")
        XCTAssertTrue(FileManager.default.fileExists(atPath: ideas.appendingPathComponent(screenshot.lastPathComponent).path))
        let after = Set(["pasted", "refresh 1", "refresh 2", "tab again"].compactMap { widths[$0] })
        XCTAssertEqual(after.count, 1, "The list's width must not depend on where it is scrolled: \(widths)")
        // The file he just moved stays in view: Refresh and coming back to the tab keep what was on screen.
        for moment in ["pasted", "refresh 1", "refresh 2", "tab again"] {
            XCTAssertEqual(movedShown[moment], true, "\(moved) is not in the List's visible rows after \(moment)")
        }
        // Away from either end, where nothing clamps the scroll, Refresh leaves the List exactly where it was.
        let clip = try list().contentView
        clip.scroll(to: NSPoint(x: 333, y: clip.bounds.minY))
        try list().reflectScrolledClipView(clip)
        for _ in 0..<40 { turn() }
        let before = try visibleNames()
        XCTAssertTrue(workspace.perform(.refresh))
        try pump("Refresh in the middle") { !model.busy && model.entries.count == Self.ideas.count + 1 }
        try record("refresh in the middle")
        XCTAssertEqual(try list().contentView.bounds.minX, 333, accuracy: 0.5)
        XCTAssertEqual(try visibleNames(), before)
    }

    /// The CEO's report of 2026-12-27: 190 items sorted by date created, the scroll bar dragged to the
    /// right, and nothing drawn there, so the three newest files looked lost.
    @MainActor
    func testListDrawsTheColumnsItIsScrolledTo() throws {
        let temporary = try XCTUnwrap(ProcessInfo.processInfo.environment["TMPDIR"])
        let root = URL(fileURLWithPath: temporary, isDirectory: true).resolvingSymlinksInPath()
            .appendingPathComponent("RichFilesListScroll-\(UUID().uuidString)", isDirectory: true)
        let folder = root.appendingPathComponent("Desktop", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let suite = "richfiles-list-scroll-\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer {
            defaults.removePersistentDomain(forName: suite)
            try? FileManager.default.removeItem(at: root)
        }
        defaults.set(Data(#"{"global":{"groupByType":false,"mode":"List","ascending":true,"foldersFirst":true,"column":"created","iconSize":112},"folders":{},"favorites":[],"showHidden":true}"#.utf8),
                     forKey: "browser-preferences-v1")
        let start = Date(timeIntervalSinceNow: -100_000)
        func add(_ name: String, minute: Int) throws {
            let file = folder.appendingPathComponent(name)
            try Data("x".utf8).write(to: file)
            try FileManager.default.setAttributes([.creationDate: start.addingTimeInterval(Double(minute) * 60)],
                                                  ofItemAtPath: file.path)
        }
        let screenshots = (0..<190).map { "Screenshot 2026-11-15 at 10.35.\($0) AM.png" }
        for (index, name) in screenshots.enumerated() { try add(name, minute: index) }

        let workspace = WindowWorkspace(start: folder, defaults: defaults)
        let model = workspace.primary
        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally() }
        let actions = BrowserActions(pasteboard: board,
                                     recoveryURL: root.appendingPathComponent("Recovery.json"))
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 1190, height: 700),
                              styleMask: [.titled, .resizable, .closable], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = NSHostingView(rootView: BrowserView(
            model: model, workspace: workspace, side: .primary, windowSize: CGSize(width: 1190, height: 700),
            actions: actions, shelfID: nil, acceptsKeyboard: { true }, sessionChanged: {}
        ).modifier(BrowserAppearance(setsWindowAppearance: false)))
        defer { window.close() }

        func settle(_ what: String, until done: () -> Bool = { true }) throws {
            let deadline = Date().addingTimeInterval(10)
            // The model changes first and the rows are drawn after it, so the turns are counted from then.
            var turns = 0
            while turns < 40 {
                window.layoutIfNeeded()
                window.displayIfNeeded()
                RunLoop.main.run(until: Date().addingTimeInterval(0.005))
                turns = done() ? turns + 1 : 0
                if Date() > deadline { XCTFail("timed out: \(what)"); throw CancellationError() }
            }
        }
        func views(_ root: NSView) -> [NSView] { [root] + root.subviews.flatMap(views) }
        func list() throws -> NSScrollView {
            try XCTUnwrap(views(XCTUnwrap(window.contentView)).first { ($0 as? PaneScrollBridge.Bridge)?.horizontal == true }?.enclosingScrollView)
        }
        /// Every file whose place is in the visible part, by the layout, against the rows drawn there.
        /// `last`: the file that must be drawn there, for a List scrolled to its end.
        func check(_ moment: String, at last: String? = nil, file: StaticString = #filePath, line: UInt = #line) throws {
            let clip = try list().contentView
            let rows = max(1, Int((clip.bounds.height - 12) / 24))
            let names = model.entries.map(\.name)
            let layout = ListColumnLayout(names: names, rows: rows, measure: { NameWidths.measure($0, size: 16) })
            var drawn = Set<String>()
            var built = 0
            for view in views(clip) where String(reflecting: type(of: view)).hasSuffix("RowHighlight.Highlight") {
                guard let url = Mirror(reflecting: view).children.first(where: { $0.label == "url" })?.value as? URL else { continue }
                built += 1
                let place = view.convert(view.bounds, to: clip)
                let index = try XCTUnwrap(names.firstIndex(of: url.lastPathComponent), "\(moment)", file: file, line: line)
                XCTAssertEqual(place.minX, layout.starts[index / rows], accuracy: 1, "\(moment): column of \(names[index])", file: file, line: line)
                XCTAssertEqual(((place.minY - 6) / 24).rounded(.down), CGFloat(index % rows), "\(moment): row of \(names[index])", file: file, line: line)
                let overlap = place.intersection(clip.bounds)
                if overlap.width > 0, overlap.height > 0 { drawn.insert(url.lastPathComponent) }
            }
            let expected = layout.columns(from: clip.bounds.minX, to: clip.bounds.maxX)
                .flatMap { names[($0 * rows)..<min(($0 + 1) * rows, names.count)] }
            XCTAssertEqual(Set(expected).subtracting(drawn).sorted(), [], "\(moment): files missing at their place", file: file, line: line)
            if let last { XCTAssertTrue(drawn.contains(last), "\(moment): \(last) is not drawn", file: file, line: line) }
            // Only the columns near the visible part have rows, so a large folder stays light.
            XCTAssertLessThan(built, names.count * 3 / 5, "\(moment)", file: file, line: line)
            XCTAssertEqual(clip.documentRect.width, (layout.starts.last ?? 0) + (layout.widths.last ?? 0) + ListColumnLayout.padding,
                           accuracy: 1, "\(moment): the bar ends where the last column ends", file: file, line: line)
        }
        func scroll(to x: CGFloat) throws {
            let view = try list()
            view.contentView.scroll(to: NSPoint(x: x, y: view.contentView.bounds.minY))
            view.reflectScrolledClipView(view.contentView)
        }
        func end() throws -> CGFloat { try list().contentView.documentRect.width - list().contentView.bounds.width }

        try settle("open") { !model.busy && model.entries.count == 190 }
        XCTAssertEqual(model.entries.map(\.name), screenshots)
        try check("opened")
        for x: CGFloat in [500, 1900, 3300] {
            try scroll(to: x)
            try settle("drag")
            try check("dragged to \(x)")
        }
        try scroll(to: end())
        try settle("end")
        try check("dragged to the end", at: "Screenshot 2026-11-15 at 10.35.189 AM.png")

        let downloads = ["RichGlance2v2.svg", "RichGlance2-icon.svg", "RichGlance2-icon.png"]
        for (index, name) in downloads.enumerated() { try add(name, minute: 200 + index) }
        let before = try list().contentView.bounds.minX
        try settle("three files another app adds") { model.entries.count == 193 }
        XCTAssertEqual(model.entries.map(\.name), screenshots + downloads, "the newest files are the last ones")
        XCTAssertEqual(try list().contentView.bounds.minX, before, accuracy: 1, "new files keep the place")
        try check("three files another app added")
        XCTAssertTrue(workspace.perform(.refresh))
        try settle("refresh") { !model.busy && model.entries.count == 193 }
        XCTAssertEqual(try list().contentView.bounds.minX, before, accuracy: 1, "a reload keeps the place")
        try check("reloaded with three new files")
        try scroll(to: end())
        try settle("new files")
        try check("the new files at the end", at: "RichGlance2-icon.png")

        model.setSort(FileSort(column: .name))
        try settle("name") { !model.busy && model.entries.count == 193 }
        XCTAssertEqual(Array(model.entries.map(\.name).prefix(3)), downloads.sorted { $0.localizedStandardCompare($1) == .orderedAscending })
        try check("sorted by name")
        model.setSort(FileSort(column: .created))
        try settle("created") { !model.busy && model.entries.count == 193 }
        try check("sorted by date created again")
        try scroll(to: end())
        try settle("end again")
        let tab = model.currentTabID
        model.newTab(root)
        try settle("other tab") { !model.busy }
        model.switchTab(tab)
        try settle("tab") { !model.busy && model.entries.count == 193 }
        try check("back from another tab", at: "RichGlance2-icon.png")
        try scroll(to: 0)
        try settle("start")
        try check("dragged back to the start")
    }
}
