import AppKit
import SwiftUI

struct MemberRow: Identifiable {
    let id: UUID
    let name: String
    let detail: String
    let icon: NSImage?
    let state: String
    let actions: [String]
    var attention = false
    var front = false
}

struct MembersPanel: View {
    @Environment(\.colorScheme) private var scheme
    let members: [MemberRow]
    let references: [MemberRow]
    let linked: Set<UUID>
    let canOmit: Bool
    let height: CGFloat
    let perform: (UUID, String) -> Void

    var body: some View {
        let palette = DesktopDesign(scheme)
        ScrollView {
            VStack(alignment: .leading, spacing: 5) {
                heading("In this view", palette)
                ForEach(members) { row in item(row, palette) }
                if !references.isEmpty {
                    Rectangle().fill(Color(nsColor: palette.line)).frame(height: 1).padding(.vertical, 4)
                    heading("Open here, not in this view", palette)
                    ForEach(references) { row in item(row, palette) }
                }
            }
            .padding(12)
        }
        .frame(width: 612, height: min(height, 38 + CGFloat(members.count + references.count) * 59 + (references.isEmpty ? 0 : 28)))
        .modifier(DesktopPopoverChrome())
    }

    private func heading(_ text: String, _ palette: DesktopDesign) -> some View {
        Text(text.uppercased()).font(.system(size: 14, weight: .bold)).tracking(1.2)
            .foregroundStyle(Color(nsColor: palette.goldText))
            .accessibilityLabel(text)
            .accessibilityAddTraits(.isHeader)
    }

    private func item(_ row: MemberRow, _ palette: DesktopDesign) -> some View {
        HStack(spacing: 8) {
            DesktopSheetRow(name: row.name,
                            detail: [row.detail, row.front ? "" : row.state].filter { !$0.isEmpty }.joined(separator: " · "),
                            icon: row.icon, outcome: "", includesCheck: false)
            if members.contains(where: { $0.id == row.id }), canOmit || linked.contains(row.id) {
                Menu {
                    if linked.contains(row.id) {
                        Button("Undock…") { perform(row.id, "Undock…") }
                    }
                    if canOmit {
                        Button("Leave Out of This View") { perform(row.id, "Leave Out of This View") }
                    }
                    Divider()
                    Text("The window stays open in its app.")
                } label: {
                    Image(systemName: "ellipsis.circle")
                }
                .fixedSize()
                .accessibilityLabel("Window actions for " + row.name)
            }
            if row.front {
                Label("In front", systemImage: "circle.fill").foregroundStyle(Color(nsColor: palette.soft))
            }
            ForEach(Array(row.actions.enumerated()), id: \.offset) { index, action in
                Button(action) { perform(row.id, action) }
                    .buttonStyle(DesktopSheetButtonStyle(primary: index == 0 && (row.attention || row.state != "Showing")))
                    .accessibilityLabel(action + " · " + row.name)
            }
        }
    }
}

struct RetainedMemberPanel: View {
    @Environment(\.colorScheme) private var scheme
    let row: MemberRow
    let perform: (String) -> Void

    var body: some View {
        let palette = DesktopDesign(scheme)
        VStack(spacing: 8) {
            if let icon = row.icon {
                Image(nsImage: icon).resizable().frame(width: 44, height: 44).accessibilityHidden(true)
            }
            Text(row.name).font(DesktopFonts.swiftTitle(22)).accessibilityAddTraits(.isHeader)
            Text(row.state).fontWeight(.semibold)
                .foregroundStyle(Color(nsColor: row.attention ? palette.attention : palette.ink))
            Text(row.detail).foregroundStyle(Color(nsColor: palette.soft)).multilineTextAlignment(.center)
            HStack(spacing: 8) {
                ForEach(Array(row.actions.enumerated()), id: \.offset) { index, action in
                    Button(action) { perform(action) }.buttonStyle(DesktopSheetButtonStyle(primary: index == 0))
                }
            }.padding(.top, 6)
        }
        .padding(16).frame(width: 386)
        .fixedSize(horizontal: false, vertical: true)
        .modifier(DesktopPopoverChrome())
    }
}

/// The chooser stays beside the canvas, so even a covered window can be
/// selected by name without covering the miniatures that remain clickable.
@MainActor
final class MemberChoice: ObservableObject {
    @Published var rows: [MemberRow] = []
    @Published var selected = Set<UUID>()
    @Published var hovered: UUID?
    var hover: (UUID?) -> Void = { _ in }
    var change: () -> Void = {}
    var open: () -> Void = {}
    var cancel: () -> Void = {}

    func toggle(_ id: UUID) {
        if !selected.insert(id).inserted { selected.remove(id) }
        change()
    }

    func sidebar() -> NSView { NSHostingView(rootView: ChooseMembers(choice: self)) }
}

private struct ChooseMembers: View {
    @Environment(\.colorScheme) private var scheme
    @ObservedObject var choice: MemberChoice
    @FocusState private var focused: UUID?

    private func option(_ row: MemberRow) -> some View {
        let palette = DesktopDesign(scheme)
        let selected = choice.selected.contains(row.id)
        let active = choice.hovered == row.id || focused == row.id
        let subtitle = [row.detail, row.state].filter { !$0.isEmpty }.joined(separator: " · ")
        return Button { choice.toggle(row.id) } label: {
            HStack(spacing: 9) {
                Image(systemName: selected ? "checkmark.square.fill" : "square")
                if let icon = row.icon { Image(nsImage: icon).resizable().frame(width: 28, height: 28) }
                VStack(alignment: .leading, spacing: 3) {
                    Text(row.name).lineLimit(1).truncationMode(.middle)
                    Text(subtitle).font(DesktopFonts.swiftText(14)).lineLimit(2)
                }
                Spacer(minLength: 0)
            }
            .padding(8).contentShape(Rectangle())
            .overlay {
                if active {
                    RoundedRectangle(cornerRadius: 7).strokeBorder(Color(nsColor: palette.goldText), lineWidth: 2)
                        .allowsHitTesting(false)
                }
            }
        }
        .buttonStyle(.plain).focused($focused, equals: row.id).id(row.id)
        .accessibilityLabel(Text(row.name + ", " + subtitle))
        .accessibilityValue(Text(selected ? "Selected" : "Not selected"))
        .help(row.name + " · " + row.detail)
        .onHover { choice.hover($0 ? row.id : nil) }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Choosing windows").fontWeight(.semibold).accessibilityAddTraits(.isHeader)
            Text("Click to add or remove. Drag across windows to add several.").font(DesktopFonts.swiftText(14))
            ScrollViewReader { reader in
                ScrollView {
                    VStack(spacing: 4) {
                        ForEach(choice.rows) { row in option(row) }
                    }
                }
                .onChange(of: choice.hovered) { id in if let id { reader.scrollTo(id) } }
                .onChange(of: focused) { choice.hover($0) }
            }
            Text("\(choice.selected.count) selected")
            HStack {
                Button("Cancel", action: choice.cancel).keyboardShortcut(.cancelAction)
                Spacer()
                Button("Open Together", action: choice.open).keyboardShortcut(.defaultAction)
                    .disabled(choice.selected.isEmpty)
            }
        }
        .padding(16)
        .modifier(DesktopPopoverChrome())
        .onAppear { focused = choice.rows.first?.id }
    }
}
