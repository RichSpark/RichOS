import AppKit
import Combine
import Foundation
import RichFilesCore

struct BrowserTab: Identifiable {
    let id: UUID
    var folder: URL

    var title: String {
        folder.path == "/" ? "Computer" : folder.lastPathComponent
    }
}

struct BrowserPlace: Identifiable {
    let title: String
    let symbol: String
    let url: URL

    var id: URL { url }
}

struct NamedWorkspace: Identifiable, Codable {
    let id: UUID
    let name: String
    let session: Data
}

enum WorkspaceSaveError: LocalizedError {
    case emptyName, nameInUse, cannotSave

    var errorDescription: String? {
        switch self {
        case .emptyName: return "Enter a workspace name."
        case .nameInUse: return "A workspace already uses that name."
        case .cannotSave: return "RichFiles could not save this workspace."
        }
    }
}

struct FolderTreeReveal: Equatable {
    let id = UUID()
    let root: String
    let nextChild: [String: String]

    init?(folder: URL, roots: [URL]) {
        let paths = folder.standardizedFileURL.pathComponents
        guard let root = roots.map(\.standardizedFileURL).filter({
            paths.starts(with: $0.pathComponents)
        }).max(by: { $0.pathComponents.count < $1.pathComponents.count }) else { return nil }

        self.root = root.path
        var parent = root
        var nextChild: [String: String] = [:]
        for component in paths.dropFirst(root.pathComponents.count) {
            let child = parent.appendingPathComponent(component, isDirectory: true)
            nextChild[parent.path] = component
            parent = child
        }
        self.nextChild = nextChild
    }
}

enum BrowserViewMode: String, Codable, CaseIterable, Identifiable {
    case details = "Details"
    case list = "List"
    case icons = "Icons"
    case columns = "Columns"
    case gallery = "Gallery"

    var id: Self { self }
    var title: String { self == .icons ? "Thumbnails" : rawValue }
}

/// Selection changes update the rows and controls that use them. The rest of
/// the browser can keep its layout while a click or key changes the selection.
@MainActor
final class BrowserSelection: ObservableObject {
    @Published var urls: Set<URL> = []
    @Published var cursor: URL?
    struct ScrollRequest: Equatable {
        let item: URL
        let id = UUID()
    }

    @Published private(set) var scrollRequest: ScrollRequest?
    var rangeAnchor: URL?
    var references: [URL: FileReference] = [:]

    /// Items that just arrived flash once when their row is drawn.
    private(set) var flashed: (paths: Set<String>, at: TimeInterval) = ([], 0)

    func moveCursor(to item: URL?, scrolling: Bool = false, repeatScroll: Bool = false) {
        if cursor != item { cursor = item }
        let target = scrolling ? item : nil
        if scrollRequest?.item != target || repeatScroll {
            scrollRequest = target.map { ScrollRequest(item: $0) }
        }
    }

    func flash(_ items: [URL]) {
        flashed = (Set(items.map { $0.standardizedFileURL.path }), ProcessInfo.processInfo.systemUptime)
    }
}

@MainActor
final class BrowserModel: ObservableObject {
    static let contentSearchCoverageDescription = TextContentQuery.coverageDescription

    @Published private(set) var folder: URL
    @Published private(set) var entries: [FileEntry] = []
    let selection = BrowserSelection()
    var selected: Set<URL> {
        get { selection.urls }
        set {
            guard selection.urls != newValue else { return }
            selection.urls = newValue
            if !settingSelection {
                selectionToRestore.removeAll()
                finishTransferSelection(.cancelled)
            }
        }
    }
    var scrollAnchor: URL? { didSet { scrollAnchorInset = 0 } }
    /// How far the List view was scrolled past the anchor's column when the anchor was saved, so a
    /// Refresh or a return to the tab puts the view back where it was instead of moving that column
    /// to the edge. Zero for an anchor set any other way.
    private(set) var scrollAnchorInset: CGFloat = 0
    @Published var status = ""
    @Published private(set) var busy = false
    @Published private(set) var openingFolder = false
    @Published private(set) var scanReport: ScanReport?
    @Published private(set) var currentVolume: VolumeInfo?
    @Published private(set) var isDisconnected = false
    @Published private(set) var volumes: [VolumeInfo] = []
    @Published private(set) var volumeStatus = ""
    @Published private(set) var tabs: [BrowserTab]
    @Published private(set) var currentTabID: UUID
    @Published private(set) var canGoBack = false
    @Published private(set) var canGoForward = false
    @Published private(set) var favorites: [URL]
    @Published private(set) var searchActive = false
    @Published var searchText = ""
    @Published var searchContent = false
    @Published var searchExtensions = ""
    @Published var searchMinimumBytes: Int64?
    @Published var searchMaximumBytes: Int64?
    @Published var searchModified: ClosedRange<Date>?
    @Published var searchRecursively = true {
        didSet {
            if oldValue != searchRecursively && !restoringVisit && searchActive {
                reloadPreservingSelection()
            }
        }
    }
    @Published var showHidden: Bool {
        didSet {
            guard !restoringView, oldValue != showHidden else { return }
            changePreferences { $0.showHidden = showHidden }
            reloadPreservingSelection()
        }
    }
    @Published var sort: FileSort {
        didSet {
            guard !restoringView else { return }
            guard oldValue != sort else { return }
            changeView { $0.fileSort = sort }
            reloadPreservingSelection()
        }
    }
    @Published var viewMode: BrowserViewMode {
        didSet {
            guard oldValue != viewMode else { return }
            firstVisibleItem = nil
            if !restoringView { changeView { $0.mode = viewMode } }
        }
    }
    @Published var iconSize: Double {
        didSet { if !restoringView && oldValue != iconSize { changeView { $0.iconSize = iconSize } } }
    }
    @Published var detailsLayout: Data? {
        didSet { if !restoringView && oldValue != detailsLayout { changeView { $0.detailsLayout = detailsLayout } } }
    }
    @Published private(set) var remembersFolderView: Bool

