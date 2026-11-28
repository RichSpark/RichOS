import AppKit
import RichDesktopCore

@MainActor
enum SaveFramingSheet {
    struct Choice {
        let name: String
        let allWindows: Bool
        let includeShelf: Bool
    }

    private final class Scope: NSPopUpButton {
        var onChange: ((Bool) -> Void)?

        @objc func changed() { onChange?(numberOfItems == 1 || indexOfSelectedItem == 1) }
    }

    static func choose(workspace: Workspace, selected: [WindowPlacement]?, all: [WindowPlacement], existing: SavedView?) -> Choice? {
        let alert = NSAlert()
        alert.messageText = existing == nil ? "Save This View" : "Update Saved View"
        let name = NSTextField(string: existing?.name ?? workspace.name)
        name.setAccessibilityLabel("Saved View Name")
        name.widthAnchor.constraint(greaterThanOrEqualToConstant: 320).isActive = true
        let scope = Scope()
        if selected != nil { scope.addItem(withTitle: "Selected Windows") }
        scope.addItem(withTitle: "All Workspace Windows")
        scope.setAccessibilityLabel("Windows to Save")
        scope.target = scope
        scope.action = #selector(Scope.changed)
        let preview = SchematicView(frames: [])
        preview.widthAnchor.constraint(equalToConstant: 180).isActive = true
        preview.heightAnchor.constraint(equalToConstant: 98).isActive = true
        let rows = NSStackView()
        rows.orientation = .vertical
        rows.alignment = .leading
        let shelf = NSButton(checkboxWithTitle: "Include RichFiles File Shelf", target: nil, action: nil)
        let hasRichFiles = workspace.windows.contains { $0.source.bundleIdentifier == "app.richos.richfiles" }
        scope.onChange = { [weak alert] allWindows in
            let placements = allWindows ? all : selected ?? all
            preview.frames = placements.map(\.frame)
            let IDs = Set(placements.map(\.windowID))
            let members = workspace.windows.filter { IDs.contains($0.id) }
            shelf.isEnabled = members.contains { $0.source.bundleIdentifier == "app.richos.richfiles" }
            for row in rows.arrangedSubviews { rows.removeArrangedSubview(row); row.removeFromSuperview() }
            for member in members.prefix(8) {
                let statement: String
                switch member.source.kind {
                case .richFiles, .richOS: statement = "Reopens"
                case .document, .web: statement = "Opens Source"
                case .application: statement = "Needs You"
                }
                rows.addArrangedSubview(NSTextField(labelWithString: "\(member.label) · \(statement)"))
            }
            if let alert, let accessory = alert.accessoryView {
                accessory.setFrameSize(accessory.fittingSize)
                alert.layout()
            }
        }
        scope.changed()
        let stack = NSStackView(views: [name, scope, preview] + (hasRichFiles ? [shelf, rows] : [rows]))
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 6
        stack.setFrameSize(stack.fittingSize)
        alert.accessoryView = stack
        alert.addButton(withTitle: existing == nil ? "Save View" : "Update")
        alert.addButton(withTitle: "Cancel")
        alert.window.initialFirstResponder = name
        if #available(macOS 14, *) { NSApp.activate() }
        else { NSApp.activate(ignoringOtherApps: true) }
        alert.window.makeKeyAndOrderFront(nil)
        guard alert.runModal() == .alertFirstButtonReturn else { return nil }
        let title = name.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        return title.isEmpty ? nil : Choice(name: title, allWindows: selected == nil || scope.indexOfSelectedItem == 1,
                                           includeShelf: shelf.isEnabled && shelf.state == .on)
    }
}
