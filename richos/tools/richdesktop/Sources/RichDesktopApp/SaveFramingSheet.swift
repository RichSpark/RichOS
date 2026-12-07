import AppKit
import RichDesktopCore
import SwiftUI

@MainActor
enum SaveFramingSheet {
    struct Choice {
        let name: String
        let placements: [RichDesktopCore.WindowPlacement]
        let shelf: [UUID: Set<Int>]
        let layout: SavedLayout?
        let bookmark: Bool
    }

    static func choose(workspace: Workspace, selected: [RichDesktopCore.WindowPlacement]?, all: [RichDesktopCore.WindowPlacement], existing: SavedView?,
                       snapshots: [UUID: WindowSource], safe: CGRect, unavailable: Set<UUID>, selectedLayout: SavedLayout? = nil,
                       wholeLayout: SavedLayout? = nil, allowBookmark: Bool = false) -> Choice? {
        let modal = DesktopModal<Choice>()
        let title = existing == nil ? "Save This View" : "Update Saved View"
        return modal.run(title: title, safe: safe) {
            FramingContent(workspace: workspace, selected: selected, all: all, existing: existing,
                           snapshots: snapshots, unavailable: unavailable, maxHeight: safe.height - 32, selectedLayout: selectedLayout,
                           wholeLayout: wholeLayout, allowBookmark: allowBookmark,
                           cancel: modal.cancel, save: modal.submit)
        }
    }

    static func choosePlace(_ kind: SavedPlace.Kind, safe: CGRect) -> String? {
        let modal = DesktopModal<String>()
        return modal.run(title: "Save This Place", safe: safe) {
            PlaceSaveContent(kind: kind, cancel: modal.cancel, save: modal.submit)
        }
    }
}

private struct FramingContent: View {
    struct Reference: Identifiable {
        let window: UUID
        let index: Int
        let url: URL
        var id: String { window.uuidString + ":" + String(index) }
    }

    @Environment(\.colorScheme) private var scheme
    @State private var name: String
    @State private var checked: Set<UUID>
    @State private var omittedReferences: Set<String> = []
    @State private var allWindows = false
    @State private var bookmark = false
    let selectedLayout: SavedLayout?
    let wholeLayout: SavedLayout?
    let allowBookmark: Bool

    let workspace: Workspace
    let selected: [RichDesktopCore.WindowPlacement]?
    let all: [RichDesktopCore.WindowPlacement]
    let existing: SavedView?
    let snapshots: [UUID: WindowSource]
    let unavailable: Set<UUID>
    let maxHeight: CGFloat
    let cancel: () -> Void
    let save: (SaveFramingSheet.Choice) -> Void

    init(workspace: Workspace, selected: [RichDesktopCore.WindowPlacement]?, all: [RichDesktopCore.WindowPlacement], existing: SavedView?,
         snapshots: [UUID: WindowSource], unavailable: Set<UUID>, maxHeight: CGFloat, selectedLayout: SavedLayout?,
         wholeLayout: SavedLayout?, allowBookmark: Bool, cancel: @escaping () -> Void,
         save: @escaping (SaveFramingSheet.Choice) -> Void) {
        self.workspace = workspace
        self.selected = selected
        self.all = all
        self.existing = existing
        self.snapshots = snapshots
        self.unavailable = unavailable
        self.selectedLayout = selectedLayout
        self.wholeLayout = wholeLayout
        self.allowBookmark = allowBookmark
        self.maxHeight = maxHeight
        self.cancel = cancel
        self.save = save
        _name = State(initialValue: existing?.name ?? (selected == nil ? workspace.name + ", everything" : "Framed windows"))
        _checked = State(initialValue: Set((selected ?? all).map(\.windowID)))
    }

    private var positions: [RichDesktopCore.WindowPlacement] { allWindows ? all : selected ?? all }
    private var picked: [RichDesktopCore.WindowPlacement] { positions.filter { checked.contains($0.windowID) } }
    private var geometry: SavedLayout? { allWindows ? wholeLayout : selectedLayout ?? wholeLayout }
    private var preview: WorkingLayout? {
        geometry.flatMap { WorkingLayout.capture(picked, primary: $0.primary, links: $0.arrangement,
                                                 area: $0.area, scale: $0.scale) }
    }

    private var references: [Reference] {
        positions.flatMap { placement -> [Reference] in
            guard checked.contains(placement.windowID),
                  let source = snapshots[placement.windowID] ?? placement.source else { return [] }
            return SuiteSources.shelfReferences(source).map { Reference(window: placement.windowID, index: $0.index, url: $0.url) }
        }
    }