    let places: [BrowserPlace]

    var selectedEntries: [FileEntry] {
        guard !selected.isEmpty else { return [] }
        return entries.filter { selected.contains($0.id) }
    }

    var breadcrumbs: [URL] {
        var result = [folder]
        var location = folder
        while location.path != "/" {
            let parent = location.deletingLastPathComponent()
            guard parent.path.hasPrefix("/"), parent.path != location.path else { break }
            result.append(parent)
            location = parent
        }
        return Array(result.reversed())
    }

    struct SearchState: Codable, Sendable {
        var text = ""
        var extensions = ""
        var minimumBytes: Int64?
        var maximumBytes: Int64?
        var modified: ClosedRange<Date>?
        var recursive = true
        var contentMode = false
        var query: FileQuery?
        var content: TextContentQuery?
    }

    private struct Visit: Codable, Sendable {
        let folder: URL
        var selectedFiles: [String: FileIdentity]?
        var anchor: URL?
        var anchorInset: CGFloat?
        var search = SearchState()
    }

    private enum SelectionTarget {
        case sameFile(FileIdentity)
        case reveal

        var identity: FileIdentity? {
            if case .sameFile(let identity) = self { return identity }
            return nil
        }
    }

    private struct TabState: Codable {
        let visit: Visit
        var back: [Visit] = []
        var forward: [Visit] = []
    }

    private struct Session: Codable {
        static let maximumBytes = 256 * 1024
        let activeTab: Int
        let tabs: [TabState]
    }

    private static let workspaceKeyPrefix = "browser-workspace-v1."

    private enum Navigation {
        case open, back, forward
        case reveal(String)
        case search(SearchState)
    }

    private var savedTabs: [UUID: TabState] = [:]
    private var back: [Visit] = []
    private var forward: [Visit] = []
    private var query: FileQuery?
    private var contentQuery: TextContentQuery?
    private var restoringVisit = false
    private var restoringView = false
    private var settingSelection = false
    private var selectionToRestore: [String: SelectionTarget] = [:]
    private(set) var transferVisit = UUID()
    private var pendingTransferSelection: BrowserTransferArrival?
    private var firstVisibleItem: URL?
    private var firstVisibleInset: CGFloat = 0
    private var scanTask: Task<Void, Never>?
    private var scanID: UUID?
    private var navigationTask: Task<Void, Never>?
    private var navigationID: UUID?
    private var navigationStarted: TimeInterval?
    private var awaitingVisibleRows: (id: UUID, started: TimeInterval)?
    private var selectionPrefix = ""
    private var prefixTime: TimeInterval = 0
    private var prefixPending = false
    private var folderWatch: FolderWatch?
    private var rereadTask: Task<Void, Never>?
    private var volumeTask: Task<Void, Never>?
    private var volumeChanges: AnyCancellable?
    private var disconnectedMounts: Set<String> = []
    private let defaults: UserDefaults
    private let resolveFolder: @Sendable (URL) throws -> URL

    init(start: URL, defaults: UserDefaults = RichFilesInstallation.preferences,
         resolveFolder: @escaping @Sendable (URL) throws -> URL = { try DirectoryReader.directoryURL($0) }) {
        let id = UUID()
        let location = start.standardizedFileURL
        let preferences = BrowserPreferences.load(from: defaults)
        let view = preferences.folders[location.path] ?? preferences.global
        self.defaults = defaults
        self.resolveFolder = resolveFolder
        folder = location
        currentTabID = id
        tabs = [BrowserTab(id: id, folder: location)]
        favorites = preferences.favorites
        showHidden = preferences.showHidden
        sort = view.fileSort
        viewMode = view.mode
        iconSize = view.iconSize
        detailsLayout = view.detailsLayout
        remembersFolderView = preferences.folders[location.path] != nil
        let home = FileManager.default.homeDirectoryForCurrentUser
        places = [
            BrowserPlace(title: "Home", symbol: "house", url: home),
            BrowserPlace(title: "Desktop", symbol: "desktopcomputer", url: home.appendingPathComponent("Desktop", isDirectory: true)),
            BrowserPlace(title: "Documents", symbol: "doc", url: home.appendingPathComponent("Documents", isDirectory: true)),
            BrowserPlace(title: "Downloads", symbol: "arrow.down.circle", url: home.appendingPathComponent("Downloads", isDirectory: true))
        ]
        let notifications = NSWorkspace.shared.notificationCenter
        volumeChanges = notifications.publisher(for: NSWorkspace.didMountNotification)
            .merge(with: notifications.publisher(for: NSWorkspace.didUnmountNotification))
            .receive(on: RunLoop.main)
            .sink { [weak self] notification in self?.volumeChanged(notification) }
        load()
        refreshVolumes()
    }

    deinit {
        scanTask?.cancel()
        rereadTask?.cancel()
        navigationTask?.cancel()
        volumeTask?.cancel()
    }

    func openFolder(_ url: URL) {
        let resolve = resolveFolder
        navigate(.open) { try resolve(url) }
    }

    func revealFile(_ location: URL) {
        navigate(.reveal(location.lastPathComponent)) {
            try FileReference(url: location).url.deletingLastPathComponent()
        }
    }

    func openAddress(_ text: String) {
        let base = folder
        navigate(.open) { try DirectoryReader.address(text, relativeTo: base) }
    }

    func refresh() {
        reloadPreservingSelection()
    }

    func refresh(revealing arrival: BrowserTransferArrival?) {
        if let arrival, arrival.visit == transferVisit, !openingFolder {
            finishTransferSelection(.cancelled)
            resetTypeSelection()
            pendingTransferSelection = arrival
        }
        refresh()
    }

    func selectCreatedItem(_ item: FileReference) {
        selectCreatedItems([item])
    }

