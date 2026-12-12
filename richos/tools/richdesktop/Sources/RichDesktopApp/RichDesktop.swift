import AppKit
import ApplicationServices
import Carbon
import OSLog
import RichDesktopCore

private enum DesktopView: Hashable {
    case desktop, overview, canvas(UUID), focus(UUID, [UUID], single: Bool), saved(UUID, UUID)

    var workspaceID: UUID? {
        switch self {
        case .canvas(let id), .focus(let id, _, _), .saved(let id, _): return id
        case .desktop, .overview: return nil
        }
    }

    var diagnosticName: String {
        switch self {
        case .desktop: return "desktop"
        case .overview: return "map"
        case .canvas: return "canvas"
        case .focus(_, _, true): return "single"
        case .focus: return "focus"
        case .saved: return "saved"
        }
    }
}

private final class DesktopMenuItem: NSMenuItem {
    var command: Selector?
}

@MainActor
final class RichDesktop: NSObject, NSApplicationDelegate, NSMenuDelegate {
    fileprivate static let openViewNotice = Notification.Name("app.richos.richdesktop.open-saved-view")
    private let desktopTile = UUID()
    private var desk: Workspace?
    private var picturedStack: [WindowOrderEntry]?
    private var sweepChanged = false
    private var deskWindows: [UUID: NativeWindow] = [:]
    private let desktopGestures = DesktopGestures()
    private struct DesktopResizeUpdate {
        let frame: CGRect
        let phase: DesktopGestures.ResizePhase
        let snapped: Bool
    }

    private final class DesktopResizeSession {
        let hit: WindowOrderEntry
        let display: DisplayCoordinates
        let lines: [ConnectedWindowLine]
        let allowsCompact: Bool
        var pending: DesktopResizeUpdate?
        var task: Task<Void, Never>?
        var window: NativeWindow?
        var current: CGRect
        var minimum: CGSize?
        var plan: WindowEdgeResizePlan?
        var participants: [CGWindowID: NativeWindow] = [:]
        var positions: [CGWindowID: CGRect] = [:]
        var minimums: [CGWindowID: CGSize] = [:]
        var compacted = Set<CGWindowID>()
        var announcedLimits: [WindowEdge: Set<CGWindowID>] = [:]

        init(hit: WindowOrderEntry, display: DisplayCoordinates, lines: [ConnectedWindowLine], allowsCompact: Bool) {
            self.hit = hit
            self.display = display
            self.lines = lines
            self.allowsCompact = allowsCompact
            self.current = hit.frame
        }
    }

    private var desktopResizeSession: DesktopResizeSession?
    private var desktopGestureBusy = false
    private var expandedTiles = Set<WindowIdentity>()
    private var workingCompactOrigins: [WindowIdentity: CGRect] = [:]
    private var retainingWorkingCompacts = false
    private var returnToWindow: NativeWindow?
    private var returnToTile: WindowIdentity?
    private var compactDisplayFrames: [CGDirectDisplayID: CGRect] = [:]
    private var compactDisplayRepair: Task<Void, Never>?
    private var recoveringCompactRelaunch = false
    private var openingApplications: [pid_t: CompactRecovery.Visit] = [:]
    private var observedForeground: pid_t?
    private var lastCompactDecision: DesktopTiming.CompactReason?
    private typealias DisplayWindows = [UUID: [WindowIdentity: CGRect]]
    private var desktopDisplayWindows: DisplayWindows = [:]
    private var disconnectedDisplayWindows: DisplayWindows = [:]
    private var displayScale: CGFloat { coordinates?.scale ?? 1 }
    private let store = WorkspaceStore(file: FileManager.default.homeDirectoryForCurrentUser
        .appendingPathComponent("Library/Application Support/RichDesktop/Workspaces.json"))
    private let focus = NativeFocus()
    private lazy var desktopDock = DockDrag(native: focus)
    private var docking: DockDrag { visits.last?.owner ?? desktopDock }
    private struct Visit {
        let view: DesktopView
        let owner: DockDrag
        var draft: WorkingLayout?
        var suspended: (plan: WorkingLayout, identities: [UUID: WindowIdentity], yielded: Bool)?
        var edited = false
        var omitted = Set<UUID>()
        var additions: [WindowImport] = []
        var directDesktopSweep = false
    }
    private var visits: [Visit] = []
    private var departing: Task<Void, Never>?
    private var returning = false
    private let surface = CanvasSurface()
    private let canvasActions = WorkspaceBar()
    private var mapTask: Task<Void, Never>?
    private var mapWindows: [NativeWindow] = []
    private var desktopPreview: [CanvasMapPreview] = []
    private var mapWallpaper: NSImage?
    private var panel: CanvasPanel!
    private var status: NSStatusItem!
    private lazy var shortcuts = DesktopShortcuts { [weak self] command in self?.perform(command) }
    private var voiceChanges: NSKeyValueObservation?
    private var controls: DesktopPanels!
    private var pendingURL: URL?
    private var compactRestoration: Task<Void, Never>?
    private var settingsWindow: DesktopPopup?
    private var aboutWindow: DesktopPopup?
    private let minimizedPanel = MinimizedWindowsPanel()
    private var wheelHintWindow: DesktopPopup?
    private var focusNotice: DesktopPopup?
    private weak var lastDockNotice: DesktopPopup?
    private var focusNoticeExpiry: Task<Void, Never>?
    private let wheelStatus = DesktopWheelStatus()
    private var wheelSettled: Timer?
    private var statusScroll: Any?
    private var desktopScroll: Any?
    private var catalogue: SavedViewsPanel!
    private var dockMonitor: Timer?
    private var dockingSuspensions = Set<Notification.Name>()
    private var yieldsControls = false
    private var backgroundOnly: Bool
    private var library = WorkspaceLibrary()
    private var currentPlace: UUID?
    private var storageProblem = false
    private var current: DesktopView = .desktop
    private var history: [DesktopView] = [.desktop]
    private var historyIndex = 0
    private var lastWorkspace: UUID?
    private var lastOverviewHover: UUID?
    private var lastFraming: [UUID: [UUID]] = [:]
    private var nativeWindows: [UUID: NativeWindow] = [:]
    private var coordinates: DisplayCoordinates?
    private var generation = 0
    private var wheel = WheelNavigation()
    private var handoff: Task<Void, Never>?
    private var placement: Task<Void, Never>?
    private var ordering: Task<Void, Never>?
    private var focusMonitor: Timer?
    private var focusedEscapeMonitor: Any?
    private var existingWindows: Set<WindowIdentity> = []
    private var loadingFocus = false
    private var pendingFocus: DesktopView?
    private var wheelPreview = false
    private var wheelWaiting = false
    private var preferredMember: UUID?
    private var placeStatuses: [UUID: CanvasPlace] = [:]
    private var pendingPlaceActions: Set<UUID> = []
    private var revealingCandidate = false
    private var openingPlaces: [UUID: CanvasPlace] = [:]
    private var stagePreview = false
    private var usingStageManager = WindowAccessibility.stageManagerEnabled
    private var paused: DesktopView?
    private var sweep: [CanvasGeometry.Member] = []
    private var canvasOwners: [UUID: String] = [:]
    private var sweepTargets = CanvasGeometry.SweepTargets(members: [])
    private var groupMembers: [UUID: [UUID]] = [:]
    private var edit: CanvasArrangement?
    private var editSelection: Set<UUID> = []
    private struct ArrangementDraft: Codable {
        let edit: CanvasArrangement
        let selection: Set<UUID>
        let before: [UUID: CGRect]
        let namingGroup: UUID?
        let groupName: String?
    }
    private var arrangementDraft: URL {
        store.file.deletingLastPathComponent().appendingPathComponent("ArrangementDraft.json")
    }
    private var canvasScale: CGFloat = 1
    private var arrangeViewport: (bounds: CGRect, scale: CGFloat)?
    private var beforeArrange: [UUID: CGRect] = [:]
    private var importLoading = false
    private var addWindowsPopup: DesktopPopup?
    private var choice: MemberChoice?
    private var choiceSidebar: NSView?
    private var frozenSweep: [CanvasGeometry.Member]?
    private var membersPopup: DesktopPopup?
    private var memberOrder: [UUID] = []
    private var groupNameEditor: DesktopPopup?
    private var groupNameDraft = ""
    private var namingGroup: UUID?
    private var askedForAccessibility = false
    private var authorizingAccessibility = false
    private var canvasLinkTask: Task<Void, Never>?
    private var sourceTask: Task<Void, Never>?
    private var reopening: DesktopView?
    private var sourceRun: UUID?
    private var visitFrames: [DesktopView: [UUID: CGRect]] = [:]
    private var restoredSources: [UUID: SourceRestore.Outcome] = [:]
    private var desktopReferences: [WindowIdentity: NativeWindow] = [:]
    private var newReferences: [WindowIdentity: NativeWindow] = [:]
    private var addedMembers: [WindowImport] = []
    private var sweepSpan: DesktopTiming.Span?
    private var pendingUpdate: Task<Void, Never>?
    private var preparingToQuit = false
    private var readyToQuit = false
    private var liveFrames: [UUID: CGRect] = [:]
    private var observedNativeFrames: [UUID: CGRect] = [:]
    private var savedViewChanged = false
    private var savingFraming = false
    private var absentMembers: [UUID: NativeWindow] = [:]
    private var recalledVisibility: [UUID: WorkspaceWindow.Visibility] = [:]
    private let trace = Logger(subsystem: "app.richos.richdesktop", category: "workspace")

    init(backgroundOnly: Bool) {
        self.backgroundOnly = backgroundOnly
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        for name in [NSWorkspace.didLaunchApplicationNotification, NSWorkspace.didDeactivateApplicationNotification,
                     NSWorkspace.didTerminateApplicationNotification] {
            NSWorkspace.shared.notificationCenter.addObserver(self, selector: #selector(trackLaunch(_:)),
                                                              name: name, object: nil)
        }
        do { library = try store.load() }
        catch { storageProblem = true }
        panel = CanvasPanel(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        panel.level = .normal
        panel.hidesOnDeactivate = false
        panel.isOpaque = true
        panel.contentView = surface
        canvasActions.translatesAutoresizingMaskIntoConstraints = false
        surface.addSubview(canvasActions)
        NSLayoutConstraint.activate([
            canvasActions.leadingAnchor.constraint(equalTo: surface.leadingAnchor),
            canvasActions.trailingAnchor.constraint(equalTo: surface.trailingAnchor),
            canvasActions.topAnchor.constraint(equalTo: surface.topAnchor),
            canvasActions.heightAnchor.constraint(equalToConstant: 44),
        ])
        surface.onPress = { [weak self] in self?.beginInput() ?? false }
        surface.onHover = { [weak self] in self?.hover($0) }
        surface.onClick = { [weak self] in self?.click($0) }
        surface.onFrame = { [weak self] in self?.frame($0, commit: $1) }
        desktopGestures.onSweep = { [weak self] in self?.sweepDesktop($0, display: $1) }
        desktopGestures.onResize = { [weak self] in
            self?.resizeDesktop($0, to: $1, on: $2, snapped: $3, phase: $4, lines: $5, allowsCompact: $6)
        }
        desktopGestures.onOpen = { [weak self] in self?.openDesktopTile($0) }
        desktopGestures.onResizeLimit = { [weak self] in self?.showFocusNotice($0, for: .seconds(7)) }
        desktopGestures.onDisarm = { [weak self] in self?.dismissFocusNotice() }
        compactDisplayFrames = displayFrames()
        surface.onScroll = { [weak self] in self?.scroll($0, at: $1) }
        surface.onEscape = { [weak self] in self?.escapeCanvas() }
        surface.isStepOutKey = { [weak self] event in
            guard let key = self?.shortcuts.binding(.canvasStepOut) else { return false }
            return key.code == UInt32(event.keyCode) && DesktopShortcut.modifiers(event.modifierFlags) == 0
        }
        surface.isChoosingWindows = { [weak self] in self?.choice != nil }
        surface.onUndo = { [weak self] in self?.undoArrange() }
        surface.onKeyboardSelection = { [weak self] selection in self?.openViaKeyboard(selection) }
        surface.onPrimaryKey = { [weak self] in
            if let choice = self?.choice { choice.open(); return true }
            return self?.acknowledgeWheel(at: nil) ?? false
        }
        surface.onToggle = { [weak self] id in
            guard let choice = self?.choice else { return false }
            choice.toggle(id)
            return true
        }
        surface.onPlaceAction = { [weak self] id, action in self?.performPlace(id, action: action) }
        surface.onEditDrag = { [weak self] tile, start, end, resize in
            self?.dragArrangement(tile, from: start, to: end, resize: resize)
        }
        controls = DesktopPanels(onAction: { [weak self] action in self?.perform(action) }, onScroll: { [weak self] event in
            self?.scroll(event, at: CGPoint(x: -1, y: -1))
        })
        controls.previewUndo = { [weak self] show in self?.docking.previewUndo(show) }
        controls.approach = { [weak self] in
            guard let self, !DesktopPreferences.enabled(.wheelHintSeen), wheelHintWindow == nil,
                  current != .overview, NSEvent.pressedMouseButtons == 0 else { return }
            showWheelHint()
        }
        wheel.pointThreshold = 24 * controls.sensitivity
        wheel.lineThreshold = 2 * controls.sensitivity
        catalogue = SavedViewsPanel(open: { [weak self] id in
            self?.openSaved(id, reopenSources: false)
        }, newWorkspace: { [weak self] in self?.newWorkspace() })

        status = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        status.autosaveName = "RichDesktop"
        if let url = Bundle.main.url(forResource: "MenuBarPointer", withExtension: "png"),
           let image = NSImage(contentsOf: url) {
            image.size = NSSize(width: 18, height: 18)
            image.isTemplate = true
            status.button?.image = image
        } else {
            trace.error("menu bar pointer resource unavailable")
            status.button?.title = "RichDesktop"
        }
        status.button?.setAccessibilityLabel("RichDesktop")
        status.button?.toolTip = "RichDesktop"
        focus.trackingCommand = { [weak self] in self?.menuOpen == true }
        focus.frameIssue = { [weak self] in
            self?.showFocusNotice("Some windows couldn’t return to their exact size or position. Check them on Desktop.")
        }
        focus.orderIssue = { [weak self] in
            self?.showFocusNotice("Window order changed. Select the document you want to continue in.")
        }
        // The status button remains a wheel surface when the Dock has no
        // safe room. Never intercept a menu list or another app's scroll.
        statusScroll = NSEvent.addLocalMonitorForEvents(matching: .scrollWheel) { [weak self] event in
            guard let self, let button = status.button, let window = button.window, event.window === window,
                  button.bounds.contains(button.convert(event.locationInWindow, from: nil)) else { return event }
            self.scroll(event, at: CGPoint(x: -1, y: -1))
            return nil
        }
        desktopScroll = NSEvent.addGlobalMonitorForEvents(matching: .scrollWheel) { [weak self] event in
            MainActor.assumeIsolated { self?.scrollOverWallpaper(event) }
        }
        configure(desktopDock)
        desktopDock.allowsPointerPress = { [weak self] in self?.desktopGestures.ownsPointer != true }
        continueLaunch()
    }

    private func configure(_ owner: DockDrag) {
        owner.showMagnet = { [weak self] in self?.desktopGestures.showMagnet($0, frame: $1, on: $2) }
        owner.isCompactTarget = { [weak self] in self?.desktopGestures.tile(number: $0) != nil }
        owner.notice = { [weak self] message in
            self?.showFocusNotice(message)
            self?.lastDockNotice = self?.focusNotice
        }
        owner.clearNotice = { [weak self] in
            guard let self, let lastDockNotice, lastDockNotice === focusNotice else { return }
            dismissFocusNotice()
        }
        owner.changed = { [weak self, weak owner] in
            guard let self, let owner, owner === docking else { return }
            updateControls()
            rebuildMenu()
            if !owner.arrangement.filledFrom.isEmpty, !DesktopPreferences.enabled(.fillHintSeen),
               controls.anchor(for: .overview) != nil {
                DesktopPreferences.set(.fillHintSeen, true)
                showWheelHint()
            }
        }
        owner.joinHint = { [weak self] join in
            guard let self, case .canvas = current, let workspace = currentWorkspace else { return nil }
            let items = CanvasGeometry.members(in: workspace.items)
            let from = items.first { $0.id == join.moving }?.groups.last
            let to = items.first { $0.id == join.target }?.groups.last
            guard from != to else { return nil }
            let labels = Dictionary(uniqueKeysWithValues: surface.tiles.filter { $0.kind == .group }.map { ($0.id, $0.title) })
            return "Move from " + (from.flatMap { labels[$0] } ?? "canvas") + " to " + (to.flatMap { labels[$0] } ?? "canvas")
        }
        owner.canvasMatches = { [weak self] expected in
            guard let actual = self?.currentWorkspace else { return false }
            return actual.id == expected.id && actual.items == expected.items && actual.arrangement == expected.arrangement
        }
        owner.canvasPicture = { [weak self] in
            guard let self, let coordinates, edit == nil else { return nil }
            return (coordinates, displayScale, picturedMembers)
        }
        owner.undoCanvas = { [weak self] edit in self?.restoreCanvas(edit.before) ?? false }
        owner.edited = { [weak self, weak owner] change, undoing in
            guard let self, let owner, owner === self.docking, !self.visits.isEmpty else { return nil }
            self.liveFrames.merge(change.result) { _, next in next }
            self.syncLiveCanvas()
            guard case .canvas(let id) = current, let coordinates,
                  let index = library.workspaces.firstIndex(where: { $0.id == id }) else {
                self.recordDraft(links: change.after, edited: true)
                return nil
            }
            let before = library.workspaces[index]
            var updated = library
            var next = CanvasArrangement.applying(change, to: before, origin: coordinates.nativeSafeFrame.origin,
                                                  scale: displayScale, live: self.liveFrames)
            if let prior = undoing?.canvas, owner.canvasMatches(prior.after) {
                next = before.restoringCanvas(prior.before)
            }
            guard next != before else { return nil }
            updated.workspaces[index] = next
            guard persist(updated) else {
                showFocusNotice("The windows changed here. The workspace wasn’t saved. Use Undo or save this view.")
                return nil
            }
            return .init(before: before, after: next)
        }
    }

    private func restoreCanvas(_ before: Workspace) -> Bool {
        guard let index = library.workspaces.firstIndex(where: { $0.id == before.id }) else { return false }
        var updated = library
        updated.workspaces[index] = updated.workspaces[index].restoringCanvas(before)
        guard persist(updated) else { return false }
        show(current, record: false)
        return true
    }

    private func continueLaunch() {
        refreshDocking()
        controls.shortcuts = shortcuts
        shortcuts.changed = { [weak self] in
            self?.rebuildMenu()
            self?.updateControls()
        }
        voiceChanges = NSWorkspace.shared.observe(\.isVoiceOverEnabled) { [weak self] _, _ in
            Task { @MainActor in
                self?.shortcuts.refresh()
                self?.rebuildMenu()
                self?.updateControls()
            }
        }
        updateScreen()
        rebuildMenu()
        controls.refreshDock()
        dockMonitor = Timer.scheduledTimer(withTimeInterval: 0.4, repeats: true) { [weak self] _ in
            Task { @MainActor in
                guard let self else { return }
                self.refreshDocking()
                if self.compactDisplayRepair == nil, !self.disconnectedDisplayWindows.isEmpty {
                    self.updateCompactDisplayFrames()
                }
                if self.compactDisplayRepair == nil {
                    lazy var stack = WindowAccessibility.order()
                    self.desktopGestures.forgetReopenedTiles(in: stack)
                    self.recoverRelaunchedCompactWindow(in: stack)
                    self.rememberDesktopDisplayWindows(in: stack)
                }
                self.desktopGestures.checkActiveWindows()
                self.checkDeskPicture()
                if self.current == .desktop, !self.backgroundOnly { self.updateControls() }
                self.controls.refreshDock()
            }
        }
        NSWorkspace.shared.notificationCenter.addObserver(self, selector: #selector(foregroundChanged),
                                                            name: NSWorkspace.didActivateApplicationNotification, object: nil)
        for name in [NSWorkspace.activeSpaceDidChangeNotification, NSWorkspace.willSleepNotification,
                     NSWorkspace.didWakeNotification, NSWorkspace.screensDidSleepNotification,
                     NSWorkspace.screensDidWakeNotification, NSWorkspace.sessionDidResignActiveNotification,
                     NSWorkspace.sessionDidBecomeActiveNotification] {
            NSWorkspace.shared.notificationCenter.addObserver(self, selector: #selector(dockingEnvironmentChanged(_:)),
                                                              name: name, object: nil)
        }
        if DesktopLogin.suite != nil {
            NSWorkspace.shared.notificationCenter.addObserver(self, selector: #selector(suiteQuit(_:)),
                                                                name: NSWorkspace.didTerminateApplicationNotification, object: nil)
        }
        NotificationCenter.default.addObserver(self, selector: #selector(displaysChanged),
                                                name: NSApplication.didChangeScreenParametersNotification, object: nil)
        DistributedNotificationCenter.default().addObserver(self, selector: #selector(receiveOpenView(_:)),
            name: Self.openViewNotice, object: Bundle.main.bundleURL.standardizedFileURL.path, suspensionBehavior: .deliverImmediately)
        DistributedNotificationCenter.default().addObserver(self, selector: #selector(suiteUpdated(_:)),
            name: DesktopUpdate.notice, object: nil, suspensionBehavior: .deliverImmediately)
        DistributedNotificationCenter.default().addObserver(self, selector: #selector(preferencesChanged(_:)),
            name: DesktopPreferences.changed, object: Bundle.main.bundleURL.standardizedFileURL.path,
            suspensionBehavior: .deliverImmediately)
        guard !desktopGestures.compactRecords.isEmpty else {
            finishLaunch()
            return
        }
        // The suite's Open RichDesktop command arrives as an Overview URL.
        // Recover Desktop tiles before that command changes the visible view.
        compactRestoration = Task { [weak self] in
            guard let self else { return }
            let restoration = DesktopTiming.Span()
            let notice = await self.resumeCompactWindows()
            self.compactRestoration = nil
            if !self.preparingToQuit {
                // A background suite launch also handles updates. Once a live
                // window is parked its icon must be usable without a command.
                if self.backgroundOnly && !self.desktopGestures.tiles.isEmpty {
                    self.revealForCommand()
                    self.refreshDocking()
                    let tiles = self.desktopGestures.tiles.values
                    let visible = tiles.filter { $0.panel.isVisible }.count
                    DesktopTiming.record(.desktopReopen, span: restoration,
                                         outcome: visible == tiles.count ? .complete : .issues,
                                         total: tiles.count, confirmed: visible, compactReason: .liveTile)
                }
                self.finishLaunch()
                if let notice { self.showFocusNotice(notice, for: .seconds(8)) }
            }
        }
    }

    private func finishLaunch() {
        restoreArrangementDraft()
        if let url = pendingURL {
            pendingURL = nil
            application(NSApp, open: [url])
        }
    }

    func application(_ application: NSApplication, open urls: [URL]) {
        guard let url = urls.first(where: {
            $0.absoluteString == "richdesktop-workspace://overview" ||
            $0.absoluteString == "richdesktop-workspace://settings"
        }) else { return }
        guard controls != nil, compactRestoration == nil else {
            pendingURL = url
            return
        }
        revealForCommand()
        if url.host == "settings" {
            settings()
        } else if application.modalWindow == nil {
            overview()
        }
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        if compactRestoration != nil {
            pendingURL = pendingURL ?? URL(string: "richdesktop-workspace://overview")
            return false
        }
        // A second LaunchServices open can arrive after the update restored Arrange.
        // Let AppKit show the existing windows without committing the restored draft.
        if edit != nil { return true }
        revealForCommand()
        overview()
        return false
    }

    @objc private func dockingEnvironmentChanged(_ event: Notification) {
        trace.info("window context changed: \(event.name.rawValue, privacy: .public)")
        docking.leaveContext()
        if !visits.isEmpty, paused == nil { pauseFocus(leavingContext: true) }
        else { focus.selectionChanged(leavingContext: true) }
        switch event.name {
        case NSWorkspace.didWakeNotification:
            dockingSuspensions.remove(NSWorkspace.willSleepNotification)
            updateCompactDisplayFrames(onWake: true)
        case NSWorkspace.screensDidWakeNotification:
            dockingSuspensions.remove(NSWorkspace.screensDidSleepNotification)
            updateCompactDisplayFrames(onWake: true)
        case NSWorkspace.sessionDidBecomeActiveNotification: dockingSuspensions.remove(NSWorkspace.sessionDidResignActiveNotification)
        case NSWorkspace.activeSpaceDidChangeNotification: break
        default: dockingSuspensions.insert(event.name)
        }
        refreshDocking()
    }

    private var workingViewIsInteractive: Bool {
        !visits.isEmpty && !loadingFocus && paused == nil && edit == nil &&
            (!liveFrames.isEmpty || !desktopGestures.workingTiles.isEmpty)
    }

    private func refreshDocking() {
        let stage = WindowAccessibility.stageManagerEnabled
        if stage != usingStageManager {
            usingStageManager = stage
            docking.leaveContext()
            if !visits.isEmpty, paused == nil { pauseFocus(leavingContext: true) }
            else { focus.selectionChanged(leavingContext: true) }
        }
        let live = current == .desktop || workingViewIsInteractive
        docking.enable(!stage && dockingSuspensions.isEmpty && live && (current == .desktop || !liveFrames.isEmpty) &&
                       !returning && !backgroundOnly && !storageProblem &&
                       DesktopPreferences.enabled(.windowDocking))
        let onDesktop = current == .desktop && !stage && dockingSuspensions.isEmpty && !returning &&
            !backgroundOnly && AXIsProcessTrusted()
        desktopGestures.nativeMembers = current == .desktop ? nil : Set(liveFrames.keys.compactMap {
            nativeWindows[$0]?.identity.number
        })
        desktopGestures.linkedWindows = docking.linkedWindowNumbers
        let canResize = (onDesktop || (live && !stage && dockingSuspensions.isEmpty && !returning && !backgroundOnly))
            && !desktopGestureBusy && !docking.busy && !menuOpen && settingsWindow?.isVisible != true
            && catalogue.window?.isVisible != true && NSApp.modalWindow == nil
        desktopGestures.enable(canResize, showTiles: onDesktop,
                               showWorkingTiles: !onDesktop && (live || retainingWorkingCompacts || paused != nil))
    }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        if readyToQuit { return .terminateNow }
        if preparingToQuit || !saveArrangementDraft() { return .terminateCancel }
        preparingToQuit = true
        Task {
            await prepareToQuit()
            sender.reply(toApplicationShouldTerminate: true)
        }
        return .terminateLater
    }

    private func prepareToQuit() async {
        desktopGestures.enable(false, showTiles: false)
        desktopGestures.input.stop()
        docking.enable(false)
        dismissFocusNotice()
        minimizedPanel.close()
        aboutWindow?.close()
        stopObservingFocusedEscape()
        panel.orderOut(nil)
        controls.dismiss()
        if let statusScroll { NSEvent.removeMonitor(statusScroll); self.statusScroll = nil }
        if let desktopScroll { NSEvent.removeMonitor(desktopScroll); self.desktopScroll = nil }
        dockMonitor?.invalidate()
        focusMonitor?.invalidate()
        handoff?.cancel()
        placement?.cancel()
        ordering?.cancel()
        canvasLinkTask?.cancel()
        sourceTask?.cancel()
        let displayRepair = compactDisplayRepair
        compactDisplayRepair = nil
        if let displayRepair {
            displayRepair.cancel()
            trace.info("Quit canceled a pending display repair")
        }
        focus.selectionChanged()
        await departing?.value
        await desktopResizeSession?.task?.value
        await displayRepair?.value
        await compactRestoration?.value
        await docking.finishPlacement()
        await reopenWorkingCompacts()
        await focus.exit()
        await restoreDesktopTiles()
        await openTilesForQuit()
        await desktopDock.endFills()
        readyToQuit = true
    }

    @objc private func suiteQuit(_ event: Notification) {
        guard let suite = DesktopLogin.suite,
              let app = event.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication,
              app.bundleURL?.standardizedFileURL == suite,
              let identifier = app.bundleIdentifier else { return }
        DesktopPreferences.synchronize()
        if !DesktopPreferences.enabled(.alwaysOn), !DesktopLogin.isRunning(suite, identifier: identifier) {
            NSApp.terminate(nil)
        }
    }

    @objc private func suiteUpdated(_ event: Notification) {
        let bundle = Bundle.main.bundleURL.standardizedFileURL
        let running = Bundle.main.object(forInfoDictionaryKey: "RichOSSuiteVersion") as? String
        guard !preparingToQuit,
              let target = DesktopUpdate.target(for: event, app: bundle, running: running) else { return }
        pendingUpdate?.cancel()
        pendingUpdate = Task { [weak self] in
            while let self, !Task.isCancelled {
                guard DesktopUpdate.version(in: target.bundle) == target.version else { return }
                if self.settingsWindow?.isVisible != true, NSApp.modalWindow == nil, self.reopening == nil {
                    guard !self.preparingToQuit else { return }
                    if !self.saveArrangementDraft() {
                        try? await Task.sleep(for: .seconds(1))
                        continue
                    }
                    self.preparingToQuit = true
                    // AppKit's terminate-later loop can block the task that
                    // would reply when terminate is called from this actor.
                    await self.prepareToQuit()
                    if !DesktopUpdate.launchHelper(bundle: target.bundle, version: target.version) {
                        NSLog("RichDesktop update reopen: could not start replacement helper")
                    }
                    NSApp.terminate(nil)
                    return
                }
                try? await Task.sleep(for: .seconds(1))
            }
        }
    }

    private var menuOpen = false
    private var menuChanged = false

    func menuWillOpen(_ menu: NSMenu) {
        if menu === status.menu { menuOpen = true }
    }

    func menuDidClose(_ menu: NSMenu) {
        guard menu === status.menu else { return }
        menuOpen = false
        guard menuChanged else { return }
        menuChanged = false
        // Give AppKit the chance to deliver the selected item's action.
        DispatchQueue.main.async { [weak self] in self?.rebuildMenu() }
    }

