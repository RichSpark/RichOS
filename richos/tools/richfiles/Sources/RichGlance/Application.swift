import AppKit
import Darwin
import OSLog
import RichFilesCore
import UniformTypeIdentifiers

@main
@MainActor
final class Application: NSObject, NSApplicationDelegate, NSWindowDelegate {
    private static let permissionLog = Logger(subsystem: "app.richos.richglance", category: "capture-permission")
    private let workspace = NSWorkspace.shared
    private var previousApplication: NSRunningApplication?
    private var returnTo: NSRunningApplication?
    private var viewer: Viewer?
    private let infoPreferences = GlanceInfoPreferences()
    private var infoMenuItem: NSMenuItem?
    private var keyMonitor: Any?
    private var openingPanel: NSOpenPanel?
    private var captureSettings: BackgroundCaptureSettings?
    private var capture: CaptureController?
    private var permissionProbe: Process?
    private var captureNotice: NSPanel?
    private var noticeCapture: UUID?
    private let screenshotStore = ScreenshotStore()
    private var lastRegionDocument: ScreenshotDocument?
    private var editor: ScreenshotEditor?
    private var pins: [ScreenshotPin] = []
    private var captureLaunch = CommandLine.arguments.contains("--capture-request")
    private var launchOrigin = Application.launchOrigin()
    private var suiteRestart: SuiteRestart?
    private var restartState = SuiteRestart.restore(UpdateWindows.self)

    private struct UpdateWindows: Codable {
        struct Placement: Codable {
            let frame: CGRect
            let minimized: Bool

            @MainActor init(_ window: NSWindow) {
                frame = window.frame
                minimized = window.isMiniaturized
            }

            @MainActor func apply(to window: NSWindow) {
                window.setFrame(frame, display: true)
                if minimized { window.miniaturize(nil) }
            }
        }
        let file: URL?
        let viewer: Placement?
        let document: UUID?
        let editor: Placement?
        let settings: Placement?
        let pins: [ScreenshotPin.Snapshot]?
    }

    static func main() {
        let arguments = Array(CommandLine.arguments.dropFirst())
        if SuiteRestart.runCommand(arguments) || GlanceHelperControl.runCommand(arguments) { return }
        if arguments == ["--check-screen-recording-access"] {
            exit(CGPreflightScreenCaptureAccess() ? EXIT_SUCCESS : EXIT_FAILURE)
        }
        if arguments.first == "--reopen-after-screen-recording" {
            reopenAfterExit(arguments)
            return
        }
        let delegate = Application()
        let app = NSApplication.shared
        app.delegate = delegate
        app.setActivationPolicy(.regular)
        delegate.installMenu()
        withExtendedLifetime(delegate) { app.run() }
    }

    override init() {
        super.init()
        previousApplication = externalFrontmost
        workspace.notificationCenter.addObserver(
            self, selector: #selector(applicationActivated(_:)),
            name: NSWorkspace.didActivateApplicationNotification, object: nil
        )
        keyMonitor = NSEvent.addLocalMonitorForEvents(matching: [.keyDown, .mouseMoved]) { [weak self] event in
            let handled = MainActor.assumeIsolated {
                guard let viewer = self?.viewer, NSApp.keyWindow === viewer.window,
                      event.window == nil || event.window === viewer.window else { return false }
                if event.type == .mouseMoved {
                    viewer.info.trackPointer(at: viewer.window.mouseLocationOutsideOfEventStream)
                    return false
                }
                return viewer.handleKey(event)
            }
            return handled ? nil : event
        }
    }

    func application(_ application: NSApplication, open urls: [URL]) {
        for url in urls {
            if let request = CaptureRequest.consume(url) {
                switch request.action {
                case .capture: beginCapture(originPID: request.originPID)
                case .captureAgain: beginCapture(originPID: request.originPID, repeatsRegion: true)
                case .copyText: beginCapture(originPID: request.originPID, copiesText: true)
                case .editor:
                    captureLaunch = false
                    openWithoutFile()
                case .closePin: pins.first(where: { $0.id == request.pinID })?.close()
                case .settings:
                    captureLaunch = false
                    openCaptureSettings()
                }
                return
            }
        }
        if let file = urls.first(where: GlanceFiles.supports) ?? urls.first(where: \.isFileURL) {
            captureLaunch = false
            open(file)
        } else if captureLaunch, viewer == nil, capture == nil {
            NSApp.terminate(nil)
        }
    }