    func selectCreatedItems(_ items: [FileReference]) {
        guard let last = items.last else { return }
        selected = Set(items.map(\.url))
        selectionToRestore = Dictionary(items.map { ($0.url.path, SelectionTarget.sameFile($0.identity)) },
                                        uniquingKeysWith: { _, latest in latest })
        firstVisibleItem = nil
        scrollAnchor = last.url
    }

    func resetTypeSelection() {
        selectionPrefix = ""
        prefixPending = false
    }

    @discardableResult
    func typeToSelect(_ characters: String, at time: TimeInterval = ProcessInfo.processInfo.systemUptime) -> Bool {
        selectionPrefix = time - prefixTime < 0.8 ? selectionPrefix + characters : characters
        prefixTime = time
        prefixPending = true
        applyTypeSelection()
        return true
    }

    private func applyTypeSelection() {
        // Partial batches are sorted but do not yet contain every possible first match.
        guard prefixPending, !openingFolder, !busy else { return }
        prefixPending = false
        guard let entry = entries.first(where: {
            $0.name.range(of: selectionPrefix, options: [.anchored, .caseInsensitive, .diacriticInsensitive]) != nil
        }) else { return }
        selected = [entry.url]
        selection.rangeAnchor = entry.url
        selection.moveCursor(to: entry.url, scrolling: true)
        scrollAnchor = entry.url
    }

    /// `inset`: how far the viewport's leading edge is past `firstItem`'s leading edge (List view only).
    func recordViewport(_ firstItem: URL, inset: CGFloat = 0, in folder: URL, tab: UUID, mode: BrowserViewMode) {
        guard !openingFolder, viewMode == mode, self.folder == folder, currentTabID == tab else { return }
        if awaitingVisibleRows != nil, entries.contains(where: { $0.url == firstItem }) {
            finishVisibleRows(.complete, confirmed: 1)
        }
        if !busy {
            firstVisibleItem = firstItem
            firstVisibleInset = inset
        }
    }

    func goUp() {
        guard folder.path != "/" else { return }
        openFolder(folder.deletingLastPathComponent())
    }

    func goBack() {
        guard let target = back.last else { return }
        navigate(.back) { try DirectoryReader.directoryURL(target.folder) }
    }

    func goForward() {
        guard let target = forward.last else { return }
        navigate(.forward) { try DirectoryReader.directoryURL(target.folder) }
    }

    func newTab(_ url: URL? = nil) {
        let id = UUID()
        let location = url ?? folder
        tabs.append(BrowserTab(id: id, folder: location))
        savedTabs[id] = TabState(visit: Visit(folder: location))
        switchTab(id)
    }

    func switchTab(_ id: UUID) {
        guard id != currentTabID, let state = savedTabs.removeValue(forKey: id) else { return }
        savedTabs[currentTabID] = TabState(visit: captureVisit(), back: back, forward: forward)
        cancelNavigation()
        currentTabID = id
        back = state.back
        forward = state.forward
        restore(state.visit)
    }

    /// Puts a tab at a new place in the strip (dragging it, round 162). The order is the tabs' real order:
    /// the saved session and a named workspace keep it.
    func moveTab(_ id: UUID, to index: Int) {
        guard let from = tabs.firstIndex(where: { $0.id == id }), tabs.indices.contains(index), from != index else { return }
        let tab = tabs.remove(at: from)
        tabs.insert(tab, at: index)
    }

    func closeTab(_ id: UUID) {
        guard tabs.count > 1, let index = tabs.firstIndex(where: { $0.id == id }) else { return }
        if id == currentTabID {
            let replacement = tabs[index == 0 ? 1 : index - 1].id
            switchTab(replacement)
        }
        tabs.remove(at: index)
        savedTabs.removeValue(forKey: id)
    }

    func sessionData() -> Data? {
        guard let index = tabs.firstIndex(where: { $0.id == currentTabID }) else { return nil }
        let current = TabState(visit: captureVisit(), back: back, forward: forward)
        let states = tabs.compactMap { $0.id == currentTabID ? current : savedTabs[$0.id] }
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        guard states.count == tabs.count,
              let data = try? encoder.encode(Session(activeTab: index, tabs: states)),
              data.count <= Session.maximumBytes else { return nil }
        return data
    }

    static func sessionData(for folder: URL) throws -> Data {
        guard isSessionURL(folder) else { throw WorkspaceHandoff.HandoffError.invalid }
        return try JSONEncoder().encode(Session(activeTab: 0, tabs: [TabState(visit: Visit(folder: folder))]))
    }

    func namedWorkspaces() -> [NamedWorkspace] {
        defaults.dictionaryRepresentation().compactMap { key, value in
            guard key.hasPrefix(Self.workspaceKeyPrefix), let data = value as? Data,
                  let workspace = try? JSONDecoder().decode(NamedWorkspace.self, from: data),
                  key == Self.workspaceKeyPrefix + workspace.id.uuidString else { return nil }
            return workspace
        }.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }

    func saveWorkspace(named draft: String, session snapshot: Data? = nil) throws {
        let name = draft.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty else { throw WorkspaceSaveError.emptyName }
        guard !namedWorkspaces().contains(where: { $0.name.localizedCaseInsensitiveCompare(name) == .orderedSame }) else {
            throw WorkspaceSaveError.nameInUse
        }
        guard let session = snapshot ?? sessionData() else { throw WorkspaceSaveError.cannotSave }
        let workspace = NamedWorkspace(id: UUID(), name: name, session: session)
        let data = try JSONEncoder().encode(workspace)
        defaults.set(data, forKey: Self.workspaceKeyPrefix + workspace.id.uuidString)
    }

    func removeWorkspace(_ id: UUID) {
        defaults.removeObject(forKey: Self.workspaceKeyPrefix + id.uuidString)
    }

