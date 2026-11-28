import AppKit

@MainActor
enum WindowPicker {
    static func choose(from options: [WindowImport], forNewWorkspace: Bool) -> (String, [WindowImport])? {
        let alert = NSAlert()
        alert.messageText = forNewWorkspace ? "New Workspace" : "Add Windows"
        alert.informativeText = options.isEmpty ? "There are no eligible windows on this display." : "Choose the windows to include."
        let name = NSTextField(string: "Workspace")
        name.placeholderString = "Workspace name"
        name.setAccessibilityLabel("Workspace Name")
        let rows = NSStackView()
        rows.orientation = .vertical
        rows.alignment = .leading
        rows.spacing = 6
        let checkboxes = options.map { option in
            let suffix = option.model.visibility.map { " · \($0.label)" } ?? ""
            let check = NSButton(checkboxWithTitle: option.model.label + suffix, target: nil, action: nil)
            check.state = .on
            rows.addArrangedSubview(check)
            return check
        }
        let scroll = NSScrollView()
        scroll.borderType = .bezelBorder
        scroll.hasVerticalScroller = true
        scroll.documentView = rows
        rows.frame = CGRect(origin: .zero, size: CGSize(width: 356, height: max(42, rows.fittingSize.height + 8)))
        scroll.translatesAutoresizingMaskIntoConstraints = false
        scroll.widthAnchor.constraint(equalToConstant: 370).isActive = true
        scroll.heightAnchor.constraint(equalToConstant: min(228, max(44, rows.frame.height))).isActive = true
        let schematic = SchematicView(frames: options.map(\.item.frame))
        schematic.widthAnchor.constraint(equalToConstant: 370).isActive = true
        schematic.heightAnchor.constraint(equalToConstant: 85).isActive = true
        let stack = NSStackView(views: (forNewWorkspace ? [name, schematic] : []) + [scroll])
        stack.orientation = .vertical
        stack.alignment = .width
        stack.spacing = 8
        stack.setFrameSize(stack.fittingSize)
        if !options.isEmpty { alert.accessoryView = stack }
        let create = alert.addButton(withTitle: forNewWorkspace ? "Create Workspace" : "Add Windows")
        create.isEnabled = !options.isEmpty
        alert.addButton(withTitle: "Cancel")
        if forNewWorkspace, !options.isEmpty { alert.window.initialFirstResponder = name }
        if #available(macOS 14, *) { NSApp.activate() }
        else { NSApp.activate(ignoringOtherApps: true) }
        guard alert.runModal() == .alertFirstButtonReturn else { return nil }
        let selected = zip(options, checkboxes).compactMap { $1.state == .on ? $0 : nil }
        let label = name.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !selected.isEmpty, !label.isEmpty else { return nil }
        return (label, selected)
    }
}
