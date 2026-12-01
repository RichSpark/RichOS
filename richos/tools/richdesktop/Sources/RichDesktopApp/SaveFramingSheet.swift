import AppKit
import RichDesktopCore
import SwiftUI

@MainActor
enum SaveFramingSheet {
    struct Choice {
        let name: String
        let placements: [RichDesktopCore.WindowPlacement]
        let shelf: [UUID: Set<Int>]
    }

    static func choose(workspace: Workspace, selected: [RichDesktopCore.WindowPlacement]?, all: [RichDesktopCore.WindowPlacement], existing: SavedView?,
                       snapshots: [UUID: WindowSource], safe: CGRect) -> Choice? {
        let modal = DesktopModal<Choice>()
        let title = existing == nil ? "Save This View" : "Update Saved View"
        return modal.run(title: title, safe: safe) {
            FramingContent(workspace: workspace, selected: selected, all: all, existing: existing,
                           snapshots: snapshots, maxHeight: safe.height - 32,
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

    let workspace: Workspace
    let selected: [RichDesktopCore.WindowPlacement]?
    let all: [RichDesktopCore.WindowPlacement]
    let existing: SavedView?
    let snapshots: [UUID: WindowSource]
    let maxHeight: CGFloat
    let cancel: () -> Void
    let save: (SaveFramingSheet.Choice) -> Void

    init(workspace: Workspace, selected: [RichDesktopCore.WindowPlacement]?, all: [RichDesktopCore.WindowPlacement], existing: SavedView?,
         snapshots: [UUID: WindowSource], maxHeight: CGFloat, cancel: @escaping () -> Void,
         save: @escaping (SaveFramingSheet.Choice) -> Void) {
        self.workspace = workspace
        self.selected = selected
        self.all = all
        self.existing = existing
        self.snapshots = snapshots
        self.maxHeight = maxHeight
        self.cancel = cancel
        self.save = save
        _name = State(initialValue: existing?.name ?? (selected == nil ? workspace.name + ", everything" : "Framed windows"))
        _checked = State(initialValue: Set((selected ?? all).map(\.windowID)))
    }

    private var positions: [RichDesktopCore.WindowPlacement] { allWindows ? all : selected ?? all }

    var body: some View {
        let palette = DesktopDesign(scheme)
        let members = Dictionary(uniqueKeysWithValues: workspace.windows.map { ($0.id, $0) })
        let placements = positions
        let references = placements.flatMap { placement -> [Reference] in
            guard checked.contains(placement.windowID),
                  let source = snapshots[placement.windowID] ?? placement.source else { return [] }
            return SuiteSources.shelfReferences(source).map { Reference(window: placement.windowID, index: $0.index, url: $0.url) }
        }
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        DesktopSheetColumns(title: existing == nil ? "Save This View" : "Update Saved View",
                            primary: existing == nil ? "Save View" : "Update", verb: "saves",
                            enabled: !trimmed.isEmpty && !checked.isEmpty,
                            height: min(maxHeight, max(408, min(660, 277 + 57 * CGFloat(placements.count + references.count)))),
                            cancel: cancel, submit: {
            let kept = references.filter { !omittedReferences.contains($0.id) }
            let shelf = Dictionary(grouping: kept, by: \.window).mapValues { Set($0.map(\.index)) }
            save(.init(name: trimmed, placements: placements.filter { checked.contains($0.windowID) }, shelf: shelf))
        }) {
            VStack(alignment: .leading, spacing: 10) {
                DesktopSheetName(name: $name, accessibilityName: "Saved View Name")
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
                ScrollView {
                    VStack(alignment: .leading, spacing: 2) {
                        ForEach(placements, id: \.windowID) { placement in
                            if let member = members[placement.windowID] {
                                let on = checked.contains(member.id)
                                let source = snapshots[member.id] ?? placement.source ?? member.source
                                Button {
                                    if on { checked.remove(member.id) } else { checked.insert(member.id) }
                                } label: {
                                    DesktopSheetRow(name: member.label, detail: metadata(source, member: member),
                                        icon: member.applicationIcon, outcome: on ? capability(source) : "Left out", selected: on)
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
        } trailing: {
            VStack(alignment: .leading, spacing: 9) {
                Text("The framing").fontWeight(.semibold)
                DesktopSchematic(items: placements.map {
                    DesktopSchematic.Item(id: $0.windowID, frame: $0.frame, icon: members[$0.windowID]?.applicationIcon,
                                          selected: checked.contains($0.windowID))
                }).frame(height: 164)
                Text("Saved the way it is framed now, in \(workspace.name). On a smaller or wider screen the same windows are fitted to it.")
                    .foregroundStyle(Color(nsColor: palette.soft)).lineSpacing(3)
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
                Button("Save Place") { save(trimmed) }.buttonStyle(DesktopSheetButtonStyle(primary: true))
                    .keyboardShortcut(.defaultAction).disabled(trimmed.isEmpty)
            }
        }
        .padding(22).frame(width: 640)
        .modifier(DesktopPopoverChrome())
    }
}