    @discardableResult
    func restoreSession(_ data: Data) -> Bool {
        guard data.count <= Session.maximumBytes,
              let session = try? JSONDecoder().decode(Session.self, from: data),
              session.tabs.indices.contains(session.activeTab), session.tabs.allSatisfy({ state in
                  ([state.visit] + state.back + state.forward).allSatisfy { visit in
                      let selected = (visit.selectedFiles ?? [:]).keys
                      return Self.isSessionURL(visit.folder)
                          && selected.allSatisfy { $0.hasPrefix("/") && !$0.utf8.contains(0) }
                          && (visit.anchor.map(Self.isSessionURL) ?? true)
                  }
              }) else { return false }

        cancelNavigation()
        let restoredTabs = session.tabs.map { BrowserTab(id: UUID(), folder: $0.visit.folder) }
        let current = session.tabs[session.activeTab]
        tabs = restoredTabs
        currentTabID = restoredTabs[session.activeTab].id
        savedTabs = Dictionary(uniqueKeysWithValues: zip(restoredTabs, session.tabs).compactMap { tab, state in
            tab.id == currentTabID ? nil : (tab.id, state)
        })
        back = current.back
        forward = current.forward
        restore(current.visit)
        return true
    }

    private static func isSessionURL(_ url: URL) -> Bool {
        url.isFileURL && (url.host == nil || url.host == "" || url.host == "localhost")
            && url.path.hasPrefix("/") && !url.path.utf8.contains(0)
    }

    func selectAll() {
        selected = Set(entries.map(\.id))
    }

    func setSort(_ value: FileSort) {
        sort = value
    }

    func submitSearch(query explicitQuery: FileQuery? = nil) {
        submitSearch(captureSearch(), query: explicitQuery)
    }

    func submitSearch(_ draft: SearchState, in root: URL? = nil, query explicitQuery: FileQuery? = nil) {
        let text = draft.text.trimmingCharacters(in: .whitespacesAndNewlines)
        let extensions = Set(draft.extensions.split { $0 == "," || $0.isWhitespace }.map(String.init))
        let lower = draft.minimumBytes ?? 0
        let upper = draft.maximumBytes ?? Int64.max
        guard lower >= 0, upper >= lower else {
            status = "Enter a valid size range."
            return
        }
        let size: ClosedRange<Int64>? = draft.minimumBytes == nil && draft.maximumBytes == nil ? nil : lower...upper
        if explicitQuery == nil && text.isEmpty && extensions.isEmpty && size == nil && draft.modified == nil {
            clearSearch(recursively: draft.recursive, contentMode: draft.contentMode)
            return
        }
        var state = draft
        let contents = draft.contentMode && explicitQuery == nil
        if contents {
            guard let content = TextContentQuery(phrase: text) else {
                status = "Enter text to search in file contents."
                return
            }
            state.content = content
        } else {
            state.content = nil
        }
        let name: FileQuery.Name? = text.isEmpty || contents ? nil : (
            text.contains("*") || text.contains("?") ? .wildcard(text) : .contains(text)
        )
        state.query = explicitQuery ?? FileQuery(name: name, extensions: extensions, size: size, modified: draft.modified)
        if let root {
            navigate(.search(state)) { try DirectoryReader.directoryURL(root) }
            return
        }
        setSearch(state)
        scrollAnchor = nil
        load()
    }

    func clearSearch() {
        clearSearch(recursively: searchRecursively, contentMode: searchContent)
    }

    private func clearSearch(recursively: Bool, contentMode: Bool) {
        let wasSearching = searchActive
        setSearch(SearchState(recursive: recursively, contentMode: contentMode))
        if wasSearching { reloadPreservingSelection() }
    }

    func stopSearch() {
        guard busy, searchActive else { return }
        scanTask?.cancel()
        scanID = nil
        busy = false
        finishTransferSelection(.cancelled)
        status = "Search stopped. \(entries.count) results so far."
    }

    func addFavorite(_ url: URL) {
        guard url.isFileURL else { return }
        let location = url.standardizedFileURL
        favorites = changePreferences { preferences in
            if !preferences.favorites.contains(where: { $0.path == location.path }) {
                preferences.favorites.append(location)
            }
        }.favorites
    }

    func removeFavorite(_ url: URL) {
        favorites = changePreferences { $0.favorites.removeAll { $0.path == url.path } }.favorites
    }

    func moveFavorite(from offsets: IndexSet, to destination: Int) {
        guard (0...favorites.count).contains(destination),
              offsets.allSatisfy(favorites.indices.contains) else { return }
        favorites = changePreferences { preferences in
            guard preferences.favorites == favorites else { return }
            let moving = offsets.map { favorites[$0] }
            var remaining = favorites.enumerated().filter { !offsets.contains($0.offset) }.map(\.element)
            let adjusted = destination - offsets.filter { $0 < destination }.count
            remaining.insert(contentsOf: moving, at: adjusted)
            preferences.favorites = remaining
        }.favorites
    }

    func setFolderViewOverride(_ enabled: Bool) {
        guard enabled != remembersFolderView else { return }
        changePreferences { preferences in
            if enabled { preferences.folders[folder.path] = currentView }
            else { preferences.folders.removeValue(forKey: folder.path) }
        }
        applyView(for: folder)
        reloadPreservingSelection()
    }

    func refreshVolumes() {
        volumeTask?.cancel()
        volumeTask = Task { [weak self] in
            let worker = Task.detached(priority: .utility) { try VolumeInfo.mounted() }
            do {
                let result = try await withTaskCancellationHandler {
                    try await worker.value
                } onCancel: { worker.cancel() }
                guard !Task.isCancelled, let self else { return }
                self.volumes = result.volumes.sorted {
                    $0.name.localizedStandardCompare($1.name) == .orderedAscending
                }
                self.volumeStatus = result.issues.isEmpty ? "" : "\(result.issues.count) volumes unavailable."
            } catch {
                guard !Task.isCancelled, let self else { return }
                self.volumeStatus = error.localizedDescription
            }
        }
    }