    private func submit() {
        let name = name.trimmingCharacters(in: .whitespacesAndNewlines)
        let preview = preview
        guard !name.isEmpty, bookmark || (!picked.isEmpty && (geometry == nil || preview != nil)) else { return }
        let kept = references.filter { !omittedReferences.contains($0.id) }
        let shelf = Dictionary(grouping: kept, by: \.window).mapValues { Set($0.map(\.index)) }
        save(.init(name: name, placements: preview?.placements ?? picked, shelf: shelf, layout: preview?.layout,
                   bookmark: bookmark))
    }

    var body: some View {
        let palette = DesktopDesign(scheme)
        let members = Dictionary(uniqueKeysWithValues: workspace.windows.map { ($0.id, $0) })
        let placements = positions
        let references = references
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        let preview = preview
        let pictured = preview?.placements ?? picked
        let noteAllowance: CGFloat = bookmark ? 0 : 48
        let contentHeight = max(408, 277 + 57 * CGFloat(placements.count + references.count))
        DesktopSheetColumns(title: existing == nil ? "Save This View" : "Update Saved View",
                            primary: bookmark ? "Save Place" : existing == nil ? "Save View" : "Update", verb: "saves",
                            enabled: !trimmed.isEmpty && (bookmark || (!picked.isEmpty && (geometry == nil || preview != nil))),
                            height: min(maxHeight, min(660, contentHeight + noteAllowance)),
                            cancel: cancel, submit: submit) {
            VStack(alignment: .leading, spacing: 10) {
                DesktopSheetName(name: $name, accessibilityName: "Saved View Name")
                if allowBookmark {
                    Picker("Save", selection: $bookmark) {
                        Text("Window layout").tag(false)
                        Text("Desktop bookmark").tag(true)
                    }.pickerStyle(.segmented)
                }
                if bookmark {
                    Text("Return to the ordinary Desktop without moving or reopening any windows.")
                    Spacer()
                } else {
                HStack(spacing: 8) {
                    Text("Comes back when you open it").fontWeight(.semibold)
                    Text(checked.count == 1 ? "1 window" : "\(checked.count) windows")
                        .foregroundStyle(Color(nsColor: palette.soft))
                    Spacer(minLength: 4)
                    if let selected, selected.count < all.count {
                        Button(allWindows ? "Use framing" : "Use all") {
                            allWindows.toggle()
                            checked = Set(positions.map(\.windowID))
                        }.buttonStyle(.borderless)
                    }
                }
                if !checked.isDisjoint(with: unavailable) {
                    Text("Some windows aren’t here. Keep them checked to save their places and original references.")
                        .fixedSize(horizontal: false, vertical: true)
                }
                ScrollView {
                    VStack(alignment: .leading, spacing: 2) {
                        ForEach(placements, id: \.windowID) { placement in
                            if let member = members[placement.windowID] {
                                let on = checked.contains(member.id)
                                let missing = unavailable.contains(member.id)
                                let source = snapshots[member.id] ?? placement.source ?? member.source
                                Button {
                                    if on { checked.remove(member.id) } else { checked.insert(member.id) }
                                } label: {
                                    DesktopSheetRow(name: member.label, detail: metadata(source, member: member),
                                        icon: member.applicationIcon, outcome: on ? (missing ? "Keep place" : capability(source)) : "Left out", selected: on)
                                }
                                .buttonStyle(.plain)
                                .accessibilityRepresentation {
                                    Toggle(member.label, isOn: Binding(get: { checked.contains(member.id) }, set: { keep in
                                        if keep { checked.insert(member.id) } else { checked.remove(member.id) }
                                    }))
                                    .toggleStyle(.checkbox)
                                    .accessibilityHint(capability(source))
                                }
                            }
                        }
                        if !references.isEmpty {
                            Text("Original references, from the File Shelf").fontWeight(.semibold).padding(.top, 10)
                        }
                        ForEach(references) { reference in
                            let on = !omittedReferences.contains(reference.id)
                            Button {
                                if on { omittedReferences.insert(reference.id) } else { omittedReferences.remove(reference.id) }
                            } label: {
                                DesktopSheetRow(name: reference.url.lastPathComponent,
                                                detail: "Reference · " + reference.url.deletingLastPathComponent().path,
                                                icon: NSImage(systemSymbolName: "photo", accessibilityDescription: nil),
                                                outcome: on ? "Opens Source" : "Left out", selected: on)
                            }
                            .buttonStyle(.plain).accessibilityAddTraits(on ? .isSelected : [])
                        }
                    }
                }
                }
            }
        } trailing: {
            if bookmark {
                Label("Desktop", systemImage: "macwindow")
            } else {
            VStack(alignment: .leading, spacing: 9) {
                Text("The framing").fontWeight(.semibold)
                DesktopSchematic(items: pictured.map {
                    DesktopSchematic.Item(id: $0.windowID, frame: $0.frame, icon: members[$0.windowID]?.applicationIcon,
                                          selected: checked.contains($0.windowID))
                }).frame(height: 164)
                if let preview {
                    let groups = preview.layout.arrangement.groups
                    Text("Front to back").fontWeight(.semibold)
                    ScrollView {
                        VStack(alignment: .leading, spacing: 5) {
                            ForEach(Array(pictured.enumerated()), id: \.element.windowID) { index, item in
                                let linked = groups.values.first { $0.tree.members.contains(item.windowID) }
                                let detail = linked.map { group in
                                    group.tree.members.compactMap { members[$0]?.label }.joined(separator: " + ")
                                } ?? "Floating"
                                Text("\(index + 1). \(members[item.windowID]?.label ?? "Window")")
                                    .fontWeight(item.windowID == preview.layout.primary ? .bold : .regular)
                                Text(detail).font(DesktopFonts.swiftText(14)).foregroundStyle(Color(nsColor: palette.soft))
                            }
                        }.frame(maxWidth: .infinity, alignment: .leading)
                    }
                }
                Text("Unchecked windows stay open. On a smaller screen RichDesktop fits this view for that visit.")
                    .fixedSize(horizontal: false, vertical: true)
                    .foregroundStyle(Color(nsColor: palette.soft)).lineSpacing(3)
            }
            }
        }
    }