    private func rebuildMenu() {
        // Finishing a return or a write can change the available commands
        // while the pointer is already on one. Replacing the tracked menu
        // underneath that click silently discards the user's choice.
        guard !menuOpen else {
            menuChanged = true
            updateControls()
            return
        }
        let menu = NSMenu(title: "RichDesktop")
        var statusText = ""
        if let ids = focusedMembers(in: current), let workspace = currentWorkspace {
            let rows = memberRows(ids, in: workspace)
            let behind = rows.filter { $0.state.hasPrefix("Behind") }.count
            statusText = "\(ids.count) window\(ids.count == 1 ? "" : "s") in focus"
            if paused != nil { statusText += " · paused" }
            else if stagePreview || wheelPreview { statusText += " · previews" }
            else if behind > 0 { statusText += " · \(behind) behind" }
            section(viewName(current) + " · " + statusText, in: menu)
            if stagePreview { section("Live Focus Unavailable in Current Layout", in: menu) }
            if wheelWaiting && !wheelPreview { section("Finishing Scroll", in: menu) }
            section("In This View", in: menu)
            appendMembers(rows, to: menu)
            if rows.count > 1 && !loadingFocus && paused == nil {
                let omit = NSMenu()
                for row in rows {
                    let item = add(row.name + " · " + row.detail, #selector(memberAction(_:)), to: omit)
                    item.image = menuIcon(row.icon)
                    item.representedObject = [row.id.uuidString, "Leave Out of This View"]
                }
                add("Leave Out of This View", nil, to: menu).submenu = omit
            }
            if let moment = linkedMediaMoment() {
                add("Play " + moment.time, #selector(playLinkedMediaMoment), to: menu)
            }
            let extras = manualReferences()
            if !extras.isEmpty {
                menu.addItem(.separator())
                section("Open Here, Not in This View", in: menu)
                for window in extras {
                    let row = add(window.title + " · Include in This View", #selector(includeReference(_:)), to: menu)
                    row.image = menuIcon(window.application.icon)
                    row.representedObject = NSNumber(value: window.identity.number)
                }
            }
            menu.addItem(.separator())
        } else if current != .desktop {
            section(viewName(current), in: menu)
            if case .canvas(let id) = current, edit == nil, let workspace = library.workspaces.first(where: { $0.id == id }),
               workspace.arranged == true || !workspace.liveCanvasMembers.isEmpty {
                add(workspace.arranged == true ? "Show Miniatures" : "Show Live Windows",
                    #selector(toggleLiveCanvas), to: menu)
                if workspace.arranged == true, !storageProblem {
                    let remove = NSMenu()
                    let members = Set(workspace.items.flatMap(\.windowIDs))
                    for window in workspace.windows where members.contains(window.id) {
                        let item = add(window.label + " · " + window.ownerName, #selector(removeWorkspaceMember(_:)), to: remove)
                        item.image = menuIcon(window.applicationIcon)
                        item.representedObject = window.id.uuidString
                    }
                    if !remove.items.isEmpty {
                        section("Windows stay open in their apps", in: remove)
                        add("Remove from Workspace", nil, to: menu).submenu = remove
                    }
                }
            }
        }
        if let statusButton = status.button {
            // Keep the pointer target still during a return. Expanding and
            // shrinking it with the focus count can move the icon out from
            // under a click. The menu and canvas already show that count.
            statusButton.toolTip = statusText.isEmpty ? "RichDesktop" : "RichDesktop · " + statusText
            statusButton.setAccessibilityHelp(statusText.isEmpty ? nil : statusText)
        }
        add("Overview", #selector(overview), to: menu, shortcut: .overview)
        add("Workspace Map…", #selector(workspaceMap), to: menu)
        add("Desktop", #selector(desktop), to: menu, shortcut: .desktop)
        if current == .desktop {
            add("Sweep Desktop Windows", #selector(armDesktopSweep), to: menu, shortcut: .desktopSweep)
            add("Resize Desktop Window", #selector(armDesktopResize), to: menu, shortcut: .desktopResize)
        }
        add("New Workspace…", #selector(newWorkspace), to: menu)
        add("Step Out", #selector(stepOut), to: menu, shortcut: .stepOut)
        add("Step In", #selector(stepInFromPointer), to: menu, shortcut: .stepIn)
        add("Back", #selector(back), to: menu, shortcut: .back)
        add("Forward", #selector(forward), to: menu, shortcut: .forward)
        add("Resume View", #selector(resume), to: menu)
        if reopening != nil { add("Stop Opening", #selector(stopOpening), to: menu) }
        menu.addItem(.separator())
        add("Dock…", #selector(dockWindow), to: menu, shortcut: .dock)
        add("Focus Window Controls", #selector(focusWindowControls), to: menu)
        if current == .desktop, desktopDock.reportedWriteFailure {
            add("Retry Saving Desktop Links", #selector(retryDesktopLinks), to: menu)
        }
        add("Fill or Back to Size…", #selector(fillGroup), to: menu, shortcut: .fill)
        add(docking.undoTitle ?? "Undo Layout Change", #selector(undoLayout), to: menu,
            shortcut: .layoutUndo)
        add("Saved Views", #selector(savedCatalogue), to: menu, shortcut: .saved)
        if current.workspaceID != nil, edit == nil { add("Choose Windows…", #selector(chooseWindows), to: menu) }
        if visits.last?.edited == true { add(Self.localEditHint, nil, to: menu) }
        add(selectedSavedView(in: current) == nil ? "Save This View…" : "Save as New…", #selector(saveView), to: menu, shortcut: .save)
        let names = library.destinations.flatMap(\.savedViews).map { ($0.id, $0.name) }
            + (library.savedPlaces ?? []).map { ($0.id, $0.name) }
        for entry in names.prefix(6) {
            add(entry.1, #selector(openNamedView(_:)), to: menu).representedObject = entry.0.uuidString
        }
        if selectedSavedView(in: current) != nil {
            add("Update Saved View", #selector(updateSavedView), to: menu)
            add(selectedSavedView(in: current)?.layout == nil ? "Put Back" : "Go Back to Saved Layout", #selector(putBack), to: menu)
        }
        if current == .desktop, !desktopGestures.tiles.isEmpty {
            section("Compact Windows on Desktop", in: menu)
            let tiles = desktopGestures.tiles.values.sorted {
                $0.window.displayName.localizedStandardCompare($1.window.displayName) == .orderedAscending
            }
            for tile in tiles {
                let item = add(tile.window.displayName + " · Open Window", #selector(openCompactFromMenu(_:)), to: menu)
                item.image = menuIcon(tile.window.application.icon)
                item.representedObject = NSNumber(value: tile.window.identity.number)
            }
        }
        add("Minimized Windows…", #selector(toggleMinimizedWindows), to: menu, shortcut: .minimized)
        add("Settings…", #selector(settings), to: menu)
        add(DesktopBuild.current.displayName, #selector(about), to: menu)
        if storageProblem {
            section("Workspace File Unavailable", in: menu)
            add("Retry Opening Workspaces…", #selector(retryLibrary), to: menu)
        }
        menu.addItem(.separator())
        add("Quit RichDesktop", #selector(quit), to: menu)
        menu.autoenablesItems = false
        menu.delegate = self
        menuNeedsUpdate(menu)
        status.menu = menu
        updateControls()
    }

    private func section(_ name: String, in menu: NSMenu) {
        if #available(macOS 14, *) { menu.addItem(.sectionHeader(title: name)) }
        else { add(name, nil, to: menu).isEnabled = false }
    }

    private func memberRows(_ ids: [UUID], in workspace: Workspace) -> [MemberRow] {
        let live = orderedMembers(ids)
        return ids.compactMap { id in
            guard let member = workspace.windows.first(where: { $0.id == id }) else { return nil }
            if let place = placeStatuses[id] {
                return MemberRow(id: id, name: member.label, detail: member.ownerName + " · " + place.detail,
                                 icon: member.applicationIcon, state: place.label, actions: place.actions,
                                 attention: place.needsAttention)
            }
            let index = live.firstIndex { $0.id == id }
            if index == nil, canOpenOnDesktop(id) {
                return MemberRow(id: id, name: member.label, detail: member.ownerName,
                                 icon: member.applicationIcon, state: "Preview only",
                                 actions: ["Open on Desktop"], attention: true)
            }
            let front = index == 0 && paused == nil
            let hiddenBy = index.map { index in
                coveringMember(live[index].frame, among: Array(live.prefix(index)))
            } ?? nil
            let state: String
            if let hiddenBy { state = "Behind " + (nativeWindows[hiddenBy]?.application.localizedName ?? "another window") }
            else { state = index == nil ? "Preview" : front ? "In front" : "Showing" }
            return MemberRow(id: id, name: member.label, detail: member.ownerName,
                             icon: member.applicationIcon, state: state,
                             actions: front ? [] : ["Focus Window"], front: front)
        }
    }

    private func appendMembers(_ members: [MemberRow], to menu: NSMenu) {
        for member in members {
            if member.actions.count <= 1 {
                let action = member.actions.first
                let label = member.state.hasPrefix("Behind") ? "Behind" : member.state == "Showing" ? "" : member.state
                let title = ([member.name, label] + [action].compactMap { $0 }).filter { !$0.isEmpty }.joined(separator: " · ")
                let item = add(title, action == nil ? nil : #selector(memberAction(_:)), to: menu)
                item.image = menuIcon(member.icon)
                item.representedObject = action.map { [member.id.uuidString, $0] }
                item.isEnabled = action != nil
            } else {
                let submenu = NSMenu(title: member.name)
                submenu.autoenablesItems = false
                for action in member.actions {
                    add(action, #selector(memberAction(_:)), to: submenu).representedObject = [member.id.uuidString, action]
                }
                let item = add(member.name + " · " + member.state, nil, to: menu)
                item.image = menuIcon(member.icon)
                item.submenu = submenu
            }
        }
    }

    private func menuIcon(_ icon: NSImage?) -> NSImage? {
        guard let copy = icon?.copy() as? NSImage else { return nil }
        copy.size = NSSize(width: 16, height: 16)
        return copy
    }

    @objc private func memberAction(_ item: NSMenuItem) {
        guard let payload = item.representedObject as? [String], payload.count == 2,
              let id = UUID(uuidString: payload[0]) else { return }
        performMember(id, action: payload[1])
    }

    private func performMember(_ id: UUID, action: String) {
        membersPopup?.close()
        membersPopup = nil
        if action == "Leave Out of This View" {
            guard !visits.isEmpty, !docking.busy, !loadingFocus, paused == nil,
                  let ids = focusedMembers(in: current), ids.count > 1, ids.contains(id) else { return }
            visits[visits.count - 1].omitted.insert(id)
            addedMembers.removeAll { $0.model.id == id }
            refreshMembership()
        } else if action == "Undock…" {
            docking.showCommand(.undock, member: id)
        } else if action == "Open on Desktop" || (action == "Focus Window" && !wheelPreview) {
            focusNamedWindow(id)
        } else {
            performPlace(id, action: action)
        }
    }

    @objc private func chooseWindows() {
        guard let workspaceID = current.workspaceID, edit == nil else { return }
        if let choice { choice.cancel(); return }
        let origin = current
        let seed = focusedMembers(in: origin) ?? []
        suspendCurrentVisit()
        if !visits.isEmpty { visits[visits.count - 1].additions = addedMembers }
        let suspended = visits
        let identities = Set(seed.compactMap { nativeWindows[$0]?.identity })
        let desktop = library.desktopViews?.contains { $0.id == workspaceID } == true
        let parent = DesktopView.canvas(desktop ? desktopTile : workspaceID)
        let returnToOrigin = current != parent || !liveFrames.isEmpty
        if returnToOrigin { show(parent, record: false, choosing: true) }
        let token = generation
        let returningToCanvas = placement
        Task { [weak self] in
            // Do not expose stale rows, or let Escape race the parent's
            // stack repair while real windows are still covering the canvas.
            await returningToCanvas?.value
            guard let self, self.generation == token, self.current == parent, self.choice == nil else { return }
            self.presentChoice(origin: origin, suspended: suspended, returnToOrigin: returnToOrigin,
                               seed: desktop ? [] : Set(seed), identities: desktop ? identities : [])
        }
    }

    private func presentChoice(origin: DesktopView, suspended: [Visit], returnToOrigin: Bool,
                               seed: Set<UUID>, identities: Set<WindowIdentity>) {
        let choice = MemberChoice()
        self.choice = choice
        let original = seed.union(deskWindows.compactMap { identities.contains($0.value.identity) ? $0.key : nil })
        choice.selected = original
        choice.hover = { [weak self] id in
            self?.choice?.hovered = id
            self?.surface.hovered = id
        }
        choice.change = { [weak self] in
            guard let self, let choice = self.choice else { return }
            surface.highlighted = choice.selected
        }
        choice.cancel = { [weak self] in
            guard let self else { return }
            dismissChoice()
            if returnToOrigin {
                docking.enable(false)
                visits = suspended
                addedMembers = suspended.last?.additions ?? []
                show(origin, record: false)
            } else { render() }
        }
        choice.open = { [weak self] in
            guard let self, let choice = self.choice, let id = current.workspaceID else { return }
            let ids = sweep.map(\.id).filter(choice.selected.contains)
            guard !ids.isEmpty else { return }
            // Confirming the current selection keeps its unsaved split,
            // order and Undo, just like dismissing the unchanged chooser.
            if returnToOrigin, choice.selected == original, Set(ids) == original {
                if id == desktopTile, !checkDeskPicture() { return }
                choice.cancel()
                return
            }
            openFraming(id, members: ids)
        }
        let sidebar = choice.sidebar()
        choiceSidebar = sidebar
        surface.addSubview(sidebar)
        sidebar.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            sidebar.trailingAnchor.constraint(equalTo: surface.trailingAnchor, constant: -16),
            sidebar.topAnchor.constraint(equalTo: surface.topAnchor, constant: 62),
            sidebar.bottomAnchor.constraint(equalTo: surface.bottomAnchor, constant: -16),
            sidebar.widthAnchor.constraint(equalToConstant: 332)
        ])
        render()
        panel.permitsKeyboardFocus = true
        panel.makeKey()
    }

    private func dismissChoice() {
        choiceSidebar?.removeFromSuperview()
        choiceSidebar = nil
        choice = nil
    }

    private func refreshChoice(_ workspace: Workspace) {
        guard let choice else { return }
        choice.selected.formIntersection(sweep.map(\.id))
        let exposed = Set(CanvasGeometry.SweepTargets(members: sweep).touched(by: canvasContent))
        let rows = memberRows(sweep.map(\.id), in: workspace)
        choice.rows = rows.map { row in
            let state = placeStatuses[row.id]?.label ?? (!exposed.contains(row.id) ? "Covered" : "")
            return MemberRow(id: row.id, name: row.name, detail: row.detail, icon: row.icon,
                             state: state, actions: [])
        }
        surface.highlighted = choice.selected
        surface.hint = "Choosing windows · Drag to add"
    }

    @objc private func showMembers(_ sender: NSButton) {
        presentMembers(above: nil, below: sender.window?.convertToScreen(sender.convert(sender.bounds, to: nil)))
    }

    private func presentMembers(above: CGRect?, below: CGRect?) {
        guard let workspace = currentWorkspace, let ids = focusedMembers(in: current), let coordinates else { return }
        closeSettings()
        if membersPopup?.isVisible == true {
            membersPopup?.close()
            membersPopup = nil
            return
        }
        let windows = manualReferences()
        let extras = windows.map { window in
            let owner = window.application.localizedName ?? "App"
            return MemberRow(id: UUID(), name: window.title, detail: owner + " · where " + owner + " put it",
                             icon: window.application.icon, state: "", actions: ["Include in This View"], attention: true)
        }
        let byID = Dictionary(uniqueKeysWithValues: zip(extras.map(\.id), windows.map(\.identity)))
        let rows = memberRows(ids, in: workspace)
        let linked = Set(ids.filter { docking.arrangement.group(of: $0) != nil })
        let content = MembersPanel(members: rows, references: extras, linked: linked,
                                   canOmit: rows.count > 1 && !loadingFocus && paused == nil,
                                   height: coordinates.appKitSafeFrame.height - 64) { [weak self] id, action in
            if let identity = byID[id] { self?.include(identity) }
            else { self?.performMember(id, action: action) }
        }
        let popup = DesktopPopup(title: "In This View", content: content)
        membersPopup = popup
        popup.place(in: coordinates.appKitSafeFrame, above: above, below: below)
        popup.makeKeyAndOrderFront(nil)
        // AppKit can raise the canvas when it finishes handling the toolbar click.
        // Put only the canvas back so the list keeps the keyboard.
        DispatchQueue.main.async { [weak self, weak popup] in
            guard let self, let popup, self.membersPopup === popup, popup.isVisible,
                  self.panel.isVisible, !self.focus.members.isEmpty, let display = self.coordinates?.nativeFrame else { return }
            self.focus.placeBackdrop(self.panel, display: display)
        }
    }

    @objc private func openNamedView(_ item: NSMenuItem) {
        guard let raw = item.representedObject as? String, let id = UUID(uuidString: raw) else { return }
        openSaved(id, reopenSources: false)
    }

    func menuNeedsUpdate(_ menu: NSMenu) {
        for case let item as DesktopMenuItem in menu.items {
            let available: Bool
            switch item.command {
            case #selector(settings):
                item.isEnabled = NSApp.modalWindow == nil
                continue
            case #selector(overview):
                item.state = current == .canvas(desktopTile) ? .on : .off
                available = true
            case #selector(desktop):
                item.state = current == .desktop ? .on : .off
                available = current != .desktop || backgroundOnly || NSApp.isHidden || catalogue.window?.isVisible == true || settingsWindow?.isVisible == true
            case #selector(undoLayout): available = docking.undoTitle != nil
            case #selector(retryDesktopLinks): available = current == .desktop && !desktopDock.busy
            case #selector(back): available = historyIndex > 0
            case #selector(forward): available = historyIndex + 1 < history.count
            case #selector(stepInFromPointer): available = pendingFocus == nil && edit == nil
            case #selector(resume): available = paused != nil
            case #selector(newWorkspace): available = !storageProblem && !importLoading
            case #selector(saveView):
                available = !storageProblem && paused == nil && !savingFraming
            case #selector(updateSavedView): available = !storageProblem && paused == nil && !savingFraming
            case #selector(putBack): available = paused == nil
            default: available = true
            }
            item.isEnabled = available && NSApp.modalWindow == nil
        }
    }

    @discardableResult
    private func add(_ title: String, _ selector: Selector?, to menu: NSMenu,
                     shortcut: DesktopShortcuts.Command? = nil) -> NSMenuItem {
        let item: NSMenuItem
        if let selector, selector != #selector(quit) {
            let command = DesktopMenuItem(title: title, action: #selector(performMenuCommand(_:)), keyEquivalent: "")
            command.command = selector
            item = command
        } else {
            item = NSMenuItem(title: title, action: selector, keyEquivalent: "")
        }
        if let shortcut, shortcuts.isRegistered(shortcut), let key = shortcuts.binding(shortcut) {
            item.keyEquivalent = key.key
            item.keyEquivalentModifierMask = key.flags
        }
        item.target = self
        menu.addItem(item)
        return item
    }

    @objc private func performMenuCommand(_ item: DesktopMenuItem) {
        guard let command = item.command else { return }
        revealForCommand()
        NSApp.sendAction(command, to: self, from: item)
    }

    private func revealForCommand() {
        if backgroundOnly {
            backgroundOnly = false
            updateControls()
        }
        guard NSApp.isHidden else { return }
        let span = DesktopTiming.Span()
        NSApp.unhideWithoutActivation()
        let revealed = !NSApp.isHidden
        DesktopTiming.record(.commandReveal, span: span, outcome: revealed ? .complete : .issues,
                             total: 1, confirmed: revealed ? 1 : 0)
    }

    @objc private func overview() {
        show(.canvas(desktopTile))
        focusOverview()
    }

    @objc private func workspaceMap() {
        show(.overview)
        focusOverview()
    }

    private func focusOverview() {
        panel.permitsKeyboardFocus = true
        panel.makeKey()
        panel.makeFirstResponder(surface)
        if !DesktopPreferences.enabled(.wheelHintSeen), wheelHintWindow == nil { showWheelHint() }
    }
    @objc private func desktop() {
        catalogue.close()
        show(.desktop)
    }
    @objc private func quit() { NSApp.terminate(nil) }
    @objc private func newWorkspace() { importWindows() }
    @objc private func addWindows() { importWindows(adding: true) }

    private func canOpenOnDesktop(_ id: UUID) -> Bool {
        !wheelPreview && !loadingFocus && paused == nil && liveFrames[id] == nil
            && nativeWindows[id] != nil && (stagePreview || focusedMembers(in: current)?.contains(id) == true)
    }

    private func focusNamedWindow(_ id: UUID) {
        if canOpenOnDesktop(id) {
            returnToWindow = nativeWindows[id]
            desktop()
            return
        }
        if let action = placeStatuses[id]?.actions.first {
            performPlace(id, action: action)
            return
        }
        if let window = nativeWindows[id], focus.members.contains(where: { $0.identity == window.identity }), let coordinates {
            preferredMember = id
            let token = generation
            ordering?.cancel()
            ordering = Task {
                defer { if self.generation == token { self.ordering = nil } }
                _ = await focus.activate(window)
                guard !Task.isCancelled, self.generation == token else { return }
                _ = await focus.reassert(on: panel, display: coordinates.nativeFrame, keeping: window)
                guard !Task.isCancelled, self.generation == token else { return }
                surface.highlighted = [id]
                renderCanvasActions()
                rebuildMenu()
            }
        } else if !stagePreview, focusedMembers(in: current)?.contains(id) == true {
            preferredMember = id
            beginFocus(current, resuming: liveFrames)
        }
    }

    private func workspace(for id: UUID?) -> Workspace? {
        if id == desktopTile { return desk ?? Workspace(id: desktopTile, name: "Desktop", windows: [], items: []) }
        if let entry = library.desktopViews?.first(where: { $0.id == id }) { return entry.workspace }
        return library.workspaces.first { $0.id == id }
    }

    private var currentWorkspace: Workspace? {
        guard var workspace = workspace(for: current.workspaceID) else { return nil }
        workspace.windows.append(contentsOf: addedMembers.map(\.model))
        workspace.items.append(contentsOf: addedMembers.map(\.item))
        return workspace
    }
    @objc private func stepInFromPointer() {
        let pointer = panel.convertPoint(fromScreen: NSEvent.mouseLocation)
        stepIn(at: surface.convert(pointer, from: nil), wheelDriven: false)
    }

    /// The suite can always open Settings, including when a notch hides
    /// the status item. Use the same menu and availability checks in place.
    @objc private func showCommands() {
        let point = NSEvent.mouseLocation
        closeSettings()
        rebuildMenu()
        status.menu?.popUp(positioning: nil, at: point, in: nil)
    }

    @objc private func dockWindow() { requestLayoutCommand(.dock) }
    @objc private func focusWindowControls() {
        refreshDocking()
        docking.focusControls()
    }
    @objc private func fillGroup() { requestLayoutCommand(.fill) }

    @objc private func armDesktopSweep() { armDesktopGesture(.sweep) }
    @objc private func armDesktopResize() { armDesktopGesture(.resize) }

    private func armDesktopGesture(_ kind: DockInput.DirectGesture) {
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            let working = kind.resizes && self.workingViewIsInteractive
            guard self.current == .desktop || working else {
                if kind == .sweep {
                    let span = DesktopTiming.Span()
                    self.trace.info("direct desktop sweep requested outside Desktop")
                    let label = self.shortcuts.binding(.desktop)?.label
                    self.showFocusNotice("Go to Desktop to sweep windows.", actionTitle: label.map { "Desktop  " + $0 } ?? "Desktop") { [weak self] in
                        self?.desktop()
                    }
                    DesktopTiming.record(.sweepFeedback, span: span, outcome: .unavailable)
                } else {
                    self.showFocusNotice("Go to Desktop to resize windows.", actionTitle: "Desktop") { [weak self] in
                        self?.desktop()
                    }
                }
                return
            }
            guard !self.desktopGestureBusy, self.desktopResizeSession == nil else { return }
            guard self.canArrange() else { return }
            self.closeSettings()
            self.catalogue.close()
            self.dismissFocusNotice()
            self.updateScreen()
            self.refreshDocking()
            guard self.desktopGestures.arm(kind) else {
                self.showFocusNotice("Desktop gestures are unavailable here.")
                return
            }
            self.showFocusNotice(kind == .sweep ? "Drag a rectangle around the windows you want · Esc cancels"
                                : "Drag a window edge or anywhere inside the window · Esc cancels", for: nil)
        }
    }

    private func requestLayoutCommand(_ action: DockCommandPanel.Action) {
        if DesktopPreferences.enabled(.windowDocking), !AXIsProcessTrusted() {
            settings()
            return
        }
        refreshDocking()
        docking.showCommand(action)
    }
    @objc private func undoLayout() { docking.undo() }
    @objc private func retryDesktopLinks() { desktopDock.retryResting() }

    private func perform(_ command: DesktopShortcuts.Command) {
        revealForCommand()
        switch command {
        case .overview: overview()
        case .desktop: desktop()
        case .stepOut: stepOut()
        case .stepIn: stepInFromPointer()
        case .back: back()
        case .forward: forward()
        case .save: saveView()
        case .saved: savedCatalogue()
        case .layoutUndo: undoLayout()
        case .dock: dockWindow()
        case .fill: fillGroup()
        case .desktopSweep: armDesktopSweep()
        case .desktopResize: armDesktopResize()
        case .minimized: toggleMinimizedWindows()
        case .canvasStepOut, .findProject: break
        }
    }

    private func perform(_ action: DesktopPanels.Action) {
        revealForCommand()
        switch action {
        case .overview: overview()
        case .desktop: desktop()
        case .save: saveView()
        case .back: back()
        case .forward: forward()
        case .saved: savedCatalogue()
        case .undo: undoLayout()
        case .members: presentMembers(above: controls.anchor(for: .members), below: nil)
        case .update: updateSavedView()
        case .settings: settings()
        }
    }

    private func updateControls() {
        var enabled: Set<DesktopPanels.Action> = [.overview, .desktop, .saved, .settings]
        controls.undoName = docking.undoTitle
        if docking.undoTitle != nil { enabled.insert(.undo) }
        if historyIndex > 0 { enabled.insert(.back) }
        if historyIndex + 1 < history.count { enabled.insert(.forward) }
        let inWorkingView = focusedMembers(in: current) != nil
        if !storageProblem, paused == nil, inWorkingView { enabled.insert(.save) }
        if inWorkingView { enabled.insert(.members) }
        let showUpdate = selectedSavedView(in: current) != nil && (savedViewChanged || !addedMembers.isEmpty)
        if showUpdate && !storageProblem { enabled.insert(.update) }
        let depth: Int
        switch current {
        case .desktop: depth = 2
        case .overview: depth = 0
        case .canvas: depth = 1
        case .focus(_, _, true): depth = 3
        case .focus, .saved: depth = 2
        }
        let selected: DesktopPanels.Action?
        if currentPlace != nil { selected = .saved }
        else {
            switch current {
            case .overview: selected = nil
            case .canvas(let id) where id == desktopTile: selected = .overview
            case .desktop: selected = .desktop
            default: selected = selectedSavedView(in: current) == nil ? nil : .saved
            }
        }
        let previous = historyIndex > 0 ? viewName(history[historyIndex - 1]) : nil
        let next = historyIndex + 1 < history.count ? viewName(history[historyIndex + 1]) : nil
        controls.set(coordinates: coordinates, enabled: enabled, selected: selected, depth: depth,
                     yielded: backgroundOnly || authorizingAccessibility,
                     previous: previous, next: next, showsUndo: docking.showsUndo,
                     showsMembers: inWorkingView, showsUpdate: showUpdate)
        surface.controlsInset = 0
        canvasActions.isHidden = (yieldsControls && paused == nil) ||
            (visits.last?.directDesktopSweep == true && paused == nil && choice == nil && edit == nil)
        surface.showsChrome = !canvasActions.isHidden
        if canvasActions.isHidden { dismissWheelHint() }
        else if wheelHintWindow?.isVisible == true { placeWheelHint() }
    }

    private func viewName(_ view: DesktopView) -> String {
        switch view {
        case .desktop: return "Desktop"
        case .overview: return "Workspace Map"
        default:
            if let name = selectedSavedView(in: view)?.name { return name }
            if view == .canvas(desktopTile) { return "Overview" }
            return workspace(for: view.workspaceID)?.name ?? "Workspace"
        }
    }

    @objc private func savedCatalogue() {
        closeSettings()
        showCatalogue()
    }

    private func showCatalogue(matching: Set<UUID>? = nil) {
        let menu = status.button.flatMap { $0.window?.convertToScreen($0.convert($0.bounds, to: nil)) }
        catalogue.show(library, matching: matching, active: currentPlace ?? selectedSavedView(in: current)?.id,
                       anchor: controls.anchor(for: .saved), menu: menu, safe: coordinates?.appKitSafeFrame)
    }

    @objc private func preferencesChanged(_ event: Notification) {
        applyPreferences()
    }

    private func applyPreferences() {
        let span = DesktopTiming.Span()
        guard DesktopPreferences.synchronize() else {
            DesktopTiming.record(.settingsApply, span: span, outcome: .issues)
            return
        }
        refreshDocking()
        updateControls()
        wheel.pointThreshold = 24 * controls.sensitivity
        wheel.lineThreshold = 2 * controls.sensitivity
        DesktopTiming.record(.settingsApply, span: span, outcome: .complete)
    }

    @objc private func settings() {
        dismissWheelHint()
        if let settingsWindow, settingsWindow.isVisible {
            focusSettings(settingsWindow)
            trace.info("raised existing Settings popup")
            return
        }
        guard NSApp.modalWindow == nil, let safe = coordinates?.appKitSafeFrame ?? NSScreen.main?.visibleFrame else { return }
        DesktopPreferences.synchronize()
        let content = DesktopSettings(wheel: wheelStatus, width: min(840, safe.width - 16),
                                      maxHeight: safe.height - 16,
                                      bindings: shortcuts, apply: { [weak self] in
            self?.applyPreferences()
            self?.placeSettings()
        }, hint: { [weak self] in
            self?.closeSettings()
            self?.showWheelHint()
        }, commands: { [weak self] in self?.showCommands() }, about: { [weak self] in self?.about() })
        let popup = DesktopPopup(title: "RichDesktop Settings", content: content, takesKeyboard: true)
        popup.onCancel = { [weak self] in self?.closeSettings() }
        popup.onResignKey = { [weak self] in self?.shortcuts.cancelRecording() }
        settingsWindow = popup
        popup.level = .normal
        if current == .overview { panel.addChildWindow(popup, ordered: .above) }
        placeSettings()
        focusSettings(popup)
    }

    @objc private func about() {
        if let aboutWindow, aboutWindow.isVisible {
            aboutWindow.makeKeyAndOrderFront(nil)
            return
        }
        guard let safe = coordinates?.appKitSafeFrame ?? NSScreen.main?.visibleFrame else { return }
        let content = DesktopAbout(build: .current) { [weak self] in self?.aboutWindow?.close() }
        let popup = DesktopPopup(title: "About RichDesktop", content: content, takesKeyboard: true)
        aboutWindow = popup
        popup.place(in: safe, above: nil)
        popup.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
    }

    @objc private func toggleMinimizedWindows() {
        if minimizedPanel.isShowing { minimizedPanel.close(); return }
        guard canArrange(), let safe = coordinates?.appKitSafeFrame ?? NSScreen.main?.visibleFrame else { return }
        closeSettings()
        catalogue.close()
        minimizedPanel.show(in: safe, compactCount: desktopGestures.tiles.count) { [weak self] target in
            Task { [weak self] in
                let restored = await Task.detached { target.restore() }.value
                guard restored else {
                    self?.showFocusNotice("That minimized window is no longer available.")
                    return
                }
                target.application.activate(options: [.activateIgnoringOtherApps])
            }
        }
    }

    private func focusSettings(_ popup: DesktopPopup) {
        popup.makeKeyAndOrderFront(nil)
        if !NSApp.isActive {
            if #available(macOS 14, *) { NSApp.activate() }
            else { NSApp.activate(ignoringOtherApps: true) }
        }
    }

    private func closeSettings() {
        guard let settingsWindow else { return }
        shortcuts.cancelRecording()
        settingsWindow.parent?.removeChildWindow(settingsWindow)
        settingsWindow.close()
        self.settingsWindow = nil
    }

    private static let localEditHint = "Only in this view · Save to keep"

    private func showFocusNotice(_ message: String, for duration: Duration? = .seconds(5), above anchor: CGRect? = nil,
                                 actionTitle: String? = nil, action: (() -> Void)? = nil) {
        guard let safe = coordinates?.appKitSafeFrame else { return }
        dismissFocusNotice()
        let text = message as NSString
        let attributes: [NSAttributedString.Key: Any] = [.font: DesktopFonts.text(16)]
        let width = min(480, safe.width - 24, ceil(text.size(withAttributes: attributes).width) + 32)
        guard width > 32 else { return }
        let lines = text.boundingRect(with: CGSize(width: width - 32, height: .greatestFiniteMagnitude),
                                      options: [.usesLineFragmentOrigin, .usesFontLeading], attributes: attributes)
        let size = CGSize(width: width, height: max(44, ceil(lines.height) + 24) + (action == nil ? 0 : 35))
        let notice = DesktopPopup(title: "RichDesktop notice",
                                  content: DesktopNotice(message: message, size: size, actionTitle: actionTitle, action: action))
        notice.collectionBehavior = [.moveToActiveSpace, .fullScreenAuxiliary]
        notice.ignoresMouseEvents = action == nil
        if let anchor {
            notice.place(in: safe, above: anchor, alignLeading: true)
        } else {
            notice.setFrame(CGRect(x: safe.midX - size.width / 2, y: safe.maxY - size.height - 12,
                                   width: size.width, height: size.height).integral, display: true)
        }
        NSAccessibility.post(element: notice, notification: .announcementRequested,
                             userInfo: [.announcement: message, .priority: NSAccessibilityPriorityLevel.medium.rawValue])
        focusNotice = notice
        notice.orderFrontRegardless()
        if let duration {
            focusNoticeExpiry = Task { [weak self] in
                try? await Task.sleep(for: duration)
                if !Task.isCancelled { self?.dismissFocusNotice() }
            }
        }
    }

    private func dismissFocusNotice() {
        let hadNotice = focusNotice != nil
        focusNoticeExpiry?.cancel()
        focusNoticeExpiry = nil
        focusNotice?.close()
        focusNotice = nil
        if hadNotice { desktopGestures.cancelIfArmed() }
    }

    private func observeFocusedEscape() {
        guard focusedEscapeMonitor == nil, AXIsProcessTrusted() else { return }
        // Observe just the plain Escape gesture and leave its delivery entirely
        // with AppKit. RichDesktop never reads or stores typed text.
        focusedEscapeMonitor = NSEvent.addGlobalMonitorForEvents(matching: .keyDown) { [weak self] event in
            guard event.keyCode == kVK_Escape, !event.isARepeat,
                  event.modifierFlags.intersection([.command, .control, .option, .shift]).isEmpty else { return }
            MainActor.assumeIsolated {
                guard let self, self.panel.isVisible, self.paused == nil, !self.loadingFocus,
                      NSApp.modalWindow == nil, let app = NSWorkspace.shared.frontmostApplication,
                      self.focus.members.contains(where: { $0.identity.process == app.processIdentifier }) else { return }
                let name = app.localizedName ?? "the focused app"
                let menu = "Choose Step Out in the RichDesktop menu."
                let command = self.shortcuts.isRegistered(.stepOut)
                    ? self.shortcuts.binding(.stepOut).map { "Step Out with " + $0.label + " or in the RichDesktop menu." } ?? menu
                    : menu
                self.showFocusNotice("Esc went to \(name), which has the keyboard. " + command)
                self.trace.info("showed native Escape guidance")
            }
        }
    }

    private func stopObservingFocusedEscape() {
        guard let monitor = focusedEscapeMonitor else { return }
        NSEvent.removeMonitor(monitor)
        focusedEscapeMonitor = nil
    }

    private func placeSettings() {
        guard let safe = coordinates?.appKitSafeFrame ?? NSScreen.main?.visibleFrame else { return }
        let menu = status.button.flatMap { $0.window?.convertToScreen($0.convert($0.bounds, to: nil)) }
        settingsWindow?.place(in: safe, above: controls.anchor(for: .settings), below: menu)
    }

    private func showWheelHint() {
        wheelHintWindow?.close()
        let hint = DesktopPopup(title: "Mouse wheel navigation", content: DesktopWheelHint(reverse: controls.invertsWheel, overview: current == .overview,
                                                                                           close: { [weak self] in
            self?.dismissWheelHint()
        }))
        wheelHintWindow = hint
        hint.onScroll = { [weak self] event in self?.scroll(event, at: CGPoint(x: -1, y: -1)) }
        placeWheelHint()
        hint.orderFrontRegardless()
    }

    private func placeWheelHint() {
        guard let hint = wheelHintWindow,
              let safe = coordinates?.appKitSafeFrame ?? NSScreen.main?.visibleFrame else { return }
        hint.place(in: safe, above: controls.anchor(for: .overview) ?? CGRect(x: safe.midX, y: safe.minY + 2, width: 0, height: 0),
                   alignLeading: controls.anchor(for: .overview) != nil)
        surface.wheelHintFrame = surface.convert(panel.convertFromScreen(hint.frame), from: nil)
    }

    private func dismissWheelHint() {
        guard wheelHintWindow != nil else { return }
        wheelHintWindow?.close()
        wheelHintWindow = nil
        surface.wheelHintFrame = nil
        DesktopPreferences.set(.wheelHintSeen, true)
        DesktopPreferences.synchronize()
    }

    @objc private func stepOut() {
        trace.info("step out from \(self.current.diagnosticName, privacy: .public)")
        if edit != nil { doneArrange() }
        if visits.count > 1 { show(visits[visits.count - 2].view); return }
        if visits.last?.directDesktopSweep == true { desktop(); return }
        switch current {
        case .desktop: overview()
        case .overview, .canvas(desktopTile): controls.showBoundary("Overview is the outermost view")
        case .canvas: workspaceMap()
        case .saved(let id, _): show(.canvas(library.desktopViews?.contains { $0.id == id } == true ? desktopTile : id))
        case .focus(let id, _, let single):
            if single, let prior = previousFraming(in: id) { show(.focus(id, prior, single: false)) }
            else { show(.canvas(id)) }
        }
    }

    private func previousFraming(in id: UUID) -> [UUID]? {
        guard let remembered = lastFraming[id], let workspace = currentWorkspace else { return nil }
        let members = Set(workspace.items.flatMap(\.windowIDs))
        let remaining = remembered.filter(members.contains)
        return remaining.count > 1 ? remaining : nil
    }

    @objc private func back() {
        guard historyIndex > 0 else { controls.showBoundary("Back: nothing earlier"); return }
        historyIndex -= 1
        show(history[historyIndex], record: false)
    }

    @objc private func forward() {
        guard historyIndex + 1 < history.count else { controls.showBoundary("Forward: nothing later"); return }
        historyIndex += 1
        show(history[historyIndex], record: false)
    }

    @objc private func resume() {
        guard let paused else { return }
        show(paused, record: false, resuming: liveFrames, keepingCompacts: compactMembers(in: paused))
    }

    private func openSaved(_ id: UUID, reopenSources: Bool = true) {
        if let place = library.savedPlaces?.first(where: { $0.id == id }) {
            if place.kind == .overview { overview() } else { desktop() }
            currentPlace = place.id
            rebuildMenu()
            return
        }
        if library.workspaces.contains(where: { $0.id == id }) {
            enterMapTile(id)
            return
        }
        guard let workspace = library.destinations.first(where: { $0.savedViews.contains(where: { $0.id == id }) }),
              let saved = workspace.savedViews.first(where: { $0.id == id }) else { return }
        let view = DesktopView.saved(workspace.id, saved.id)
        guard reopening != view else { return }
        show(view, reopenSources: reopenSources, freshVisit: true)
    }

    @objc private func receiveOpenView(_ event: Notification) {
        guard let raw = event.userInfo?["view"] as? String, let id = UUID(uuidString: raw) else { return }
        revealForCommand()
        openSaved(id)
    }

    @objc private func saveView() {
        closeSettings()
        guard !storageProblem, paused == nil else { return }
        if current != .overview {
            saveFraming(replacing: nil)
        } else if let safe = coordinates?.appKitSafeFrame {
            let kind = SavedPlace.Kind.overview
            guard let name = SaveFramingSheet.choosePlace(kind, safe: safe) else { return }
            let place = SavedPlace(name: name, kind: kind)
            var updated = library
            updated.savedPlaces = (updated.savedPlaces ?? []) + [place]
            if persist(updated) {
                currentPlace = place.id
                rebuildMenu()
                surface.showNotice("Saved “" + name + "”.")
            }
        }
    }

    @objc private func updateSavedView() {
        guard let saved = selectedSavedView(in: current) else { return }
        saveFraming(replacing: saved)
    }

    @objc private func putBack() {
        guard let saved = selectedSavedView(in: current) else { return }
        show(current, record: false, freshVisit: true, resize: Set(saved.placements.map(\.windowID)))
    }

    private func saveFraming(replacing saved: SavedView?) {
        guard !savingFraming, !storageProblem, let coordinates, edit == nil, !docking.busy else { return }
        closeSettings()
        catalogue.close()
        savingFraming = true
        let token = generation
        let safe = coordinates.nativeSafeFrame
        let existing = selectedSavedView(in: current)
        let selected = focusedMembers(in: current).map(Set.init)
        let onDesk = current == .desktop || current == .canvas(desktopTile)
        Task { [weak self] in
            guard let self else { return }
            defer { self.savingFraming = false }
            await self.departing?.value
            await self.focus.finishPendingPlacement()
            let visible = await Task.detached { WindowAccessibility.snapshot(on: coordinates.nativeFrame) }.value
            guard self.generation == token else { return }
            guard let workspace = onDesk ? self.makeDesk(visible, on: coordinates) : self.currentWorkspace else { return }
            let desktop = workspace.id == self.desktopTile || self.library.desktopViews?.contains { $0.id == workspace.id } == true
            // A matching app or document alone may still be the wrong
            // suite tab. Keep the original reference until this visit has
            // confirmed that member against its owning app.
            let candidates = Self.link(workspace, to: visible).filter { id, window in
                guard existing?.placements.contains(where: { $0.windowID == id }) == true else { return true }
                guard let member = self.nativeWindows[id] else { return false }
                return member.identity == window.identity && CFEqual(member.element, window.element)
            }
            let unavailable = Set(workspace.windows.map(\.id)).subtracting(candidates.keys)
            let retained = WorkingLayout.retained(existing, selection: selected, available: Set(self.liveFrames.keys),
                                                  edited: self.visits.last?.edited == true)
            let links = self.visits.last?.owner.arrangement ?? workspace.arrangement ?? .init()
            // A new save must reproduce the pictured sizes even when every
            // window is loose. Keep position-only behavior for legacy updates.
            let modern = saved == nil || saved?.layout != nil || !links.groups.isEmpty || workspace.arrangement != nil
            let models = Dictionary(uniqueKeysWithValues: workspace.windows.map { ($0.id, $0) })
            let previous = Dictionary(uniqueKeysWithValues: (existing?.placements ?? []).map { ($0.windowID, $0) })
            var all = CanvasGeometry.members(in: workspace.items).map { member -> WindowPlacement in
                let old = previous[member.id]
                // Canvas and legacy coordinates are relative to the usable
                // display. Live windows and saved layouts use screen coordinates.
                let previousScreen = existing?.layout == nil ? nil : old?.frame
                let screen = candidates[member.id]?.frame ?? previousScreen
                    ?? (old?.frame ?? member.frame).offsetBy(dx: safe.minX, dy: safe.minY)
                let frame = modern ? screen : screen.offsetBy(dx: -safe.minX, dy: -safe.minY)
                return WindowPlacement(windowID: member.id, frame: frame,
                                       source: old?.source ?? models[member.id]?.source)
            }
            let order = Dictionary(uniqueKeysWithValues: visible.enumerated().map { ($0.element.identity, $0.offset) })
            if modern {
                all.sort { left, right in
                    let a = candidates[left.windowID].flatMap { order[$0.identity] } ?? Int.max
                    let b = candidates[right.windowID].flatMap { order[$0.identity] } ?? Int.max
                    return a < b
                }
            }
            let subset = retained?.placements ?? selected.map { ids in all.filter { ids.contains($0.windowID) } }
            let primary = self.preferredMember ?? self.visits.last?.draft?.layout.primary
            let scale = self.displayScale
            func layout(_ stack: [WindowPlacement], _ links: DockArrangement) -> SavedLayout? {
                guard modern else { return nil }
                return WorkingLayout.capture(stack, primary: primary, links: links, area: safe, scale: scale)?.layout
            }
            let whole = layout(all, selected == nil ? links : workspace.arrangement ?? links)
            let local = retained?.layout ?? subset.flatMap { layout($0, links) }
            var snapshots: [UUID: WindowSource] = [:]
            for placement in all {
                if let window = candidates[placement.windowID] {
                    if let fresh = await SuiteSources.capture(window, includingShelf: true) {
                        snapshots[placement.windowID] = fresh
                    } else if let bundle = window.application.bundleIdentifier, window.document != nil {
                        snapshots[placement.windowID] = await Task.detached {
                            WindowAccessibility.source(for: bundle, document: window.document)
                        }.value
                    }
                }
                guard self.generation == token else { return }
            }
            self.trace.info("show save view sheet")
            guard let choice = SaveFramingSheet.choose(workspace: workspace, selected: subset, all: all, existing: saved,
                                                      snapshots: snapshots, safe: coordinates.appKitSafeFrame,
                                                      unavailable: unavailable, selectedLayout: local, wholeLayout: whole, allowBookmark: onDesk),
                  self.generation == token else { return }
            if choice.bookmark {
                let place = SavedPlace(name: choice.name, kind: .desktop)
                var updated = self.library
                updated.savedPlaces = (updated.savedPlaces ?? []) + [place]
                if self.persist(updated) { self.currentPlace = place.id; self.showFocusNotice("Saved Desktop bookmark.") }
                return
            }
            let positions = choice.placements.map { placement in
                var selected = placement
                if let source = snapshots[placement.windowID] ?? placement.source {
                    selected.source = SuiteSources.selectingShelf(choice.shelf[placement.windowID] ?? [], in: source)
                }
                return selected
            }
            guard !positions.isEmpty else { return }
            guard !modern || choice.layout != nil else { self.showFocusNotice("The layout changed. Choose the windows again."); return }
            var updated = self.library
            let view = SavedView(id: saved?.id ?? UUID(), name: choice.name, placements: positions,
                                 savedAt: Date(), layout: choice.layout)
            if desktop {
                let records = positions.compactMap { item -> WorkspaceWindow? in
                    guard var member = models[item.windowID] else { return nil }
                    if let source = item.source { member.source = source }
                    if let live = candidates[item.windowID] { member.attachment = live.identity.attachment }
                    return member
                }
                let entry = DesktopFraming(windows: records, view: view)
                var entries = updated.desktopViews ?? []
                if let index = entries.firstIndex(where: { $0.id == entry.id }) { entries[index] = entry }
                else { entries.append(entry) }
                updated.desktopViews = entries
            } else {
                guard let index = updated.workspaces.firstIndex(where: { $0.id == workspace.id }) else { return }
                updated.workspaces[index].windows = workspace.windows
                updated.workspaces[index].items = workspace.items
                if let old = updated.workspaces[index].savedViews.firstIndex(where: { $0.id == view.id }) {
                    updated.workspaces[index].savedViews[old] = view
                } else {
                    updated.workspaces[index].savedViews.append(view)
                }
            }
            if self.persist(updated) {
                if !onDesk {
                    let destination = DesktopView.saved(desktop ? view.id : workspace.id, view.id)
                    self.addedMembers = []
                    if destination == self.current, self.visits.last?.view == destination,
                       let selected, selected == Set(positions.map(\.windowID)) {
                        // Updating the same working set is a library operation.
                        // Reopening here would steal the next click, replace
                        // the active Undo history and interrupt a live Fill.
                        let index = self.visits.count - 1
                        self.visits[index].edited = false
                        self.visits[index].omitted = []
                        self.visits[index].additions = []
                        self.visits[index].draft = view.layout.map { WorkingLayout(placements: positions, layout: $0) }
                        self.savedViewChanged = false
                        self.render()
                        self.rebuildMenu()
                    } else {
                        self.show(destination, freshVisit: true)
                    }
                }
                self.showFocusNotice("Saved “" + view.name + "”.")
            }
        }
    }

    @objc private func retryLibrary() {
        guard storageProblem else { return }
        while storageProblem {
            do {
                library = try store.load()
                storageProblem = false
                refreshDocking()
                rebuildMenu()
                if current == .overview { refreshMap() }
            } catch {
                guard retryStorage(error, opening: true) else { return }
            }
        }
    }

    private func retryStorage(_ error: Error, opening: Bool) -> Bool {
        let reason: String
        switch error as? WorkspaceStore.StoreError {
        case .unsupportedVersion:
            reason = "Use a compatible RichDesktop version to open this library."
        case .invalidLibrary:
            reason = "The library contains damaged or unfamiliar data. Keep a copy and use a compatible version or restore a known good copy."
        case .changedOnDisk:
            reason = "The library changed outside this operation. Quit and reopen RichDesktop to see those changes."
        case .backupMismatch:
            reason = "The recovery copy differs from this library. Quit RichDesktop and keep that copy somewhere safe before moving it out of the folder."
        case nil:
            reason = error.localizedDescription
        }
        let alert = NSAlert()
        alert.messageText = opening ? "Couldn’t open workspaces" : "Changes weren’t saved"
        alert.informativeText = reason + "\n\n" + store.file.path + "\n\nQuit RichDesktop before restoring a copy. Keep the current file separately so you can recover later edits."
        alert.addButton(withTitle: "Retry")
        alert.addButton(withTitle: "Cancel").keyEquivalent = "\u{1b}"
        return alert.runModal() == .alertFirstButtonReturn
    }

    @discardableResult
    private func persist(_ updated: WorkspaceLibrary) -> Bool {
        guard !storageProblem else { return false }
        let previous = library
        if previous.version == 1, updated.needsNewFormat,
           FileManager.default.fileExists(atPath: store.file.path) {
            let alert = NSAlert()
            alert.messageText = "Upgrade your workspace library?"
            alert.informativeText = "Saving this layout needs a newer format. Older versions of RichDesktop won’t open it. We’ll keep a verified copy of the old library beside it as " + store.backup.lastPathComponent + ". Restoring that copy leaves out later changes."
            alert.addButton(withTitle: "Upgrade and Save")
            alert.addButton(withTitle: "Cancel").keyEquivalent = "\u{1b}"
            guard alert.runModal() == .alertFirstButtonReturn else { return false }
        }
        repeat {
            do {
                library = try store.save(updated, replacing: previous)
                rebuildMenu()
                return true
            } catch {
                guard retryStorage(error, opening: false) else { return false }
            }
        } while true
    }

    /// A nested selection borrows its parent's draft. Leaving the chain
    /// releases all drafts, including their Undo stacks. History stores
    /// destinations only. Drain any in-flight native repair before reuse.
    private func changeVisit(to view: DesktopView, fresh: Bool) {
        let old = docking
        old.enable(false)
        returning = true
        let prior = departing
        departing = Task {
            await prior?.value
            await old.finishPlacement()
        }
        if !visits.isEmpty { visits[visits.count - 1].additions = addedMembers }
        let focused = focusedMembers(in: view) != nil
        let workspace = workspace(for: view.workspaceID)
        let liveCanvas = workspace.map { view == .canvas($0.id) && ($0.arranged == true || edit != nil) } ?? false
        guard focused || liveCanvas else { visits.removeAll(); return }
        if let index = visits.lastIndex(where: { $0.view == view }) {
            visits.removeSubrange((index + 1)..<visits.count)
            if fresh {
                // Revert or replace ends the draft and its Undo history together.
                let owner = DockDrag(native: focus, borrowed: true)
                configure(owner)
                visits[index] = Visit(view: view, owner: owner)
            }
            return
        }
        let nested: Bool
        if case let .focus(id, members, _) = view, current.workspaceID == id {
            nested = current == .canvas(id) || focusedMembers(in: current).map { Set(members).isStrictSubset(of: Set($0)) } == true
        } else { nested = false }
        if nested { suspendCurrentVisit() }
        else { visits.removeAll() }
        let owner = DockDrag(native: focus, borrowed: true)
        configure(owner)
        visits.append(Visit(view: view, owner: owner))
    }

    /// Retain the actual front document, stack and filled frames across
    /// a child visit. Do not flatten an active parent into a saved layout.
    private func suspendCurrentVisit() {
        guard !visits.isEmpty, let coordinates, !loadingFocus, !docking.busy else { return }
        let order = orderedMembers(Array(liveFrames.keys))
        let stack = order.map { WindowPlacement(windowID: $0.id, frame: $0.frame) }
        let identities = nativeWindows.filter { liveFrames[$0.key] != nil }.mapValues(\.identity)
        guard stack.count == liveFrames.count, identities.count == stack.count,
              let plan = WorkingLayout.suspended(stack, links: docking.arrangement,
                                                 area: coordinates.nativeSafeFrame, scale: displayScale) else { return }
        visits[visits.count - 1].suspended = (plan, identities, yieldsControls)
    }

    private func recordDraft(links: DockArrangement, edited: Bool, showEditHint: Bool = true) {
        guard !visits.isEmpty, let coordinates, !liveFrames.isEmpty else { return }
        let index = visits.count - 1
        let rows = WindowAccessibility.order()
        let byNumber = Dictionary(uniqueKeysWithValues: nativeWindows.map { ($0.value.identity.number, $0.key) })
        let order = rows.compactMap { byNumber[$0.number] }
        let items = order.compactMap { id in liveFrames[id].map { WindowPlacement(windowID: id, frame: $0) } }
        let key = preferredMember ?? focus.members.first.flatMap { byNumber[$0.identity.number] }
        visits[index].draft = WorkingLayout.capture(items, primary: key, links: links,
                                                     area: coordinates.nativeSafeFrame, scale: displayScale)
        if edited && focusedMembers(in: current) != nil && !visits[index].edited {
            visits[index].edited = true
            savedViewChanged = true
            if showEditHint { showFocusNotice(Self.localEditHint, above: controls.anchor(for: .save)) }
        }
        renderCanvasActions()
        rebuildMenu()
    }

    private func workingLayout(for view: DesktopView, workspace: Workspace, members: Set<UUID>,
                               windows: [UUID: NativeWindow], safe: CGRect, reserved: CGRect) -> WorkingLayout? {
        let ids = members.intersection(windows.keys)
        if let parent = visits.last?.suspended {
            visits[visits.count - 1].suspended = nil
            if parent.plan.layout.area == safe, parent.plan.layout.scale == displayScale,
               parent.identities == windows.filter({ ids.contains($0.key) }).mapValues(\.identity) {
                yieldsControls = parent.yielded
                return parent.plan
            }
            showFocusNotice("The display or windows changed. This view has been fitted again.")
        }
        let confirmed = workspace.windows.compactMap { item -> WindowPlacement? in
            guard ids.contains(item.id), let window = windows[item.id] else { return nil }
            return WindowPlacement(windowID: item.id, frame: window.frame, source: item.source)
        }
        var original: WorkingLayout?
        var zoom = false
        if let saved = selectedSavedView(in: view) {
            // A legacy view retains its existing position-only contract.
            guard let layout = saved.layout else { return nil }
            original = WorkingLayout(placements: saved.placements, layout: layout)
        } else if let parent = visits.dropLast().last?.draft {
            original = parent
            zoom = true
        } else {
            guard workspace.id == desktopTile || workspace.arrangement != nil || focusedMembers(in: view) != nil else { return nil }
            let stack = CanvasGeometry.members(in: workspace.items).map { WindowPlacement(windowID: $0.id, frame: $0.frame) }
            original = WorkingLayout.capture(stack, primary: preferredMember, links: workspace.arrangement ?? .init(),
                                             area: safe, scale: displayScale)
            if workspace.id != desktopTile { original?.translateCanvas(by: safe.origin) }
            zoom = focusedMembers(in: view) != nil
        }
        // Rebuild an untouched incomplete visit from its source when more
        // windows become available. This recovers their original splits.
        // Once edited, the user's local changes take precedence.
        if focusedMembers(in: view) != nil, let visit = visits.last, let draft = visit.draft,
           visit.edited || ids.isSubset(of: Set(draft.placements.map(\.windowID))) {
            original = draft
            zoom = false
        }
        guard let original = original?.including(confirmed) else { return nil }
        if zoom, visits.last?.directDesktopSweep == true,
           let expanded = original.expandingDesktopSelection(ids, in: safe, scale: displayScale) {
            yieldsControls = false
            return expanded
        }
        let savedDesktop = library.desktopViews?.contains { $0.id == view.workspaceID } == true
        let visit = original.fitForVisit(ids, safe: safe, reserved: reserved, scale: displayScale, zoom: zoom,
                                         preserveSavedFrames: savedDesktop)
        yieldsControls = visit.yieldsControls
        return visit.plan
    }

    private func show(_ view: DesktopView, record: Bool = true, reopenSources: Bool = false,
                      freshVisit: Bool = false, deferFocus: Bool = false, choosing: Bool = false,
                      resize: Set<UUID> = [], resuming: [UUID: CGRect] = [:],
                      keepingCompacts: [UUID: NativeWindow] = [:],
                      directSweep: (frames: [UUID: CGRect], omission: String?)? = nil) {
        let mapSpan = view == .overview ? DesktopTiming.Span() : nil
        if edit != nil, view != current {
            doneArrange()
            guard edit == nil else { return }
        }
        closeSettings()
        addWindowsPopup?.close()
        addWindowsPopup = nil
        clearGroupName()
        frozenSweep = nil
        sweepChanged = false
        picturedStack = nil
        dismissChoice()
        if view != .desktop { returnToWindow = nil }
        changeVisit(to: view, fresh: freshVisit)
        if directSweep != nil, !visits.isEmpty { visits[visits.count - 1].directDesktopSweep = true }
        let previousFrames = directSweep?.frames ?? visibleWindowTiles()
        surface.stopTransition()
        surface.clearNotice()
        dismissFocusNotice()
        stopObservingFocusedEscape()
        surface.afterPaint = nil
        generation += 1
        handoff?.cancel()
        placement?.cancel()
        ordering?.cancel()
        sourceTask?.cancel()
        sourceRun = nil
        reopening = nil
        if current.workspaceID != view.workspaceID { visitFrames = [:] }
        // Resetting geometry never grants permission to replace a chat or tabs.
        if current.workspaceID != view.workspaceID || reopenSources { restoredSources = [:] }
        if freshVisit { visitFrames[view] = nil }
        authorizingAccessibility = false
        openingPlaces = [:]
        stagePreview = false
        liveFrames = [:]
        observedNativeFrames = [:]
        savedViewChanged = visits.last?.edited ?? false
        let leftOut = view != current && focusedMembers(in: current) != nil && focusedMembers(in: view) == nil
            ? Array(newReferences.values) : []
        desktopReferences = [:]
        if freshVisit || view != current { newReferences = [:] }
        if freshVisit || view != current { addedMembers = visits.last?.additions ?? [] }
        if view.workspaceID != current.workspaceID { absentMembers = [:] }
        ordering = nil
        canvasLinkTask?.cancel()
        mapTask?.cancel()
        focusMonitor?.invalidate()
        focusMonitor = nil
        loadingFocus = false
        yieldsControls = false
        paused = nil
        focus.selectionChanged()
        pendingFocus = nil
        preferredMember = nil
        wheelPreview = false
        wheelWaiting = false
        placeStatuses = [:]
        recalledVisibility = [:]
        pendingPlaceActions = []
        surface.places = [:]
        surface.pointerNotice = nil
        if record, view != current {
            history.removeSubrange((historyIndex + 1)..<history.count)
            history.append(view)
            historyIndex = history.count - 1
        }
        current = view
        retainingWorkingCompacts = !keepingCompacts.isEmpty
        if current != .desktop {
            desktopGestures.enable(false, showTiles: false, showWorkingTiles: retainingWorkingCompacts)
        }
        currentPlace = nil
        memberOrder = []
        membersPopup?.close()
        membersPopup = nil
        panel.level = view == .overview || view == .canvas(desktopTile)
            ? NSWindow.Level(rawValue: NSWindow.Level.normal.rawValue + 1) : .normal
        trace.info("show \(view.diagnosticName, privacy: .public)")
        if let id = view.workspaceID {
            lastWorkspace = library.workspaces.contains { $0.id == id } ? id : desktopTile
        }
        if let id = view.workspaceID, let ids = focusedMembers(in: view), ids.count > 1 { lastFraming[id] = ids }
        // A sweep starts on this already visible canvas. Keep its screen
        // and stacking position. Let the first zoom frame reach the display
        // before constructing new toolbar controls and menu items.
        let sweeping = sweepSpan != nil && view.workspaceID == desktopTile && !deferFocus && panel.isVisible &&
            focusedMembers(in: view) != nil && leftOut.isEmpty
        if view == .desktop {
            panel.orderOut(nil)
            restoreDesktopPlacements()
        } else {
            if !sweeping && directSweep == nil { updateScreen() }
            if mapSpan != nil { refreshDesktopPreview() }
            render(controls: !sweeping)
            if let mapSpan {
                let count = desktopPreview.count
                surface.afterPaint = { [weak self] in
                    self?.trace.info("first Overview paint with \(count, privacy: .public) Desktop windows")
                    DesktopTiming.record(.desktopPreview, span: mapSpan, outcome: .complete, total: count, confirmed: count)
                }
            }
            if !sweeping { panel.orderFrontRegardless() }
            if view == .overview { refreshMap() }
            if focusedMembers(in: view) != nil {
                let next = visibleWindowTiles()
                let from = previousFrames.filter { next[$0.key] != nil }
                if deferFocus {
                    surface.transition(from: from, to: next, duration: 0.15)
                    restoreDesktopPlacements()
                } else {
                    beginFocus(view, reopening: reopenSources, resize: resize, resuming: resuming,
                               from: from, incompleteSweep: directSweep?.omission, keepingCompacts: keepingCompacts)
                }
            }
            else if !choosing, let workspace = currentWorkspace, workspace.arranged == true, edit == nil {
                let openLeaves = workspace.liveCanvasMembers
                if openLeaves.isEmpty { restoreDesktopPlacements() }
                else { beginFocus(view, canvasLeaves: openLeaves) }
            } else { restoreDesktopPlacements() }
            if sweeping {
                let token = generation
                RunLoop.main.perform { [weak self] in
                    MainActor.assumeIsolated {
                        guard let self, self.generation == token else { return }
                        self.renderCanvasActions()
                        self.rebuildMenu()
                    }
                }
                return
            }
            refreshCanvasLinks()
        }
        rebuildMenu()
        if let window = leftOut.first {
            let message = leftOut.count == 1
                ? "“" + window.title + "” is still open in " + (window.application.localizedName ?? "its app") + "."
                : "The \(leftOut.count) windows you left out are still open in their apps."
            if view == .desktop { showFocusNotice(message) }
            else { surface.showNotice(message) }
        }
    }

    private func refreshCanvasLinks() {
        canvasLinkTask?.cancel()
        guard let workspace = currentWorkspace, let coordinates else { return }
        if focusedMembers(in: current) != nil { return }
        let token = generation
        let layout = placement
        let known = workspace.windows.compactMap { nativeWindows[$0.id] }
        canvasLinkTask = Task { [weak self] in
            let linkSpan = DesktopTiming.Span()
            // Match WindowServer and Accessibility geometry after the layout has stopped moving windows.
            await layout?.value
            guard let self, !Task.isCancelled, self.generation == token else {
                DesktopTiming.record(.canvasLink, span: linkSpan, outcome: .canceled)
                return
            }
            let trusted = AXIsProcessTrusted()
            let available = await Task.detached {
                WindowAccessibility.snapshot(on: coordinates.nativeFrame, retaining: known)
            }.value
            guard !Task.isCancelled, self.generation == token else {
                DesktopTiming.record(.canvasLink, span: linkSpan, outcome: .canceled)
                return
            }
            var linked = Self.link(workspace, to: available)
            if workspace.id == self.desktopTile {
                for (id, window) in self.deskWindows where self.desktopGestures.tiles[window.identity] != nil {
                    linked[id] = window
                }
            }
            let outcome: DesktopTiming.Outcome = !trusted ? .unavailable : linked.count == workspace.windows.count ? .complete : .issues
            DesktopTiming.record(.canvasLink, span: linkSpan, outcome: outcome,
                                 total: workspace.windows.count, confirmed: linked.count)
            if !self.wheelPreview, !self.stagePreview, self.pendingFocus == nil {
                self.updatePlaces(workspace, with: linked)
            }
        }
    }

    private func syncLiveCanvas() {
        guard let coordinates, !liveFrames.isEmpty, paused == nil, edit == nil, !stagePreview else { return }
        let safe = coordinates.nativeSafeFrame
        let positions = liveFrames.mapValues { $0.offsetBy(dx: -safe.minX, dy: -safe.minY) }
        surface.liveIDs = Set(positions.keys)
        // A native split has its own divider and handle. The miniature's
        // old bounding box must disappear with the picture it described.
        surface.linkedBounds = []
        surface.tiles = surface.tiles.map { tile in
            guard tile.kind == .window, let frame = positions[tile.id] else { return tile }
            var updated = tile
            updated.frame = frame
            return updated
        }
        let members = Dictionary(uniqueKeysWithValues: sweep.map { ($0.id, $0) })
        let ordered = orderedMembers(Array(positions.keys)).map(\.id)
        let remaining = Set(positions.keys).subtracting(ordered)
        let front = (ordered + remaining).compactMap { id -> CanvasGeometry.Member? in
            guard let member = members[id], let frame = positions[id] else { return nil }
            return CanvasGeometry.Member(id: id, frame: frame, groups: member.groups)
        }
        sweep = front + sweep.filter { positions[$0.id] == nil }
        sweepTargets = CanvasGeometry.SweepTargets(members: sweep)
    }

    private func visibleWindowTiles() -> [UUID: CGRect] {
        Dictionary(surface.tiles.filter { $0.kind == .window }.map { ($0.id, $0.frame) }, uniquingKeysWith: { frame, _ in frame })
    }

    private func restoreDesktopPlacements() {
        let token = generation
        placement = Task { [weak self] in
            guard let self, !Task.isCancelled, self.generation == token else { return }
            await self.departing?.value
            guard !Task.isCancelled, self.generation == token else { return }
            await self.reopenWorkingCompacts()
            await self.focus.exit()
            guard !Task.isCancelled, self.generation == token else { return }
            await self.restoreDesktopTiles()
            guard !Task.isCancelled, self.generation == token else { return }
            self.returning = false
            if self.current == .desktop {
                if let selected = self.returnToWindow {
                    self.returnToWindow = nil
                    let activated = await self.focus.bringForward([selected], key: selected)
                    guard !Task.isCancelled, self.generation == token else { return }
                    if !activated {
                        self.showFocusNotice("Couldn’t bring that window forward. Choose it again on Desktop.")
                    }
                }
                self.refreshDocking()
                if let identity = self.returnToTile {
                    self.returnToTile = nil
                    self.desktopGestures.selectTile(identity)
                }
                return
            }
            self.panel.orderFrontRegardless()
            // Returning the borrowed documents can hand the keyboard back
            // to their app after Arrange has already appeared.
            if self.edit != nil, self.namingGroup == nil, self.addWindowsPopup == nil {
                self.focusArrangement()
            }
            if self.current == .canvas(self.desktopTile) { await self.refreshDesk(token) }
        }
    }

    /// While the desk is small, compare just the native row numbers, order
    /// and frames. Read document attributes again only after a real change.
    /// During a drag keep the original picture and reject that gesture.
    @discardableResult
    private func checkDeskPicture() -> Bool {
        guard current == .canvas(desktopTile), let coordinates, let picturedStack else { return true }
        let now = WindowAccessibility.visibleStack(on: coordinates.nativeFrame)
        guard now != picturedStack || sweepChanged else { return true }
        if frozenSweep != nil {
            let represented = Set(deskWindows.values.map { $0.identity.number })
            if !sweepChanged, now.filter({ represented.contains($0.number) }) ==
                picturedStack.filter({ represented.contains($0.number) }) { return true }
            sweepChanged = true
            surface.highlighted = []
            surface.sweepCaption = "The windows changed. Choose them again."
            return false
        }
        self.picturedStack = nil
        let token = generation
        mapTask?.cancel()
        mapTask = Task { [weak self] in await self?.refreshDesk(token) }
        return false
    }

    /// Project the real desk only after the previous visit has returned its
    /// borrowed windows. No named workspace or source is created on disk.
    private func refreshDesk(_ token: Int) async {
        guard let coordinates else { return }
        let rows = WindowAccessibility.visibleStack(on: coordinates.nativeFrame)
        let stack = await Task.detached { WindowAccessibility.snapshot(on: coordinates.nativeFrame) }.value
        guard !Task.isCancelled, generation == token, current == .canvas(desktopTile) else { return }
        picturedStack = rows
        if frozenSweep != nil {
            sweepChanged = true
            return
        }
        let chosen = choice?.selected ?? []
        let compact = desktopGestures.tiles.values.filter { $0.display.id == coordinates.id }.sorted {
            $0.window.identity.number < $1.window.identity.number
        }.map(\.window)
        let compactIDs = Set(desktopGestures.tiles.keys)
        desk = makeDesk(compact + stack.filter { !compactIDs.contains($0.identity) }, on: coordinates)
        nativeWindows = deskWindows
        render()
        if !chosen.isSubset(of: Set(deskWindows.keys)) {
            surface.showNotice("A chosen window is gone. Check the selection.")
        }
        refreshCanvasLinks()
        rebuildMenu()
    }

    private func makeDesk(_ stack: [NativeWindow], on coordinates: DisplayCoordinates) -> Workspace {
        let snapshot = desktopDock.desktopMembers(stack, on: coordinates)
        let normal = snapshot.links.frames(scale: coordinates.scale)
        let byIdentity = Dictionary(uniqueKeysWithValues: snapshot.windows.map { ($0.value.identity, $0.key) })
        var workspace = Workspace(id: desktopTile, name: "Desktop", windows: [], items: [])
        for window in stack {
            guard let id = byIdentity[window.identity], let bundle = window.application.bundleIdentifier else { continue }
            let source = WindowSource.reference(for: bundle, document: window.document)
            workspace.windows.append(WorkspaceWindow(id: id, label: window.title, source: source,
                                                     nativeSize: window.frame.size, attachment: window.identity.attachment))
            let frame = desktopGestures.tiles[window.identity]?.frame ?? normal[id] ?? window.frame
            workspace.items.append(.window(id: id, frame: frame))
        }
        workspace.arrangement = snapshot.links
        deskWindows = snapshot.windows
        return workspace
    }

    private func sweepDesktop(_ chosen: [WindowOrderEntry], display: DisplayCoordinates) {
        guard current == .desktop, desktopResizeSession == nil, !desktopGestureBusy,
              !returning, !desktopDock.busy else { return }
        trace.info("direct desktop sweep released with \(chosen.count, privacy: .public) targets")
        guard !chosen.isEmpty else {
            showFocusNotice("No windows in that rectangle.")
            return
        }
        desktopGestureBusy = true
        refreshDocking()
        let token = generation
        let feedback = DesktopTiming.Span()
        let selected = Set(chosen.map(\.number))
        let tiles = chosen.compactMap { desktopGestures.tile(number: $0.number) }
        Task { [weak self] in
            guard let self else { return }
            defer {
                self.desktopGestureBusy = false
                self.refreshDocking()
            }
            let tileNumbers = Set(tiles.map { CGWindowID($0.panel.windowNumber) })
            let (live, access) = await Task.detached {
                // The tile owns the retained element. Only ordinary windows
                // need discovery before drawing. Revalidate both in beginFocus.
                let live = selected == tileNumbers ? [] : WindowAccessibility.snapshot(on: display.nativeFrame)
                let present = Set(live.map(\.identity.number)).union(tileNumbers)
                let blocked = chosen.filter { !present.contains($0.number) }
                return (live, Dictionary(uniqueKeysWithValues: blocked.map { ($0.number, WindowAccessibility.desktopAccess(to: $0)) }))
            }.value
            guard self.generation == token, self.current == .desktop else { return }
            let latest = Dictionary(uniqueKeysWithValues: self.desktopGestures.stack(on: display)
                .filter { selected.contains($0.number) }.map { ($0.number, $0) })
            let byNumber = Dictionary(uniqueKeysWithValues: live.map { ($0.identity.number, $0) })
            let byTile = Dictionary(uniqueKeysWithValues: tiles.map { (CGWindowID($0.panel.windowNumber), $0) })
            let confirmed = chosen.filter { latest[$0.number] == $0 }
            let windows = confirmed.compactMap { byNumber[$0.number] ?? byTile[$0.number]?.window }
            let excluded = chosen.filter { row in
                !confirmed.contains(row) || (byNumber[row.number] == nil && byTile[row.number] == nil)
            }
            let reasons = excluded.map { row in
                let owner = NSRunningApplication(processIdentifier: row.process)?.localizedName ?? "A window"
                if latest[row.number] == nil { return owner + " left during the sweep." }
                if latest[row.number] != row { return owner + " moved during the sweep." }
                return owner + " " + (access[row.number]?.reason ?? "could not be opened.")
            }
            guard !windows.isEmpty else {
                self.trace.notice("direct desktop sweep found no usable native windows")
                self.showFocusNotice(reasons.joined(separator: " ") + " Nothing was opened.")
                return
            }
            var workspace = self.makeDesk(windows, on: display)
            let ids = Dictionary(uniqueKeysWithValues: self.deskWindows.map { ($0.value.identity, $0.key) })
            let source = Dictionary(uniqueKeysWithValues: confirmed.compactMap { row -> (UUID, CGRect)? in
                guard let window = byNumber[row.number] ?? byTile[row.number]?.window,
                      let id = ids[window.identity] else { return nil }
                return (id, row.frame)
            })
            workspace.items = workspace.items.compactMap { item in
                source[item.id].map { .window(id: item.id, frame: $0) }
            }
            workspace.arrangement = nil
            let members = workspace.items.map(\.id)
            guard !members.isEmpty else {
                self.showFocusNotice("RichDesktop couldn’t open the selected windows.")
                return
            }
            self.coordinates = display
            self.panel.setFrame(display.appKitSafeFrame, display: false)
            self.desk = workspace
            self.nativeWindows = self.deskWindows
            self.sweepSpan = feedback
            self.trace.info("direct desktop sweep selected \(members.count, privacy: .public) windows and \(tiles.count, privacy: .public) tiles")
            let safe = display.nativeSafeFrame
            let animation = source.mapValues { $0.offsetBy(dx: -safe.minX, dy: -safe.minY) }
            let omitted = chosen.count - members.count
            if omitted > 0 {
                self.trace.notice("direct desktop sweep omitted \(omitted, privacy: .public) unavailable targets")
                DesktopTiming.record(.sweepFeedback, span: feedback, outcome: .issues,
                                     total: chosen.count, confirmed: members.count)
            }
            let omission = reasons.isEmpty ? nil : reasons.joined(separator: " ") +
                " Opened the other \(members.count) window\(members.count == 1 ? "" : "s")."
            self.show(.focus(self.desktopTile, members, single: members.count == 1),
                      directSweep: (animation, omission))
        }
    }

    private func resizeDesktop(_ row: WindowOrderEntry, to frame: CGRect, on display: DisplayCoordinates,
                               snapped: Bool, phase: DesktopGestures.ResizePhase,
                               lines: [ConnectedWindowLine], allowsCompact: Bool) {
        if let tile = desktopGestures.tile(number: row.number), !lines.contains(where: { $0.members.count > 1 }) {
            if phase == .release { desktopGestures.update(tile, to: frame) }
            return
        }
        if phase == .cancel, desktopResizeSession == nil { return }
        guard current == .desktop || workingViewIsInteractive || phase == .cancel,
              !desktopGestureBusy, !returning, !docking.busy else { return }
        let session = desktopResizeSession ?? DesktopResizeSession(hit: row, display: display,
                                                                  lines: lines, allowsCompact: allowsCompact)
        guard session.hit == row else { return }
        desktopResizeSession = session
        session.pending = DesktopResizeUpdate(frame: frame, phase: phase, snapped: snapped)
        guard session.task == nil else { return }
        session.task = Task { [weak self, weak session] in
            guard let self, let session else { return }
            await self.runDesktopResize(session)
        }
    }

    private func runDesktopResize(_ session: DesktopResizeSession) async {
        defer { session.task = nil }
        if !session.allowsCompact || current != .desktop || session.lines.contains(where: { $0.members.count > 1 }) {
            await runEdgeResize(session)
            return
        }
        if session.window == nil {
            let hit = session.hit
            let display = session.display.nativeFrame
            session.window = await Task.detached {
                WindowAccessibility.snapshot(on: display).first { $0.isCurrent(in: [hit]) && $0.frame == hit.frame }
            }.value
            guard let window = session.window else {
                desktopResizeSession = nil
                desktopGestures.cancel(notifyResize: false)
                let app = NSRunningApplication(processIdentifier: hit.process)?.localizedName ?? "The app"
                guard WindowAccessibility.row(hit.number) != nil else {
                    showFocusNotice(app + "’s window closed during the drag. Nothing else was changed.")
                    return
                }
                let access = await Task.detached { WindowAccessibility.desktopAccess(to: hit) }.value
                guard current == .desktop, desktopResizeSession == nil else { return }
                showFocusNotice(app + " " + (access.reason ?? "could not be resized."))
                return
            }
            let desktop = desktopDock.desktopMembers([window], on: session.display)
            if let id = desktop.windows.keys.first, desktopDock.arrangement.group(of: id) != nil {
                desktopGestures.cancel(notifyResize: false)
                desktopResizeSession = nil
                showFocusNotice((window.application.localizedName ?? "This window") +
                                " is docked. Pull it free by its title bar first.")
                return
            }
        }
        guard let window = session.window else { return }
        while let update = session.pending {
            session.pending = nil
            let terminal = update.phase != .change
            let snapTiming = terminal && update.snapped ? DesktopTiming.Span() : nil
            let desired = update.phase == .cancel ? window.frame : update.frame
            let result = await applyDesktopResize(session, window: window, desired: desired, cancel: update.phase == .cancel)
            let app = window.application.localizedName ?? "The app"
            if !result, WindowAccessibility.row(window.identity.number) == nil {
                desktopGestures.cancel(notifyResize: false)
                desktopResizeSession = nil
                showFocusNotice(app + "’s window closed during the drag. Nothing else was changed.")
                return
            }
            let compact = desktopGestures.tiles[window.identity] != nil
            if !terminal, result {
                let atMinimum = session.minimum.map { desired.width == $0.width || desired.height == $0.height } ?? false
                desktopGestures.resizeRepresentation(of: session.hit,
                    suffix: compact ? " · compact" : atMinimum ? " · " + app + "’s smallest" : "")
            }
            if terminal {
                if let snapTiming {
                    DesktopTiming.record(.desktopResizeSnap, span: snapTiming, outcome: result ? .complete : .issues,
                                         total: 1, confirmed: result ? 1 : 0)
                }
                if !result && update.phase == .release {
                    if session.current != window.frame {
                        _ = await applyDesktopResize(session, window: window, desired: window.frame, cancel: true)
                    }
                    let size = "\(Int(desired.width)) × \(Int(desired.height))."
                    let message = session.current == window.frame
                        ? app + " kept its size. It did not accept " + size
                        : app + " did not accept " + size
                    if (desired.width < window.frame.width || desired.height < window.frame.height),
                       let current = window.currentFrame(), current == session.current,
                       desktopGestures.tiles[window.identity] == nil {
                        showFocusNotice(message, for: .seconds(8), actionTitle: "Make It Compact There") { [weak self] in
                            self?.dismissFocusNotice()
                            Task { [weak self] in
                                guard let self, !self.desktopGestureBusy, self.current == .desktop else { return }
                                self.desktopGestureBusy = true
                                defer { self.desktopGestureBusy = false; self.refreshDocking() }
                                if !(await self.compactDesktopWindow(window, from: current, to: desired,
                                                                    on: session.display, minimum: current.size)) {
                                    self.showFocusNotice("That window could not be compacted.")
                                } else {
                                    self.showCompactWindowNotice(app)
                                }
                            }
                        }
                    } else { showFocusNotice(message) }
                } else if compact && update.phase == .release {
                    showCompactWindowNotice(app)
                }
                desktopResizeSession = nil
                return
            }
        }
    }

    private func runEdgeResize(_ session: DesktopResizeSession) async {
        if session.plan == nil {
            let rows = Dictionary(grouping: session.lines.flatMap { $0.members.map(\.row) }, by: \.number)
                .compactMapValues(\.first)
            let compact = Set(rows.keys.filter { desktopGestures.tile(number: $0) != nil })
            let native = rows.values.filter { !compact.contains($0.number) }
            let owners = Set(native.map(\.process))
            let participants = await Task.detached {
                WindowAccessibility.visibleMatches(in: Array(native),
                    applications: NSWorkspace.shared.runningApplications.filter { owners.contains($0.processIdentifier) },
                    timeout: 0.25, boundOwnerReads: true)
            }.value
            guard desktopResizeSession === session, participants[session.hit.number] != nil || compact.contains(session.hit.number) else {
                desktopResizeSession = nil
                desktopGestures.cancel(notifyResize: false)
                return
            }
            let eligible = Set(participants.keys).union(compact)
            let lines = session.lines.compactMap { line -> ConnectedWindowLine? in
                guard let first = line.members.first else { return nil }
                let peers = line.members.dropFirst().map(\.row).filter { eligible.contains($0.number) }
                return ConnectedWindowLine(source: first.row, edge: first.edge, peers: peers, tolerance: 0.5 / session.display.scale)
            }
            session.plan = WindowEdgeResizePlan(source: session.hit, lines: lines)
            session.participants = participants
            session.positions = rows.filter { eligible.contains($0.key) }.mapValues(\.frame)
        }
        guard let plan = session.plan else { return }
        while let update = session.pending {
            session.pending = nil
            let settled = await placeConnectedEdges(plan, session: session, update: update)
            if update.phase != .change {
                if settled, update.phase == .release, current != .desktop,
                   plan.lines.contains(where: { line in
                       line.members.contains { member in session.positions[member.row.number] != member.row.frame }
                   }) {
                    recordDraft(links: docking.arrangement, edited: true, showEditHint: session.announcedLimits.isEmpty)
                }
                desktopResizeSession = nil
                return
            }
        }
    }

    private func placeConnectedEdges(_ plan: WindowEdgeResizePlan, session: DesktopResizeSession,
                                     update: DesktopResizeUpdate) async -> Bool {
        let display = session.display
        let working = current != .desktop
        let source = update.phase == .cancel ? session.hit.frame : update.frame
        let keys = Dictionary(uniqueKeysWithValues: session.participants.keys.map { ($0, UUID()) })
        let numbers = Dictionary(uniqueKeysWithValues: keys.map { ($0.value, $0.key) })
        for _ in 0...(keys.count * 2) {
            let compact = Set(session.positions.keys.filter { desktopGestures.tile(number: $0) != nil })
            let planned = plan.frames(toward: source, minimums: session.minimums,
                                      canCompact: session.allowsCompact, compact: compact)
            let wantsCompact = update.phase == .cancel ? [] : planned.wantsCompact
            for number in session.compacted.subtracting(wantsCompact) {
                guard let window = session.participants[number], let frame = planned.frames[number] else { continue }
                let tile = working ? desktopGestures.workingTiles[window.identity] : desktopGestures.tiles[window.identity]
                guard let tile, let restored = await openCompactWindow(tile, at: frame.origin, size: frame.size) else { return false }
                if working {
                    finishWorkingCompact(tile, at: restored)
                } else {
                    desktopGestures.remove(window.identity)
                    desktopGestures.clearRecord(window.identity)
                }
                session.compacted.remove(number)
                session.positions[number] = restored
            }
            let targets = planned.frames.filter {
                session.positions[$0.key] != $0.value && keys[$0.key] != nil && !wantsCompact.contains($0.key)
            }
            if !targets.isEmpty {
                let windows = Dictionary(uniqueKeysWithValues: targets.keys.compactMap { number in
                    session.participants[number].map { (keys[number]!, $0) }
                })
                let original = Dictionary(uniqueKeysWithValues: targets.keys.compactMap { number in
                    session.positions[number].map { (keys[number]!, $0) }
                })
                let desired = Dictionary(uniqueKeysWithValues: targets.map { (keys[$0.key]!, $0.value) })
                let request = DockPlacement(windows: windows, released: [:], original: original, desired: desired,
                                            safe: display.nativeSafeFrame, tolerance: 0.5 / display.scale, permit: DockWritePermit())
                let answer = await focus.placeDock(request, borrowed: working)
                if let accepted = answer.accepted {
                    for (key, frame) in accepted {
                        guard let number = numbers[key] else { continue }
                        session.positions[number] = frame
                        if working, let id = nativeWindows.first(where: { $0.value.identity.number == number })?.key {
                            liveFrames[id] = frame
                            observedNativeFrames[id] = frame
                        }
                    }
                } else if answer.unrestored.isEmpty, let refusal = answer.refusal, let number = numbers[refusal.id] {
                    var minimum = session.minimums[number] ?? .zero
                    let before = minimum
                    if refusal.observed.width > refusal.requested.width { minimum.width = max(minimum.width, refusal.observed.width) }
                    if refusal.observed.height > refusal.requested.height { minimum.height = max(minimum.height, refusal.observed.height) }
                    guard minimum != before, update.phase != .cancel else { return false }
                    session.minimums[number] = minimum
                    continue
                } else {
                    trace.notice("Connected resize did not verify its native frames")
                    return false
                }
            }
            for (number, frame) in planned.frames where compact.contains(number) || wantsCompact.contains(number) {
                if let window = session.participants[number], wantsCompact.contains(number) {
                    let tile = working ? desktopGestures.workingTiles[window.identity] : desktopGestures.tiles[window.identity]
                    if let tile {
                        desktopGestures.update(tile, to: frame)
                    } else {
                        guard let before = session.positions[number], let minimum = session.minimums[number],
                              await compactDesktopWindow(window, from: before, to: frame, on: display,
                                                         minimum: minimum, working: working) else { return false }
                        session.compacted.insert(number)
                    }
                } else if let tile = desktopGestures.tile(number: number) {
                    desktopGestures.update(tile, to: frame)
                }
                session.positions[number] = frame
            }
            if update.phase != .cancel {
                reportEdgeResize(plan, planned: planned, session: session, update: update)
            }
            return true
        }
        return false
    }

    private func reportEdgeResize(_ plan: WindowEdgeResizePlan, planned: WindowEdgeResizePlan.Result,
                                  session: DesktopResizeSession, update: DesktopResizeUpdate) {
        let guides = plan.lines.filter { $0.members.count > 1 }.flatMap { line in
            line.members.compactMap { member in planned.frames[member.row.number].map { member.edge.line(in: $0) } }
        }
        let names = Set(plan.lines.flatMap { line in
            line.members.dropFirst().compactMap { member in
                session.participants[member.row.number]?.application.localizedName
                    ?? desktopGestures.tile(number: member.row.number)?.window.application.localizedName
            }
        }).sorted()
        var label = names.isEmpty ? nil : ListFormatter.localizedString(byJoining: names)
            + (names.count == 1 ? " stays connected" : " stay connected")
        var stops: [String] = []
        var notices: [String] = []
        for stop in planned.stopped {
            let number = stop.row.number
            let tile = desktopGestures.tile(number: number)
            let isIcon = tile != nil || session.compacted.contains(number)
            let minimum = isIcon ? WindowEdgeResizePlan.compactMinimum : session.minimums[number]
            guard let minimum, let name = tile?.window.application.localizedName
                ?? session.participants[number]?.application.localizedName else { continue }
            let points = Int((stop.edge.acrossWidth ? minimum.width : minimum.height).rounded())
            guard points > 0 else { continue }
            let dimension = stop.edge.acrossWidth ? "width" : "height"
            let subject = isIcon ? "\(name)’s icon" : name
            stops.append("\(subject): smallest \(dimension), \(points) pt")
            if (isIcon || !session.allowsCompact), session.announcedLimits[stop.edge, default: []].insert(number).inserted {
                var message = "\(subject) is at its smallest \(dimension): \(points) pt. The edge stops here."
                if !isIcon {
                    let shortcut = shortcuts.binding(.desktopResize)?.label ?? "⌃⌥R"
                    message += " Press \(shortcut) first to go smaller: \(name) becomes its icon."
                }
                notices.append(message)
            }
        }
        if !stops.isEmpty { label = stops.joined(separator: " · ") }
        if !notices.isEmpty { showFocusNotice(notices.joined(separator: " "), for: .seconds(7)) }
        if update.phase == .change, !guides.isEmpty || label != nil {
            desktopGestures.showResizeLine(guides, label: label, on: session.display)
        }
    }

    private func showCompactWindowNotice(_ app: String) {
        showFocusNotice(app + " is compact here. Drag it to move it, drag its edge to resize it. Double-click opens it.")
    }

    private func applyDesktopResize(_ session: DesktopResizeSession, window: NativeWindow, desired: CGRect,
                                    cancel: Bool) async -> Bool {
        let display = session.display
        let edges = session.lines.compactMap { $0.members.first?.edge }
        if let tile = desktopGestures.tiles[window.identity] {
            if !cancel && (desired.width < tile.minimum.width || desired.height < tile.minimum.height) {
                desktopGestures.update(tile, to: WindowEdgeResizePlan.iconFrame(desired, along: edges))
                return true
            }
            guard let restored = await openCompactWindow(tile, at: desired.origin, size: desired.size) else { return false }
            desktopGestures.remove(window.identity)
            desktopGestures.clearRecord(window.identity)
            session.current = restored
        }
        if desired == session.current { return true }
        let id = UUID()
        let request = DockPlacement(windows: [id: window], released: [:], original: [id: session.current],
                                    desired: [id: desired], safe: display.nativeSafeFrame,
                                    tolerance: 0.5 / display.scale, permit: DockWritePermit())
        let result = await focus.placeDock(request)
        if let accepted = result.accepted?[id] {
            session.current = accepted
            return true
        }
        if cancel || !result.unrestored.isEmpty { return false }
        if let refusal = result.refusal {
            focus.measure(window, scale: display.scale, actual: refusal.observed,
                          requested: refusal.requested, cell: refusal.cell)
        }
        let observed = result.refusal?.observed
        let fixed = observed == nil ? await focus.fixedDesktopWindow(window) : false
        let minimum = observed.map { actual in
            CGSize(width: actual.width > desired.width ? actual.width : 1,
                   height: actual.height > desired.height ? actual.height : 1)
        } ?? (fixed ? session.current.size : CGSize(width: 1, height: 1))
        guard desired.width < minimum.width || desired.height < minimum.height else { return false }
        session.minimum = minimum
        let hold = WindowEdgeResizePlan.compactPull
        if desired.width >= minimum.width - hold && desired.height >= minimum.height - hold {
            let plan = WindowEdgeResizePlan(source: session.hit, lines: session.lines)
            guard let constrained = plan.frames(toward: desired, minimums: [session.hit.number: minimum],
                                                canCompact: false, compact: []).frames[session.hit.number] else { return false }
            if constrained == session.current { return true }
            let placement = DockPlacement(windows: request.windows, released: request.released, original: request.original,
                                          desired: [id: constrained], safe: request.safe, tolerance: request.tolerance,
                                          permit: DockWritePermit())
            guard let resized = await focus.placeDock(placement).accepted?[id] else { return false }
            session.current = resized
            return true
        }
        let icon = WindowEdgeResizePlan.iconFrame(desired, along: edges)
        return await compactDesktopWindow(window, from: session.current, to: icon, on: display, minimum: minimum)
    }

    private func compactDesktopWindow(_ window: NativeWindow, from native: CGRect, to frame: CGRect,
                                      on display: DisplayCoordinates, minimum: CGSize, working: Bool = false) async -> Bool {
        guard (working || current == .desktop), dockingSuspensions.isEmpty,
              let home = RestingDesktop.Display(coordinates: display) else { return false }
        let record = DesktopGestures.CompactRecord(identity: window.identity.attachment, original: window.frame,
                                                   minimum: minimum, home: home, frame: frame, parkingX: 0,
                                                   name: window.displayName, bundle: window.application.bundleIdentifier)
        guard let parked = await parkCompactWindow(window, from: native, record: record, persist: !working) else {
            trace.notice("Compact window could not verify parking")
            return false
        }
        openingApplications[window.identity.process] = nil
        desktopGestures.add(window, at: frame, on: display, minimum: minimum, parked: parked, record: record, working: working)
        if working {
            workingCompactOrigins[window.identity] = native
            focus.showMember(window, visible: false)
            if let id = nativeWindows.first(where: { $0.value.identity == window.identity })?.key {
                liveFrames[id] = nil
                observedNativeFrames[id] = nil
            }
        }
        trace.info("Desktop window compacted without minimizing to the Dock")
        rebuildMenu()
        return true
    }

    private func parkCompactWindow(_ window: NativeWindow, from frame: CGRect,
                                   record: DesktopGestures.CompactRecord, persist: Bool = true) async -> CGRect? {
        let main = CGDisplayBounds(CGMainDisplayID())
        let others = NSScreen.screens.compactMap(DisplayCoordinates.init(screen:)).map(\.nativeFrame).filter { $0 != main }
        let bounds = [main] + others
        for point in NativeFocus.desktopParkingOrigins(for: frame.size, displays: bounds) {
            var record = record
            record.parkingX = point.x
            record.observed = nil
            guard !persist || desktopGestures.record(record) else { return nil }
            switch await focus.parkDesktopWindow(window, from: frame, at: point, displays: bounds) {
            case .parked(let parked):
                record.observed = parked
                if persist { _ = desktopGestures.record(record) }
                return parked
            case .unchanged:
                continue
            case .unverified:
                trace.notice("Compact window move needs recovery")
                return nil
            }
        }
        if persist { desktopGestures.clearRecord(window.identity) }
        return nil
    }

    private func openCompactWindow(_ tile: DesktopGestures.Tile, at point: CGPoint, size: CGSize? = nil) async -> CGRect? {
        await placeCompactWindow(tile.window, from: tile.parkedFrame, at: point,
                                 size: size ?? tile.window.frame.size, on: tile.display)
    }

    private func placeCompactWindow(_ window: NativeWindow, from parked: CGRect, at point: CGPoint,
                                    size requested: CGSize, on display: DisplayCoordinates) async -> CGRect? {
        let safe = display.nativeSafeFrame
        let size = CGSize(width: min(requested.width, safe.width), height: min(requested.height, safe.height))
        let origin = CGPoint(x: max(safe.minX, min(point.x, safe.maxX - size.width)),
                             y: max(safe.minY, min(point.y, safe.maxY - size.height)))
        let id = UUID()
        let request = DockPlacement(windows: [id: window], released: [:], original: [id: parked],
                                    desired: [id: CGRect(origin: origin, size: size)], safe: safe,
                                    tolerance: 1 / display.scale, permit: DockWritePermit())
        return await focus.placeDock(request).accepted?[id]
    }

    @objc private func trackLaunch(_ event: Notification) {
        guard let app = event.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication else { return }
        let pid = app.processIdentifier
        if event.name == NSWorkspace.didLaunchApplicationNotification {
            guard app.activationPolicy == .regular, let date = app.windowLaunchDate else { return }
            openingApplications[pid] = .init(process: pid, date: date)
        } else {
            if observedForeground == pid { observedForeground = nil }
            openingApplications[pid] = nil
        }
    }

    private var canRecoverCompactWindow: Bool {
        current == .desktop && !returning && !preparingToQuit && compactRestoration == nil &&
            compactDisplayRepair == nil && desktopResizeSession == nil && !usingStageManager && !desktopGestureBusy &&
            !desktopGestures.ownsPointer && displayRepairPointerIdle && !desktopDock.busy &&
            dockingSuspensions.isEmpty && AXIsProcessTrusted()
    }

    // Log decisions, not timer ticks. Only the reason and counts leave this method.
    private func reportCompactDecision(_ reason: DesktopTiming.CompactReason, _ outcome: DesktopTiming.Outcome,
                                       since span: DesktopTiming.Span) {
        guard lastCompactDecision != reason || outcome == .complete else { return }
        lastCompactDecision = reason
        DesktopTiming.record(.desktopReopen, span: span, outcome: outcome, total: 1,
                             confirmed: outcome == .complete ? 1 : 0, compactReason: reason)
    }

    private func recoverRelaunchedCompactWindow(in stack: @autoclosure () -> [WindowOrderEntry]) {
        guard !recoveringCompactRelaunch, canRecoverCompactWindow,
              let app = NSWorkspace.shared.frontmostApplication, app.activationPolicy == .regular,
              let bundle = app.bundleIdentifier, let launch = app.windowLaunchDate else { return }
        let records = desktopGestures.compactRecords.filter {
            $0.canRecoverOnRelaunch && $0.bundle == bundle && $0.identity.launched != launch
        }
        let pid = app.processIdentifier
        let entering = observedForeground != pid
        var opening = openingApplications[pid]
        guard entering || opening?.date == launch || !records.isEmpty else { return }
        let span = DesktopTiming.Span()
        let rows = stack().filter { $0.process == pid }
        guard !rows.isEmpty else { return }
        let displays = NSScreen.screens.compactMap(DisplayCoordinates.init(screen:))
        let reachable = rows.filter { row in
            displays.contains { FocusLayout.hasReachableTitle(in: row.frame, area: $0.nativeSafeFrame, occupied: []) }
        }
        if entering {
            lastCompactDecision = nil
            observedForeground = pid
            if opening == nil, reachable.isEmpty {
                opening = .init(entry: .activation(Set(rows.map(\.number))), process: pid, date: launch)
            }
        }
        opening?.presented.formUnion(reachable.map(\.number))
        let compact = Set(desktopGestures.tiles.keys).union(desktopGestures.workingTiles.keys)
        let candidates = CompactRecovery.candidates(rows: rows, launch: launch, opening: opening,
                                                    displays: displays.map(\.nativeFrame), records: records, compact: compact)
        if case .activation = opening?.entry, candidates.isEmpty {
            opening = nil
        }
        openingApplications[pid] = opening
        guard !candidates.isEmpty else {
            if !records.isEmpty, !reachable.isEmpty {
                if opening == nil {
                    for record in records { desktopGestures.clearRecord(record.identity.identity) }
                } else {
                    reportCompactDecision(.waitingForSibling, .unavailable, since: span)
                }
            } else if reachable.isEmpty {
                let owned = compact.contains { $0.process == pid && $0.launched == launch }
                reportCompactDecision(owned ? .liveTile : .noCandidate, .unavailable, since: span)
            }
            return
        }
        let presses = NativeFocus.presses
        recoveringCompactRelaunch = true
        Task {
            defer { recoveringCompactRelaunch = false }
            let match = await Task.detached { () -> (CompactRecovery, NativeWindow)? in
                let matches = WindowAccessibility.visibleMatches(in: rows, applications: [app], timeout: 0.2,
                                                                 includeSources: false, boundOwnerReads: true)
                let root = AXUIElementCreateApplication(app.processIdentifier)
                AXUIElementSetMessagingTimeout(root, 0.12)
                let focused = WindowAccessibility.value(root, kAXFocusedWindowAttribute)
                for candidate in candidates {
                    guard let window = matches[candidate.row.number],
                          candidate.accepts(focused: focused.map { CFEqual($0, window.element) } == true) else { continue }
                    return (candidate, window)
                }
                return nil
            }.value
            guard let (candidate, window) = match else {
                reportCompactDecision(.noEligibleMatch, .unavailable, since: span)
                return
            }
            guard window.identity.launched == launch, canRecoverCompactWindow,
                  candidate.record != nil || openingApplications[pid]?.includes(window.identity) == true,
                  NativeFocus.presses == presses, desktopGestures.tiles[window.identity] == nil,
                  desktopGestures.workingTiles[window.identity] == nil,
                  NSWorkspace.shared.frontmostApplication?.processIdentifier == app.processIdentifier,
                  displays == NSScreen.screens.compactMap(DisplayCoordinates.init(screen:)) else {
                reportCompactDecision(.stateChanged, .interrupted, since: span)
                return
            }
            let display = displays.first { screen in
                if let record = candidate.record {
                    return RestingDesktop.Display(coordinates: screen)?.id == record.home.id
                }
                return screen.nativeFrame == candidate.cornerDisplay
            } ?? displays.first { $0.id == CGMainDisplayID() }
            guard let display else { return }
            let point = candidate.origin(on: display.nativeFrame, safe: display.nativeSafeFrame)
            let reason: DesktopTiming.CompactReason
            if candidate.record != nil { reason = .exactRecord }
            else if case .activation = opening?.entry { reason = .runningWindow }
            else { reason = records.isEmpty ? .missingRecord : .changedRecord }
            let restored = await placeCompactWindow(window, from: candidate.row.frame, at: point,
                                                    size: candidate.row.frame.size, on: display)
            reportCompactDecision(reason, restored == nil ? .issues : .complete, since: span)
            if restored != nil {
                openingApplications[pid]?.presented.insert(window.identity.number)
                if let record = candidate.record { desktopGestures.clearRecord(record.identity.identity) }
            }
        }
    }

    @objc private func openCompactFromMenu(_ sender: NSMenuItem) {
        guard let number = (sender.representedObject as? NSNumber)?.uint32Value,
              let tile = desktopGestures.tiles.values.first(where: { $0.window.identity.number == number }) else { return }
        openDesktopTile(tile.window.identity)
    }

    private func openDesktopTile(_ identity: WindowIdentity) {
        let working = current != .desktop
        let tile = working ? desktopGestures.workingTiles[identity] : desktopGestures.tiles[identity]
        guard let tile, !desktopGestureBusy else { return }
        desktopGestureBusy = true
        refreshDocking()
        Task { [weak self] in
            guard let self else { return }
            defer { self.desktopGestureBusy = false; self.refreshDocking() }
            guard let frame = await self.openCompactWindow(tile, at: tile.frame.origin) else {
                self.showFocusNotice("That window could not be opened.")
                return
            }
            if working {
                self.finishWorkingCompact(tile, at: frame)
            } else {
                self.desktopGestures.remove(identity)
                self.desktopGestures.clearRecord(identity)
            }
            let native = NativeWindow(identity: identity, application: tile.window.application, element: tile.window.element,
                                      title: tile.window.title, document: tile.window.document, frame: frame)
            _ = await self.focus.bringForward([native], key: native)
        }
    }

    private func finishWorkingCompact(_ tile: DesktopGestures.Tile, at frame: CGRect) {
        let window = tile.window
        if let original = workingCompactOrigins.removeValue(forKey: window.identity) {
            focus.recordWorkingMove(window, from: original, to: frame)
        }
        desktopGestures.removeWorkingTile(window.identity)
        focus.showMember(window, visible: true)
        if let id = nativeWindows.first(where: { $0.value.identity == window.identity })?.key {
            liveFrames[id] = frame
            observedNativeFrames[id] = frame
        }
    }

    private func reopenWorkingCompacts(except retained: Set<WindowIdentity> = []) async {
        for tile in Array(desktopGestures.workingTiles.values) where !retained.contains(tile.window.identity) {
            guard let original = workingCompactOrigins[tile.window.identity],
                  await openCompactWindow(tile, at: original.origin, size: original.size) != nil else { continue }
            workingCompactOrigins[tile.window.identity] = nil
            desktopGestures.removeWorkingTile(tile.window.identity)
        }
    }

    private func restoreDesktopTiles() async {
        for identity in expandedTiles {
            guard let tile = desktopGestures.tiles[identity],
                  let record = desktopGestures.compactRecords.first(where: { $0.identity.identity == identity }),
                  let native = tile.window.currentFrame() else { continue }
            if let parked = await parkCompactWindow(tile.window, from: native, record: record) {
                desktopGestures.updateParking(identity, to: parked)
            } else {
                desktopGestures.remove(identity)
            }
        }
        expandedTiles.removeAll()
    }

    private func openTilesForQuit() async {
        for tile in desktopGestures.tiles.values {
            if let frame = await openCompactWindow(tile, at: tile.frame.origin),
               var record = desktopGestures.compactRecords.first(where: { $0.identity.identity == tile.window.identity }) {
                record.observed = frame
                _ = desktopGestures.record(record)
            }
        }
    }

    private func resumeCompactWindows() async -> String? {
        guard AXIsProcessTrusted(), current == .desktop else { return nil }
        let records = desktopGestures.compactRecords
        guard !records.isEmpty else { return nil }
        let owners = Set(records.map { $0.identity.process })
        let (matches, numbers) = await Task.detached {
            let matches = WindowAccessibility.visibleMatches(in: WindowAccessibility.order().filter { owners.contains($0.process) },
                applications: NSWorkspace.shared.runningApplications.filter { owners.contains($0.processIdentifier) },
                timeout: 0.5, boundOwnerReads: true)
            return (matches, WindowAccessibility.windowNumbers())
        }.value
        let displays = NSScreen.screens.compactMap(DisplayCoordinates.init(screen:))
        guard let main = displays.first(where: { $0.id == CGMainDisplayID() }), current == .desktop else { return nil }
        var closed: [String] = []
        var changed: [String] = []
        for record in records {
            let owner = NSRunningApplication(processIdentifier: record.identity.process)
            let name = record.name ?? owner?.localizedName ?? "A compact window"
            guard owner?.windowLaunchDate == record.identity.launched, numbers?.contains(record.identity.number) != false else {
                if owner?.windowLaunchDate == record.identity.launched || !record.canRecoverOnRelaunch {
                    closed.append(name)
                    desktopGestures.clearRecord(record.identity.identity)
                } else if record.closureReported != true, !backgroundOnly {
                    var retained = record
                    retained.closureReported = true
                    if desktopGestures.record(retained) { closed.append(name) }
                }
                continue
            }
            guard let window = matches[record.identity.number], window.identity == record.identity.identity else {
                changed.append(name)
                continue
            }
            guard window.frame == record.observed ||
                  (record.observed == nil && (window.frame == record.original || window.frame.minX == record.parkingX)) else {
                desktopGestures.clearRecord(window.identity)
                changed.append(name)
                continue
            }
            let display = displays.first { RestingDesktop.Display(coordinates: $0)?.id == record.home.id } ?? main
            let frame = record.frame.offsetBy(dx: display.nativeFrame.minX - record.home.frame.minX,
                                              dy: display.nativeFrame.minY - record.home.frame.minY)
            let parked = abs(window.frame.minX - record.parkingX) < 0.5 &&
                NativeFocus.isParkedOnDesktop(window.frame, displays: displays.map(\.nativeFrame))
            let original = NativeWindow(identity: window.identity, application: window.application, element: window.element,
                                        title: window.title, document: window.document, frame: record.original)
            if parked {
                desktopGestures.add(original, at: frame, on: display, minimum: record.minimum,
                                    parked: window.frame, record: record)
            } else if let restored = await parkCompactWindow(window, from: window.frame, record: record) {
                desktopGestures.add(original, at: frame, on: display, minimum: record.minimum,
                                    parked: restored, record: record)
            } else {
                changed.append(name)
            }
        }
        guard !backgroundOnly else { return nil }
        let restored = desktopGestures.tiles.count
        let waiting = desktopGestures.waitingForDisplay
        let saved = library.destinations.reduce(library.savedPlaces?.count ?? 0) { $0 + $1.savedViews.count }
        guard restored > 0 || saved > 0 || waiting > 0 || !closed.isEmpty || !changed.isEmpty else { return nil }
        var summary = ["RichDesktop is open again. \(restored) compact and \(saved) saved."]
        if waiting > 0 { summary.append("\(waiting) waiting for a display.") }
        if !closed.isEmpty { summary.append("Closed: " + closed.joined(separator: ", ") + ".") }
        if !changed.isEmpty { summary.append("Could not restore " + changed.joined(separator: ", ") + ".") }
        return summary.joined(separator: " ")
    }

    private func updateScreen() {
        let pointer = NSEvent.mouseLocation
        if let current = NSScreen.screens.first(where: { $0.frame.contains(pointer) }) ?? NSScreen.main,
           let display = DisplayCoordinates(screen: current) {
            coordinates = display
            panel.setFrame(current.visibleFrame, display: true)
        }
    }

    private func importWindows(adding: Bool = false) {
        guard !storageProblem, !importLoading, NSApp.modalWindow == nil else { return }
        closeSettings()
        if adding, addWindowsPopup?.isVisible == true {
            addWindowsPopup?.close()
            addWindowsPopup = nil
            return
        }
        guard canArrange() else { return }
        if !adding { updateScreen() }
        guard let coordinates else { return }
        let token = generation
        importLoading = true
        Task { [weak self] in
            let available = await Task.detached {
                WindowAccessibility.importable(on: coordinates.nativeFrame)
            }.value
            guard let self else { return }
            defer { self.importLoading = false }
            guard self.generation == token else { return }
            var options = available
            if let edit = self.edit, adding {
                let present = Set(edit.workspace.items.flatMap(\.windowIDs))
                options = available.compactMap { candidate in
                    guard let attachment = candidate.model.attachment,
                          let previous = edit.workspace.windows.first(where: { $0.attachment == attachment }) else { return candidate }
                    guard !present.contains(previous.id) else { return nil }
                    return WindowImport(model: previous, item: .window(id: previous.id, frame: candidate.item.frame))
                }
            }
            if adding {
                self.addWindowsPopup = WindowPicker.additions(options, anchor: self.canvasActions.addWindowsAnchor,
                                                            safe: coordinates.appKitSafeFrame) { [weak self] option in
                    guard let self, self.generation == token, self.edit != nil else { return }
                    self.addWindowsPopup?.close()
                    self.addWindowsPopup = nil
                    self.edit?.add([option.model], items: [option.item])
                    self.editSelection = [option.item.id]
                    self.render()
                    self.surface.hint = "“" + option.model.label + "” is back in this workspace."
                }
                return
            }
            guard let (name, selected) = WindowPicker.choose(from: options, across: coordinates.nativeFrame,
                                                               in: coordinates.appKitSafeFrame), self.generation == token else { return }
            let workspace = Workspace(name: name, windows: selected.map(\.model), items: selected.map(\.item))
            var updated = self.library
            updated.workspaces.append(workspace)
            self.persist(updated)
            if self.library.workspaces.contains(where: { $0.id == workspace.id }) {
                self.show(.canvas(workspace.id))
                self.surface.showNotice("“" + name + "” is a workspace now. Drag across a few windows to work with them, or press Arrange to group them.", for: 6)
                self.rememberSuiteSources(in: workspace, on: coordinates.nativeFrame)
            }
        }
    }

    private func canArrange() -> Bool {
        if AXIsProcessTrusted() {
            authorizingAccessibility = false
            updateControls()
            if current != .desktop, paused == nil, !panel.isVisible {
                panel.orderFrontRegardless()
            }
            return true
        }
        // Overview is above ordinary windows. Yield it while macOS presents its
        // own authorization surface and raise it on the user's next successful try.
        panel.orderOut(nil)
        dismissWheelHint()
        authorizingAccessibility = true
        updateControls()
        if !askedForAccessibility {
            askedForAccessibility = true
            _ = AXIsProcessTrustedWithOptions([kAXTrustedCheckOptionPrompt.takeUnretainedValue(): true] as CFDictionary)
        } else {
            let alert = NSAlert()
            alert.messageText = "Allow RichDesktop to arrange windows"
            alert.informativeText = "Turn on RichDesktop in Privacy & Security → Accessibility, then try again."
            alert.addButton(withTitle: "Open System Settings")
            alert.addButton(withTitle: "Cancel")
            if alert.runModal() == .alertFirstButtonReturn,
               let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility") {
                NSWorkspace.shared.open(url)
            }
        }
        return false
    }

    private func rememberSuiteSources(in workspace: Workspace, on display: CGRect) {
        let suiteOwners = Set(["com.richos.app", "app.richos.richfiles"])
        guard workspace.windows.contains(where: { suiteOwners.contains($0.source.bundleIdentifier) }) else { return }
        Task { [weak self] in
            let live = await Task.detached { WindowAccessibility.snapshot(on: display) }.value
            let linked = Self.link(workspace, to: live)
            var sources: [UUID: WindowSource] = [:]
            for (id, window) in linked where suiteOwners.contains(window.application.bundleIdentifier ?? "") {
                sources[id] = await SuiteSources.capture(window, includingShelf: false)
            }
            guard let self, !sources.isEmpty,
                  let index = self.library.workspaces.firstIndex(where: { $0.id == workspace.id }) else { return }
            var updated = self.library
            for slot in updated.workspaces[index].windows.indices {
                let known = updated.workspaces[index].windows[slot]
                if known.source.suiteState == nil, let source = sources[known.id] {
                    updated.workspaces[index].windows[slot].source = source
                }
            }
            if updated != self.library { self.persist(updated) }
        }
    }

    private func render(controls: Bool = true) {
        surface.resetKeyboardSelection()
        surface.highlighted = []
        surface.hovered = nil
        if let namingGroup, editSelection != [namingGroup] { clearGroupName() }
        surface.editing = edit != nil
        surface.liveIDs = []
        surface.linkedBounds = []
        surface.isMap = current == .overview
        surface.sweepCaption = ""
        surface.allowsSweep = current.workspaceID != nil && edit == nil
        if current == .overview {
            surface.title = "Workspace Map"
            surface.hint = ""
            surface.hovered = overviewWheelTarget
            surface.mapReturns = true
            renderMap()
        } else if let workspace = edit?.workspace ?? currentWorkspace {
            surface.title = current == .canvas(desktopTile) ? "Overview" : selectedSavedView(in: current)?.name ?? workspace.name
            surface.hint = edit == nil ? "Drag across windows to focus" : "Click windows to select them. Drag one to move it, or its corner to resize it. A group is selected by its name."
            render(workspace)
            if edit != nil { surface.highlighted = editSelection }
        }
        if controls {
            renderCanvasActions()
            placeGroupNameEditor()
        }
    }

    private func renderCanvasActions() {
        canvasActions.clear()
        canvasActions.overview = current == .overview
        canvasActions.arranging = edit != nil
        func button(_ title: String, _ action: Selector, enabled: Bool = true,
                    primary: Bool = false, tip: String? = nil) {
            canvasActions.button(title, self, action, enabled: enabled, primary: primary, tip: tip)
        }
        func label(_ title: String, style: WorkspaceBarLabel.Style = .secondary) {
            canvasActions.label(title, style: style)
        }

        if let edit {
            let groups = editSelection.filter { groupMembers[$0] != nil }.count
            let windows = editSelection.count - groups
            let parts = [(windows, "window"), (groups, "group")].compactMap {
                $0.0 == 0 ? nil : "\($0.0) \($0.1)\($0.0 == 1 ? "" : "s")"
            }
            label("Arranging", style: .badge)
            label(edit.workspace.name, style: .title)
            label(parts.isEmpty ? "Nothing selected" : parts.joined(separator: ", ") + " selected")
            button("Group", #selector(groupSelection), enabled: windows >= 2 && groups == 0,
                   tip: windows < 2 ? "Select two or more windows first" : "Group the selected windows at half the size")
            button("Ungroup", #selector(ungroupSelection), enabled: groups > 0 && windows == 0,
                   tip: groups == 0 ? "Select a group by its name first" : "Take the group apart at its original size")
            button("Rename", #selector(renameSelection), enabled: groups == 1 && windows == 0,
                   tip: groups != 1 ? "Select one group by its name first" : "Change the group’s name")
            button("Remove from Workspace", #selector(removeSelection), enabled: !editSelection.isEmpty,
                   tip: editSelection.isEmpty ? "Select a window first" : "The selected windows stay open")
            button("Add Windows…", #selector(addWindows), tip: "Bring in a window from this display")
            canvasActions.spacer()
            button("Undo", #selector(undoArrange), enabled: edit.canUndo,
                   tip: edit.canUndo ? "Take back the last change ⌘Z" : "Nothing to take back yet")
            button("Cancel", #selector(cancelArrange), tip: "Leave the canvas the way it was · Esc")
            button("Done", #selector(doneArrange), primary: true, tip: "Keep this arrangement")
        } else if current == .overview {
            canvasActions.setMapCaption("Point at a workspace and roll the wheel in to enter it.    A click opens it too.")
            canvasActions.spacer()
            button("Commands", #selector(showCommands))
            button("▢  New Workspace", #selector(newWorkspace), enabled: !storageProblem)
        } else if current == .canvas(desktopTile), choice == nil {
            label("Desktop", style: .title)
            let count = desk?.items.count ?? 0
            let compact = desktopGestures.tiles.values.filter { $0.display.id == coordinates?.id }.count
            label("\(count) window\(count == 1 ? "" : "s")" + (compact > 0 ? ", \(compact) compact" : ""))
            label("Drag across windows or roll in where you point.")
            canvasActions.spacer()
            button("Return to Desktop", #selector(desktop))
        } else if let workspace = currentWorkspace {
            let members = focusedMembers(in: current)
            let parent = members == nil ? "Overview" : workspace.name
            button("‹  " + parent, #selector(stepOut),
                   tip: "Step out one level" + (shortcuts.binding(.canvasStepOut).map { " · " + $0.label } ?? ""))
            if members == nil {
                if choice != nil {
                    label("Choosing windows", style: .title)
                    label("Drag to add windows. Click to add or remove one.")
                    return
                }
                label(workspace.name, style: .title)
                button("Choose Windows", #selector(chooseWindows))
                let count = workspace.items.flatMap(\.windowIDs).count
                if workspace.id == desktopTile {
                    label(AXIsProcessTrusted() ? (count == 0 ? "No available windows on this display" : "Drag across windows to work together. Roll in to return.") : "Allow Accessibility in Settings to see windows here.")
                    canvasActions.spacer()
                    button("Return to Desktop", #selector(desktop))
                    return
                }
                let groupCount = groupMembers.count
                let groupText = groupCount == 0 ? "no groups yet" : "\(groupCount) group\(groupCount == 1 ? "" : "s")"
                label("\(count) window\(count == 1 ? "" : "s"), " + groupText)
                canvasActions.spacer()
                if reopening != nil {
                    label("Opening workspace", style: .ink)
                    button("Stop Opening", #selector(stopOpening))
                } else {
                    label("▱  Drag across a few windows and release to work with them at full size.", style: .ink)
                }
                if workspace.arranged == true || !workspace.liveCanvasMembers.isEmpty {
                    button(workspace.arranged == true ? "Show Miniatures" : "Show Live Windows",
                           #selector(toggleLiveCanvas), enabled: !storageProblem && !docking.busy,
                           tip: workspace.arranged == true ? "Return to the workspace canvas" :
                               "Work in the real windows here. Docking changes this workspace.")
                }
                button("Arrange", #selector(beginArrange), enabled: !storageProblem,
                       tip: "Move, resize and group the windows on this canvas")
                return
            }
            let ids = members ?? []
            if let saved = selectedSavedView(in: current) {
                label(saved.name, style: .title)
                if savedViewChanged || !addedMembers.isEmpty {
                    label("●  Unsaved changes", style: .attention)
                    button("Update Saved View", #selector(updateSavedView), enabled: !storageProblem, primary: true)
                    button(saved.layout == nil ? "Put Back" : "Go Back to Saved Layout", #selector(putBack))
                    button("Save as New…", #selector(saveView))
                } else {
                    let time = saved.savedAt.map { DateFormatter.localizedString(from: $0, dateStyle: .medium, timeStyle: .short) }
                    label(time.map { "Saved " + $0 } ?? "Saved")
                }
            } else {
                label(ids.count == 1 ? workspace.windows.first { $0.id == ids.first }?.label ?? "1 window" : "\(ids.count) windows in focus", style: .title)
                label("●  Not saved yet", style: .attention)
                button("+  Save This View…", #selector(saveView), enabled: !storageProblem, primary: true)
            }
            let behind = memberRows(ids, in: workspace).filter { $0.state.hasPrefix("Behind") }
            if !behind.isEmpty {
                label("Behind")
                for member in behind.prefix(2) {
                    let item = canvasActions.button(member.name, self, #selector(focusBehind(_:)), tip: "Bring " + member.name + " to the front")
                    item.identifier = NSUserInterfaceItemIdentifier(member.id.uuidString)
                }
            }
            canvasActions.spacer()
            let needsYou = ids.filter { placeStatuses[$0]?.needsAttention == true }.count
            if needsYou > 0 {
                let text = needsYou == 1 ? "1 item needs you" : "\(needsYou) items need you"
                button("⚠  " + text, #selector(showMembers(_:)))
            }
            if let moment = linkedMediaMoment() {
                button("Play " + moment.time, #selector(playLinkedMediaMoment), tip: "Open this moment in the owning app")
            }
            button("Choose Windows", #selector(chooseWindows))
            button("In this view  ⌄", #selector(showMembers(_:)))
        }
    }

    @objc private func focusBehind(_ button: NSButton) {
        if let value = button.identifier?.rawValue, let id = UUID(uuidString: value) { focusNamedWindow(id) }
    }

    private func orderedMembers(_ ids: [UUID]) -> [(id: UUID, frame: CGRect)] {
        guard !liveFrames.isEmpty else { return [] }
        let active = Dictionary(uniqueKeysWithValues: ids.compactMap { id -> (CGWindowID, UUID)? in
            guard let number = nativeWindows[id]?.identity.number, liveFrames[id] != nil else { return nil }
            return (number, id)
        })
        return WindowAccessibility.order().compactMap { row in active[row.number].map { ($0, row.frame) } }
    }

    private func coveringMember(_ frame: CGRect, among earlier: [(id: UUID, frame: CGRect)]) -> UUID? {
        let area = coordinates?.nativeSafeFrame ?? frame
        guard !FocusLayout.hasReachableTitle(in: frame, area: area, occupied: earlier.map(\.frame)) else { return nil }
        let title = CGRect(x: frame.minX, y: frame.minY, width: frame.width, height: min(frame.height, FocusLayout.titleStripHeight))
        return earlier.first { $0.frame.intersects(title) }?.id
    }

    // The painted members already account for fit, nesting, miniature
    // scale and any live documents. Keep that actual destination for Undo.
    private var picturedMembers: [UUID: CGRect] {
        Dictionary(uniqueKeysWithValues: sweep.map { ($0.id, $0.frame) })
    }

    @objc private func beginArrange() {
        closeSettings()
        guard NSApp.modalWindow == nil, let workspace = currentWorkspace, canArrange() else { return }
        beforeArrange = picturedMembers
        edit = CanvasArrangement(workspace)
        let bounds = CanvasGeometry.enclosingFrame(workspace.items.map(\.frame))
        if !bounds.isNull { arrangeViewport = (bounds, canvasScale) }
        editSelection = []
        show(current, record: false)
        focusArrangement()
    }

    private func saveArrangementDraft() -> Bool {
        guard let edit else { return true }
        do {
            let draft = ArrangementDraft(edit: edit, selection: editSelection, before: beforeArrange,
                                         namingGroup: namingGroup, groupName: namingGroup == nil ? nil : groupNameDraft)
            try FileManager.default.createDirectory(at: arrangementDraft.deletingLastPathComponent(),
                                                   withIntermediateDirectories: true,
                                                   attributes: [.posixPermissions: 0o700])
            try JSONEncoder().encode(draft).write(to: arrangementDraft, options: .atomic)
            return true
        } catch {
            surface.showNotice("RichDesktop will wait to restart until it can save this arrangement.")
            return false
        }
    }

    private func restoreArrangementDraft() {
        guard !storageProblem, let data = try? Data(contentsOf: arrangementDraft),
              let draft = try? JSONDecoder().decode(ArrangementDraft.self, from: data),
              let workspace = workspace(for: draft.edit.workspace.id) else { return }
        backgroundOnly = false
        let view = DesktopView.canvas(workspace.id)
        show(view, record: false)
        edit = draft.edit
        editSelection = draft.selection
        beforeArrange = draft.before
        let bounds = CanvasGeometry.enclosingFrame(workspace.items.map(\.frame))
        if !bounds.isNull { arrangeViewport = (bounds, canvasScale) }
        render()
        focusArrangement()
        if let group = draft.namingGroup { editGroupName(group, draft: draft.groupName ?? "") }
    }

    private func focusArrangement() {
        panel.permitsKeyboardFocus = true
        panel.makeKey()
        panel.makeFirstResponder(surface)
    }

    @objc private func cancelArrange() {
        let changed = edit.map { $0.workspace != currentWorkspace } ?? false
        endArrange()
        if changed { surface.showNotice("Nothing was changed. The canvas is the way it was.") }
    }

    private func endArrange() {
        do {
            if FileManager.default.fileExists(atPath: arrangementDraft.path) {
                try FileManager.default.removeItem(at: arrangementDraft)
            }
        } catch {
            surface.showNotice("RichDesktop could not remove the saved arrangement draft. Try again.")
            return
        }
        arrangeViewport = nil
        beforeArrange = [:]
        edit = nil
        editSelection = []
        show(current, record: false)
    }

    @objc private func doneArrange() {
        guard let edit, let index = library.workspaces.firstIndex(where: { $0.id == edit.workspace.id }) else { return }
        guard edit.workspace != library.workspaces[index] else { endArrange(); return }
        var updated = library
        updated.workspaces[index] = edit.workspace
        updated.workspaces[index].arranged = true
        let before = library.workspaces[index]
        if persist(updated) {
            docking.recordArrange(from: before, to: updated.workspaces[index], picture: beforeArrange)
            endArrange()
            surface.showNotice("Arrangement kept.")
        }
    }

    @objc private func undoArrange() {
        edit?.undo()
        editSelection = []
        render()
    }

    @objc private func groupSelection() {
        guard let id = edit?.group(editSelection, named: "Group \(groupMembers.count + 1)") else { return }
        editSelection = [id]
        render()
        editGroupName(id)
    }

    @objc private func ungroupSelection() {
        clearGroupName()
        let windows = editSelection.flatMap { groupMembers[$0] ?? [] }
        for id in editSelection { edit?.ungroup(id) }
        editSelection = Set(windows)
        render()
        surface.showNotice("Ungrouped. Every window is still on the canvas.")
    }

    @objc private func renameSelection() {
        if let id = editSelection.first { editGroupName(id) }
    }

    @objc private func removeSelection() {
        let count = editSelection.reduce(0) { $0 + (groupMembers[$1]?.count ?? 1) }
        edit?.remove(editSelection)
        editSelection = []
        render()
        surface.hint = count == 1
            ? "1 window is out of this workspace. It stays open, and Add Windows brings it back."
            : "\(count) windows are out of this workspace. They stay open, and Add Windows brings them back."
    }

    private func editGroupName(_ id: UUID, draft: String = "") {
        clearGroupName()
        guard let tile = surface.tiles.first(where: { $0.id == id && $0.kind == .group }) else { return }
        groupNameDraft = draft
        let content = DesktopGroupNameEditor(draft: draft, original: tile.title,
                                             changed: { [weak self] in self?.groupNameDraft = $0 },
                                             commit: { [weak self] in self?.commitGroupName($0) })
        let editor = DesktopPopup(title: "Group Name", content: content)
        editor.onCancel = { [weak self] in self?.escapeCanvas() }
        groupNameEditor = editor
        namingGroup = id
        placeGroupNameEditor()
        panel.addChildWindow(editor, ordered: .above)
        editor.makeKey()
        editor.orderFrontRegardless()
    }

    private func commitGroupName(_ name: String) {
        guard let id = namingGroup else { return }
        edit?.rename(id, to: name)
        clearGroupName()
        render()
        panel.makeKey()
        panel.makeFirstResponder(surface)
    }

    private func placeGroupNameEditor() {
        guard let editor = groupNameEditor, let id = namingGroup,
              let tile = surface.tiles.first(where: { $0.id == id && $0.kind == .group }) else { return }
        let size = editor.contentView?.fittingSize ?? CGSize(width: 386, height: 48)
        let rect = CGRect(x: max(8, min(surface.bounds.maxX - size.width - 8, tile.frame.minX - 4)),
                          y: max(46, tile.frame.minY - size.height), width: size.width, height: size.height)
        editor.setFrame(panel.convertToScreen(surface.convert(rect, to: nil)), display: true)
    }

    private func clearGroupName() {
        if let groupNameEditor {
            panel.removeChildWindow(groupNameEditor)
            groupNameEditor.close()
        }
        groupNameEditor = nil
        namingGroup = nil
        groupNameDraft = ""
    }

    private func dragArrangement(_ tile: CanvasTile, from start: CGPoint, to end: CGPoint, resize: Bool) {
        let member = sweep.first { $0.id == tile.id }
        let movement = CGVector(dx: (end.x - start.x) / canvasScale, dy: (end.y - start.y) / canvasScale)
        if resize {
            let size = surface.arrangedSize(of: tile, from: start, to: end)
            edit?.resize(tile.id, to: CGSize(width: size.width / canvasScale, height: size.height / canvasScale))
            editSelection = edit?.units([tile.id]) ?? [tile.id]
        } else {
            if !editSelection.contains(tile.id) { editSelection = edit?.units([tile.id]) ?? [tile.id] }
            let frame = member?.frame ?? tile.frame
            let centre = CGPoint(x: frame.midX + end.x - start.x, y: frame.midY + end.y - start.y)
            let parent = (member?.groups.count ?? 0) > 1 ? member?.groups.last : nil
            let destination = surface.tiles.reversed().first { group in
                guard group.kind == .group else { return false }
                let members = sweep.filter { $0.groups.contains(group.id) && ($0.id != tile.id || group.id == parent) }
                let bounds = CanvasGeometry.enclosingFrame(members.map(\.frame))
                return !bounds.isNull && bounds.insetBy(dx: -5, dy: -5).contains(centre)
            }?.id
            if editSelection.count == 1, let member, member.id == tile.id, parent != destination {
                edit?.moveWindow(tile.id, into: destination, by: movement)
            } else {
                edit?.move(editSelection, by: movement)
            }
        }
        render()
        if !resize, editSelection.count == 1,
           let notice = groupChange(for: tile.id, previous: member?.groups) {
            surface.showNotice(notice)
        }
    }

    private func groupChange(for id: UUID, previous: [UUID]?) -> String? {
        guard let previous, let current = sweep.first(where: { $0.id == id })?.groups,
              previous != current else { return nil }
        if current.count > 1, let group = surface.tiles.first(where: { $0.id == current.last }) {
            return "Moved into “" + group.title + "”."
        }
        return "Moved out of the group."
    }

    private func escapeCanvas() {
        if current == .canvas(desktopTile), choice == nil { desktop(); return }
        if let choice { choice.cancel(); return }
        if namingGroup != nil {
            clearGroupName()
            render()
            panel.makeFirstResponder(surface)
        } else if edit != nil { cancelArrange() }
        else { stepOut() }
    }

    private func refreshMap() {
        guard let coordinates, current == .overview else { return }
        mapTask?.cancel()
        let token = generation
        mapTask = Task { [weak self] in
            let windows = await Task.detached {
                WindowAccessibility.snapshot(on: coordinates.nativeFrame)
            }.value
            guard let self, !Task.isCancelled, self.generation == token, self.current == .overview else { return }
            self.mapWindows = windows
            self.refreshDesktopPreview()
            let screen = NSScreen.screens.first { $0.frame == coordinates.appKitFrame }
            self.mapWallpaper = screen.flatMap { NSWorkspace.shared.desktopImageURL(for: $0) }
                .flatMap { NSImage(contentsOf: $0) }
            self.renderMap()
        }
    }

    /// WindowServer supplies the first frame without waiting for other applications to answer AX.
    private func refreshDesktopPreview() {
        guard let coordinates else { desktopPreview = []; return }
        let ownProcess = ProcessInfo.processInfo.processIdentifier
        let apps = Dictionary(uniqueKeysWithValues: NSWorkspace.shared.runningApplications
            .filter { $0.activationPolicy == .regular && !$0.isHidden && !$0.isTerminated && $0.processIdentifier != ownProcess }
            .map { ($0.processIdentifier, $0) })
        let known = Dictionary(uniqueKeysWithValues: mapWindows.map { ($0.identity.number, $0) })
        desktopPreview = WindowAccessibility.order().compactMap { row in
            guard row.frame.intersects(coordinates.nativeFrame), let owner = apps[row.process] else { return nil }
            let linked = known[row.number].flatMap {
                $0.identity.process == row.process && $0.identity.launched == owner.windowLaunchDate ? $0 : nil
            }
            return CanvasMapPreview(frame: row.frame, name: linked?.title ?? owner.localizedName ?? "Window", icon: owner.icon)
        }
    }

    private func renderMap() {
        let count = desktopPreview.count
        let desktop = (desktopTile, "Desktop", desktopPreview,
                       "The regular desktop · \(count) window\(count == 1 ? "" : "s")", "", true)
        var entries = library.workspaces.map { workspace in
            let members = CanvasGeometry.members(in: workspace.items)
            let ids = Dictionary(uniqueKeysWithValues: workspace.windows.map { ($0.id, $0) })
            let previews = members.compactMap { member -> CanvasMapPreview? in
                guard let window = ids[member.id] else { return nil }
                let icon = NSWorkspace.shared.urlForApplication(withBundleIdentifier: window.source.bundleIdentifier)
                    .map { NSWorkspace.shared.icon(forFile: $0.path) }
                return CanvasMapPreview(frame: member.frame, name: window.label, icon: icon)
            }
            let open = !Self.link(workspace, to: mapWindows).isEmpty
            let count = workspace.items.flatMap(\.windowIDs).count
            let status = "\(open ? "Open" : "Closed") · \(count) window\(count == 1 ? "" : "s")"
            let last = workspace.savedViews.last.map { "Saved view: " + $0.name } ?? ""
            return (workspace.id, workspace.name, previews, status, last, open)
        }
        entries.insert(desktop, at: min(1, entries.count))
        let columns = 3
        let rows = (entries.count + columns - 1) / columns
        let margin: CGFloat = surface.bounds.width < 1300 ? 32 : 44
        let gap: CGFloat = 42
        let width = max(40, (surface.bounds.width - margin * 2 - CGFloat(columns - 1) * gap) / CGFloat(columns))
        let rowHeight = (surface.bounds.height - 100 - 42) / CGFloat(max(2, rows))
        let height = max(24, min(width * 0.60, rowHeight - 67))
        surface.tiles = entries.enumerated().map { index, entry in
            let frame = CGRect(x: margin + CGFloat(index % columns) * (width + gap),
                               y: 43 + CGFloat(index / columns) * (height + 77), width: width, height: height)
            var tile = CanvasTile(id: entry.0, title: entry.1, frame: frame, kind: .workspace, icon: nil)
            tile.map = CanvasMapTile(previews: entry.2, subtitle: entry.3, context: entry.4, open: entry.5,
                                     wallpaper: entry.0 == desktopTile ? mapWallpaper : nil,
                                     display: entry.0 == desktopTile ? coordinates?.nativeFrame : nil)
            return tile
        }
    }

    private func render(_ workspace: Workspace) {
        let presented: [CanvasItem]
        if let saved = selectedSavedView(in: current) {
            let included = Set(focusedMembers(in: current) ?? [])
            presented = saved.placements.filter { included.contains($0.windowID) }
                .map { .window(id: $0.windowID, frame: $0.frame) } + addedMembers.map(\.item)
        } else if let ids = focusedMembers(in: current) {
            presented = CanvasGeometry.framing(Set(ids), in: workspace.items)
        } else {
            presented = workspace.items
        }
        let deskBounds = current == .canvas(desktopTile) ? coordinates?.nativeFrame : nil
        let bounds = arrangeViewport?.bounds ?? deskBounds ?? CanvasGeometry.enclosingFrame(presented.map(\.frame))
        let miniature = focusedMembers(in: current) == nil && workspace.arranged != true && edit == nil
        let fit = CanvasGeometry.fitted(bounds, within: canvasContent, maximumScale: arrangeViewport?.scale ?? (miniature ? 0.72 : 1))
        groupMembers = [:]
        guard !fit.isNull else {
            surface.tiles = []
            sweep = []
            sweepTargets = CanvasGeometry.SweepTargets(members: [])
            return
        }
        canvasScale = fit.width / bounds.width
        sweep = CanvasGeometry.members(in: presented).map { member in
            let frame = member.frame
            return CanvasGeometry.Member(id: member.id,
                frame: CGRect(x: fit.minX + (frame.minX - bounds.minX) * canvasScale,
                              y: fit.minY + (frame.minY - bounds.minY) * canvasScale,
                              width: frame.width * canvasScale, height: frame.height * canvasScale),
                groups: [workspace.id] + member.groups)
        }
        let names = Dictionary(workspace.windows.map { ($0.id, $0) }, uniquingKeysWith: { value, _ in value })
        canvasOwners = [:]
        let windows: [CanvasTile] = sweep.compactMap { member in
            guard let entry = names[member.id] else { return nil }
            let appURL = NSWorkspace.shared.urlForApplication(withBundleIdentifier: entry.source.bundleIdentifier)
            let icon = appURL.map { NSWorkspace.shared.icon(forFile: $0.path) }
            canvasOwners[member.id] = appURL.map { $0.deletingPathExtension().lastPathComponent } ?? entry.label
            return CanvasTile(id: member.id, title: entry.label, frame: member.frame, kind: .window, icon: icon)
        }
        surface.tiles = windows + groupTiles(for: presented)
        surface.arrangeGroups = edit == nil ? [:] : groupMembers
        if let edit {
            for member in sweep { surface.arrangeGroups[member.id] = Array(edit.units([member.id])) }
        }
        refreshWindowTags(in: workspace)
    }

    private var canvasContent: CGRect {
        CGRect(x: 22, y: 82, width: max(1, surface.bounds.width - 44 - (choice == nil ? 0 : 350)), height: max(1, surface.bounds.height - 106))
    }

    private func refreshWindowTags(in workspace: Workspace) {
        let tiles = surface.tiles.filter { $0.kind != .coveredLabel }
        let windows = tiles.filter { $0.kind == .window }
        let names = Dictionary(workspace.windows.map { ($0.id, $0) }, uniquingKeysWith: { value, _ in value })
        let titleWidths = Dictionary(windows.map { ($0.id, CanvasSurface.titleWidth($0.title)) },
                                     uniquingKeysWith: { value, _ in value })
        // Previews can arrive after layout. Reserve both possible name positions
        // so neither the icon caption nor the preview tag can disappear under a card.
        let visibleLabelFrames = Dictionary(windows.map { tile in
            let width = titleWidths[tile.id, default: 0]
            return (tile.id, [CanvasSurface.iconTitleFootprint(for: tile, titleWidth: width),
                              CanvasSurface.windowTagFrame(for: tile)])
        }, uniquingKeysWith: { value, _ in value })
        let titlesNeedingTags = Set(windows.filter { tile in
            if (placeStatuses[tile.id] != nil || names[tile.id]?.visibility != nil), tile.frame.height < 46 { return true }
            return tile.frame.width < 60 || tile.frame.height < 22 ||
                CanvasSurface.iconTitleFrame(in: tile.frame).width < titleWidths[tile.id, default: 0]
        }.map(\.id))
        let labels = CanvasGeometry.coveredLabels(for: sweep, within: canvasContent, titleWidths: titleWidths,
                                                 visibleLabelFrames: visibleLabelFrames,
                                                 titlesNeedingTags: titlesNeedingTags) { member, cover in
            let name = names[member]?.label ?? "Window"
            let text = cover.flatMap { canvasOwners[$0] }.map { name + " behind " + $0 } ?? name
            let state = placeStatuses[member]?.label ?? names[member]?.visibility?.label
            return CanvasSurface.titleWidth(state.map { text + " · " + $0 } ?? text) + 42
        }
        // Tags are click targets. A sweep counts only exposed bodies and
        // their icon substitutes, never a label for a hidden document.
        sweepTargets = CanvasGeometry.SweepTargets(members: sweep)
        let covered = windows.compactMap { window -> CanvasTile? in
            guard let label = labels[window.id] else { return nil }
            return CanvasTile(id: window.id, title: window.title, frame: label.frame, kind: .coveredLabel,
                              icon: window.icon, coveringApp: label.coveringWindow.flatMap { canvasOwners[$0] })
        }
        if surface.liveIDs.isEmpty, let links = workspace.arrangement {
            let frames = Dictionary(uniqueKeysWithValues: sweep.map { ($0.id, $0.frame) })
            surface.linkedBounds = links.groups.values.compactMap { group in
                let selected = group.tree.members.compactMap { frames[$0] }
                return selected.count > 1 ? CanvasGeometry.enclosingFrame(selected) : nil
            }
        }
        surface.tiles = covered + tiles
        if !loadingFocus { syncLiveCanvas() }
        refreshChoice(workspace)
    }

    @objc private func removeWorkspaceMember(_ item: NSMenuItem) {
        guard case .canvas(let id) = current, edit == nil, !storageProblem, !docking.busy, !loadingFocus,
              let raw = item.representedObject as? String, let member = UUID(uuidString: raw),
              let index = library.workspaces.firstIndex(where: { $0.id == id }) else { return }
        let before = library.workspaces[index]
        guard before.arranged == true,
              let next = CanvasArrangement.removingMember(member, from: before, scale: displayScale) else { return }
        var updated = library
        updated.workspaces[index] = next
        if persist(updated) {
            docking.recordArrange(from: before, to: next, picture: picturedMembers, name: "Remove from Workspace")
            show(current, record: false)
            showFocusNotice("Removed from this workspace. The window stays open in its app.")
        }
    }

    @objc private func toggleLiveCanvas() {
        guard case .canvas(let id) = current, edit == nil, !storageProblem, !docking.busy,
              let index = library.workspaces.firstIndex(where: { $0.id == id }) else { return }
        var updated = library
        let live = updated.workspaces[index].arranged != true
        guard !live || canArrange() else { return }
        updated.workspaces[index].arranged = live
        if persist(updated) { show(current, record: false, freshVisit: true) }
    }

    private func groupTiles(for items: [CanvasItem]) -> [CanvasTile] {
        items.flatMap { item -> [CanvasTile] in
            guard case .group(let id, let name, _, let children) = item else { return [] }
            groupMembers[id] = item.windowIDs
            let bounds = CanvasGeometry.enclosingFrame(sweep.filter { $0.groups.contains(id) }.map(\.frame))
            return [CanvasTile(id: id, title: name, frame: bounds.insetBy(dx: -5, dy: -5), kind: .group, icon: nil,
                               memberCount: item.windowIDs.count)]
                + groupTiles(for: children)
        }
    }

    private func selectedSavedView(in view: DesktopView) -> SavedView? {
        guard case .saved(let workspaceID, let savedID) = view else { return nil }
        return workspace(for: workspaceID)?.savedViews.first { $0.id == savedID }
    }

    private func focusedMembers(in view: DesktopView) -> [UUID]? {
        let original: [UUID]
        if case .focus(_, let ids, _) = view { original = ids }
        else if let saved = selectedSavedView(in: view) { original = saved.placements.map(\.windowID) }
        else { return nil }
        let visit = visits.last { $0.view == view }
        let additions = view == current ? addedMembers : visit?.additions ?? []
        let omitted = visit?.omitted ?? []
        return (original + additions.map(\.model.id)).filter { !omitted.contains($0) }
    }

    private func manualReferences() -> [NativeWindow] {
        let stack = WindowAccessibility.order()
        return desktopReferences.merging(newReferences) { _, latest in latest }.values
            .filter { $0.isCurrent(in: stack) }
            .sorted { $0.title.localizedStandardCompare($1.title) == .orderedAscending }
    }

    @objc private func includeReference(_ sender: NSMenuItem) {
        guard let raw = sender.representedObject as? NSNumber,
              let identity = manualReferences().first(where: { $0.identity.number == raw.uint32Value })?.identity else { return }
        include(identity)
    }

    private func include(_ identity: WindowIdentity) {
        guard !visits.isEmpty, !loadingFocus, !docking.busy,
              let window = newReferences[identity] ?? desktopReferences[identity],
              window.isCurrent(in: WindowAccessibility.order()), let coordinates,
              let origin = window.currentFrame(), let bundle = window.application.bundleIdentifier else { return }
        let source = WindowSource(kind: window.document?.isFileURL == true ? .document : window.document == nil ? .application : .web,
                                  bundleIdentifier: bundle, url: window.document)
        let attachment = WorkspaceWindow.Attachment(process: identity.process, launched: identity.launched, number: identity.number)
        let member = WorkspaceWindow(label: window.title, source: source, nativeSize: origin.size, attachment: attachment)
        let safe = coordinates.nativeSafeFrame
        if workingViewIsInteractive {
            let stack = orderedMembers(Array(liveFrames.keys)).map { WindowPlacement(windowID: $0.id, frame: $0.frame) }
            let joined = WindowPlacement(windowID: member.id, frame: origin)
            guard stack.count == liveFrames.count,
                  let plan = WorkingLayout.addingLooseWindow(joined, to: stack, links: docking.arrangement,
                                                            area: safe, scale: displayScale,
                                                            avoiding: desktopGestures.workingTiles.values.map(\.frame)) else {
                showFocusNotice("Couldn’t add this window while keeping the current layout. It stays open on the Desktop.")
                return
            }
            var identities = nativeWindows.filter { liveFrames[$0.key] != nil }.mapValues(\.identity)
            identities[member.id] = identity
            visits[visits.count - 1].suspended = (plan, identities, yieldsControls)
        }
        let item = CanvasItem.window(id: member.id, frame: origin.offsetBy(dx: -safe.minX, dy: -safe.minY))
        desktopReferences.removeValue(forKey: identity)
        newReferences.removeValue(forKey: identity)
        addedMembers.append(WindowImport(model: member, item: item))
        refreshMembership()
    }

    private func refreshMembership() {
        guard !visits.isEmpty else { return }
        let first = !visits[visits.count - 1].edited
        visits[visits.count - 1].edited = true
        show(current, record: false, keepingCompacts: compactMembers(in: current))
        if first { showFocusNotice(Self.localEditHint, above: controls.anchor(for: .save)) }
    }

    private func compactMembers(in view: DesktopView) -> [UUID: NativeWindow] {
        let selected = Set(focusedMembers(in: view) ?? [])
        return nativeWindows.filter { selected.contains($0.key) && desktopGestures.workingTiles[$0.value.identity] != nil }
    }

    private func beginInput() -> Bool {
        // A moving picture is not a second invitation to zoom. In particular,
        // never take the keyboard back from a document being exposed.
        guard !loadingFocus else { return false }
        sweepSpan = nil
        panel.permitsKeyboardFocus = true
        panel.makeKey()
        panel.makeFirstResponder(surface)
        reassertOrPause()
        return true
    }

    private func hover(_ point: CGPoint?) {
        if let choice {
            choice.hover(point.flatMap { surface.tile(at: $0)?.id })
            return
        }
        if current == .canvas(desktopTile) {
            surface.hovered = point.flatMap { surface.tile(at: $0)?.id }
            return
        }
        guard current == .overview else { return }
        let hovered = point.flatMap { surface.tile(at: $0)?.id }
        if let hovered { lastOverviewHover = hovered }
        surface.hovered = hovered ?? overviewWheelTarget
        surface.mapReturns = hovered == nil
    }

    private var overviewWheelTarget: UUID {
        if let lastOverviewHover, lastOverviewHover == desktopTile ||
            library.workspaces.contains(where: { $0.id == lastOverviewHover }) { return lastOverviewHover }
        return lastWorkspace ?? desktopTile
    }

    private func click(_ point: CGPoint) {
        if acknowledgeWheel(at: point) { return }
        if stagePreview { return }
        if edit != nil {
            if let tile = surface.tile(at: point) {
                toggleEditSelection(tile.id)
            } else {
                editSelection = []
            }
            render()
            return
        }
        if current == .canvas(desktopTile), choice == nil {
            enterOverviewTarget(at: point, wheelDriven: false)
            return
        }
        guard let tile = surface.tile(at: point) else { return }
        if let choice { choice.toggle(tile.id); return }
        if current == .overview { enterMapTile(tile.id) }
        else if let place = placeStatuses[tile.id], focusedMembers(in: current) != nil, liveFrames.count > 0 {
            showRetainedPlace(tile, place: place)
        } else if let id = current.workspaceID {
            if let members = groupMembers[tile.id] { openFraming(id, members: members) }
            else { openFraming(id, members: [tile.id]) }
        }
    }

    private func showRetainedPlace(_ tile: CanvasTile, place: CanvasPlace) {
        guard let coordinates else { return }
        membersPopup?.close()
        let row = MemberRow(id: tile.id, name: tile.title, detail: place.detail, icon: tile.icon,
                            state: place.label, actions: place.actions, attention: place.needsAttention)
        let popup = DesktopPopup(title: tile.title, content: RetainedMemberPanel(row: row) { [weak self] action in
            self?.performMember(tile.id, action: action)
        })
        membersPopup = popup
        let screenRect = panel.convertToScreen(surface.convert(tile.frame, to: nil))
        let anchor = CGRect(x: screenRect.midX - 193, y: screenRect.midY + 75, width: 386, height: 0)
        popup.place(in: coordinates.appKitSafeFrame, above: nil, below: anchor)
        popup.makeKeyAndOrderFront(nil)
    }

    private func toggleEditSelection(_ id: UUID) {
        let unit = edit?.units([id]) ?? [id]
        if unit.isSubset(of: editSelection) { editSelection.subtract(unit) }
        else { editSelection.formUnion(unit) }
    }

    private func openViaKeyboard(_ selection: [UUID]) {
        guard pendingFocus == nil, let first = selection.first else { return }
        // Accessibility identifies the exact member. Its center may
        // belong to a different, overlapping document.
        if edit != nil { toggleEditSelection(first); render(); return }
        if let choice { choice.toggle(first); return }
        if stagePreview { focusNamedWindow(first); return }
        if current == .overview { enterMapTile(first) }
        else if current == .canvas(desktopTile), let tile = surface.tiles.first(where: { $0.id == first }) {
            enterOverviewTarget(at: CGPoint(x: tile.frame.midX, y: tile.frame.midY), wheelDriven: false)
        } else if let id = current.workspaceID {
            var seen: Set<UUID> = []
            let members = selection.flatMap { groupMembers[$0] ?? [$0] }.filter { seen.insert($0).inserted }
            openFraming(id, members: members)
        }
    }

    private func sweepCaption(_ ids: [UUID], adding: Bool) -> String {
        guard !ids.isEmpty else { return adding ? "Drag across windows to add them" : "No windows selected" }
        let names = ids.compactMap { canvasOwners[$0] }
        let subject: String
        if names.count <= 3, Set(names).count == ids.count, names.allSatisfy({ !$0.isEmpty && $0.count <= 24 }) {
            subject = names.count == 1 ? names[0] : names.dropLast().joined(separator: ", ") + " and " + names.last!
        } else {
            subject = "\(ids.count) window\(ids.count == 1 ? "" : "s")"
        }
        return (adding ? "Let go to add " : "Let go to work with ") + subject
    }

    private func frame(_ rectangle: CGRect, commit: Bool) {
        guard pendingFocus == nil, !wheelPreview, !stagePreview else { return }
        let unavailable = Set(currentWorkspace?.windows.filter { $0.visibility == .fullscreen || $0.visibility == .offSpace }.map(\.id) ?? [])
        if frozenSweep == nil { frozenSweep = sweep }
        defer {
            if commit {
                frozenSweep = nil
                if sweepChanged {
                    sweepSpan = nil
                    checkDeskPicture()
                    sweepChanged = false
                    surface.showNotice("The windows changed. Choose them again.")
                }
            }
        }
        if commit, choice != nil, current == .canvas(desktopTile), picturedStack == nil || !checkDeskPicture() {
            sweepChanged = true
        }
        guard !sweepChanged, frozenSweep == sweep else {
            surface.highlighted = choice?.selected ?? []
            surface.sweepCaption = "The windows changed. Choose them again."
            surface.hint = surface.sweepCaption
            return
        }
        let ids = sweepTargets.touched(by: rectangle.intersection(canvasContent)).filter { !unavailable.contains($0) }
        if let choice {
            if commit { choice.selected.formUnion(ids) }
            surface.highlighted = choice.selected.union(ids)
            surface.sweepCaption = sweepCaption(ids.filter { !choice.selected.contains($0) }, adding: true)
            return
        }
        if !commit {
            let first = sweepSpan == nil
            let span = sweepSpan ?? DesktopTiming.Span()
            sweepSpan = span
            surface.highlighted = Set(ids)
            surface.sweepCaption = sweepCaption(ids, adding: false)
            if first {
                surface.presentFirstFrame { DesktopTiming.record(.sweepFeedback, span: span, outcome: .complete) }
            }
        } else if let id = current.workspaceID, !ids.isEmpty {
            let operation = DesktopTiming.Span(id: sweepSpan?.id ?? UUID())
            sweepSpan = operation
            trace.info("sweep commit \(ids.count, privacy: .public) members")
            openFraming(id, members: ids)
        } else {
            surface.highlighted = []
            surface.sweepCaption = ""
            sweepSpan = nil
        }
    }

    private func enterMapTile(_ id: UUID) {
        guard id != desktopTile else { show(.canvas(desktopTile)); return }
        let view = DesktopView.canvas(id)
        show(view)
        guard AXIsProcessTrusted(), let workspace = currentWorkspace, let coordinates else { return }
        let token = generation
        Task { [weak self] in
            let visible = await Task.detached { WindowAccessibility.snapshot(on: coordinates.nativeFrame) }.value
            guard let self, self.generation == token, self.reopening == nil,
                  Self.link(workspace, to: visible).isEmpty else { return }
            self.restoreSources(view: view, workspace: workspace, saved: nil, missing: Set(workspace.items.flatMap(\.windowIDs)))
        }
    }

    private func enterOverviewTarget(at point: CGPoint, wheelDriven: Bool) {
        guard let tile = surface.tile(at: point) else {
            if wheelDriven { scheduleWheelFocus(.desktop) } else { desktop() }
            return
        }
        if let identity = deskWindows[tile.id]?.identity, desktopGestures.tiles[identity] != nil {
            returnToTile = identity
            if wheelDriven { scheduleWheelFocus(.desktop) } else { desktop() }
            return
        }
        let group = desk?.arrangement?.group(of: tile.id).flatMap { desk?.arrangement?.groups[$0] }
        openFraming(desktopTile, members: group?.tree.members ?? [tile.id], wheelDriven: wheelDriven)
    }

    private func openFraming(_ workspace: UUID, members: [UUID], wheelDriven: Bool = false) {
        if workspace == desktopTile, current == .canvas(desktopTile) {
            guard !returning, let stack = picturedStack, checkDeskPicture() else {
                surface.highlighted = []
                sweepSpan = nil
                surface.showNotice("The windows changed. Choose them again.")
                return
            }
            let rows = Dictionary(uniqueKeysWithValues: stack.map { ($0.number, $0) })
            let live = members.filter { id in
                guard let window = deskWindows[id] else { return false }
                if desktopGestures.tiles[window.identity] != nil { return true }
                guard let row = rows[window.identity.number] else { return false }
                return window.isCurrent(in: [row]) && window.frame == row.frame
            }
            guard !live.isEmpty else { surface.showNotice("Those windows are unavailable."); return }
            let destination = DesktopView.focus(desktopTile, live, single: live.count == 1)
            let frames = visibleWindowTiles().filter { live.contains($0.key) }
            if wheelDriven {
                scheduleWheelFocus(destination, directSweep: (frames, nil))
            } else {
                show(destination, directSweep: (frames, nil))
            }
            return
        }
        let matches = library.workspaces.first(where: { $0.id == workspace })?.savedMatches(selection: Set(members)) ?? []
        if matches.count > 1 {
            surface.highlighted = []
            showCatalogue(matching: Set(matches.map(\.id)))
        } else if let match = matches.first {
            show(.saved(workspace, match.id))
        } else {
            show(.focus(workspace, members, single: members.count == 1))
        }
    }

    private func scrollOverWallpaper(_ event: NSEvent) {
        guard current == .desktop, !backgroundOnly, !menuOpen, !returning, dockingSuspensions.isEmpty,
              !desktopGestures.ownsPointer, !desktopDock.busy, AXIsProcessTrusted() else { return }
        let pointer = NSEvent.mouseLocation
        guard let display = NSScreen.screens.compactMap(DisplayCoordinates.init(screen:))
            .first(where: { $0.appKitSafeFrame.contains(pointer) }) else { return }
        let native = display.nativeRect(fromAppKit: CGRect(origin: pointer, size: .zero)).origin
        guard !desktopGestures.stack(on: display).contains(where: { $0.frame.contains(native) }) else { return }
        scroll(event, at: CGPoint(x: -1, y: -1))
    }

    private func stepIntoDesktopWindow() {
        let pointer = NSEvent.mouseLocation
        guard let display = NSScreen.screens.compactMap(DisplayCoordinates.init(screen:))
            .first(where: { $0.appKitSafeFrame.contains(pointer) }) else { return }
        let native = display.nativeRect(fromAppKit: CGRect(origin: pointer, size: .zero)).origin
        let stack = desktopGestures.stack(on: display)
        guard let row = stack.first(where: { $0.frame.contains(native) }) else {
            controls.showBoundary("Nothing further in from here")
            return
        }
        guard desktopGestures.tile(number: row.number) == nil else {
            showFocusNotice("Double-click the compact window or choose Open Window.")
            return
        }
        let related = desktopDock.linkedNumbers(containing: row)
        sweepDesktop(stack.filter { $0 == row || related.contains($0.number) }, display: display)
    }

    private func scroll(_ event: NSEvent, at point: CGPoint) {
        let phase: WheelNavigation.Phase = event.momentumPhase.contains(.ended) ? .momentumEnded
            : event.momentumPhase.isEmpty ? .direct : .momentum
        let now = ProcessInfo.processInfo.systemUptime
        let delta = controls.invertsWheel ? -event.scrollingDeltaY : event.scrollingDeltaY
        guard phase == .momentumEnded || (delta != 0 && abs(delta) >= abs(event.scrollingDeltaX)) else { return }
        let step = wheel.scroll(Double(delta), units: event.hasPreciseScrollingDeltas ? .points : .lines,
                                phase: phase, at: event.timestamp, deliveredAt: now)
        wheelSettled?.invalidate()
        if phase == .momentumEnded { wheelStatus.text = "settled" }
        else {
            wheelSettled = Timer.scheduledTimer(withTimeInterval: WheelNavigation.quietInterval, repeats: false) { [weak self] _ in
                Task { @MainActor in self?.wheelStatus.text = "settled" }
            }
        }
        guard let step else { return }
        dismissWheelHint()
        let start = current
        if step == .up, pendingFocus == .desktop {
            handoff?.cancel()
            pendingFocus = nil
            wheelWaiting = false
            wheelPreview = false
            returnToWindow = nil
            surface.pointerNotice = nil
            render()
        } else if step == .up { stepOut() }
        else { stepIn(at: point, wheelDriven: true) }
        let direction = step == .up ? "out" : "in"
        wheelStatus.text = start == current ? "at the end, coasting" : "1 step \(direction), coasting"
    }

    private func stepIn(at point: CGPoint, wheelDriven: Bool) {
        guard pendingFocus == nil, edit == nil else { return }
        func commit(_ view: DesktopView) {
            if wheelDriven { scheduleWheelFocus(view) }
            else { show(view) }
        }
        switch current {
        case .desktop: stepIntoDesktopWindow()
        case .overview:
            let target = surface.tile(at: point)?.id ?? overviewWheelTarget
            enterMapTile(target)
        case .canvas(let id):
            if id == desktopTile {
                enterOverviewTarget(at: point, wheelDriven: wheelDriven)
                return
            }
            let group = surface.group(at: point).flatMap { groupMembers[$0.id] }
            let firstGroup = surface.tiles.first(where: { $0.kind == .group }).flatMap { groupMembers[$0.id] }
            let members = group ?? previousFraming(in: id) ?? firstGroup ?? []
            if members.isEmpty { controls.showBoundary("Nothing further in from here") }
            else { commit(.focus(id, members, single: members.count == 1)) }
        case .focus(let id, let members, false):
            if let selected = stepTarget(at: point, among: members) { commit(.focus(id, [selected], single: true)) }
        case .focus(_, _, true): controls.showBoundary("This window is as far in as it goes")
        case .saved(let id, _):
            if let members = focusedMembers(in: current), let member = stepTarget(at: point, among: members) {
                if members.count == 1 { controls.showBoundary("This window is as far in as it goes") }
                else { commit(.focus(id, [member], single: true)) }
            }
        }
    }

    private func stepTarget(at point: CGPoint, among members: [UUID]) -> UUID? {
        if let tile = surface.tile(at: point), members.contains(tile.id) { return tile.id }
        let foreground = NSWorkspace.shared.frontmostApplication?.processIdentifier
        let selected = Dictionary(uniqueKeysWithValues: members.compactMap { id -> (CGWindowID, UUID)? in
            guard liveFrames[id] != nil, let number = nativeWindows[id]?.identity.number else { return nil }
            return (number, id)
        })
        if let active = WindowAccessibility.order().first(where: { $0.process == foreground && selected[$0.number] != nil }) {
            return selected[active.number]
        }
        return preferredMember ?? members.first
    }

    private func scheduleWheelFocus(_ view: DesktopView, directSweep: (frames: [UUID: CGRect], omission: String?)? = nil) {
        if view == .desktop {
            surface.pointerNotice = (CGPoint(x: surface.bounds.midX, y: 74), "Finishing Scroll")
        } else {
            show(view, deferFocus: true, directSweep: directSweep)
        }
        pendingFocus = view
        wheelWaiting = true
        handoff?.cancel()
        let span = DesktopTiming.Span()
        handoff = Task { [weak self] in
            while !Task.isCancelled, let self, let pending = self.pendingFocus {
                switch self.wheel.handoff(at: ProcessInfo.processInfo.systemUptime) {
                case .ready:
                    self.pendingFocus = nil
                    self.wheelWaiting = false
                    self.surface.pointerNotice = nil
                    DesktopTiming.record(.wheelSettle, span: span, outcome: self.wheelPreview ? .interrupted : .complete)
                    if pending == .desktop {
                        if self.wheelPreview {
                            self.surface.hint = "Click a window or press Return to resume Desktop."
                        } else { self.desktop() }
                    } else if self.wheelPreview { self.renderWheelPreviews() }
                    else { self.beginFocus(pending, from: directSweep?.frames ?? [:]) }
                    return
                case .showPreview:
                    if !self.wheelPreview {
                        self.wheelPreview = true
                        self.preferredMember = nil
                        self.surface.highlighted = []
                        self.surface.pointerNotice = nil
                        if pending == .desktop { self.surface.hint = "Waiting for the wheel to stop" }
                        else { self.renderWheelPreviews() }
                    }
                    try? await Task.sleep(for: .milliseconds(25))
                case .waitingForQuiet: try? await Task.sleep(for: .milliseconds(25))
                }
            }
        }
    }

    private func acknowledgeWheel(at point: CGPoint?) -> Bool {
        if wheelPreview {
            if current == .canvas(desktopTile), !wheelWaiting {
                if let point { returnToWindow = surface.tile(at: point).flatMap { deskWindows[$0.id] } }
                desktop()
                return true
            }
            // After the automatic handoff expires, only an explicit Focus Window
            // button or Return after quiet may bring back native input.
            if point == nil, !wheelWaiting, let target = focusedMembers(in: current)?.first {
                performPlace(target, action: "Focus Window")
            }
            return true
        }
        guard pendingFocus != nil else { return false }
        let target = point.flatMap { surface.tile(at: $0)?.id }
            ?? preferredMember ?? focusedMembers(in: current)?.first
        if let target {
            preferredMember = target
            surface.highlighted = [target]
        }
        surface.pointerNotice = (point ?? CGPoint(x: surface.bounds.midX, y: 74), "Finishing Scroll")
        return true
    }

    private func renderWheelPreviews() {
        let reason = WindowAccessibility.stageManagerEnabled
            ? "Stage Manager is on. Open windows individually from the list." : "Live Focus Unavailable in Current Layout"
        let message = stagePreview ? reason : "Waiting for the wheel to stop"
        let caption = CanvasPlace(label: "Preview", detail: message,
                                  actions: wheelWaiting || stagePreview ? [] : ["Focus Window"])
        let affected = focusedMembers(in: current) ?? []
        if stagePreview {
            for id in affected where placeStatuses[id] == nil {
                placeStatuses[id] = canOpenOnDesktop(id)
                    ? CanvasPlace(label: "Preview", detail: message, actions: ["Open on Desktop"]) : caption
            }
        } else {
            placeStatuses = Dictionary(uniqueKeysWithValues: affected.map { ($0, caption) })
        }
        surface.places = placeStatuses
        if let workspace = currentWorkspace { refreshWindowTags(in: workspace) }
        surface.hint = stagePreview ? message : wheelWaiting
            ? "The wheel kept turning for three seconds after the roll in, so these windows are previews."
            : "The wheel has stopped. Choose a window to focus it."
        renderCanvasActions()
        rebuildMenu()
    }

    private func performPlace(_ id: UUID, action: String) {
        if action == "Open on Desktop" {
            if canOpenOnDesktop(id) { focusNamedWindow(id) }
            return
        }
        if action == "Focus Window", wheelPreview {
            guard !wheelWaiting, !stagePreview else { return }
            wheelPreview = false
            preferredMember = id
            placeStatuses = [:]
            surface.places = [:]
            placement?.cancel()
            beginFocus(current)
            return
        }
        guard !pendingPlaceActions.contains(id), let workspace = currentWorkspace, let coordinates,
              let member = workspace.windows.first(where: { $0.id == id }) else { return }
        let saved = selectedSavedView(in: current)
        let source = saved?.placements.first(where: { $0.windowID == id })?.source ?? member.source
        if action == "Keep Its Place" {
            surface.hint = "“" + member.label + "” keeps its place in this view."
            return
        }
        closeSettings()
        let token = generation
        pendingPlaceActions.insert(id)
        Task { [weak self] in
            guard let self else { return }
            defer {
                if self.generation == token { self.pendingPlaceActions.remove(id) }
            }
            let result: SourceRestore.Outcome
            switch action {
            case "Reconnect Window":
                let available = await Task.detached { WindowAccessibility.snapshot(on: coordinates.nativeFrame) }.value
                guard self.generation == token else { return }
                let assigned = Set(Self.link(workspace, to: available).filter { $0.key != id }.map { $0.value.identity })
                let choices = available.filter {
                    $0.application.bundleIdentifier == source.bundleIdentifier && !assigned.contains($0.identity)
                }
                guard let chosen = await self.chooseReconnect(choices, member: member, in: workspace,
                                                              display: coordinates, token: token) else { return }
                result = .linked(chosen)
            case "Show App":
                guard let owner = NSRunningApplication.runningApplications(withBundleIdentifier: source.bundleIdentifier).first,
                      owner.unhide() else { return }
                await self.refreshAfterExplicitOpen(in: workspace)
                return
            case "Restore Window":
                let previous = self.absentMembers[id]
                let restored = await Task.detached {
                    if let previous { return WindowAccessibility.restoreMinimized(previous) }
                    return WindowAccessibility.restoreMinimized(member)
                }.value
                guard self.generation == token else { return }
                if restored {
                    await self.refreshAfterExplicitOpen(in: workspace)
                } else {
                    self.restoredSources[id] = .needsWindow
                    self.updatePlaces(workspace, with: self.nativeWindows)
                }
                return
            case "Open Chat", "Open Window", "Open App":
                self.markOpening(member, source: source)
                self.updatePlaces(workspace, with: self.nativeWindows)
                if source.kind == .application {
                    result = await SourceRestore.openApplication(source)
                } else if source.kind == .richFiles || source.kind == .richOS {
                    result = await SuiteSources.restore(id, source: source, display: coordinates.nativeFrame,
                                                        explicitChat: action == "Open Chat")
                } else {
                    result = await SourceRestore.open(source, on: coordinates.nativeFrame)
                }
            case "Locate":
                guard let replacement = self.locateOriginal(source) else { return }
                guard self.updateSource(replacement, for: member, in: workspace, saved: saved) else { return }
                result = await SourceRestore.open(replacement, on: coordinates.nativeFrame)
            default:
                return
            }
            guard self.generation == token else { return }
            self.openingPlaces.removeValue(forKey: id)
            self.restoredSources[id] = result
            if case .linked(let linked, let opened) = result, self.attach(linked, member: id, workspaceID: workspace.id) {
                let old = self.current
                self.show(old, record: false, resize: opened ? [id] : [])
                if action == "Reconnect Window" { self.surface.showNotice("“" + member.label + "” is reconnected.") }
            } else {
                self.updatePlaces(workspace, with: self.nativeWindows)
                if action == "Open Chat", case .needsChat = result {
                    self.showFocusNotice("RichOS kept your current chat open. Finish any draft or active reply, then choose Open Chat again.", for: .seconds(8))
                }
            }
        }
    }

    private func markOpening(_ member: WorkspaceWindow, source: WindowSource) {
        let progress: String
        switch source.kind {
        case .web:
            if let url = source.url, let time = mediaTime(in: url) { progress = "Opening the link at " + time }
            else { progress = "Opening the link in " + member.ownerName }
        case .document: progress = "Opening the original in " + member.ownerName
        default: progress = "Opening in " + member.ownerName
        }
        let previous = placeStatuses[member.id]
        openingPlaces[member.id] = CanvasPlace(label: previous?.label ?? "Opening",
            detail: previous?.detail ?? "", actions: [], progress: progress)
    }

    private func mediaTime(in url: URL) -> String? {
        guard let raw = URLComponents(url: url, resolvingAgainstBaseURL: false)?
            .queryItems?.first(where: { $0.name == "t" || $0.name == "start" })?.value,
              let seconds = Int(raw.hasSuffix("s") ? String(raw.dropLast()) : raw), seconds >= 0
        else { return nil }
        return String(format: "%d:%02d", seconds / 60, seconds % 60)
    }

    private func linkedMediaMoment() -> (url: URL, time: String, app: URL)? {
        guard let workspace = currentWorkspace, let saved = selectedSavedView(in: current),
              paused == nil, !wheelPreview, !stagePreview else { return nil }
        for placement in saved.placements {
            guard liveFrames[placement.windowID] != nil, placeStatuses[placement.windowID] == nil,
                  let member = workspace.windows.first(where: { $0.id == placement.windowID }),
                  let app = nativeWindows[member.id]?.application.bundleURL else { continue }
            let source = placement.source ?? member.source
            guard source.kind == .web, let url = source.url, ["http", "https"].contains(url.scheme?.lowercased() ?? ""),
                  url.host != nil, let time = mediaTime(in: url) else { continue }
            return (url, time, app)
        }
        return nil
    }

    @objc private func playLinkedMediaMoment() {
        guard let moment = linkedMediaMoment() else { return }
        let generation = self.generation
        let options = NSWorkspace.OpenConfiguration()
        options.addsToRecentItems = false
        Task { [weak self] in
            do {
                _ = try await NSWorkspace.shared.open([moment.url], withApplicationAt: moment.app, configuration: options)
                self?.trace.info("opened an explicit saved media moment")
            } catch {
                guard let self, self.generation == generation else { return }
                self.trace.info("the owning app could not open a saved media moment")
                self.showFocusNotice("Couldn’t play this moment. Choose Play " + moment.time + " to try again.")
            }
        }
    }

    private func locateOriginal(_ source: WindowSource) -> WindowSource? {
        let chooser = NSOpenPanel()
        chooser.title = "Locate Original"
        chooser.allowsMultipleSelection = false
        guard chooser.runModal() == .OK, let url = chooser.url, url.isFileURL else { return nil }
        var updated = source
        updated.url = url
        updated.bookmark = try? url.bookmarkData(options: [.minimalBookmark], includingResourceValuesForKeys: [.fileResourceIdentifierKey])
        return updated
    }

    private func updateSource(_ source: WindowSource, for member: WorkspaceWindow, in workspace: Workspace, saved: SavedView?) -> Bool {
        var updated = library
        let changed = updated.updateMembers(in: workspace.id) { owner in
            guard let position = owner.windows.firstIndex(where: { $0.id == member.id }) else { return false }
            owner.windows[position].source = source
            if let saved, let view = owner.savedViews.firstIndex(where: { $0.id == saved.id }),
               let item = owner.savedViews[view].placements.firstIndex(where: { $0.windowID == member.id }) {
                owner.savedViews[view].placements[item].source = source
            }
            return true
        }
        guard changed else { return false }
        return persist(updated)
    }

    private func attach(_ window: NativeWindow, member id: UUID, workspaceID: UUID) -> Bool {
        var updated = library
        let changed = updated.updateMembers(in: workspaceID) { owner in
            guard let position = owner.windows.firstIndex(where: { $0.id == id }) else { return false }
            owner.windows[position].attachment = window.identity.attachment
            owner.windows[position].visibility = nil
            return true
        }
        guard changed else { return false }
        return persist(updated)
    }

    /// Keep row numbers stable while inspecting lookalikes. A choice never
    /// authorizes another document that appeared while the picker was open.
    private func chooseReconnect(_ choices: [NativeWindow], member: WorkspaceWindow, in workspace: Workspace,
                                 display: DisplayCoordinates, token: Int) async -> NativeWindow? {
        var revealed: NativeWindow?
        var order: NativeOrder?
        var selected: NativeWindow?
        guard !revealingCandidate else { return nil }
        revealingCandidate = true
        defer { revealingCandidate = false }

        func verified(_ candidate: NativeWindow) async -> NativeWindow? {
            let now = await Task.detached { WindowAccessibility.snapshot(on: display.nativeFrame) }.value
            guard generation == token, let owner = currentWorkspace, owner.id == workspace.id,
                  !Self.link(owner, to: now).contains(where: { $0.key != member.id && $0.value.identity == candidate.identity })
            else { return nil }
            return now.first { $0.identity == candidate.identity && CFEqual($0.element, candidate.element) }
        }

        while generation == token, let action = ReconnectWindow.choose(choices, application: member.ownerName,
                                                                        safe: display.appKitSafeFrame, revealed: revealed) {
            if case .use(let chosen) = action {
                selected = chosen
                break
            }
            guard case .reveal(let candidate) = action else { break }
            if order == nil { order = await focus.captureOrder(on: display.nativeFrame, visiting: []) }
            order?.visited.insert(candidate.identity)
            guard order != nil, generation == token, let window = await verified(candidate),
                  await focus.bringForward([window], key: window) else {
                if generation == token { surface.showNotice("Couldn’t reveal that window. Separate the windows and try again.") }
                break
            }
            revealed = window
        }
        if generation == token, let order { await focus.returnOrder(order) }
        guard generation == token, let selected else { return nil }
        guard let window = await verified(selected) else {
            if generation == token { surface.showNotice("That window changed. Choose Reconnect Window to try again.") }
            return nil
        }
        return window
    }

    private func refreshAfterExplicitOpen(in workspace: Workspace) async {
        if current.workspaceID == workspace.id { show(current, record: false) }
    }

    private func updatePlaces(_ workspace: Workspace, with linked: [UUID: NativeWindow]) {
        guard current.workspaceID == workspace.id, !wheelPreview, !stagePreview, pendingFocus == nil else { return }
        placeStatuses = [:]
        let saved = selectedSavedView(in: current)
        for item in workspace.windows where linked[item.id] == nil {
            let source = saved?.placements.first(where: { $0.windowID == item.id })?.source ?? item.source
            let app = NSRunningApplication.runningApplications(withBundleIdentifier: source.bundleIdentifier).first
            let visibility = recalledVisibility[item.id] ?? item.visibility
            let status: CanvasPlace
            if let opening = openingPlaces[item.id] {
                placeStatuses[item.id] = opening
                continue
            }
            switch restoredSources[item.id] {
            case .openedInApp:
                status = CanvasPlace(label: "Opened in App",
                    detail: "\(item.ownerName) opened the source. Its windows stayed where they were.",
                    actions: ["Reconnect Window"])
            case .needsChat:
                status = CanvasPlace(label: "Needs you", detail: "Open the saved conversation in RichOS.", actions: ["Open Chat"])
            case .needsWindow:
                status = CanvasPlace(label: "Needs you", detail: "Choose an existing window.",
                    actions: ["Reconnect Window", source.kind == .application ? "Open App" : "Open Window"])
            case .missing where source.kind == .document && SourceRestore.resolveFile(source) != nil:
                status = CanvasPlace(label: "Original available", detail: source.url?.path ?? "Open the original to reconnect this place.",
                                     actions: ["Open Window", "Keep Its Place"])
            case .missing:
                status = CanvasPlace(label: "Original unavailable", detail: source.url?.path ?? "The saved place will stay here.",
                                     actions: ["Locate", "Reconnect Window", "Keep Its Place"])
            case .failed:
                status = CanvasPlace(label: "Needs you", detail: "The original could not be opened.",
                                     actions: ["Reconnect Window", source.kind == .application ? "Open App" : "Open Window"])
            default:
                if source.kind == .document, source.url?.isFileURL == true, SourceRestore.resolveFile(source) == nil {
                    status = CanvasPlace(label: "Original unavailable", detail: source.url?.path ?? "The saved place will stay here.",
                                         actions: ["Locate", "Reconnect Window", "Keep Its Place"])
                } else if app?.isHidden == true {
                    status = CanvasPlace(label: "Hidden", detail: "Show this app to use its windows.", actions: ["Show App"])
                } else if app != nil, visibility == .minimized {
                    status = CanvasPlace(label: "Minimized", detail: "Its place is still in this view.", actions: ["Restore Window"])
                } else if app != nil, visibility == .fullscreen || visibility == .offSpace {
                    status = CanvasPlace(label: visibility?.label ?? "Unavailable", detail: "Open its Space to use it.", actions: [])
                } else if app != nil, visibility != .closed {
                    status = CanvasPlace(label: "Needs you", detail: "Choose an existing window or open the original.",
                        actions: source.kind == .application ? ["Reconnect Window", "Open App"] : ["Reconnect Window", "Open Window"])
                } else {
                    status = CanvasPlace(label: "Closed", detail: "Its place is still in this view.",
                        actions: ["Open Window", "Keep Its Place"])
                }
            }
            placeStatuses[item.id] = status
        }
        surface.places = placeStatuses
        refreshWindowTags(in: workspace)
        renderCanvasActions()
        rebuildMenu()
    }

    private func beginFocus(_ view: DesktopView, reopening: Bool = false, resize: Set<UUID> = [],
                            canvasLeaves: [UUID]? = nil, resuming: [UUID: CGRect] = [:],
                            from: [UUID: CGRect] = [:], incompleteSweep: String? = nil,
                            keepingCompacts: [UUID: NativeWindow] = [:]) {
        guard let id = view.workspaceID, let selected = canvasLeaves ?? focusedMembers(in: view), let coordinates,
              let workspace = currentWorkspace, workspace.id == id else { return }
        let ids: [UUID]
        if let preferredMember, selected.contains(preferredMember) {
            ids = [preferredMember] + selected.filter { $0 != preferredMember }
        } else { ids = selected }
        let token = generation
        let canvas = sweep
        let saved = selectedSavedView(in: view)
        let span = sweepSpan ?? DesktopTiming.Span()
        func reservedArea(_ safe: CGRect) -> CGRect {
            CGRect(x: safe.minX, y: safe.minY + 44, width: safe.width,
                   height: max(0, safe.height - 44))
        }
        let safe = coordinates.nativeSafeFrame
        let reserved = reservedArea(safe)
        func onCanvas(_ items: [WindowPlacement], in safe: CGRect) -> [UUID: CGRect] {
            Dictionary(uniqueKeysWithValues: items.map {
                ($0.windowID, $0.frame.offsetBy(dx: -safe.minX, dy: -safe.minY))
            })
        }
        // Start a sweep directly toward its working footprint. The pictured
        // stack is enough for drawing only. Reidentify every real participant
        // independently below before any placement can begin.
        var motionEnd: TimeInterval = 0
        let directSweep = sweepSpan != nil && id == desktopTile && visits.last?.suspended == nil
        var jointSweep = false
        let openingDesktopSweep = directSweep && visits.last?.directDesktopSweep == true
        let pictured = directSweep ? workspace.windows.compactMap { deskWindows[$0.id] } : []
        if directSweep,
           let picture = workingLayout(for: view, workspace: workspace, members: Set(ids),
                                       windows: deskWindows, safe: safe, reserved: reserved) {
            jointSweep = openingDesktopSweep && picture.placesSweepTogether && ids.count > 1 && incompleteSweep == nil
            motionEnd = surface.project(from: from, to: onCanvas(picture.placements, in: safe),
                                        waitingForSweep: openingDesktopSweep)
            surface.linkedBounds = []
        } else if !from.isEmpty {
            surface.transition(from: from, to: visibleWindowTiles(), duration: 0.15)
        }
        if let operation = sweepSpan {
            surface.presentFirstFrame { DesktopTiming.record(.sweepTransition, span: operation, outcome: .complete) }
        }
        sweepSpan = nil
        loadingFocus = true
        placement = Task { [weak self] in
            guard let self else { return }
            defer {
                // The placement may show other notices while bringing the
                // selected windows forward. Report omissions once it settles.
                if let incompleteSweep, !Task.isCancelled, self.generation == token {
                    self.showFocusNotice(incompleteSweep, for: .seconds(8))
                }
            }
            await self.departing?.value
            await self.focus.finishPendingPlacement()
            guard !Task.isCancelled, self.generation == token else { return }
            let retained = Set(keepingCompacts.values.map(\.identity))
            await self.reopenWorkingCompacts(except: retained)
            self.returning = false
            // An all-icon sweep can go from the parked frames straight to
            // the working layout. Other visits still open each tile first.
            var parked: [UUID: CGRect] = [:]
            if jointSweep && keepingCompacts.isEmpty && !WindowAccessibility.stageManagerEnabled {
                for member in ids {
                    guard let window = self.deskWindows[member], !self.expandedTiles.contains(window.identity),
                          let tile = self.desktopGestures.tiles[window.identity], tile.display.nativeSafeFrame == safe,
                          safe.contains(window.frame), tile.parkedFrame.intersects(coordinates.nativeFrame) else {
                        parked.removeAll()
                        break
                    }
                    parked[member] = tile.parkedFrame
                }
            }
            if id == self.desktopTile && parked.isEmpty {
                for member in ids where keepingCompacts[member] == nil {
                    guard let identity = self.deskWindows[member]?.identity,
                          let tile = self.desktopGestures.tiles[identity],
                          !self.expandedTiles.contains(identity) else { continue }
                    if await self.openCompactWindow(tile, at: tile.window.frame.origin) != nil {
                        self.expandedTiles.insert(identity)
                    }
                    guard !Task.isCancelled, self.generation == token else { return }
                }
            }
            guard let coordinates = self.coordinates else { return }
            let safe = coordinates.nativeSafeFrame
            let reserved = reservedArea(safe)
            let restoredTiles: [NativeWindow] = id == self.desktopTile ? ids.compactMap { member in
                guard keepingCompacts[member] == nil,
                      let window = self.deskWindows[member], self.expandedTiles.contains(window.identity) else { return nil }
                return window
            } : []
            var parkedFrames: [WindowIdentity: CGRect] = [:]
            for (member, frame) in parked {
                if let identity = self.deskWindows[member]?.identity { parkedFrames[identity] = frame }
            }
            var available = await Task.detached(priority: openingDesktopSweep ? .high : nil) { [parkedFrames] in
                let snapshot = WindowAccessibility.snapshot(on: coordinates.nativeFrame, reusing: pictured,
                                                            parked: parkedFrames)
                return WindowAccessibility.restoredWindows(restoredTiles, addingTo: snapshot)
            }.value
            guard !Task.isCancelled, self.generation == token else { return }
            self.existingWindows = Set(available.map(\.identity))
            var linked = Self.link(workspace, to: available)
            let selectedIDs = Set(ids)
            let liveIDs = selectedIDs.subtracting(keepingCompacts.keys)
            let onScreen = Set(WindowAccessibility.order().map(\.number))
            let missingLive = workspace.windows.contains { member in
                guard liveIDs.contains(member.id), linked[member.id] == nil,
                      let number = member.attachment?.number else { return false }
                return onScreen.contains(number)
            }
            if missingLive, AXIsProcessTrusted() {
                // A surface change or sheet dismissal can briefly make AX and WindowServer disagree.
                try? await Task.sleep(for: .milliseconds(120))
                let known = workspace.windows.compactMap { member -> NativeWindow? in
                    guard let window = self.nativeWindows[member.id],
                          member.attachment == window.identity.attachment else { return nil }
                    return window
                }
                let retried = await Task.detached {
                    let snapshot = WindowAccessibility.snapshot(on: coordinates.nativeFrame, retaining: known)
                    return WindowAccessibility.restoredWindows(restoredTiles, addingTo: snapshot)
                }.value
                guard !Task.isCancelled, self.generation == token else { return }
                available = retried
                linked = Self.link(workspace, to: retried)
                self.existingWindows.formUnion(retried.map(\.identity))
            }
            if id == self.desktopTile {
                linked = linked.filter { key, window in
                    if self.addedMembers.contains(where: { $0.model.id == key }) { return true }
                    guard let shown = self.deskWindows[key] else { return false }
                    if let expected = parked[key], expected != window.frame,
                       !NativeFocus.remainsParked(window.frame, from: expected, on: coordinates.nativeFrame,
                                                  displays: Array(self.displayFrames().values)) { return false }
                    return shown.identity == window.identity && CFEqual(shown.element, window.element)
                }
                if !liveIDs.isSubset(of: linked.keys), self.visits.last?.draft == nil {
                    self.loadingFocus = false
                    self.show(.canvas(id), record: false)
                    self.surface.showNotice("A selected window changed. Choose the windows again.")
                    return
                }
            }
            if let saved {
                for item in saved.placements {
                    let id = item.windowID
                    guard let source = item.source, source.kind == .richFiles || source.kind == .richOS,
                          let window = linked[id] else { continue }
                    if reopening || source.kind == .richOS {
                        let fresh = await SuiteSources.capture(window, includingShelf: true)
                        guard !Task.isCancelled, self.generation == token else { return }
                        // The owner just checked this exact window. The user
                        // may already have switched back without using Open Chat.
                        // Only a new recall requires the saved Output position.
                        let matches = reopening ? fresh.map(source.matchesSuiteSnapshot) == true
                                                : SuiteSources.sameConversation(source, fresh)
                        self.restoredSources[id] = matches ? nil : (reopening ? .needsWindow : .needsChat)
                    }
                    // A pending choice excludes the window. An explicitly
                    // restored folder must still be the exact linked element.
                    guard let result = self.restoredSources[id] else { continue }
                    if case .linked(let confirmed, _) = result, confirmed.identity == window.identity,
                       CFEqual(confirmed.element, window.element) { continue }
                    linked[id] = nil
                }
            }
            self.nativeWindows = linked.merging(keepingCompacts) { _, compact in compact }
            let members = Set(ids.compactMap { self.nativeWindows[$0]?.identity })
            self.desktopReferences = Dictionary(uniqueKeysWithValues: available.filter { !members.contains($0.identity) }
                .map { ($0.identity, $0) })
            for member in members { self.newReferences.removeValue(forKey: member) }
            // Rebuilding this visit keeps the documents that already floated
            // in front. Activating an added window can raise its app's other
            // document too, and that document is still outside membership.
            self.focus.ungroupedFrontWindows.formUnion(self.newReferences.keys)
            if saved != nil {
                let absent = workspace.windows.filter { liveIDs.contains($0.id) && linked[$0.id] == nil }
                let known = Dictionary(self.deskWindows.values.map { ($0.identity, $0) }, uniquingKeysWith: { first, _ in first })
                let states = await Task.detached { WindowAccessibility.savedVisibility(absent, known: known) }.value
                guard !Task.isCancelled, self.generation == token else { return }
                self.recalledVisibility = states
            }
            self.updatePlaces(workspace, with: self.nativeWindows)
            if WindowAccessibility.stageManagerEnabled {
                self.stagePreview = true
                self.loadingFocus = false
                self.renderWheelPreviews()
                DesktopTiming.record(.desktopHandoff, span: span, outcome: .unavailable, total: ids.count, confirmed: 0)
                return
            }
            let candidates = ids.compactMap { id -> WindowPlacement? in
                guard liveIDs.contains(id), let window = self.nativeWindows[id], let tile = canvas.first(where: { $0.id == id }),
                      saved != nil || tile.groups.count == 1 else { return nil }
                let savedFrame = saved?.placements.first(where: { $0.windowID == id })?.frame
                let size = resize.contains(id) ? savedFrame?.size ?? window.frame.size : window.frame.size
                let safe = coordinates.nativeSafeFrame
                if let verified = resuming[id], verified.size == size, window.frame == verified {
                    return WindowPlacement(windowID: id, frame: verified)
                }
                if !resize.contains(id), let moved = self.visitFrames[view]?[id], moved.size == size {
                    return WindowPlacement(windowID: id, frame: moved)
                }
                if let origin = savedFrame?.origin {
                    return WindowPlacement(windowID: id, frame: CGRect(x: safe.minX + origin.x, y: safe.minY + origin.y,
                                                                       width: size.width, height: size.height))
                }
                return WindowPlacement(windowID: id, frame: CGRect(x: safe.minX + tile.frame.midX - size.width / 2,
                                                                   y: safe.minY + tile.frame.midY - size.height / 2,
                                                                   width: size.width, height: size.height))
            }
            let primaryFits = candidates.first.map { $0.frame.height <= reserved.height && $0.frame.width <= reserved.width } ?? true
            self.yieldsControls = !primaryFits
            let plan = self.workingLayout(for: view, workspace: workspace, members: liveIDs,
                                          windows: self.nativeWindows, safe: safe, reserved: reserved)
            self.updateControls()
            let desired = plan.map { working in working.placements.filter { !working.previewOnly.contains($0.windowID) } }
                ?? FocusLayout.place(candidates, in: primaryFits ? reserved : safe).live
            let parents = Set(self.visits.dropLast().flatMap { visit in
                visit.suspended.map { Array($0.identities.values) } ?? []
            })
            if !openingDesktopSweep || motionEnd == 0 {
                motionEnd = max(motionEnd, self.surface.project(from: self.visibleWindowTiles(),
                    to: onCanvas(desired, in: safe), waitingForSweep: openingDesktopSweep))
            }
            let originals = self.deskWindows.filter { parked[$0.key] != nil }.mapValues(\.frame)
            if !parked.isEmpty {
                guard plan?.placesSweepTogether == true, desired.count == parked.count,
                      originals.keys == parked.keys else {
                    self.loadingFocus = false
                    self.show(.canvas(id), record: false)
                    return
                }
                self.expandedTiles.formUnion(members)
                DesktopTiming.record(.sweepFromParking, span: span, outcome: .complete,
                                     total: ids.count, confirmed: parked.count)
            }
            let reveal = openingDesktopSweep && ids.count > 1 && incompleteSweep == nil
                ? SweepReveal(canvas: self.panel) : nil
            let presses = NativeFocus.presses
            let applied = await self.focus.apply(desired, windows: self.nativeWindows, resize: resize,
                                                working: plan, keeping: parents.union(retained), recent: available,
                                                sweepPresses: openingDesktopSweep ? presses : nil,
                                                compactOrigins: originals)
            let live = applied.live
            guard !Task.isCancelled, self.generation == token else { return }
            self.liveFrames = Dictionary(uniqueKeysWithValues: live.map { ($0.windowID, $0.frame) })
            self.trace.info("placed \(live.count, privacy: .public) of \(ids.count, privacy: .public) selected windows (\(candidates.count, privacy: .public) linked, \(desired.count, privacy: .public) planned)")
            // One zoom for a direct sweep, even if an app clamps its size.
            // Prepare focus behind the moving canvas as soon as placement
            // succeeds. The real frames replace the projection at reveal.
            if openingDesktopSweep {
                DesktopTiming.record(.sweepPlacement, span: span, outcome: live.count == ids.count ? .complete : .issues,
                                     total: ids.count, confirmed: live.count)
                let complete = live.count == ids.count && !applied.incompleteRepair && NativeFocus.presses == presses
                let animating = self.surface.finishSweep(to: onCanvas(live, in: safe), reveal: complete ? reveal : nil)
                DesktopTiming.record(.sweepReveal, span: span, outcome: animating ? .complete : .unavailable,
                                     total: ids.count, confirmed: animating ? live.count : 0)
            } else {
                motionEnd = max(motionEnd, self.surface.project(from: self.visibleWindowTiles(), to: onCanvas(live, in: safe)))
                let remaining = motionEnd - ProcessInfo.processInfo.systemUptime
                if remaining > 0 { try? await Task.sleep(for: .seconds(remaining)) }
            }
            guard !Task.isCancelled, self.generation == token else { return }
            let primary = self.preferredMember ?? plan?.layout.primary
            let keyWindow = primary.flatMap { self.liveFrames[$0] == nil ? nil : self.nativeWindows[$0] }
            var needsKeyboardChoice = false
            if let window = keyWindow ?? self.focus.members.first {
                let ordered = await self.focus.reassert(on: self.panel, display: coordinates.nativeFrame,
                                                        keeping: window, since: presses)
                guard !Task.isCancelled, self.generation == token else { return }
                // Once the user clicks, keyboard ownership is their choice.
                // Do not guess which document they meant or count a moving
                // focus as a verified handoff. A bad stack is always an issue.
                let activated = NativeFocus.presses == presses ? await self.focus.hasKeyboard(window) : false
                guard !Task.isCancelled, self.generation == token else { return }
                let outcome: DesktopTiming.Outcome
                if !ordered { outcome = .issues }
                else if NativeFocus.presses != presses { outcome = .interrupted }
                else { outcome = activated ? .complete : .issues }
                self.trace.info("handoff \(outcome.rawValue, privacy: .public), verified order \(ordered, privacy: .public)")
                DesktopTiming.record(.desktopHandoff, span: span, outcome: outcome,
                                     total: ids.count, confirmed: outcome == .complete ? live.count : 0)
                needsKeyboardChoice = outcome == .issues
                if !ordered {
                    self.surface.stopTransition()
                    self.focus.selectionChanged()
                    await self.focus.exit()
                    guard !Task.isCancelled, self.generation == token else { return }
                    self.loadingFocus = false
                    self.liveFrames = [:]
                    self.render()
                    self.stagePreview = true
                    self.renderWheelPreviews()
                    self.panel.orderFrontRegardless()
                    return
                }
            } else {
                DesktopTiming.record(.desktopHandoff, span: span, outcome: .unavailable, total: ids.count)
            }
            self.loadingFocus = false
            self.retainingWorkingCompacts = false
            if live.count < desired.count || plan?.previewOnly.isEmpty == false {
                self.showFocusNotice("Some windows are previews. Choose Open on Desktop in the window list to use one individually.")
            } else if plan?.placesSweepTogether == true, live.indices.contains(where: { i in
                live[..<i].contains { $0.frame.intersects(live[i].frame) }
            }) {
                self.showFocusNotice("Some windows overlap at their smallest sizes. Use In This View to bring any of them forward.")
            } else if let limit = applied.sweepLimit,
                      let name = self.nativeWindows[limit.id]?.application.localizedName {
                let wide = limit.observed.width > limit.requested.width
                let dimension = wide ? "width" : "height"
                let points = Int((wide ? limit.observed.width : limit.observed.height).rounded())
                self.showFocusNotice("\(name) is at its smallest \(dimension): \(points) pt. It can’t take less of the screen than that, so the proportions here are a little different from the Desktop’s.")
            } else if applied.separatedForFit {
                self.showFocusNotice("The split doesn’t fit here. These windows are separate for this visit. Your saved layout is unchanged.")
            }
            if canvasLeaves == nil {
                self.surface.hint = live.isEmpty ? "Preview. The selected windows could not be placed here." : "In This View"
            }
            self.renderCanvasActions()
            if !live.isEmpty {
                self.syncLiveCanvas()
                self.docking.attach(self.nativeWindows, frames: self.liveFrames, links: applied.links,
                                    scale: self.displayScale)
                self.recordDraft(links: self.docking.arrangement, edited: false)
                self.refreshDocking()
                if canvasLeaves == nil { self.observeFocusedEscape() }
                if needsKeyboardChoice && NativeFocus.presses == presses {
                    self.showFocusNotice("Click the window you want to type in, or select it in the window list.")
                } else if canvasLeaves == nil && !resuming.isEmpty {
                    self.showFocusNotice("Back in the view.")
                }
                self.focusMonitor = Timer.scheduledTimer(withTimeInterval: 0.18, repeats: true) { [weak self] _ in
                    Task { @MainActor in
                        self?.observeNativeMoves()
                        self?.reassertOrPause()
                    }
                }
            }
            if reopening {
                self.restoreSources(view: view, workspace: workspace, saved: saved,
                                    missing: Set(ids).subtracting(self.nativeWindows.keys))
            }
        }
    }

    private func observeNativeMoves() {
        guard !loadingFocus, paused == nil, !liveFrames.isEmpty, !docking.busy, desktopResizeSession == nil else { return }
        let ids = focusedMembers(in: current) ?? []
        let updatedOrder = orderedMembers(ids).map(\.id)
        if updatedOrder != memberOrder {
            memberOrder = updatedOrder
            syncLiveCanvas()
            renderCanvasActions()
            rebuildMenu()
        }
        let visible = Dictionary(uniqueKeysWithValues: WindowAccessibility.order().map { ($0.number, $0.frame) })
        let observed = liveFrames.keys.reduce(into: [UUID: CGRect]()) { result, id in
            if let number = nativeWindows[id]?.identity.number { result[id] = visible[number] }
        }
        let previous = liveFrames
        for (id, frame) in observed {
            guard let old = liveFrames[id], frame != old, observedNativeFrames[id] == frame else { continue }
            if case .canvas(let workspaceID) = self.current {
                var updated = library
                guard let index = updated.workspaces.firstIndex(where: { $0.id == workspaceID }),
                      let item = updated.workspaces[index].items.firstIndex(where: { $0.id == id }),
                      let member = updated.workspaces[index].windows.firstIndex(where: { $0.id == id }) else { continue }
                let original = updated.workspaces[index].items[item].frame
                let footprint = CGRect(x: original.minX + frame.minX - old.minX,
                                       y: original.minY + frame.minY - old.minY, width: frame.width, height: frame.height)
                updated.workspaces[index].items[item] = .window(id: id, frame: footprint)
                updated.workspaces[index].windows[member].nativeSize = frame.size
                if persist(updated) { liveFrames[id] = frame }
            } else if let window = nativeWindows[id] {
                focus.recordWorkingMove(window, from: old, to: frame)
                liveFrames[id] = frame
                visitFrames[current, default: [:]][id] = frame
                recordDraft(links: docking.arrangement, edited: true)
                renderCanvasActions()
                rebuildMenu()
            }
        }
        if previous != liveFrames { syncLiveCanvas() }
        observedNativeFrames = observed
    }

    @objc private func stopOpening() {
        guard reopening != nil else { return }
        sourceTask?.cancel()
        sourceRun = nil
        reopening = nil
        openingPlaces = [:]
        if let workspace = currentWorkspace { updatePlaces(workspace, with: nativeWindows) }
        surface.hint = "Stopped opening. Any windows already opened stay where their apps put them."
        renderCanvasActions()
        rebuildMenu()
    }

    private func restoreSources(view: DesktopView, workspace: Workspace, saved: SavedView?, missing: Set<UUID>) {
        guard !missing.isEmpty, let coordinates, reopening == nil else { return }
        let token = generation
        let request = UUID()
        let span = DesktopTiming.Span()
        sourceRun = request
        reopening = view
        renderCanvasActions()
        rebuildMenu()
        sourceTask = Task { [weak self] in
            guard let self else { return }
            var recovered: [UUID: NativeWindow] = [:]
            var newWindows: Set<UUID> = []
            for item in workspace.windows where missing.contains(item.id) {
                guard self.generation == token, self.sourceRun == request, !Task.isCancelled else {
                    DesktopTiming.record(.desktopReopen, span: span, outcome: .interrupted,
                                         total: missing.count, confirmed: recovered.count)
                    return
                }
                let source = saved?.placements.first(where: { $0.windowID == item.id })?.source ?? item.source
                let result: SourceRestore.Outcome
                if source.kind == .application {
                    result = .needsWindow
                } else {
                    self.markOpening(item, source: source)
                    self.updatePlaces(workspace, with: self.nativeWindows)
                    if source.kind == .richFiles || source.kind == .richOS {
                        result = await SuiteSources.restore(item.id, source: source, display: coordinates.nativeFrame)
                    } else {
                        result = await SourceRestore.open(source, on: coordinates.nativeFrame)
                    }
                }
                guard self.generation == token, self.sourceRun == request, !Task.isCancelled else {
                    DesktopTiming.record(.desktopReopen, span: span, outcome: .interrupted,
                                         total: missing.count, confirmed: recovered.count)
                    return
                }
                self.openingPlaces.removeValue(forKey: item.id)
                self.restoredSources[item.id] = result
                if case .linked(let native, let opened) = result {
                    recovered[item.id] = native
                    if opened { newWindows.insert(item.id) }
                }
                self.updatePlaces(workspace, with: self.nativeWindows.merging(recovered) { _, newer in newer })
            }
            DesktopTiming.record(.desktopReopen, span: span, outcome: recovered.count == missing.count ? .complete : .issues,
                                 total: missing.count, confirmed: recovered.count)
            self.sourceRun = nil
            self.reopening = nil
            var updated = self.library
            if !recovered.isEmpty, updated.updateMembers(in: workspace.id, { owner in
                for slot in owner.windows.indices {
                    if let window = recovered[owner.windows[slot].id] {
                        owner.windows[slot].attachment = window.identity.attachment
                        owner.windows[slot].visibility = nil
                    }
                }
                return true
            }) {
                if self.persist(updated) { self.show(view, record: false, resize: newWindows) }
            } else {
                self.updatePlaces(workspace, with: self.nativeWindows)
            }
            let total = saved?.placements.count ?? workspace.items.flatMap(\.windowIDs).count
            let count = max(0, total - missing.count + recovered.count)
            self.surface.showNotice("Opened \(count) of \(total) windows." +
                (count < total ? " \(total - count) still need you." : ""))
            self.renderCanvasActions()
            self.rebuildMenu()
        }
    }

    private static func link(_ workspace: Workspace, to available: [NativeWindow]) -> [UUID: NativeWindow] {
        var result: [UUID: NativeWindow] = [:]
        for member in workspace.windows {
            let sameApplication = available.filter { $0.application.bundleIdentifier == member.source.bundleIdentifier }
            if let attachment = member.attachment, let attached = sameApplication.first(where: {
                $0.identity.process == attachment.process && $0.identity.launched == attachment.launched && $0.identity.number == attachment.number
            }) {
                result[member.id] = attached
            } else if let url = member.source.url {
                let documented = sameApplication.filter { $0.document == url }
                if documented.count == 1 { result[member.id] = documented[0] }
            }
        }
        let counts = Dictionary(grouping: result.values, by: \.identity)
        return result.filter { counts[$0.value.identity]?.count == 1 }
    }

    private func reassertOrPause() {
        guard !revealingCandidate, !loadingFocus, desktopResizeSession == nil,
              ordering == nil, paused == nil, panel.isVisible, !focus.members.isEmpty, let coordinates,
              NSApp.modalWindow == nil, membersPopup?.isKeyWindow != true, settingsWindow?.isKeyWindow != true,
              catalogue.window?.isKeyWindow != true, !focus.isOrdered(on: panel, display: coordinates.nativeFrame) else { return }
        let token = generation
        let front = NSWorkspace.shared.frontmostApplication
        let selected = focus.members.first { $0.identity.process == front?.processIdentifier }
        ordering = Task { [weak self] in
            guard let self else { return }
            defer { if self.generation == token { self.ordering = nil } }
            var arriving: WindowIdentity?
            if let front, front.activationPolicy == .regular {
                let inspect: @Sendable () -> (WindowIdentity?, Set<WindowIdentity>) = {
                    let focused = WindowAccessibility.focusedStandardWindow(in: front, on: coordinates.nativeFrame)
                    return (focused, focused.map { WindowAccessibility.inputSurfaces(over: $0) } ?? [])
                }
                var (focused, inputSurfaces) = await Task.detached(operation: inspect).value
                guard !Task.isCancelled, self.generation == token else { return }
                if selected == nil, let first = focused, self.existingWindows.contains(first), self.newReferences[first] == nil {
                    // Opening a document can first focus the app's old window.
                    // Observe the settled focus before treating that as a departure.
                    try? await Task.sleep(for: .milliseconds(350))
                    guard !Task.isCancelled, self.generation == token,
                          NSWorkspace.shared.frontmostApplication?.processIdentifier == front.processIdentifier else { return }
                    (focused, inputSurfaces) = await Task.detached(operation: inspect).value
                    guard !Task.isCancelled, self.generation == token else { return }
                }
                if let focused, self.existingWindows.contains(focused),
                   self.newReferences[focused] == nil,
                   !self.focus.members.contains(where: { $0.identity == focused }) {
                    self.trace.info("pre-existing nonmember took keyboard focus")
                    self.pauseFocus()
                    return
                }
                if selected == nil {
                    // An app can activate before its new document is ready.
                    // Let the next focus check inspect it before pausing the view.
                    guard let focused else { return }
                    arriving = focused
                }
                self.focus.ungroupedFrontWindows.formUnion(inputSurfaces.subtracting(self.existingWindows))
                let active = self.focus.members
                let attached = await Task.detached { WindowAccessibility.hasAttachedTransient(active, in: front) }.value
                guard !Task.isCancelled, self.generation == token, !attached else { return }
            }
            let windows = await Task.detached { WindowAccessibility.snapshot(on: coordinates.nativeFrame) }.value
            guard !Task.isCancelled, self.generation == token else { return }
            if let arriving, !windows.contains(where: { $0.identity == arriving }) { return }
            let knownNumbers = Set(WindowAccessibility.order().map(\.number))
            let activeMembers = self.focus.members
            if activeMembers.contains(where: { !knownNumbers.contains($0.identity.number) }),
               self.panel.isVisible, AXIsProcessTrusted() {
                let absent = self.nativeWindows.filter { !knownNumbers.contains($0.value.identity.number) }
                let states = await Task.detached {
                    absent.compactMapValues { WindowAccessibility.visibility(of: $0) }
                }.value
                guard !Task.isCancelled, self.generation == token else { return }
                self.absentMembers.merge(absent) { _, latest in latest }
                if let id = self.current.workspaceID, let index = self.library.workspaces.firstIndex(where: { $0.id == id }),
                   !states.isEmpty {
                    var revised = self.library
                    for slot in revised.workspaces[index].windows.indices {
                        let memberID = revised.workspaces[index].windows[slot].id
                        if let state = states[memberID] { revised.workspaces[index].windows[slot].visibility = state }
                    }
                    self.persist(revised)
                }
                self.show(self.current, record: false)
                return
            }
            let newWindows = windows.filter { window in
                !self.existingWindows.contains(window.identity)
                    && !activeMembers.contains { $0.identity == window.identity }
            }
            let previousReferences = Set(self.newReferences.keys)
            self.newReferences = self.newReferences.filter { knownNumbers.contains($0.key.number) }
            for window in newWindows {
                self.newReferences[window.identity] = window
                self.focus.ungroupedFrontWindows.insert(window.identity)
            }
            if previousReferences != Set(self.newReferences.keys) { self.rebuildMenu() }
            // Typing in a newly opened reference needs no change to the stack.
            if self.focus.isOrdered(on: self.panel, display: coordinates.nativeFrame) { return }
            let appearedInFront = newWindows.first { $0.identity.process == front?.processIdentifier }
            let ordered = await self.focus.reassert(on: self.panel, display: coordinates.nativeFrame, keeping: appearedInFront ?? selected)
            guard !Task.isCancelled, self.generation == token else { return }
            if !ordered { self.pauseFocus() }
        }
    }

    private func pauseFocus(leavingContext: Bool = false) {
        surface.stopTransition()
        generation += 1
        handoff?.cancel()
        placement?.cancel()
        ordering?.cancel()
        ordering = nil
        sourceTask?.cancel()
        sourceRun = nil
        reopening = nil
        openingPlaces = [:]
        focus.selectionChanged(leavingContext: leavingContext)
        dismissFocusNotice()
        stopObservingFocusedEscape()
        trace.info("pause \(self.current.diagnosticName, privacy: .public)")
        paused = current
        loadingFocus = false
        retainingWorkingCompacts = false
        refreshDocking()
        focusMonitor?.invalidate()
        focusMonitor = nil
        panel.orderOut(nil)
        rebuildMenu()
        showFocusNotice("View paused. Choose Resume View in the RichDesktop menu to return.")
    }

    @objc private func foregroundChanged() {
        if NSWorkspace.shared.frontmostApplication?.processIdentifier != ProcessInfo.processInfo.processIdentifier {
            closeSettings()
        }
        guard panel.isVisible else { return }
        if current == .overview { refreshMap() }
        else if !focus.members.isEmpty { reassertOrPause() }
    }

    private func displayFrames() -> [CGDirectDisplayID: CGRect] {
        Dictionary(uniqueKeysWithValues: NSScreen.screens.compactMap(DisplayCoordinates.init(screen:))
            .map { ($0.id, $0.nativeFrame) })
    }

    private func rememberDesktopDisplayWindows(in stack: @autoclosure () -> [WindowOrderEntry]) {
        guard current == .desktop, !backgroundOnly, !returning, AXIsProcessTrusted(),
              displayRepairPointerIdle, !desktopGestureBusy, !desktopDock.busy,
              dockingSuspensions.isEmpty, displayFrames() == compactDisplayFrames else { return }
        let displays = NSScreen.screens.compactMap(RestingDesktop.Display.init)
        guard displays.count > 1 || !disconnectedDisplayWindows.isEmpty else { return }
        let regularApps = NSWorkspace.shared.runningApplications.filter { $0.activationPolicy == .regular && !$0.isHidden }
        let launches = Dictionary(uniqueKeysWithValues: regularApps.compactMap { app in
            app.windowLaunchDate.map { (app.processIdentifier, $0) }
        })
        let waiting = Set(disconnectedDisplayWindows.values.flatMap(\.keys))
        let compact = Set(desktopGestures.tiles.keys)
        var frames = Dictionary(uniqueKeysWithValues: displays.map { ($0.id, [WindowIdentity: CGRect]()) })
        for row in stack() {
            guard let launched = launches[row.process],
                  let home = displays.first(where: { $0.frame.contains(row.frame) }) else { continue }
            let id = WindowIdentity(process: row.process, launched: launched, number: row.number)
            guard !waiting.contains(id), !compact.contains(id) else { continue }
            frames[home.id]?[id] = row.frame
        }
        desktopDisplayWindows = frames
    }

    private var displayRepairPointerIdle: Bool {
        NSEvent.pressedMouseButtons == 0 && !CGEventSource.buttonState(.combinedSessionState, button: .left)
    }

    private func repairDesktopDisplayWindows(_ homes: DisplayWindows, on displays: [UUID: DisplayCoordinates],
                                             since presses: UInt32) async -> Bool {
        func hasQuietPointer() -> Bool {
            !Task.isCancelled && current == .desktop && displayRepairPointerIdle &&
                NativeFocus.presses == presses
        }
        guard AXIsProcessTrusted(), hasQuietPointer() else { return false }
        let wanted = homes.values.reduce(into: [WindowIdentity: CGRect]()) { $0.merge($1) { _, latest in latest } }
        let rows = WindowAccessibility.order().filter { row in
            wanted.contains { id, frame in id.number == row.number && id.process == row.process && frame != row.frame }
        }
        guard !rows.isEmpty else { return hasQuietPointer() }
        let owners = Set(rows.map(\.process))
        let windows = await Task.detached {
            WindowAccessibility.visibleMatches(in: rows,
                applications: NSWorkspace.shared.runningApplications.filter { owners.contains($0.processIdentifier) },
                timeout: 0.15, includeSources: false, boundOwnerReads: true)
        }.value
        for (home, frames) in homes {
            guard let display = displays[home] else { continue }
            for (identity, target) in frames {
                guard hasQuietPointer() else { return false }
                guard let window = windows[identity.number], window.identity == identity,
                      display.nativeSafeFrame.contains(target) else { continue }
                let id = UUID()
                let request = DockPlacement(windows: [id: window], released: [:], original: [id: window.frame],
                                            desired: [id: target], safe: display.nativeSafeFrame,
                                            tolerance: 0.5 / display.scale, permit: DockWritePermit())
                _ = await focus.placeDock(request)
            }
        }
        return hasQuietPointer()
    }

    private func updateCompactDisplayFrames(onWake: Bool = false) {
        guard !preparingToQuit else { return }
        if onWake && compactDisplayRepair != nil { return }
        let frames = displayFrames()
        let geometryChanged = frames != compactDisplayFrames
        let repark = geometryChanged || (onWake && !desktopGestures.tiles.isEmpty)
        guard repark || (current == .desktop && compactDisplayRepair == nil &&
                         !disconnectedDisplayWindows.isEmpty && dockingSuspensions.isEmpty &&
                         AXIsProcessTrusted()) else { return }
        let connected = Dictionary(uniqueKeysWithValues: NSScreen.screens.compactMap { screen in
            guard let display = DisplayCoordinates(screen: screen),
                  let home = RestingDesktop.Display(coordinates: display) else { return nil as (UUID, DisplayCoordinates)? }
            return (home.id, display)
        })
        let oldWindows = desktopDisplayWindows
        for (home, windows) in oldWindows where connected[home] == nil {
            disconnectedDisplayWindows[home, default: [:]].merge(windows) { saved, _ in saved }
            desktopDisplayWindows[home] = nil
        }
        let kept = oldWindows.filter { connected[$0.key] != nil }
        let returningWindows = disconnectedDisplayWindows.filter { connected[$0.key] != nil }
        guard repark || !returningWindows.isEmpty else { return }
        compactDisplayFrames = frames
        let toRestore = geometryChanged ? kept.merging(returningWindows) { current, returning in
            current.merging(returning) { _, beforeDisconnect in beforeDisconnect }
        } : returningWindows
        let previous = compactDisplayRepair
        previous?.cancel()
        compactDisplayRepair = Task { [weak self] in
            await previous?.value
            guard let self, !Task.isCancelled else { return }
            defer { if !Task.isCancelled { self.compactDisplayRepair = nil } }
            let bounds = Array(frames.values)
            if geometryChanged {
                // Move exposed parked windows as soon as the new bounds are
                // available. Ordinary window restoration can wait for wake.
                await self.reparkCompactWindows(in: bounds, settled: false)
            }
            // Displays can reconnect while WindowServer is still waking. Keep
            // both the ordinary and compact window repairs alive until it is ready.
            while self.dockingSuspensions.contains(NSWorkspace.screensDidSleepNotification) ||
                    self.dockingSuspensions.contains(NSWorkspace.willSleepNotification) {
                try? await Task.sleep(for: .milliseconds(100))
                if Task.isCancelled { return }
            }
            // WindowServer can adjust a window as the display finishes waking.
            try? await Task.sleep(for: .milliseconds(300))
            guard !Task.isCancelled, !self.preparingToQuit, self.displayFrames() == frames else { return }
            if repark { await self.reparkCompactWindows(in: bounds, settled: true) }
            var reportedPointerWait = false
            while !toRestore.isEmpty, !Task.isCancelled, self.current == .desktop, AXIsProcessTrusted() {
                let pointerIdle = self.displayRepairPointerIdle
                if !pointerIdle, !reportedPointerWait {
                    self.trace.info("Display window restore is waiting for the mouse button to be released")
                    reportedPointerWait = true
                }
                if self.dockingSuspensions.isEmpty, pointerIdle,
                   await self.repairDesktopDisplayWindows(toRestore, on: connected, since: NativeFocus.presses) {
                    guard !Task.isCancelled else { return }
                    for home in returningWindows.keys { self.disconnectedDisplayWindows[home] = nil }
                    return
                }
                // A wake click can interrupt a write. Keep the original frames
                // until a quiet pass completes or a newer display change takes over.
                try? await Task.sleep(for: .milliseconds(100))
            }
        }
    }

    private func reparkCompactWindows(in displays: [CGRect], settled: Bool) async {
        for tile in Array(desktopGestures.tiles.values) where !expandedTiles.contains(tile.window.identity) {
            guard !Task.isCancelled, !preparingToQuit else { return }
            guard let row = WindowAccessibility.row(tile.window.identity.number), tile.window.isCurrent(in: [row]),
                  let record = desktopGestures.compactRecords.first(where: {
                      $0.identity.identity == tile.window.identity
                  }) else { continue }
            let safe = NativeFocus.isParkedOnDesktop(row.frame, displays: displays)
            if settled {
                if safe && row.frame == tile.parkedFrame { continue }
            } else {
                // AppKit can move ordinary windows through provisional
                // display modes. The early pass is only for a still-parked
                // window whose former edge is now part of another display.
                guard !safe, row.frame == tile.parkedFrame else { continue }
            }

            let parked = await parkCompactWindow(tile.window, from: row.frame, record: record)
            if parked == nil { _ = desktopGestures.record(record) }
            guard !Task.isCancelled else { return }
            if let parked {
                desktopGestures.updateParking(tile.window.identity, to: parked)
                continue
            }
            guard settled else { continue }

            try? await Task.sleep(for: .milliseconds(200))
            guard !Task.isCancelled else { return }
            if let current = WindowAccessibility.row(row.number), tile.window.isCurrent(in: [current]),
               let parked = await parkCompactWindow(tile.window, from: current.frame, record: record) {
                desktopGestures.updateParking(tile.window.identity, to: parked)
            } else if !Task.isCancelled {
                desktopGestures.remove(tile.window.identity)
                trace.notice("Compact window returned to its app after a display change")
            }
        }
    }

    @objc private func displaysChanged() {
        updateCompactDisplayFrames()
        let waitingBefore = desktopGestures.waitingForDisplay
        defer {
            refreshDocking()
            let waiting = desktopGestures.waitingForDisplay
            if waiting > waitingBefore {
                showFocusNotice(waiting == 1 ? "One compact window is waiting for its display."
                                : "\(waiting) compact windows are waiting for their displays.")
            }
        }
        docking.leaveContext()
        guard let previous = coordinates else { updateScreen(); updateControls(); return }
        let displays = NSScreen.screens.compactMap(DisplayCoordinates.init(screen:))
        guard let surviving = displays.first(where: { $0.id == previous.id }),
              surviving.appKitFrame == previous.appKitFrame, surviving.nativeFrame == previous.nativeFrame else {
            trace.info("active display geometry changed")
            focus.selectionChanged(leavingContext: true)
            desktop()
            updateScreen()
            updateControls()
            return
        }
        guard surviving != previous else { return }
        let directViewStillFits = visits.last?.directDesktopSweep == true && surviving.scale == previous.scale &&
            (loadingFocus || liveFrames.values.allSatisfy { surviving.nativeSafeFrame.contains($0) })
        if !visits.isEmpty, paused == nil, !directViewStillFits {
            trace.info("active display insets or scale changed during a visit")
            pauseFocus(leavingContext: true)
        }
        coordinates = surviving
        panel.setFrame(surviving.appKitSafeFrame, display: true)
        if current != .desktop { render() }
        updateControls()
    }
}

@main
enum Main {
    @MainActor static func main() {
        let arguments = CommandLine.arguments
        let bundle = Bundle.main.bundleURL.standardizedFileURL
        if arguments.count == 4, arguments[1] == "--reopen-updated", let previous = pid_t(arguments[2]),
           previous > 1, getppid() == previous || getppid() == 1 {
            let span = DesktopTiming.Span()
            let opened = DesktopUpdate.reopen(bundle: bundle, waitingFor: previous, version: arguments[3], background: true)
            DesktopTiming.record(.updateRestart, span: span, outcome: opened ? .complete : .issues,
                                 total: 1, confirmed: opened ? 1 : 0, flush: true)
            exit(opened ? 0 : 1)
        }
        if arguments.count == 2, arguments[1] == "--start-for-suite" {
            guard DesktopPreferences.synchronize() else { exit(1) }
            exit(DesktopLogin.launchQuietly(bundle) ? 0 : 1)
        }
        if arguments.dropFirst().first == "--settings" {
            exit(DesktopPreferences.answer(arguments.dropFirst(2), bundle: bundle) ? 0 : 1)
        }
        if arguments.count == 3, arguments[1] == "--activate-saved-view" {
            guard let id = UUID(uuidString: arguments[2]), let bundleID = Bundle.main.bundleIdentifier else { exit(2) }
            let deadline = Date().addingTimeInterval(2.5)
            var active = false
            repeat {
                active = NSRunningApplication.runningApplications(withBundleIdentifier: bundleID).contains {
                    $0.processIdentifier != getpid() && $0.bundleURL?.standardizedFileURL == bundle && $0.isFinishedLaunching
                }
                if !active { RunLoop.current.run(until: Date().addingTimeInterval(0.04)) }
            } while !active && Date() < deadline
            guard active else { exit(1) }
            DistributedNotificationCenter.default().postNotificationName(RichDesktop.openViewNotice, object: bundle.path,
                userInfo: ["view": id.uuidString], deliverImmediately: true)
            return
        }
        let app = NSApplication.shared
        _ = app.setActivationPolicy(.accessory)
        let delegate = RichDesktop(backgroundOnly: arguments.dropFirst().contains("--suite-background"))
        app.delegate = delegate
        withExtendedLifetime(delegate) { app.run() }
    }
}
