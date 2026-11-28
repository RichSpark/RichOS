import AppKit
import RichDesktopCore

@MainActor
final class SavedViewsPanel: NSWindowController, NSTableViewDataSource, NSTableViewDelegate, NSSearchFieldDelegate {
    private struct Entry {
        let workspace: String
        let view: SavedView
    }

    private let search = NSSearchField()
    private let table = NSTableView()
    private let openButton = NSButton(title: "Open View", target: nil, action: nil)
    private var entries: [Entry] = []
    private var filtered: [Entry] = []
    private let open: (UUID, Bool) -> Void
    private var reopensSources = true

    init(open: @escaping (UUID, Bool) -> Void) {
        self.open = open
        let panel = NSPanel(contentRect: CGRect(x: 0, y: 0, width: 440, height: 405), styleMask: [.titled, .closable],
                            backing: .buffered, defer: false)
        panel.title = "Saved Views"
        panel.isFloatingPanel = true
        panel.isReleasedWhenClosed = false
        super.init(window: panel)
        search.placeholderString = "Find a saved view"
        search.delegate = self
        search.target = self
        search.action = #selector(openSelection)
        search.sendsSearchStringImmediately = true
        search.setAccessibilityLabel("Filter Saved Views")
        let column = NSTableColumn(identifier: NSUserInterfaceItemIdentifier("view"))
        column.resizingMask = .autoresizingMask
        table.addTableColumn(column)
        table.headerView = nil
        table.rowHeight = 52
        table.intercellSpacing = .zero
        table.delegate = self
        table.dataSource = self
        table.target = self
        table.doubleAction = #selector(openSelection)
        table.setAccessibilityLabel("Saved Views")
        let scroll = NSScrollView()
        scroll.hasVerticalScroller = true
        scroll.documentView = table
        openButton.target = self
        openButton.action = #selector(openSelection)
        openButton.keyEquivalent = "\r"
        let stack = NSStackView(views: [search, scroll, openButton])
        stack.orientation = .vertical
        stack.alignment = .width
        stack.spacing = 12
        stack.translatesAutoresizingMaskIntoConstraints = false
        guard let body = panel.contentView else { return }
        body.addSubview(stack)
        NSLayoutConstraint.activate([
            stack.leadingAnchor.constraint(equalTo: body.leadingAnchor, constant: 16),
            stack.trailingAnchor.constraint(equalTo: body.trailingAnchor, constant: -16),
            stack.topAnchor.constraint(equalTo: body.topAnchor, constant: 16),
            stack.bottomAnchor.constraint(equalTo: body.bottomAnchor, constant: -16),
        ])
    }

    required init?(coder: NSCoder) { nil }

    func show(_ library: WorkspaceLibrary, matching: Set<UUID>? = nil) {
        reopensSources = matching == nil
        entries = library.workspaces.flatMap { workspace in
            workspace.savedViews.filter { matching?.contains($0.id) ?? true }
                .map { Entry(workspace: workspace.name, view: $0) }
        }.sorted { $0.view.name.localizedStandardCompare($1.view.name) == .orderedAscending }
        search.stringValue = ""
        updateFilter()
        if window?.isVisible != true { window?.center() }
        if #available(macOS 14, *) { NSApp.activate() }
        else { NSApp.activate(ignoringOtherApps: true) }
        showWindow(nil)
        window?.makeKeyAndOrderFront(nil)
        window?.makeFirstResponder(search)
    }

    private func updateFilter() {
        let text = search.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        filtered = text.isEmpty ? entries : entries.filter {
            $0.view.name.localizedCaseInsensitiveContains(text) || $0.workspace.localizedCaseInsensitiveContains(text)
        }
        table.reloadData()
        if !filtered.isEmpty { table.selectRowIndexes(IndexSet(integer: 0), byExtendingSelection: false) }
        openButton.isEnabled = !filtered.isEmpty
    }

    func numberOfRows(in tableView: NSTableView) -> Int { filtered.count }

    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        guard filtered.indices.contains(row) else { return nil }
        let entry = filtered[row]
        let name = NSTextField(labelWithString: entry.view.name)
        name.font = NSFont.systemFont(ofSize: 15, weight: .semibold)
        let detail = NSTextField(labelWithString: "\(entry.workspace) · \(entry.view.placements.count) windows")
        detail.textColor = .secondaryLabelColor
        let text = NSStackView(views: [name, detail])
        text.orientation = .vertical
        text.alignment = .leading
        text.spacing = 2
        let thumbnail = SchematicView(frames: entry.view.placements.map(\.frame))
        thumbnail.widthAnchor.constraint(equalToConstant: 68).isActive = true
        thumbnail.heightAnchor.constraint(equalToConstant: 44).isActive = true
        let cell = NSStackView(views: [thumbnail, text])
        cell.spacing = 12
        return cell
    }

    func controlTextDidChange(_ notification: Notification) { updateFilter() }

    func control(_ control: NSControl, textView: NSTextView, doCommandBy commandSelector: Selector) -> Bool {
        guard commandSelector == #selector(NSResponder.moveDown(_:)), !filtered.isEmpty else { return false }
        window?.makeFirstResponder(table)
        return true
    }

    @objc private func openSelection() {
        let row = table.selectedRow
        guard filtered.indices.contains(row) else { return }
        close()
        open(filtered[row].view.id, reopensSources)
    }
}

final class SchematicView: NSView {
    override var isFlipped: Bool { true }
    var frames: [CGRect] { didSet { needsDisplay = true } }

    init(frames: [CGRect]) {
        self.frames = frames
        super.init(frame: .zero)
        setAccessibilityElement(false)
    }

    required init?(coder: NSCoder) { nil }

    override func draw(_ dirtyRect: NSRect) {
        NSColor.controlBackgroundColor.setFill()
        NSBezierPath(roundedRect: bounds, xRadius: 6, yRadius: 6).fill()
        paintSchematic(frames, in: bounds.insetBy(dx: 6, dy: 5))
    }
}