    private func metadata(_ source: WindowSource, member: WorkspaceWindow) -> String {
        if let url = source.url {
            return member.ownerName + " · " + (url.isFileURL ? url.deletingLastPathComponent().path : url.host ?? url.absoluteString)
        }
        return member.ownerAndVisibility
    }

    private func capability(_ source: WindowSource) -> String {
        switch source.kind {
        case .richOS, .richFiles: return source.suiteState == nil ? "Needs You" : "Reopens"
        case .document: return SourceRestore.resolveFile(source) == nil ? "Needs You" : "Opens Source"
        case .web: return source.url == nil ? "Needs You" : "Opens Source"
        case .application: return "Needs You"
        }
    }
}

private struct PlaceSaveContent: View {
    @Environment(\.colorScheme) private var scheme
    @State private var name: String
    let kind: SavedPlace.Kind
    let cancel: () -> Void
    let save: (String) -> Void

    init(kind: SavedPlace.Kind, cancel: @escaping () -> Void, save: @escaping (String) -> Void) {
        self.kind = kind
        self.cancel = cancel
        self.save = save
        _name = State(initialValue: kind.title)
    }

    var body: some View {
        let palette = DesktopDesign(scheme)
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        VStack(alignment: .leading, spacing: 14) {
            Text("Save This Place").font(DesktopFonts.swiftTitle(26)).accessibilityAddTraits(.isHeader)
            DesktopSheetName(name: $name, accessibilityName: "Saved Place Name")
            Label(kind.title, systemImage: kind == .desktop ? "macwindow" : "square.grid.2x2").fontWeight(.semibold)
            Text(kind == .desktop ? "Returns to the regular Desktop." : "Returns to Overview, the map of every workspace.")
                .foregroundStyle(Color(nsColor: palette.soft))
            HStack(spacing: 6) {
                DesktopKeycap("Return")
                Text("saves ·").foregroundStyle(Color(nsColor: palette.soft))
                DesktopKeycap("Esc")
                Text("cancels").foregroundStyle(Color(nsColor: palette.soft))
                Spacer(minLength: 8)
                Button("Cancel", action: cancel).buttonStyle(DesktopSheetButtonStyle()).keyboardShortcut(.cancelAction)
                Button("Save Place") {
                    let name = name.trimmingCharacters(in: .whitespacesAndNewlines)
                    if !name.isEmpty { save(name) }
                }.buttonStyle(DesktopSheetButtonStyle(primary: true))
                    .keyboardShortcut(.defaultAction).disabled(trimmed.isEmpty)
            }
        }
        .padding(22).frame(width: 640)
        .modifier(DesktopPopoverChrome())
    }
}