    private func volumeChanged(_ notification: Notification) {
        if let path = (notification.userInfo?[NSWorkspace.volumeURLUserInfoKey] as? URL)?.standardizedFileURL.path
            ?? (notification.userInfo?["NSDevicePath"] as? String),
           path.hasPrefix("/"), path != "/" {
            if notification.name == NSWorkspace.didUnmountNotification {
                disconnectedMounts.insert(path)
                if folder.path == path || folder.path.hasPrefix(path + "/") { load() }
            } else {
                disconnectedMounts.remove(path)
            }
        }
        refreshVolumes()
    }

    nonisolated static func folderChildren(
        of folder: URL, showHidden: Bool = false, revealing child: String? = nil
    ) async throws -> [FileEntry] {
        let worker = Task.detached(priority: .utility) {
            let entries = try readChildFolders(folder, showHidden: showHidden || child != nil)
            guard !showHidden, let child else { return entries }
            return entries.filter { !$0.isHidden || $0.name == child }
        }
        return try await withTaskCancellationHandler {
            try await worker.value
        } onCancel: { worker.cancel() }
    }

    nonisolated static func addressSuggestions(
        _ draft: String, relativeTo folder: URL, showHidden: Bool = false, limit: Int = 12
    ) async throws -> [URL] {
        guard limit > 0, !draft.isEmpty else { return [] }
        let worker = Task.detached(priority: .utility) {
            if draft == "~" {
                return [try DirectoryReader.address(draft, relativeTo: folder)]
            }
            let base: URL
            let fragment: String
            if let slash = draft.lastIndex(of: "/") {
                let prefix = String(draft[...slash])
                base = try DirectoryReader.address(prefix, relativeTo: folder)
                fragment = String(draft[draft.index(after: slash)...])
            } else {
                base = folder
                fragment = draft
            }
            let children = try readChildFolders(base, showHidden: showHidden || fragment.hasPrefix("."))
            return Array(children.lazy.filter {
                fragment.isEmpty || $0.name.range(of: fragment, options: [.anchored, .caseInsensitive]) != nil
            }.prefix(limit).map(\.url))
        }
        return try await withTaskCancellationHandler {
            try await worker.value
        } onCancel: { worker.cancel() }
    }

    /// Whether `folder` holds at least one folder, so the sidebar draws an arrow only where
    /// opening it shows something (catalog entry 15). Stops reading at the first folder.
    nonisolated static func hasChildFolders(of folder: URL, showHidden: Bool) async -> Bool {
        let worker = Task.detached(priority: .utility) { () -> Bool in
            var found = false
            _ = try? DirectoryReader.scan(folder, showHidden: showHidden, isCancelled: { found || Task.isCancelled }) {
                if $0.contains(where: { $0.kind == .directory }) { found = true }
            }
            return found
        }
        return await withTaskCancellationHandler { await worker.value } onCancel: { worker.cancel() }
    }

    private nonisolated static func readChildFolders(_ folder: URL, showHidden: Bool) throws -> [FileEntry] {
        var folders: [FileEntry] = []
        _ = try DirectoryReader.scan(folder, showHidden: showHidden, isCancelled: { Task.isCancelled }) {
            folders.append(contentsOf: $0.filter { $0.kind == .directory })
        }
        return folders.sorted(by: FileSort().precedes)
    }

    private func navigate(_ direction: Navigation, resolve: @escaping @Sendable () throws -> URL) {
        cancelNavigation()
        let id = UUID()
        navigationID = id
        navigationStarted = ProcessInfo.processInfo.systemUptime
        openingFolder = true
        navigationTask = Task { [weak self] in
            let worker = Task.detached(priority: .userInitiated) { try resolve() }
            do {
                let url = try await withTaskCancellationHandler {
                    try await worker.value
                } onCancel: { worker.cancel() }
                guard !Task.isCancelled, let self, self.navigationID == id else { return }
                self.navigationID = nil
                self.openingFolder = false
                self.completeNavigation(direction, to: url)
                self.navigationStarted = nil
            } catch {
                guard !Task.isCancelled, let self, self.navigationID == id else { return }
                self.navigationID = nil
                self.openingFolder = false
                self.navigationStarted = nil
                self.status = error.localizedDescription
                self.resetTypeSelection()
            }
        }
    }

    private func completeNavigation(_ direction: Navigation, to url: URL) {
        let leaving = captureVisit()
        switch direction {
        case .open:
            if url.path == folder.path {
                reloadPreservingSelection()
                return
            }
            back.append(leaving)
            forward.removeAll()
            restore(Visit(folder: url, search: SearchState(recursive: searchRecursively)))
        case .reveal(let name):
            if url.path != folder.path || searchActive {
                back.append(leaving)
                forward.removeAll()
            }
            let item = url.appendingPathComponent(name).standardizedFileURL
            restore(Visit(folder: url, anchor: item,
                          search: SearchState(recursive: searchRecursively)), revealing: item)
        case .search(let state):
            if url.path != folder.path {
                back.append(leaving)
                forward.removeAll()
            }
            restore(Visit(folder: url, search: state))
        case .back:
            guard let target = back.popLast() else { return }
            forward.append(leaving)
            restore(Visit(folder: url, selectedFiles: target.selectedFiles, anchor: target.anchor,
                          anchorInset: target.anchorInset, search: target.search))
        case .forward:
            guard let target = forward.popLast() else { return }
            back.append(leaving)
            restore(Visit(folder: url, selectedFiles: target.selectedFiles, anchor: target.anchor,
                          anchorInset: target.anchorInset, search: target.search))
        }
    }

    private func cancelNavigation() {
        resetTypeSelection()
        navigationID = nil
        navigationStarted = nil
        navigationTask?.cancel()
        openingFolder = false
    }