    func applicationOpenUntitledFile(_ sender: NSApplication) -> Bool {
        if restartState == nil, viewer == nil, editor == nil, capture == nil, captureSettings?.window?.isVisible != true, !captureLaunch { openWithoutFile() }
        return true
    }

    func applicationDidBecomeActive(_ notification: Notification) {
        if capture == nil { editor?.refreshShelf() }
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        suiteRestart = SuiteRestart(operation: .richGlanceSuiteRestart) { [weak self] in
            self?.snapshotForUpdate()
        }
        if let state = restartState {
            restoreUpdateWindows(state)
            // LaunchServices can deliver the initial untitled event after this delegate method.
            DispatchQueue.main.async { [weak self] in self?.restartState = nil }
        }
        if screenshotStore.keepsHistory {
            let store = screenshotStore
            DispatchQueue.global(qos: .utility).async { _ = try? store.entries() }
        }
        let arguments = CommandLine.arguments
        guard captureLaunch, arguments.count >= 5, arguments[2] == "--retry-screen-recording",
              let originPID = pid_t(arguments[3]), capture == nil else { return }
        if arguments.count == 6 {
            captureLaunch = false
            open(URL(fileURLWithPath: arguments[5]), activate: originPID == 0)
        }
        beginCapture(originPID: originPID > 0 ? originPID : nil,
                     repeatsRegion: arguments[4] == "again", copiesText: arguments[4] == "text")
    }

    private func snapshotForUpdate() -> Data? {
        guard capture == nil, permissionProbe == nil, openingPanel == nil, captureNotice == nil,
              !captureLaunch, editor?.canRestartAfterUpdate != false
        else { return nil }
        let windows = [viewer?.window, editor?.window, captureSettings?.window].compactMap { $0 }
        guard !windows.contains(where: { $0.styleMask.contains(.fullScreen) }),
              NSApp.windows.filter({ $0.isVisible && $0.canBecomeMain }).allSatisfy({ window in
                  windows.contains { $0 === window }
              }) else { return nil }
        let settings = captureSettings?.window.flatMap {
            $0.isVisible || $0.isMiniaturized || NSApp.isHidden ? UpdateWindows.Placement($0) : nil
        }
        let pinned = pins.compactMap { $0.snapshot() }
        guard pinned.count == pins.count else { return nil }
        let snapshot = UpdateWindows(file: viewer?.file, viewer: viewer.map { .init($0.window) },
                                     document: editor?.restartDocument, editor: editor.map { .init($0.window) },
                                     settings: settings, pins: pinned)
        guard snapshot.viewer == nil || snapshot.file?.isFileURL == true else { return nil }
        return try? JSONEncoder().encode(snapshot)
    }

