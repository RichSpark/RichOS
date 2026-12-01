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
        Text(text.uppercased()).font(.system(size: 11, weight: .bold)).tracking(1.2)
            .foregroundStyle(Color(nsColor: palette.goldText))
            .accessibilityLabel(text)
            .accessibilityAddTraits(.isHeader)
    }

    private func item(_ row: MemberRow, _ palette: DesktopDesign) -> some View {
        HStack(spacing: 8) {
            DesktopSheetRow(name: row.name,
                            detail: [row.detail, row.front ? "" : row.state].filter { !$0.isEmpty }.joined(separator: " · "),
                            icon: row.icon, outcome: "", includesCheck: false)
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