    private func captureVisit() -> Visit {
        Visit(folder: folder, selectedFiles: selectionSnapshot().compactMapValues(\.identity),
              anchor: firstVisibleItem ?? scrollAnchor,
              anchorInset: (firstVisibleItem == nil ? scrollAnchorInset : firstVisibleInset).nonZero,
              search: captureSearch())
    }

    private func selectionSnapshot() -> [String: SelectionTarget] {
        var snapshot = selectionToRestore
        for entry in selectedEntries where snapshot[entry.url.path] == nil {
            snapshot[entry.url.path] = .sameFile(entry.identity)
        }
        return snapshot
    }

    private func captureSearch() -> SearchState {
        SearchState(
            text: searchText, extensions: searchExtensions, minimumBytes: searchMinimumBytes,
            maximumBytes: searchMaximumBytes, modified: searchModified, recursive: searchRecursively,
            contentMode: searchContent, query: query, content: contentQuery
        )
    }

    private func restore(_ visit: Visit, revealing item: URL? = nil) {
        selection.rangeAnchor = nil
        selection.moveCursor(to: nil)
        folder = visit.folder
        if let index = tabs.firstIndex(where: { $0.id == currentTabID }) {
            tabs[index].folder = folder
        }
        canGoBack = !back.isEmpty
        canGoForward = !forward.isEmpty
        scrollAnchor = visit.anchor
        scrollAnchorInset = visit.anchorInset ?? 0
        setSearch(visit.search)
        applyView(for: folder)
        var selection = (visit.selectedFiles ?? [:]).mapValues(SelectionTarget.sameFile)
        if let item { selection[item.path] = .reveal }
        load(restoring: selection)
    }

    private func setSearch(_ state: SearchState) {
        transferVisit = UUID()
        finishTransferSelection(.cancelled)
        restoringVisit = true
        searchText = state.text
        searchContent = state.contentMode
        searchExtensions = state.extensions
        searchMinimumBytes = state.minimumBytes
        searchMaximumBytes = state.maximumBytes
        searchModified = state.modified
        searchRecursively = state.recursive
        query = state.query
        contentQuery = state.content
        searchActive = query != nil
        restoringVisit = false
    }

    private func reloadPreservingSelection() {
        if let firstVisibleItem {
            scrollAnchor = firstVisibleItem
            scrollAnchorInset = firstVisibleInset
        }
        load(restoring: selectionSnapshot())
    }

    private func load(restoring selection: [String: SelectionTarget] = [:]) {
        finishVisibleRows(.cancelled)
        scanTask?.cancel()
        rereadTask?.cancel()
        rereadTask = nil
        firstVisibleItem = nil
        let id = UUID()
        scanID = id
        scanReport = nil
        currentVolume = nil
        entries = []
        setSelection([])
        isDisconnected = disconnectedMounts.contains { folder.path == $0 || folder.path.hasPrefix($0 + "/") }
        if isDisconnected {
            finishTransferSelection(.unavailable)
            selectionToRestore.removeAll()
            busy = false
            status = "Reconnect the volume, then refresh this folder."
            return
        }
        awaitingVisibleRows = (id, navigationStarted ?? ProcessInfo.processInfo.systemUptime)
        busy = true
        if contentQuery != nil {
            status = "Searching file contents…"
        } else {
            status = searchActive ? "Searching…" : "Reading folder…"
        }
        selectionToRestore = selection
        let location = folder
        let ordering = sort
        let hidden = showHidden
        let scope: DirectoryReader.Scope = searchActive && searchRecursively ? .descendants : .folder
        let filter = query ?? FileQuery()
        let contents = contentQuery
        scanTask = Task { [weak self] in
            // Watched before it is read, so nothing that arrives while it is read is missed.
            let watch = await FolderWatch.open(location) { self?.folderChanged() }
            guard !Task.isCancelled, self?.scanID == id else { return }
            self?.folderWatch = watch
            let updates = Self.scan(location, scope: scope, query: filter, content: contents, showHidden: hidden, sort: ordering)
            do {
                for try await update in updates {
                    guard !Task.isCancelled, let self, self.scanID == id else { return }
                    self.apply(update)
                }
            } catch {
                guard !Task.isCancelled, let self, self.scanID == id else { return }
                self.busy = false
                self.status = error.localizedDescription
                self.selectionToRestore.removeAll()
                self.resetTypeSelection()
                self.finishVisibleRows(.unavailable)
                self.finishTransferSelection(.unavailable)
            }
        }
    }

    /// Something was added to, removed from or renamed in the folder on screen, by any app (a download, a
    /// screenshot). A folder that keeps changing is read again at most every 0.3 s, and never for more
    /// than a fifth of the time.
    private func folderChanged(after pause: Duration = .milliseconds(300)) {
        guard rereadTask == nil, !searchActive else { return }
        rereadTask = Task { [weak self] in
            repeat {
                try? await Task.sleep(for: pause)
                if Task.isCancelled { return }
            } while self?.busy == true || self?.openingFolder == true
            await self?.reread()
        }
    }

    /// Reads the folder again behind the rows on screen and replaces them at once, so the view keeps its
    /// place and its selection. Refresh, which starts over, is `load`.
    private func reread() async {
        let id = scanID
        let started = ContinuousClock.now
        folderWatch?.changed = false
        var latest: ListingUpdate?
        do {
            for try await update in Self.scan(folder, scope: .folder, query: FileQuery(), content: nil,
                                              showHidden: showHidden, sort: sort) { latest = update }
        } catch { latest = nil }
        guard !Task.isCancelled, scanID == id else { return }
        rereadTask = nil
        if let latest, let report = latest.report, !busy, !openingFolder, !searchActive, latest.entries != entries {
            entries = latest.entries
            let listed = Set(entries.map(\.id))
            if !selected.isSubset(of: listed) { setSelection(selected.intersection(listed)) }
            scanReport = report
            currentVolume = latest.volume
            status = Self.summary(of: report, label: "items")
        }
        if folderWatch?.changed == true { folderChanged(after: max(.milliseconds(300), (ContinuousClock.now - started) * 4)) }
    }