    private func restoreUpdateWindows(_ state: UpdateWindows) {
        for snapshot in state.pins ?? [] {
            guard let pin = ScreenshotPin(snapshot: snapshot) else { continue }
            presentPin(pin)
        }
        if let file = state.file {
            open(file, activate: false)
            if let window = viewer?.window { state.viewer?.apply(to: window) }
        }
        if let placement = state.editor {
            let document: ScreenshotDocument? = state.document.flatMap { id in
                guard let entry = try? screenshotStore.entries().first(where: { $0.id == id }) else { return nil }
                return try? screenshotStore.load(entry)
            }
            showEditor(document, origin: nil, previousWindow: viewer?.window, activate: false)
            if let window = editor?.window { placement.apply(to: window) }
        }
        if let placement = state.settings {
            captureSettings = BackgroundCaptureSettings()
            captureSettings?.showWindow(nil)
            if let window = captureSettings?.window { placement.apply(to: window) }
        }
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows: Bool) -> Bool {
        if let capture {
            capture.revisitPermission()
            return false
        }
        guard !captureLaunch else { return false }
        if let window = captureSettings?.window, window.isVisible {
            window.makeKeyAndOrderFront(nil)
            return true
        }
        if viewer == nil, editor == nil { openWithoutFile() }
        else if !hasVisibleWindows { if let editor { editor.show() } else { viewer?.show() } }
        return true
    }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        if let editor, !editor.allowApplicationQuit() { return .terminateCancel }
        return .terminateNow
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        // Capture launches have their own shutdown after output feedback has had time to show.
        !captureLaunch && capture == nil && captureNotice == nil && editor == nil && pins.isEmpty
    }

    func windowShouldClose(_ sender: NSWindow) -> Bool {
        if sender is ScreenshotPin { return true }
        // Hand back foreground ownership before the last window disappears.
        if NSApp.isActive, let origin = returnTo, !origin.isTerminated {
            if #available(macOS 14, *) {
                _ = origin.activate(from: .current, options: [])
            } else {
                _ = origin.activate(options: [])
            }
        }
        return true
    }

    func windowWillClose(_ notification: Notification) {
        if let pin = notification.object as? ScreenshotPin {
            pins.removeAll { $0 === pin }
            GlancePins.publish(pins.map(\.id))
            return
        }
        viewer?.stop()
        viewer = nil
        returnTo = nil
    }

    private var externalFrontmost: NSRunningApplication? {
        guard let front = workspace.frontmostApplication, front != .current,
              front.activationPolicy == .regular else { return nil }
        return front
    }

    @objc private func applicationActivated(_ note: Notification) {
        guard let app = note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication,
              app != .current, app.activationPolicy == .regular else { return }
        previousApplication = app
    }

    private func open(_ file: URL, activate: Bool = true) {
        let finder = NSRunningApplication.runningApplications(withBundleIdentifier: "com.apple.finder").first
        if let origin = [launchOrigin, externalFrontmost, previousApplication, finder]
            .compactMap({ $0 }).first(where: { !$0.isTerminated }) {
            returnTo = origin
        }
        launchOrigin = nil
        let viewer = self.viewer ?? Viewer(preferences: infoPreferences)
        self.viewer = viewer
        viewer.pinImage = { [weak self] image in self?.pin(image, frame: nil, captureID: nil) }
        viewer.openEditor = { [weak self, weak viewer] document in
            self?.showEditor(document, origin: self?.returnTo, previousWindow: viewer?.window)
        }
        viewer.info.editImage = { [weak self] in self?.editViewerImage() }
        viewer.info.preferencesChanged = { [weak self] in self?.updateInfoShortcut() }
        openingPanel?.cancel(nil)
        viewer.window.delegate = self
        viewer.open(file.standardizedFileURL)
        viewer.show()
        if activate {
            if #available(macOS 14, *) { NSApp.activate() }
            else { NSApp.activate(ignoringOtherApps: true) }
        }
    }

    private static func launchOrigin() -> NSRunningApplication? {
        let arguments = CommandLine.arguments
        guard let flag = arguments.firstIndex(of: "--return-to"), arguments.indices.contains(flag + 1),
              let pid = pid_t(arguments[flag + 1]), let origin = NSRunningApplication(processIdentifier: pid),
              ["app.richos.richfiles", "com.richos.app"].contains(origin.bundleIdentifier ?? "") else { return nil }
        return origin
    }

    private func openWithoutFile() {
        if (try? screenshotStore.entries().isEmpty) == false { editLastCapture() }
        else { showEditor(nil, origin: externalFrontmost ?? previousApplication, previousWindow: nil) }
    }

    @objc private func chooseImage() {
        guard openingPanel == nil else { return }
        let panel = NSOpenPanel()
        panel.allowedContentTypes = GlanceFiles.contentTypes
        panel.allowsMultipleSelection = false
        openingPanel = panel
        panel.begin { [weak self, weak panel] result in
            guard let self else { return }
            openingPanel = nil
            if result == .OK, let file = panel?.url { open(file) }
            else if viewer == nil, editor == nil, capture == nil { NSApp.terminate(nil) }
        }
    }

    @objc private func startCapture() { beginCapture(originPID: nil) }
    @objc private func captureAgain() { beginCapture(originPID: nil, repeatsRegion: true) }
    @objc private func copyRegionText() { beginCapture(originPID: nil, copiesText: true) }

    @objc private func openCaptureSettings() {
        if captureSettings == nil { captureSettings = BackgroundCaptureSettings() }
        captureSettings?.showWindow(nil)
        if #available(macOS 14, *) { NSApp.activate() }
        else { NSApp.activate(ignoringOtherApps: true) }
    }

    private func beginCapture(originPID: pid_t?, fromEditor: Bool = false, repeatsRegion: Bool = false, copiesText: Bool = false) {
        if let capture {
            capture.revisitPermission()
            return
        }
        captureNotice?.orderOut(nil)
        captureNotice = nil
        noticeCapture = nil
        let shortcutOrigin = originPID.flatMap(NSRunningApplication.init(processIdentifier:))
        let reliableOrigin = shortcutOrigin.flatMap { app in
            app != .current && !app.isTerminated && app.activationPolicy == .regular ? app : nil
        }
        let origin = reliableOrigin ?? externalFrontmost
        let keyWindow = origin == nil && NSApp.isActive ? NSApp.keyWindow : nil
        let baseline = repeatsRegion ? lastRegionBaseline() : nil
        let session = CaptureController(previousWindow: keyWindow,
                                        previousApp: origin ?? previousApplication, store: screenshotStore,
                                        preferredAction: fromEditor ? .editor : nil, repeatsRegion: repeatsRegion, copiesText: copiesText, pinImage: { [weak self] document in
            self?.pin(document.original, frame: document.screenRect, captureID: document.id)
        }, openEditor: { [weak self] document in
            if document.repeatTarget != nil { self?.lastRegionDocument = document }
            self?.showEditor(document, origin: origin ?? self?.previousApplication, previousWindow: keyWindow,
                             newCapture: true, baseline: baseline)
        },
                                        refreshPermission: { [weak self] session, originPID in
            self?.refreshCapturePermission(for: session, originPID: originPID)
        }) { [weak self] message, display, retained in
            guard let self else { return }
            capture = nil
            editor?.refreshShelf()
            if let message, let display { showCaptureNotice(message, display: display, retained: retained) }
            else { endCaptureLaunch() }
        }
        capture = session
        openingPanel?.cancel(nil)
        session.start()
    }

    private func lastRegionBaseline() -> ScreenshotDocument? {
        guard let region = screenshotStore.lastRegion() else { return nil }
        if let current = editor?.savedDocument(region.id) { return current }
        if let lastRegionDocument, lastRegionDocument.id == region.id, !screenshotStore.keepsHistory { return lastRegionDocument }
        guard let entry = try? screenshotStore.entries().first(where: { $0.id == region.id }) else { return nil }
        return try? screenshotStore.load(entry)
    }

    private func refreshCapturePermission(for session: CaptureController, originPID: pid_t?) {
        guard permissionProbe == nil, let executable = Bundle.main.executableURL else { return }
        let probe = Process()
        probe.executableURL = executable
        probe.arguments = ["--check-screen-recording-access"]
        probe.terminationHandler = { [weak self, weak session] process in
            let granted = process.terminationReason == .exit && process.terminationStatus == EXIT_SUCCESS
            Task { @MainActor in
                guard let self else { return }
                self.permissionProbe = nil
                guard granted, let session, self.capture === session, session.canRevisitPermission else { return }
                self.reopenForCapture(session, originPID: originPID)
            }
        }
        do {
            try probe.run()
            permissionProbe = probe
        } catch {
            // The existing permission panel stays usable if the check cannot launch.
        }
    }

    private func reopenForCapture(_ session: CaptureController, originPID: pid_t?) {
        guard let executable = Bundle.main.executableURL else { return }
        let helper = Process()
        helper.executableURL = executable
        var arguments = ["--reopen-after-screen-recording", String(getpid()), String(originPID ?? 0)]
        arguments.append(session.copiesText ? "text" : session.repeatsRegion ? "again" : "capture")
        if let file = viewer?.file { arguments.append(file.path) }
        helper.arguments = arguments
        do {
            try helper.run()
            session.cancel()
            NSApp.terminate(nil)
        } catch {
            // Leave the open image and permission panel available if the helper cannot launch.
        }
    }

    private static func reopenAfterExit(_ arguments: [String]) {
        guard arguments.count >= 3, let oldPID = pid_t(arguments[1]), oldPID > 0 else { return }
        // Launch Services allows only one RichGlance instance. Wait until this helper
        // has been reparented and the previous app is gone from Launch Services.
        permissionLog.info("Waiting for RichGlance to exit after the Screen Recording grant")
        Task { @MainActor in
            let deadline = ContinuousClock.now + .seconds(5)
            while getppid() == oldPID || NSRunningApplication(processIdentifier: oldPID)?.isTerminated == false {
                guard ContinuousClock.now < deadline else {
                    permissionLog.error("The previous RichGlance instance did not exit")
                    exit(EXIT_FAILURE)
                }
                try? await Task.sleep(for: .milliseconds(25))
            }
            let configuration = NSWorkspace.OpenConfiguration()
            configuration.activates = arguments[2] == "0" && arguments.count == 5
            configuration.addsToRecentItems = false
            configuration.arguments = ["--capture-request", "--retry-screen-recording"] + arguments.dropFirst(2)
            do {
                let app = try await NSWorkspace.shared.openApplication(at: Bundle.main.bundleURL, configuration: configuration)
                guard app.processIdentifier != oldPID else {
                    permissionLog.error("Launch Services returned the previous RichGlance instance")
                    exit(EXIT_FAILURE)
                }
                permissionLog.info("Reopened RichGlance after the Screen Recording grant")
                exit(EXIT_SUCCESS)
            } catch {
                permissionLog.error("Could not reopen RichGlance after the Screen Recording grant")
                exit(EXIT_FAILURE)
            }
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 10) { exit(EXIT_FAILURE) }
        dispatchMain()
    }

    private func showCaptureNotice(_ message: String, display: CGRect, retained: UUID?) {
        noticeCapture = retained
        let label = NSTextField(labelWithString: "✓  " + message)
        label.font = .systemFont(ofSize: 16, weight: .semibold)
        let labelInsets: CGFloat = retained == nil ? 16 : 91
        let minimumWidth: CGFloat = retained == nil ? 285 : 348
        let width = min(display.width - 24, max(minimumWidth, ceil(label.fittingSize.width) + labelInsets))
        let dark = NSApp.effectiveAppearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
        let panel = NSPanel(contentRect: CGRect(x: display.midX - width / 2, y: display.maxY - 84, width: width, height: 38),
                            styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.level = .statusBar
        panel.hasShadow = true
        panel.hidesOnDeactivate = false
        panel.ignoresMouseEvents = retained == nil
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle]
        let background = NSView(frame: CGRect(x: 0, y: 0, width: width, height: 38))
        background.wantsLayer = true
        background.layer?.backgroundColor = (dark ? NSColor(red: 0.094, green: 0.141, blue: 0.251, alpha: 1)
                                                   : NSColor(red: 0.992, green: 0.988, blue: 0.973, alpha: 1)).cgColor
        background.layer?.cornerRadius = 19
        label.textColor = dark ? .white : .black
        label.alignment = .center
        label.frame = CGRect(x: 8, y: 9, width: width - labelInsets, height: 20)
        background.addSubview(label)
        if retained != nil {
            let edit = NSButton(title: "Edit…", target: self, action: #selector(editFromNotice))
            edit.font = .systemFont(ofSize: 16, weight: .semibold)
            edit.bezelStyle = .rounded
            edit.frame = CGRect(x: width - 81, y: 4, width: 72, height: 30)
            background.addSubview(edit)
        }
        panel.contentView = background
        CaptureFrame.excludeFromCapture(panel)
        captureNotice = panel
        panel.orderFrontRegardless()
        DispatchQueue.main.asyncAfter(deadline: .now() + 3) { [weak self, weak panel] in
            guard let self, let panel, captureNotice === panel else { return }
            panel.orderOut(nil)
            captureNotice = nil
            noticeCapture = nil
            endCaptureLaunch()
        }
    }

    private func endCaptureLaunch() {
        if captureLaunch, viewer == nil, editor == nil, pins.isEmpty {
            RichFilesDiagnostics.flush()
            NSApp.terminate(nil)
        }
        captureLaunch = false
    }

    @objc private func editFromNotice() {
        guard let id = noticeCapture else { return }
        captureNotice?.orderOut(nil)
        captureNotice = nil
        noticeCapture = nil
        editRecent(id: id)
    }

    @objc private func editLastCapture() { editRecent(id: nil) }

    private func editRecent(id: UUID?) {
        do {
            let entries = try screenshotStore.entries()
            guard let entry = id == nil ? entries.first : entries.first(where: { $0.id == id }) else {
                showHistoryError("There is no recent capture to edit.")
                return
            }
            guard let document = try screenshotStore.load(entry) else {
                showHistoryError("This capture could not be opened.")
                editor?.refreshShelf()
                return
            }
            showEditor(document, origin: externalFrontmost ?? previousApplication, previousWindow: NSApp.keyWindow)
        } catch {
            showHistoryError("This capture could not be opened.")
        }
    }

    private func showHistoryError(_ message: String) {
        let alert = NSAlert()
        alert.messageText = message
        alert.addButton(withTitle: "OK")
        alert.runModal()
    }

    private func showEditor(_ document: ScreenshotDocument?, origin: NSRunningApplication?, previousWindow: NSWindow?,
                            newCapture: Bool = false, baseline: ScreenshotDocument? = nil, activate: Bool = true) {
        captureLaunch = false
        if let editor {
            if let document { editor.changeDocument(document, newCapture: newCapture, baseline: baseline) }
            editor.show(activate: activate)
            return
        }
        let editor = ScreenshotEditor(store: screenshotStore)
        self.editor = editor
        editor.capture = { [weak self] in self?.beginCapture(originPID: nil, fromEditor: true) }
        editor.captureAgain = { [weak self] in self?.captureAgain() }
        editor.pinImage = { [weak self] image, id in self?.pin(image, frame: nil, captureID: id) }
        editor.discardedOriginal = { [weak self] id in
            for pin in self?.pins.filter({ $0.captureID == id }) ?? [] { pin.close() }
            if self?.lastRegionDocument?.id == id { self?.lastRegionDocument = nil }
        }
        editor.closed = { [weak self, weak editor, weak previousWindow] in
            guard let self else { return }
            let returnWindow = editor?.canvas?.document.sourceFile != nil ? viewer?.window : previousWindow
            self.editor = nil
            if let returnWindow, returnWindow.isVisible, !returnWindow.isMiniaturized {
                returnWindow.makeKeyAndOrderFront(nil)
            } else if let origin, !origin.isTerminated, NSApp.isActive {
                if #available(macOS 14, *) { _ = origin.activate(from: .current, options: []) }
                else { _ = origin.activate(options: []) }
            }
        }
        if let document { editor.changeDocument(document, newCapture: newCapture, baseline: baseline) }
        editor.show(activate: activate)
    }

    @objc private func showRecents() {
        if editor == nil, (try? screenshotStore.entries().isEmpty) == false { editLastCapture() }
        else { showEditor(nil, origin: externalFrontmost ?? previousApplication, previousWindow: NSApp.keyWindow) }
        editor?.showShelf()
    }

    private var keyEditor: ScreenshotEditor? {
        guard let editor, NSApp.keyWindow === editor.window else { return nil }
        return editor
    }
    @objc private func copyScreenshot() { keyEditor?.copyImage() }
    @objc private func saveScreenshot() { keyEditor?.saveImage() }

    @objc private func openInPreview() { viewer?.openInPreview() }

    @objc private func pinViewer() { viewer?.pinToScreen() }

    private func pin(_ image: CGImage, frame: CGRect?, captureID: UUID?) {
        let started = ProcessInfo.processInfo.systemUptime
        presentPin(ScreenshotPin(image: image, anchoredAt: frame, captureID: captureID))
        RichFilesDiagnostics.record(.glancePin, id: UUID(), outcome: .complete, started: started, total: 1, confirmed: 1)
    }

    private func presentPin(_ pin: ScreenshotPin) {
        pin.delegate = self
        pins.append(pin)
        pin.orderFrontRegardless()
        GlancePins.publish(pins.map(\.id))
    }

    func applicationWillTerminate(_ notification: Notification) { GlancePins.publish([]) }
    @objc private func showInfo() { viewer?.info.toggleInfo() }
    @objc private func showInfoByDefault() { viewer?.info.toggleDefault() }
    @objc private func changeInfoShortcut() { viewer?.info.beginRecording() }

    private func updateInfoShortcut() {
        infoMenuItem?.keyEquivalent = infoPreferences.shortcut.key
        infoMenuItem?.keyEquivalentModifierMask = infoPreferences.shortcut.flags
    }

    private var keyViewer: Viewer? {
        guard let viewer, NSApp.keyWindow === viewer.window, openingPanel == nil, capture == nil else { return nil }
        return viewer
    }

    @objc private func editViewerImage() { keyViewer?.editImage() }

    static func makeEditMenu(target: Application? = nil) -> NSMenu {
        let menu = NSMenu(title: "Edit")
        menu.addItem(withTitle: "Edit", action: #selector(editViewerImage), keyEquivalent: "e").target = target
        menu.addItem(.separator())
        menu.addItem(withTitle: "Undo", action: NSSelectorFromString("undo:"), keyEquivalent: "z")
        let redo = menu.addItem(withTitle: "Redo", action: NSSelectorFromString("redo:"), keyEquivalent: "z")
        redo.keyEquivalentModifierMask = [.command, .shift]
        menu.addItem(.separator())
        menu.addItem(withTitle: "Cut", action: #selector(NSText.cut(_:)), keyEquivalent: "x")
        menu.addItem(withTitle: "Copy", action: #selector(NSText.copy(_:)), keyEquivalent: "c")
        menu.addItem(withTitle: "Paste", action: #selector(NSText.paste(_:)), keyEquivalent: "v")
        menu.addItem(withTitle: "Select All", action: #selector(NSText.selectAll(_:)), keyEquivalent: "a")
        return menu
    }

    private func installMenu() {
        let menuBar = NSMenu()
        let app = NSMenuItem()
        app.submenu = NSMenu()
        app.submenu?.addItem(withTitle: "About RichGlance", action: #selector(NSApplication.orderFrontStandardAboutPanel(_:)), keyEquivalent: "")
        app.submenu?.addItem(.separator())
        app.submenu?.addItem(withTitle: "Capture Settings…", action: #selector(openCaptureSettings), keyEquivalent: "").target = self
        app.submenu?.addItem(.separator())
        app.submenu?.addItem(withTitle: "Hide RichGlance", action: #selector(NSApplication.hide(_:)), keyEquivalent: "h")
        app.submenu?.addItem(withTitle: "Quit RichGlance", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        menuBar.addItem(app)

        let file = NSMenuItem()
        let fileMenu = NSMenu(title: "File")
        fileMenu.delegate = self
        file.submenu = fileMenu
        fileMenu.addItem(withTitle: "Open…", action: #selector(chooseImage), keyEquivalent: "o").target = self
        fileMenu.addItem(withTitle: "Open in Preview", action: #selector(openInPreview), keyEquivalent: "").target = self
        fileMenu.addItem(withTitle: "Pin to Screen", action: #selector(pinViewer), keyEquivalent: "").target = self
        fileMenu.addItem(withTitle: "Capture…", action: #selector(startCapture), keyEquivalent: "").target = self
        fileMenu.addItem(withTitle: "Capture Again", action: #selector(captureAgain), keyEquivalent: "").target = self
        fileMenu.addItem(withTitle: "Copy Text from Screen…", action: #selector(copyRegionText), keyEquivalent: "").target = self
        let editLast = fileMenu.addItem(withTitle: "Edit Last Capture", action: #selector(editLastCapture), keyEquivalent: "e")
        editLast.keyEquivalentModifierMask = [.command, .shift]
        editLast.target = self
        fileMenu.addItem(withTitle: "Recent Captures", action: #selector(showRecents), keyEquivalent: "").target = self
        fileMenu.addItem(.separator())
        fileMenu.addItem(withTitle: "Copy Image", action: #selector(copyScreenshot), keyEquivalent: "c").target = self
        fileMenu.addItem(withTitle: "Save PNG…", action: #selector(saveScreenshot), keyEquivalent: "s").target = self
        fileMenu.addItem(.separator())
        fileMenu.addItem(withTitle: "Close", action: #selector(NSWindow.performClose(_:)), keyEquivalent: "w")
        menuBar.addItem(file)

        let edit = NSMenuItem()
        edit.submenu = Self.makeEditMenu(target: self)
        menuBar.addItem(edit)

        let view = NSMenuItem()
        let viewMenu = NSMenu(title: "View")
        infoMenuItem = viewMenu.addItem(withTitle: "Show Info", action: #selector(showInfo), keyEquivalent: "")
        infoMenuItem?.target = self
        updateInfoShortcut()
        viewMenu.addItem(withTitle: "Show Info by Default", action: #selector(showInfoByDefault), keyEquivalent: "").target = self
        viewMenu.addItem(withTitle: "Change Info Shortcut…", action: #selector(changeInfoShortcut), keyEquivalent: "").target = self
        view.submenu = viewMenu
        menuBar.addItem(view)

        let window = NSMenuItem()
        let windowMenu = NSMenu(title: "Window")
        window.submenu = windowMenu
        windowMenu.addItem(withTitle: "Minimize", action: #selector(NSWindow.performMiniaturize(_:)), keyEquivalent: "m")
        windowMenu.addItem(withTitle: "Zoom", action: #selector(NSWindow.performZoom(_:)), keyEquivalent: "")
        menuBar.addItem(window)
        NSApp.windowsMenu = windowMenu
        NSApp.mainMenu = menuBar
    }
}

extension Application: NSMenuItemValidation {
    func validateMenuItem(_ menuItem: NSMenuItem) -> Bool {
        if menuItem.action == #selector(editViewerImage) { return keyViewer?.canEditImage == true }
        if menuItem.action == #selector(startCapture) { return capture?.canRevisitPermission ?? true }
        if menuItem.action == #selector(editLastCapture) { return (try? screenshotStore.entries().isEmpty) == false }
        if menuItem.action == #selector(showRecents) { return capture == nil }
        if menuItem.action == #selector(copyScreenshot) || menuItem.action == #selector(saveScreenshot) {
            menuItem.isHidden = keyEditor?.hasDocument != true
            return keyEditor?.hasDocument == true && keyEditor?.canvas?.isTyping == false
        }
        if menuItem.action == #selector(openInPreview) { return viewer?.file != nil }
        if menuItem.action == #selector(showInfo) {
            menuItem.title = viewer?.info.explicitlyShown == true ? "Hide Info" : "Show Info"
            return viewer?.info.isHidden == false && openingPanel == nil
        }
        if menuItem.action == #selector(showInfoByDefault) {
            menuItem.state = infoPreferences.showByDefault ? .on : .off
            return viewer?.info.isHidden == false && openingPanel == nil
        }
        if menuItem.action == #selector(changeInfoShortcut) {
            return viewer?.info.isHidden == false && openingPanel == nil
        }
        return true
    }
}

extension Application: NSMenuDelegate {
    func menuNeedsUpdate(_ menu: NSMenu) {
        for item in menu.items where item.action == #selector(copyScreenshot) || item.action == #selector(saveScreenshot) {
            item.isHidden = keyEditor == nil
        }
    }
}
