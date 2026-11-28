import AppKit
import ApplicationServices
import OSLog
import RichDesktopCore

private enum DesktopView: Equatable {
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

@MainActor
final class RichDesktop: NSObject, NSApplicationDelegate {
    private let desktopTile = UUID()
    private let store = WorkspaceStore(file: FileManager.default.homeDirectoryForCurrentUser
        .appendingPathComponent("Library/Application Support/RichDesktop/Workspaces.json"))
    private let focus = NativeFocus()
    private let surface = CanvasSurface()
    private let canvasActions = NSStackView()
    private var panel: CanvasPanel!
    private var status: NSStatusItem!
    private var shortcuts: DesktopShortcuts?
    private var controls: DesktopPanels!
    private var catalogue: SavedViewsPanel!
    private var dockMonitor: Timer?
    private var yieldsControls = false
    private var library = WorkspaceLibrary()
    private var storageProblem = false
    private var current: DesktopView = .desktop
    private var history: [DesktopView] = [.desktop]
    private var historyIndex = 0
    private var lastWorkspace: UUID?
    private var lastFraming: [UUID: [UUID]] = [:]
    private var nativeWindows: [UUID: NativeWindow] = [:]
    private var coordinates: DisplayCoordinates?
    private var generation = 0
    private var wheel = WheelNavigation()
    private var handoff: Task<Void, Never>?
    private var placement: Task<Void, Never>?
    private var ordering: Task<Void, Never>?
    private var focusMonitor: Timer?
    private var existingWindows: Set<WindowIdentity> = []
    private var loadingFocus = false
    private var pendingFocus: DesktopView?
    private var paused: DesktopView?
    private var sweep: [CanvasGeometry.Member] = []
    private var labels: [UUID: CGRect] = [:]
    private var groupMembers: [UUID: [UUID]] = [:]
    private var edit: CanvasArrangement?
    private var editSelection: Set<UUID> = []
    private var canvasScale: CGFloat = 1
    private var importLoading = false
    private var askedForAccessibility = false
    private var previewTask: Task<Void, Never>?
    private let trace = Logger(subsystem: "app.richos.richdesktop", category: "workspace")

    func applicationDidFinishLaunching(_ notification: Notification) {
        do { library = try store.load() }
        catch { storageProblem = true }
        panel = CanvasPanel(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        panel.level = .normal
        panel.hidesOnDeactivate = false
        panel.isOpaque = true
        panel.contentView = surface
        canvasActions.spacing = 6
        canvasActions.translatesAutoresizingMaskIntoConstraints = false
        surface.addSubview(canvasActions)
        NSLayoutConstraint.activate([
            canvasActions.trailingAnchor.constraint(equalTo: surface.trailingAnchor, constant: -18),
            canvasActions.topAnchor.constraint(equalTo: surface.topAnchor, constant: 18),
        ])
        surface.onPress = { [weak self] in self?.beginInput() }
        surface.onHover = { [weak self] in self?.hover($0) }
        surface.onClick = { [weak self] in self?.click($0) }
        surface.onFrame = { [weak self] in self?.frame($0, commit: $1) }
        surface.onScroll = { [weak self] in self?.scroll($0, at: $1) }
        surface.onEscape = { [weak self] in self?.escapeCanvas() }
        surface.onUndo = { [weak self] in self?.undoArrange() }
        surface.onEditDrag = { [weak self] tile, start, end in self?.dragArrangement(tile, from: start, to: end) }
        controls = DesktopPanels(onAction: { [weak self] action in self?.perform(action) }, onScroll: { [weak self] event in
            self?.scroll(event, at: CGPoint(x: -1, y: -1))
        })
        wheel.pointThreshold = 24 * controls.sensitivity
        wheel.lineThreshold = 2 * controls.sensitivity
        catalogue = SavedViewsPanel { [weak self] id in self?.openSaved(id) }

        status = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        status.button?.image = NSImage(systemSymbolName: "rectangle.on.rectangle", accessibilityDescription: "RichDesktop")
        status.button?.setAccessibilityLabel("RichDesktop")
        status.button?.toolTip = "RichDesktop"
        shortcuts = DesktopShortcuts { [weak self] command in self?.perform(command) }
        updateScreen()
        rebuildMenu()
        controls.refreshDock()
        dockMonitor = Timer.scheduledTimer(withTimeInterval: 0.4, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.controls.refreshDock() }
        }
        NSWorkspace.shared.notificationCenter.addObserver(self, selector: #selector(foregroundChanged),
                                                            name: NSWorkspace.didActivateApplicationNotification, object: nil)
        NotificationCenter.default.addObserver(self, selector: #selector(displaysChanged),
                                                name: NSApplication.didChangeScreenParametersNotification, object: nil)
        let arguments = CommandLine.arguments
        if let index = arguments.firstIndex(of: "--import-current-windows"), arguments.indices.contains(index + 1) {
            importWindows(nameForFixture: arguments[index + 1])
        }
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        overview()
        return false
    }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        panel.orderOut(nil)
        controls.dismiss()
        dockMonitor?.invalidate()
        focusMonitor?.invalidate()
        handoff?.cancel()
        placement?.cancel()
        ordering?.cancel()
        previewTask?.cancel()
        focus.selectionChanged()
        Task {
            await focus.exit()
            sender.reply(toApplicationShouldTerminate: true)
        }
        return .terminateLater
    }