    private func finishVisibleRows(_ outcome: RichFilesDiagnostics.Outcome, confirmed: Int = 0) {
        guard let sample = awaitingVisibleRows else { return }
        awaitingVisibleRows = nil
        RichFilesDiagnostics.record(.listingVisible, id: sample.id, outcome: outcome,
                                    started: sample.started, total: entries.count, confirmed: confirmed)
    }

    private func setSelection(_ selection: Set<URL>) {
        settingSelection = true
        selected = selection
        settingSelection = false
    }

    func apply(_ update: ListingUpdate) {
        entries = update.entries
        if !selectionToRestore.isEmpty {
            let available = entries.compactMap { entry -> URL? in
                guard let target = selectionToRestore.removeValue(forKey: entry.url.path) else { return nil }
                if let identity = target.identity, identity != entry.identity { return nil }
                return entry.id
            }
            if !available.isEmpty { setSelection(selected.union(available)) }
        }
        if let anchor = scrollAnchor, let listed = entries.first(where: { $0.id.path == anchor.path })?.id, listed != anchor {
            let inset = scrollAnchorInset
            scrollAnchor = listed
            scrollAnchorInset = inset
        }
        guard let report = update.report else {
            status = "\(entries.count) \(searchActive ? "results" : "items") loaded…"
            return
        }
        scanReport = report
        currentVolume = update.volume
        selectionToRestore.removeAll()
        selectTransferArrivals()
        busy = false
        applyTypeSelection()
        let label = searchActive ? "results" : "items"
        if entries.isEmpty { finishVisibleRows(.complete) }
        status = Self.summary(of: report, label: label)
    }

    private static func summary(of report: ScanReport, label: String) -> String {
        let unavailable = report.inaccessible == 0 ? "" : " · \(report.inaccessible) unavailable"
        let coverage = report.contentCoverage.map {
            " · \($0.searchedFiles) files read · \($0.skippedItems) items or folders unsearched"
        } ?? ""
        return "\(report.matched) \(label)\(coverage)\(unavailable)"
    }

    private func selectTransferArrivals() {
        guard let arrival = pendingTransferSelection else { return }
        let identities = Dictionary(arrival.items.map { ($0.url.path, $0.identity) },
                                    uniquingKeysWith: { _, latest in latest })
        let listed = Dictionary(uniqueKeysWithValues: entries.compactMap { entry in
            identities[entry.url.path] == entry.identity ? (entry.url.path, entry.url) : nil
        })
        let items = arrival.items.compactMap { listed[$0.url.path] }
        guard let target = items.last else {
            finishTransferSelection(.unavailable)
            return
        }
        setSelection(Set(items))
        firstVisibleItem = nil
        scrollAnchor = target
        selection.rangeAnchor = target
        selection.flash(items)
        selection.moveCursor(to: target, scrolling: true, repeatScroll: true)
        finishTransferSelection(items.count == arrival.items.count ? .complete : .issues, confirmed: items.count)
    }

    private func finishTransferSelection(_ outcome: RichFilesDiagnostics.Outcome, confirmed: Int = 0) {
        guard let arrival = pendingTransferSelection else { return }
        pendingTransferSelection = nil
        RichFilesDiagnostics.record(.transferSelection, id: arrival.id, outcome: outcome,
                                    started: arrival.started, total: arrival.items.count, confirmed: confirmed)
    }

    struct ListingUpdate: Sendable {
        let entries: [FileEntry]
        var report: ScanReport?
        var volume: VolumeInfo?
    }

    private nonisolated static func scan(
        _ folder: URL, scope: DirectoryReader.Scope, query: FileQuery, content: TextContentQuery?,
        showHidden: Bool, sort: FileSort
    ) -> AsyncThrowingStream<ListingUpdate, Error> {
        AsyncThrowingStream(bufferingPolicy: .bufferingNewest(1)) { continuation in
            let worker = Task.detached(priority: .userInitiated) {
                let started = ProcessInfo.processInfo.systemUptime
                let operationID = UUID()
                var firstRowsMS: Int?
                do {
                    var entries: [FileEntry] = []
                    var pending: [FileEntry] = []
                    var nextEmission: UInt64 = 0
                    func finishBatch() {
                        guard !pending.isEmpty else { return }
                        let added = pending.sorted(by: sort.precedes)
                        entries = mergeSortedEntries(entries, added, sort: sort)
                        pending.removeAll(keepingCapacity: true)
                    }
                    let report = try DirectoryReader.scan(
                        folder, scope: scope, showHidden: showHidden, query: query, content: content,
                        firstBatchSize: scope == .folder && content == nil ? 16 : 128,
                        isCancelled: { Task.isCancelled }
                    ) { batch in
                        pending.append(contentsOf: batch)
                        let now = DispatchTime.now().uptimeNanoseconds
                        // Show the first rows promptly. Each later snapshot adds at least as
                        // many rows as the last one published to avoid re-merging a large
                        // sorted prefix for every small batch.
                        if now >= nextEmission && pending.count >= entries.count {
                            finishBatch()
                            if firstRowsMS == nil { firstRowsMS = RichFilesDiagnostics.milliseconds(since: started) }
                            continuation.yield(ListingUpdate(entries: entries))
                            nextEmission = DispatchTime.now().uptimeNanoseconds + 100_000_000
                        }
                    }
                    try Task.checkCancellation()
                    finishBatch()
                    let volume = try? VolumeInfo(containing: folder)
                    try Task.checkCancellation()
                    continuation.yield(ListingUpdate(entries: entries, report: report, volume: volume))
                    continuation.finish()
                    RichFilesDiagnostics.record(.listing, id: operationID,
                                                outcome: report.inaccessible == 0 ? .complete : .issues,
                                                started: started, total: report.examined, confirmed: report.matched,
                                                firstRowsMS: firstRowsMS)
                } catch {
                    continuation.finish(throwing: error)
                    RichFilesDiagnostics.record(.listing, id: operationID,
                                                outcome: error is CancellationError ? .cancelled : .unavailable,
                                                started: started, total: 0, confirmed: 0, firstRowsMS: firstRowsMS)
                }
            }
            continuation.onTermination = { _ in worker.cancel() }
        }
    }

