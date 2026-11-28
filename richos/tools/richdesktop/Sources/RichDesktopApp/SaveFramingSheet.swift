import AppKit
import RichDesktopCore

@MainActor
enum SaveFramingSheet {
    struct Choice {
        let name: String
        let allWindows: Bool
        let includeShelf: Bool
    }

    static func choose(workspace: Workspace, selected: [UUID]?, existing: SavedView?) -> Choice? {
        let alert = NSAlert()
        alert.messageText = existing == nil ? "Save This View" : "Update Saved View"
        let name = NSTextField(string: existing?.name ?? workspace.name)
        name.setAccessibilityLabel("Saved View Name")
        name.widthAnchor.constraint(greaterThanOrEqualToConstant: 320).isActive = true
        let scope = NSPopUpButton()
        if selected != nil { scope.addItem(withTitle: "Selected Windows") }
        scope.addItem(withTitle: "All Workspace Windows")
        scope.setAccessibilityLabel("Windows to Save")
        let rows = workspace.windows.filter { selected == nil || selected?.contains($0.id) == true }.prefix(8).map { member in
            let statement: String
            switch member.source.kind {
            case .richFiles, .richOS: statement = "Reopens"
            case .document, .web: statement = "Opens Source"
            case .application: statement = "Needs You"
            }
            return NSTextField(labelWithString: "\(member.label) · \(statement)")
        }
        let shelf = NSButton(checkboxWithTitle: "Include RichFiles File Shelf", target: nil, action: nil)
        let hasRichFiles = workspace.windows.contains { $0.source.bundleIdentifier == "app.richos.richfiles" }
        let stack = NSStackView(views: [name, scope] + (hasRichFiles ? [shelf] : []) + rows)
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
                                           includeShelf: hasRichFiles && shelf.state == .on)
    }
}