    private func rebuildMenu() {
        let menu = NSMenu(title: "RichDesktop")
        add("Overview", #selector(overview), to: menu)
        add("Desktop", #selector(desktop), to: menu)
        add("New Workspace…", #selector(newWorkspace), to: menu).isEnabled = !storageProblem
        add("Step Out", #selector(stepOut), to: menu)
        add("Step In", #selector(stepInFromPointer), to: menu)
        add("Back", #selector(back), to: menu)
        add("Forward", #selector(forward), to: menu)
        add("Resume View", #selector(resume), to: menu).isEnabled = paused != nil
        if let members = focusedMembers(in: current), let workspace = currentWorkspace {
            let list = NSMenu(title: "In This View")
            for id in members {
                guard let member = workspace.windows.first(where: { $0.id == id }) else { continue }
                let row = add(member.label, #selector(focusNamedWindow(_:)), to: list)
                row.representedObject = id.uuidString
                row.toolTip = "Focus Window"
            }
            add("In This View", nil, to: menu).submenu = list
            status.button?.toolTip = paused == nil ? "RichDesktop · \(members.count) windows in focus" : "RichDesktop · Paused"
        } else {
            status.button?.toolTip = "RichDesktop"
        }
        menu.addItem(.separator())
        add("Saved Views", #selector(savedCatalogue), to: menu)
        add("Save This View…", #selector(saveView), to: menu).isEnabled = current.workspaceID != nil && !storageProblem
        add("Settings…", #selector(settings), to: menu)
        if storageProblem { add("Workspace File Unavailable", nil, to: menu).isEnabled = false }
        menu.addItem(.separator())
        add("Quit RichDesktop", #selector(quit), to: menu)
        menu.autoenablesItems = false
        status.menu = menu
        updateControls()
    }

    @discardableResult
    private func add(_ title: String, _ selector: Selector?, to menu: NSMenu) -> NSMenuItem {
        let item = NSMenuItem(title: title, action: selector, keyEquivalent: "")
        item.target = self
        menu.addItem(item)
        return item
    }

    @objc private func overview() { show(.overview) }
    @objc private func desktop() { show(.desktop) }
    @objc private func quit() { NSApp.terminate(nil) }
    @objc private func newWorkspace() { importWindows() }
    @objc private func addWindows() { importWindows(adding: true) }

    @objc private func focusNamedWindow(_ sender: NSMenuItem) {
        guard let raw = sender.representedObject as? String, let id = UUID(uuidString: raw) else { return }
        if let window = nativeWindows[id], focus.members.contains(where: { $0.identity == window.identity }), let coordinates {
            Task {
                _ = await focus.activate(window)
                _ = await focus.reassert(on: panel, display: coordinates.nativeFrame, keeping: window)
            }
        } else if let workspace = current.workspaceID {
            openFraming(workspace, members: [id])
        }
    }

    private var currentWorkspace: Workspace? {
        library.workspaces.first { $0.id == current.workspaceID }
    }
    @objc private func stepInFromPointer() {
        let pointer = panel.convertPoint(fromScreen: NSEvent.mouseLocation)
        stepIn(at: surface.convert(pointer, from: nil), wheelDriven: false)
    }

    private func perform(_ command: DesktopShortcuts.Command) {
        switch command {
        case .overview: overview()
        case .desktop: desktop()
        case .stepOut: stepOut()
        case .stepIn: stepInFromPointer()
        case .back: back()
        case .forward: forward()
        case .save: saveView()
        case .saved: savedCatalogue()
        }
    }

    private func perform(_ action: DesktopPanels.Action) {
        switch action {
        case .overview: overview()
        case .desktop: desktop()
        case .save: saveView()
        case .back: back()
        case .forward: forward()
        case .saved: savedCatalogue()
        case .settings: settings()
        }
    }

    private func updateControls() {
        var enabled: Set<DesktopPanels.Action> = [.overview, .desktop, .saved, .settings]
        if historyIndex > 0 { enabled.insert(.back) }
        if historyIndex + 1 < history.count { enabled.insert(.forward) }
        if current.workspaceID != nil, !storageProblem, paused == nil { enabled.insert(.save) }
        let depth: Int
        switch current {
        case .desktop, .overview: depth = 0
        case .canvas: depth = 1
        case .focus(_, _, true): depth = 3
        case .focus, .saved: depth = 2
        }
        controls.set(coordinates: coordinates, enabled: enabled,
                     selected: current == .overview ? .overview : current == .desktop ? .desktop : nil,
                     depth: depth, yielded: yieldsControls && paused == nil)
    }

    @objc private func savedCatalogue() { catalogue.show(library) }

    @objc private func settings() {
        let alert = NSAlert()
        alert.messageText = "RichDesktop Settings"
        let direction = NSButton(checkboxWithTitle: "Reverse wheel direction", target: nil, action: nil)
        direction.state = controls.invertsWheel ? .on : .off
        let labels = NSButton(checkboxWithTitle: "Show button names", target: nil, action: nil)
        labels.state = controls.showsLabels ? .on : .off
        let transparency = NSButton(checkboxWithTitle: "See-through panels", target: nil, action: nil)
        transparency.state = controls.seeThrough ? .on : .off
        let previews = NSButton(checkboxWithTitle: "Window previews", target: nil, action: nil)
        previews.state = controls.previewsEnabled ? .on : .off
        let sensitivity = NSPopUpButton()
        sensitivity.addItems(withTitles: ["Less", "Standard", "More"])
        sensitivity.selectItem(at: controls.sensitivity > 1.1 ? 0 : controls.sensitivity < 0.9 ? 2 : 1)
        sensitivity.setAccessibilityLabel("Wheel Sensitivity")
        let choices = NSStackView(views: [NSTextField(labelWithString: "Wheel sensitivity"), sensitivity])
        let bindings = DesktopShortcuts.Command.allCases.map { command in
            let status = shortcuts?.isRegistered(command) == true ? "" : " · unavailable"
            return NSTextField(labelWithString: "\(command.title)   \(command.chord.label)\(status)")
        }
        let stack = NSStackView(views: [direction, choices, transparency, labels, previews, NSBox()] + bindings)
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 8
        stack.setFrameSize(stack.fittingSize)
        alert.accessoryView = stack
        alert.addButton(withTitle: "Done")
        alert.addButton(withTitle: "Cancel")
        guard alert.runModal() == .alertFirstButtonReturn else { return }
        controls.change("InvertWheel", to: direction.state == .on)
        controls.change("WheelSensitivity", to: [1.45, 1, 0.72][max(0, sensitivity.indexOfSelectedItem)])
        controls.change("SeeThroughPanels", to: transparency.state == .on)
        controls.change("ShowPanelLabels", to: labels.state == .on)
        controls.change("WindowPreviews", to: previews.state == .on)
        if controls.previewsEnabled, !CGPreflightScreenCaptureAccess() { _ = CGRequestScreenCaptureAccess() }
        refreshPreviews()
        wheel.pointThreshold = 24 * controls.sensitivity
        wheel.lineThreshold = 2 * controls.sensitivity
    }

    @objc private func stepOut() {
        trace.info("step out from \(self.current.diagnosticName, privacy: .public)")
        if edit != nil { doneArrange() }
        switch current {
        case .desktop: show(.overview)
        case .overview: show(.desktop)
        case .canvas: show(.overview)
        case .saved(let id, _): show(.canvas(id))
        case .focus(let id, _, let single):
            if single, let prior = lastFraming[id], prior.count > 1 { show(.focus(id, prior, single: false)) }
            else { show(.canvas(id)) }
        }
    }

    @objc private func back() {
        guard historyIndex > 0 else { return }
        historyIndex -= 1
        show(history[historyIndex], record: false)
    }

    @objc private func forward() {
        guard historyIndex + 1 < history.count else { return }
        historyIndex += 1
        show(history[historyIndex], record: false)
    }

    @objc private func resume() {
        guard let paused else { return }
        self.paused = nil
        show(paused, record: false)
    }

    private func openSaved(_ id: UUID) {
        guard let workspace = library.workspaces.first(where: { $0.savedViews.contains(where: { $0.id == id }) }),
              let saved = workspace.savedViews.first(where: { $0.id == id }) else { return }
        show(.saved(workspace.id, saved.id))
    }

    @objc private func saveView() {
        guard !storageProblem, let id = current.workspaceID,
              let index = library.workspaces.firstIndex(where: { $0.id == id }) else { return }
        let selected: Set<UUID>
        if let ids = focusedMembers(in: current) { selected = Set(ids) }
        else { selected = Set(library.workspaces[index].windows.map(\.id)) }
        guard let safe = coordinates?.nativeSafeFrame else { return }
        let placements = sweep.filter { selected.contains($0.id) }.map { member in
            let local = nativeWindows[member.id]?.currentFrame()?.offsetBy(dx: -safe.minX, dy: -safe.minY)
            return WindowPlacement(windowID: member.id, frame: local ?? member.frame)
        }
        guard !placements.isEmpty else { return }
        let field = NSTextField(string: library.workspaces[index].name)
        field.frame.size.width = 280
        let alert = NSAlert()
        alert.messageText = "Save This View"
        alert.accessoryView = field
        alert.addButton(withTitle: "Save View")
        alert.addButton(withTitle: "Cancel")
        alert.window.initialFirstResponder = field
        guard alert.runModal() == .alertFirstButtonReturn else { return }
        let name = field.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty else { return }
        var updated = library
        updated.workspaces[index].savedViews.append(SavedView(name: name, placements: placements))
        persist(updated)
    }

    @discardableResult
    private func persist(_ updated: WorkspaceLibrary) -> Bool {
        do {
            try store.save(updated)
            library = updated
            rebuildMenu()
            return true
        } catch {
            surface.hint = "The workspace could not be saved. Its previous version is available."
            return false
        }
    }

    private func show(_ view: DesktopView, record: Bool = true) {
        if edit != nil, view != current {
            doneArrange()
            guard edit == nil else { return }
        }
        let previousFrames = visibleWindowTiles()
        surface.stopTransition()
        generation += 1
        handoff?.cancel()
        placement?.cancel()
        ordering?.cancel()
        ordering = nil
        previewTask?.cancel()
        if view.workspaceID != current.workspaceID || !CGPreflightScreenCaptureAccess() { surface.previews = [:] }
        focusMonitor?.invalidate()
        focusMonitor = nil
        loadingFocus = false
        yieldsControls = false
        paused = nil
        focus.selectionChanged()
        pendingFocus = nil
        if record, view != current {
            history.removeSubrange((historyIndex + 1)..<history.count)
            history.append(view)
            historyIndex = history.count - 1
        }
        current = view
        trace.info("show \(view.diagnosticName, privacy: .public)")
        if let id = view.workspaceID { lastWorkspace = id }
        if let id = view.workspaceID, let ids = focusedMembers(in: view), ids.count > 1 { lastFraming[id] = ids }
        if view == .desktop {
            panel.orderOut(nil)
            restoreDesktopPlacements()
        } else {
            updateScreen()
            render()
            panel.orderFrontRegardless()
            if focusedMembers(in: view) != nil {
                let next = visibleWindowTiles()
                let from = previousFrames.filter { next[$0.key] != nil }
                surface.transition(from: from, to: next, duration: 0.15)
                beginFocus(view)
            }
            else { restoreDesktopPlacements() }
            refreshPreviews()
        }
        rebuildMenu()
    }

    private func refreshPreviews() {
        previewTask?.cancel()
        guard controls.previewsEnabled, CGPreflightScreenCaptureAccess(), let workspace = currentWorkspace, let coordinates else {
            surface.previews = [:]
            return
        }
        let token = generation
        let requested = Set(surface.tiles.filter { $0.kind == .window && $0.frame.width >= 160 && $0.frame.height >= 100 }.map(\.id))
        previewTask = Task { [weak self] in
            let available = await Task.detached { WindowAccessibility.snapshot(on: coordinates.nativeFrame) }.value
            guard let self, !Task.isCancelled, self.generation == token else { return }
            let linked = Self.link(workspace, to: available).filter { requested.contains($0.key) }
            let images = await WindowPreviews.read(linked)
            guard !Task.isCancelled, self.generation == token, CGPreflightScreenCaptureAccess() else { return }
            self.surface.previews = images.mapValues { NSImage(cgImage: $0, size: .zero) }
        }
    }

    private func visibleWindowTiles() -> [UUID: CGRect] {
        Dictionary(surface.tiles.filter { $0.kind == .window }.map { ($0.id, $0.frame) }, uniquingKeysWith: { frame, _ in frame })
    }

    private func restoreDesktopPlacements() {
        let token = generation
        placement = Task { [weak self] in
            guard let self, !Task.isCancelled, self.generation == token else { return }
            await self.focus.exit()
            guard !Task.isCancelled, self.generation == token, self.current != .desktop else { return }
            self.panel.orderFrontRegardless()
        }
    }

    private func updateScreen() {
        let pointer = NSEvent.mouseLocation
        if let current = NSScreen.screens.first(where: { $0.frame.contains(pointer) }) ?? NSScreen.main,
           let display = DisplayCoordinates(screen: current) {
            coordinates = display
            panel.setFrame(current.visibleFrame, display: true)
        }
    }

    private func importWindows(adding: Bool = false, nameForFixture: String? = nil) {
        guard !storageProblem, !importLoading else { return }
        guard AXIsProcessTrusted() else {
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
            return
        }
        if !adding { updateScreen() }
        guard let coordinates else { return }
        let token = generation
        importLoading = true
        Task { [weak self] in
            let available = await Task.detached {
                WindowAccessibility.importable(on: coordinates.nativeFrame, includingUnavailable: nameForFixture == nil)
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
            let chosen: (String, [WindowImport])?
            if let nameForFixture { chosen = options.isEmpty ? nil : (nameForFixture, options) }
            else { chosen = WindowPicker.choose(from: options, forNewWorkspace: !adding) }
            guard let (name, selected) = chosen, self.generation == token else { return }
            if adding {
                self.edit?.add(selected.map(\.model), items: selected.map(\.item))
                self.render()
                return
            }
            let workspace = Workspace(name: name, windows: selected.map(\.model), items: selected.map(\.item))
            var updated = self.library
            updated.workspaces.append(workspace)
            self.persist(updated)
            if self.library.workspaces.contains(where: { $0.id == workspace.id }) { self.show(.canvas(workspace.id)) }
        }
    }

    private func render() {
        surface.highlighted = []
        surface.hovered = nil
        surface.editing = edit != nil
        surface.allowsSweep = current.workspaceID != nil && edit == nil
        if current == .overview {
            surface.title = "Overview"
            surface.hint = "Point and roll in to enter"
            renderMap()
        } else if let workspace = edit?.workspace ?? currentWorkspace {
            surface.title = selectedSavedView(in: current)?.name ?? workspace.name
            surface.hint = edit == nil ? "Drag across windows to focus" : "Arranging · \(editSelection.count) selected"
            render(workspace)
            if edit != nil { surface.highlighted = editSelection }
        }
        renderCanvasActions()
    }

    private func renderCanvasActions() {
        for view in canvasActions.arrangedSubviews { canvasActions.removeArrangedSubview(view); view.removeFromSuperview() }
        func button(_ title: String, _ action: Selector, enabled: Bool = true) {
            let control = NSButton(title: title, target: self, action: action)
            control.isEnabled = enabled
            canvasActions.addArrangedSubview(control)
        }
        if let edit {
            let group = editSelection.count == 1 && editSelection.first.map { groupMembers[$0] != nil } == true
            button("Group", #selector(groupSelection), enabled: editSelection.count >= 2)
            button("Ungroup", #selector(ungroupSelection), enabled: group)
            button("Rename", #selector(renameSelection), enabled: group)
            button("Remove from Workspace", #selector(removeSelection), enabled: !editSelection.isEmpty)
            button("Add Windows…", #selector(addWindows))
            button("Undo", #selector(undoArrange), enabled: edit.canUndo)
            button("Cancel", #selector(cancelArrange))
            button("Done", #selector(doneArrange))
        } else if current == .overview {
            button("New Workspace", #selector(newWorkspace), enabled: !storageProblem)
        } else if case .canvas = current {
            button("Arrange", #selector(beginArrange), enabled: !storageProblem)
        }
    }

    @objc private func beginArrange() {
        guard let workspace = currentWorkspace else { return }
        edit = CanvasArrangement(workspace)
        editSelection = []
        render()
    }

    @objc private func cancelArrange() {
        edit = nil
        editSelection = []
        render()
    }

    @objc private func doneArrange() {
        guard let edit, let index = library.workspaces.firstIndex(where: { $0.id == edit.workspace.id }) else { return }
        var updated = library
        updated.workspaces[index] = edit.workspace
        if persist(updated) { cancelArrange() }
    }

    @objc private func undoArrange() {
        edit?.undo()
        editSelection = []
        render()
    }

    @objc private func groupSelection() {
        guard let label = editGroupName(current: "Group \(groupMembers.count + 1)"),
              let id = edit?.group(editSelection, named: label) else { return }
        editSelection = [id]
        render()
    }

    @objc private func ungroupSelection() {
        guard let id = editSelection.first else { return }
        edit?.ungroup(id)
        editSelection = []
        render()
    }

    @objc private func renameSelection() {
        guard let id = editSelection.first, let current = surface.tiles.first(where: { $0.id == id }),
              let name = editGroupName(current: current.title) else { return }
        edit?.rename(id, to: name)
        render()
    }

    @objc private func removeSelection() {
        edit?.remove(editSelection)
        editSelection = []
        render()
    }

    private func editGroupName(current: String) -> String? {
        let alert = NSAlert()
        alert.messageText = "Group Name"
        let field = NSTextField(string: current)
        field.frame.size.width = 260
        alert.accessoryView = field
        alert.window.initialFirstResponder = field
        alert.addButton(withTitle: "Done")
        alert.addButton(withTitle: "Cancel")
        guard alert.runModal() == .alertFirstButtonReturn else { return nil }
        let name = field.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        return name.isEmpty ? nil : name
    }

    private func dragArrangement(_ tile: CanvasTile, from start: CGPoint, to end: CGPoint) {
        let member = sweep.first { $0.id == tile.id }
        let dx = (end.x - start.x) / canvasScale, dy = (end.y - start.y) / canvasScale
        if tile.frame.maxX - start.x <= 13, tile.frame.maxY - start.y <= 13 {
            edit?.resize(tile.id, to: CGSize(width: tile.frame.width / canvasScale + dx, height: tile.frame.height / canvasScale + dy))
        } else if let group = surface.group(at: end), !groupMembers[group.id, default: []].contains(tile.id), tile.kind == .window {
            edit?.moveWindow(tile.id, into: group.id)
        } else if (member?.groups.count ?? 0) > 1, surface.group(at: end) == nil, tile.kind == .window {
            edit?.moveWindow(tile.id, into: nil)
        } else {
            edit?.move(tile.id, by: CGVector(dx: dx, dy: dy))
        }
        editSelection = [tile.id]
        render()
    }

    private func escapeCanvas() {
        if edit != nil { cancelArrange() }
        else { stepOut() }
    }

    private func renderMap() {
        let entries = [(desktopTile, "Desktop")] + library.workspaces.map { ($0.id, $0.name) }
        let width = max(120, (surface.bounds.width - 76) / 3)
        let height = min(225, surface.bounds.height / 3)
        surface.tiles = entries.enumerated().map { index, entry in
            CanvasTile(id: entry.0, title: entry.1,
                       frame: CGRect(x: 20 + CGFloat(index % 3) * (width + 18), y: 82 + CGFloat(index / 3) * (height + 16),
                                     width: width, height: height), kind: .workspace, icon: nil)
        }
    }

    private func render(_ workspace: Workspace) {
        let presented: [CanvasItem]
        if let saved = selectedSavedView(in: current) {
            presented = saved.placements.map { .window(id: $0.windowID, frame: $0.frame) }
        } else if let ids = focusedMembers(in: current) {
            presented = CanvasGeometry.framing(Set(ids), in: workspace.items)
        } else {
            presented = workspace.items
        }
        let content = CGRect(x: 22, y: 82, width: max(1, surface.bounds.width - 44), height: max(1, surface.bounds.height - 106))
        let bounds = CanvasGeometry.enclosingFrame(presented.map(\.frame))
        let fit = CanvasGeometry.fitted(bounds, within: content, maximumScale: focusedMembers(in: current) == nil ? 0.72 : 1)
        labels = [:]
        groupMembers = [:]
        guard !fit.isNull else { surface.tiles = []; sweep = []; return }
        canvasScale = fit.width / bounds.width
        let outer = CanvasItem.group(id: workspace.id, name: workspace.name, frame: fit, items: presented)
        sweep = CanvasGeometry.members(in: [outer])
        labels = CanvasGeometry.coveredLabels(for: sweep, within: content)
        let names = Dictionary(workspace.windows.map { ($0.id, $0) }, uniquingKeysWith: { value, _ in value })
        let windows: [CanvasTile] = sweep.compactMap { member in
            guard let entry = names[member.id] else { return nil }
            let appURL = NSWorkspace.shared.urlForApplication(withBundleIdentifier: entry.source.bundleIdentifier)
            let icon = appURL.map { NSWorkspace.shared.icon(forFile: $0.path) }
            let suffix = entry.visibility.map { " · \($0.label)" } ?? ""
            return CanvasTile(id: member.id, title: entry.label + suffix, frame: member.frame, kind: .window, icon: icon)
        }
        let covered = windows.compactMap { window -> CanvasTile? in
            guard let frame = labels[window.id] else { return nil }
            return CanvasTile(id: window.id, title: window.title, frame: frame, kind: .coveredLabel, icon: nil)
        }
        surface.tiles = covered + windows + groupTiles(for: presented)
    }

    private func groupTiles(for items: [CanvasItem]) -> [CanvasTile] {
        items.flatMap { item -> [CanvasTile] in
            guard case .group(let id, let name, _, let children) = item else { return [] }
            groupMembers[id] = item.windowIDs
            let bounds = CanvasGeometry.enclosingFrame(sweep.filter { $0.groups.contains(id) }.map(\.frame))
            return [CanvasTile(id: id, title: name, frame: bounds.insetBy(dx: -5, dy: -5), kind: .group, icon: nil)]
                + groupTiles(for: children)
        }
    }

    private func selectedSavedView(in view: DesktopView) -> SavedView? {
        guard case .saved(let workspaceID, let savedID) = view else { return nil }
        return library.workspaces.first(where: { $0.id == workspaceID })?.savedViews.first { $0.id == savedID }
    }

    private func focusedMembers(in view: DesktopView) -> [UUID]? {
        if case .focus(_, let ids, _) = view { return ids }
        return selectedSavedView(in: view)?.placements.map(\.windowID)
    }

    private func beginInput() {
        panel.permitsKeyboardFocus = true
        panel.makeKey()
        panel.makeFirstResponder(surface)
        reassertOrPause()
    }

    private func hover(_ point: CGPoint?) {
        guard current == .overview else { return }
        let hovered = point.flatMap { surface.tile(at: $0)?.id }
        surface.hovered = hovered ?? lastWorkspace ?? desktopTile
        surface.hint = hovered == nil ? "Roll in returns here" : "Roll in to enter"
    }

    private func click(_ point: CGPoint) {
        guard pendingFocus == nil else { return }
        if edit != nil {
            if let tile = surface.tile(at: point) {
                if !editSelection.insert(tile.id).inserted { editSelection.remove(tile.id) }
            } else {
                editSelection = []
            }
            render()
            return
        }
        guard let tile = surface.tile(at: point) else { return }
        if current == .overview { show(tile.id == desktopTile ? .desktop : .canvas(tile.id)) }
        else if let id = current.workspaceID {
            if let members = groupMembers[tile.id] { openFraming(id, members: members) }
            else { openFraming(id, members: [tile.id]) }
        }
    }

    private func frame(_ rectangle: CGRect, commit: Bool) {
        let unavailable = Set(currentWorkspace?.windows.filter { $0.visibility == .fullscreen || $0.visibility == .offSpace }.map(\.id) ?? [])
        let ids = CanvasGeometry.sweep(rectangle, members: sweep, labels: labels).filter { !unavailable.contains($0) }
        if !commit {
            surface.highlighted = Set(ids)
            surface.hint = ids.isEmpty ? "No windows in this frame" : "Release to focus \(ids.count) \(ids.count == 1 ? "window" : "windows")"
        } else if let id = current.workspaceID, !ids.isEmpty {
            trace.info("sweep commit \(ids.count, privacy: .public) members")
            openFraming(id, members: ids)
        } else {
            surface.hint = "Drag across windows to focus"
        }
    }

    private func openFraming(_ workspace: UUID, members: [UUID]) {
        let matches = library.workspaces.first(where: { $0.id == workspace })?.savedMatches(selection: Set(members)) ?? []
        if matches.count == 1, let match = matches.first { show(.saved(workspace, match.id)) }
        else { show(.focus(workspace, members, single: members.count == 1)) }
    }

    private func scroll(_ event: NSEvent, at point: CGPoint) {
        let phase: WheelNavigation.Phase = event.momentumPhase.contains(.ended) ? .momentumEnded
            : event.momentumPhase.isEmpty ? .direct : .momentum
        let now = ProcessInfo.processInfo.systemUptime
        let delta = controls.invertsWheel ? -event.scrollingDeltaY : event.scrollingDeltaY
        guard let step = wheel.scroll(Double(delta), units: event.hasPreciseScrollingDeltas ? .points : .lines,
                                      phase: phase, at: now) else { return }
        if step == .up { stepOut(); return }
        stepIn(at: point, wheelDriven: true)
    }

    private func stepIn(at point: CGPoint, wheelDriven: Bool) {
        func commit(_ view: DesktopView) {
            if wheelDriven { scheduleWheelFocus(view) }
            else { show(view) }
        }
        switch current {
        case .desktop: show(.overview)
        case .overview:
            let target = surface.tile(at: point)?.id ?? lastWorkspace ?? desktopTile
            show(target == desktopTile ? .desktop : .canvas(target))
        case .canvas(let id):
            let group = surface.group(at: point).flatMap { groupMembers[$0.id] }
            let firstGroup = surface.tiles.first(where: { $0.kind == .group }).flatMap { groupMembers[$0.id] }
            let members = group ?? lastFraming[id] ?? firstGroup ?? []
            if !members.isEmpty { commit(.focus(id, members, single: members.count == 1)) }
        case .focus(let id, let members, false):
            if let selected = surface.tile(at: point)?.id ?? members.first { commit(.focus(id, [selected], single: true)) }
        case .focus(_, _, true): break
        case .saved(let id, _):
            if let member = surface.tile(at: point)?.id ?? focusedMembers(in: current)?.first {
                commit(.focus(id, [member], single: true))
            }
        }
    }

    private func scheduleWheelFocus(_ view: DesktopView) {
        pendingFocus = view
        handoff?.cancel()
        surface.hint = "Finishing Scroll"
        handoff = Task { [weak self] in
            while !Task.isCancelled, let self, let pending = self.pendingFocus {
                switch self.wheel.handoff(at: ProcessInfo.processInfo.systemUptime) {
                case .ready: self.show(pending); return
                case .showPreview: self.surface.hint = "Select a window to focus it"; self.pendingFocus = nil; return
                case .waitingForQuiet: try? await Task.sleep(for: .milliseconds(25))
                }
            }
        }
    }

    private func beginFocus(_ view: DesktopView) {
        guard let id = view.workspaceID, let ids = focusedMembers(in: view), let coordinates,
              let workspace = library.workspaces.first(where: { $0.id == id }) else { return }
        let token = generation
        let canvas = sweep
        let saved = selectedSavedView(in: view)
        loadingFocus = true
        placement = Task { [weak self] in
            let available = await Task.detached { WindowAccessibility.snapshot(on: coordinates.nativeFrame) }.value
            guard let self, !Task.isCancelled, self.generation == token else { return }
            self.existingWindows = Set(available.map(\.identity))
            self.nativeWindows = Self.link(workspace, to: available)
            let candidates = ids.compactMap { id -> WindowPlacement? in
                guard let window = self.nativeWindows[id], let tile = canvas.first(where: { $0.id == id }),
                      saved != nil || tile.groups.count == 1 else { return nil }
                let size = window.frame.size
                let safe = coordinates.nativeSafeFrame
                if let origin = saved?.placements.first(where: { $0.windowID == id })?.frame.origin {
                    return WindowPlacement(windowID: id, frame: CGRect(x: safe.minX + origin.x, y: safe.minY + origin.y,
                                                                       width: size.width, height: size.height))
                }
                return WindowPlacement(windowID: id, frame: CGRect(x: safe.minX + tile.frame.midX - size.width / 2,
                                                                   y: safe.minY + tile.frame.midY - size.height / 2,
                                                                   width: size.width, height: size.height))
            }
            let safe = coordinates.nativeSafeFrame
            let reserved = CGRect(x: safe.minX, y: safe.minY + 70, width: safe.width,
                                  height: max(0, safe.height - 70 - self.controls.reservedHeight))
            let primaryFits = candidates.first.map { $0.frame.height <= reserved.height && $0.frame.width <= reserved.width } ?? true
            self.yieldsControls = !primaryFits
            self.updateControls()
            let layout = FocusLayout.place(candidates, in: primaryFits ? reserved : safe)
            let live = await self.focus.apply(layout.live, windows: self.nativeWindows)
            guard !Task.isCancelled, self.generation == token else { return }
            self.trace.info("placed \(live.count, privacy: .public) of \(ids.count, privacy: .public) selected windows")
            let original = self.visibleWindowTiles()
            let destinations = Dictionary(uniqueKeysWithValues: layout.live.filter { live.contains($0.windowID) }.map {
                ($0.windowID, $0.frame.offsetBy(dx: -safe.minX, dy: -safe.minY))
            })
            if !destinations.isEmpty {
                self.surface.transition(from: original, to: destinations, duration: 0.15)
                if !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion { try? await Task.sleep(for: .milliseconds(145)) }
                guard !Task.isCancelled, self.generation == token else { return }
                self.surface.tiles = self.surface.tiles.map { tile in
                    guard let frame = destinations[tile.id], tile.kind == .window else { return tile }
                    var located = tile
                    located.frame = frame
                    return located
                }
            }
            if let window = self.focus.members.first {
                self.trace.info("handoff requesting keyboard focus")
                let activated = await self.focus.activate(window)
                guard !Task.isCancelled, self.generation == token else { return }
                let ordered = await self.focus.reassert(on: self.panel, display: coordinates.nativeFrame, keeping: window)
                guard !Task.isCancelled, self.generation == token else { return }
                self.trace.info("handoff activation \(activated, privacy: .public), verified order \(ordered, privacy: .public)")
                if !activated || !ordered {
                    self.pauseFocus()
                    return
                }
            }
            self.loadingFocus = false
            self.surface.hint = live.isEmpty ? "Preview. The selected windows could not be placed here." : "In This View"
            if !live.isEmpty {
                self.focusMonitor = Timer.scheduledTimer(withTimeInterval: 0.18, repeats: true) { [weak self] _ in
                    Task { @MainActor in self?.reassertOrPause() }
                }
            }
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
        guard !loadingFocus, ordering == nil, paused == nil, panel.isVisible, !focus.members.isEmpty, let coordinates,
              !focus.isOrdered(on: panel, display: coordinates.nativeFrame) else { return }
        let token = generation
        let front = NSWorkspace.shared.frontmostApplication
        let selected = focus.members.first { $0.identity.process == front?.processIdentifier }
        ordering = Task { [weak self] in
            guard let self else { return }
            defer { if self.generation == token { self.ordering = nil } }
            if let front, front.activationPolicy == .regular {
                let focused = await Task.detached {
                    WindowAccessibility.focusedStandardWindow(in: front, on: coordinates.nativeFrame)
                }.value
                guard !Task.isCancelled, self.generation == token else { return }
                if let focused, self.existingWindows.contains(focused),
                   !self.focus.members.contains(where: { $0.identity == focused }) {
                    self.trace.info("pre-existing nonmember took keyboard focus")
                    self.pauseFocus()
                    return
                }
            }
            let ordered = await self.focus.reassert(on: self.panel, display: coordinates.nativeFrame, keeping: selected)
            guard !Task.isCancelled, self.generation == token else { return }
            if !ordered { self.pauseFocus() }
        }
    }

    private func pauseFocus() {
        trace.info("pause \(self.current.diagnosticName, privacy: .public)")
        paused = current
        loadingFocus = false
        focusMonitor?.invalidate()
        focusMonitor = nil
        panel.orderOut(nil)
        rebuildMenu()
    }

    @objc private func foregroundChanged() {
        guard panel.isVisible, !focus.members.isEmpty else { return }
        reassertOrPause()
    }

    @objc private func displaysChanged() {
        guard let previous = coordinates else { updateScreen(); updateControls(); return }
        let displays = NSScreen.screens.compactMap(DisplayCoordinates.init(screen:))
        guard let surviving = displays.first(where: { $0.id == previous.id }),
              surviving.appKitFrame == previous.appKitFrame, surviving.nativeFrame == previous.nativeFrame else {
            trace.info("active display geometry changed")
            desktop()
            updateScreen()
            updateControls()
            return
        }
        guard surviving != previous else { return }
        coordinates = surviving
        panel.setFrame(surviving.appKitSafeFrame, display: true)
        if current != .desktop { render() }
        updateControls()
    }
}

@main
enum Main {
    @MainActor static func main() {
        let app = NSApplication.shared
        _ = app.setActivationPolicy(.accessory)
        let delegate = RichDesktop()
        app.delegate = delegate
        withExtendedLifetime(delegate) { app.run() }
    }
}