    private nonisolated static func mergeSortedEntries(_ first: [FileEntry], _ second: [FileEntry], sort: FileSort) -> [FileEntry] {
        guard !first.isEmpty else { return second }
        var merged: [FileEntry] = []
        merged.reserveCapacity(first.count + second.count)
        var left = 0
        var right = 0
        while left < first.count && right < second.count {
            if sort.precedes(second[right], first[left]) {
                merged.append(second[right])
                right += 1
            } else {
                merged.append(first[left])
                left += 1
            }
        }
        merged.append(contentsOf: first[left...])
        merged.append(contentsOf: second[right...])
        return merged
    }

    private var currentView: ViewPreferences {
        ViewPreferences(mode: viewMode, sort: sort, iconSize: iconSize, detailsLayout: detailsLayout)
    }

    private func applyView(for location: URL) {
        restoringView = true
        let preferences = BrowserPreferences.load(from: defaults)
        let override = preferences.folders[location.path]
        let view = override ?? preferences.global
        remembersFolderView = override != nil
        sort = view.fileSort
        viewMode = view.mode
        iconSize = view.iconSize
        detailsLayout = view.detailsLayout
        showHidden = preferences.showHidden
        if favorites != preferences.favorites { favorites = preferences.favorites }
        restoringView = false
    }

    private func changeView(_ change: (inout ViewPreferences) -> Void) {
        changePreferences { preferences in
            if var override = preferences.folders[folder.path] {
                change(&override)
                preferences.folders[folder.path] = override
            } else {
                change(&preferences.global)
            }
        }
    }

    @discardableResult
    private func changePreferences(_ change: (inout BrowserPreferences) -> Void) -> BrowserPreferences {
        var preferences = BrowserPreferences.load(from: defaults)
        change(&preferences)
        preferences.save(to: defaults)
        return preferences
    }

}

struct ViewPreferences: Codable {
    private enum Column: String, Codable {
        case name, fileExtension, type, size, modified, created

        init(_ column: FileSort.Column) {
            switch column {
            case .name: self = .name
            case .fileExtension: self = .fileExtension
            case .type: self = .type
            case .size: self = .size
            case .modified: self = .modified
            case .created: self = .created
            }
        }

        var fileColumn: FileSort.Column {
            switch self {
            case .name: return .name
            case .fileExtension: return .fileExtension
            case .type: return .type
            case .size: return .size
            case .modified: return .modified
            case .created: return .created
            }
        }
    }

    var mode: BrowserViewMode
    private var column: Column
    private var ascending: Bool
    private var foldersFirst: Bool
    private var groupByType: Bool?
    var iconSize: Double
    var detailsLayout: Data?

    init(mode: BrowserViewMode = .list, sort: FileSort = FileSort(), iconSize: Double = 112, detailsLayout: Data? = nil) {
        self.mode = mode
        column = Column(sort.column)
        ascending = sort.ascending
        foldersFirst = sort.foldersFirst
        groupByType = sort.groupByType
        self.iconSize = iconSize
        self.detailsLayout = detailsLayout
    }

    var fileSort: FileSort {
        get {
            FileSort(column: column.fileColumn, ascending: ascending, foldersFirst: foldersFirst,
                     groupByType: groupByType ?? false)
        }
        set {
            column = Column(newValue.column)
            ascending = newValue.ascending
            foldersFirst = newValue.foldersFirst
            groupByType = newValue.groupByType
        }
    }

}

struct BrowserPreferences: Codable {
    private static let key = "browser-preferences-v1"

    var global = ViewPreferences()
    var folders: [String: ViewPreferences] = [:]
    var favorites: [URL] = []
    var showHidden = false

    static func load(from defaults: UserDefaults) -> Self {
        guard let data = defaults.data(forKey: key),
              let decoded = try? JSONDecoder().decode(Self.self, from: data) else { return Self() }
        return decoded
    }

    func save(to defaults: UserDefaults) {
        guard let data = try? JSONEncoder().encode(self) else { return }
        defaults.set(data, forKey: Self.key)
    }
}

private extension CGFloat {
    var nonZero: CGFloat? { self == 0 ? nil : self }
}

/// Says when an entry is added to, removed from or renamed in a folder: a kernel event on the open folder,
/// so nothing polls and an unchanged folder costs nothing.
@MainActor
final class FolderWatch {
    /// Set by each event; a reader clears it before it reads, to know whether it has to read again.
    var changed = false
    private let source: DispatchSourceFileSystemObject

    /// Off the main thread, because opening a folder on a server that does not answer can block. Nil when the
    /// folder cannot be opened; it is then shown as it was read, as before.
    static func open(_ folder: URL, onChange: @escaping @MainActor () -> Void) async -> FolderWatch? {
        let path = folder.path
        let descriptor = await Task.detached(priority: .userInitiated) { Darwin.open(path, O_EVTONLY | O_CLOEXEC) }.value
        return descriptor < 0 ? nil : FolderWatch(descriptor, onChange: onChange)
    }

    private init(_ descriptor: Int32, onChange: @escaping @MainActor () -> Void) {
        source = DispatchSource.makeFileSystemObjectSource(fileDescriptor: descriptor, eventMask: .write, queue: .main)
        source.setCancelHandler { close(descriptor) }
        source.setEventHandler { [weak self] in
            MainActor.assumeIsolated {
                self?.changed = true
                onChange()
            }
        }
        source.resume()
    }

    deinit { source.cancel() }
}
