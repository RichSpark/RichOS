import AppKit
import RichDesktopCore
import SwiftUI

@MainActor
final class SavedViewsPanel {
    private(set) var window: DesktopPopup?
    private let open: (UUID) -> Void
    private let newWorkspace: () -> Void

    init(open: @escaping (UUID) -> Void, newWorkspace: @escaping () -> Void) {
        self.open = open
        self.newWorkspace = newWorkspace
    }

    func show(_ library: WorkspaceLibrary, matching: Set<UUID>? = nil, active: UUID? = nil,
              anchor: CGRect? = nil, menu: CGRect? = nil, safe: CGRect? = nil) {
        guard let safe = safe ?? NSScreen.main?.visibleFrame else { return }
        close()
        let visible = Set(WindowAccessibility.order().map(\.number))
        var entries = library.destinations.flatMap { workspace in
            workspace.savedViews.filter { matching?.contains($0.id) ?? true }.map { view in
                let members = Dictionary(uniqueKeysWithValues: workspace.windows.map { ($0.id, $0) })
                let live = view.placements.contains { placement in
                    guard let attachment = members[placement.windowID]?.attachment,
                          let owner = NSRunningApplication(processIdentifier: attachment.process),
                          owner.windowLaunchDate == attachment.launched else { return false }
                    return visible.contains(attachment.number)
                }
                let missing = view.placements.filter { placement in
                    guard let source = placement.source ?? members[placement.windowID]?.source else { return false }
                    return source.kind == .document && SourceRestore.resolveFile(source) == nil
                }.count
                let status = missing > 0 ? "\(missing) item\(missing == 1 ? " needs" : "s need") you"
                    : active == view.id ? "On screen now" : live ? "Open" : savedTime(view.savedAt)
                let count = view.placements.count
                return CatalogueEntry(id: view.id, name: view.name, status: status + " · \(count) window\(count == 1 ? "" : "s")",
                                      context: "In " + workspace.name, open: live || active == view.id, attention: missing > 0,
                                      items: view.placements.map {
                    DesktopSchematic.Item(id: $0.windowID, frame: $0.frame, icon: members[$0.windowID]?.applicationIcon)
                }, icon: nil, savedAt: view.savedAt)
            }
        }
        if matching == nil {
            entries += (library.savedPlaces ?? []).map { place in
                CatalogueEntry(id: place.id, name: place.name,
                               status: active == place.id ? "On screen now" : savedTime(place.savedAt),
                               context: "A place to jump back to", open: active == place.id, attention: false,
                               items: [], icon: place.kind == .desktop ? "macwindow" : "square.grid.2x2", savedAt: place.savedAt)
            }
        }
        entries.sort { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
        let wheel = CatalogueSelection()
        let first = entries.firstIndex { $0.id == active } ?? entries.indices.max {
            (entries[$0].savedAt ?? .distantPast) < (entries[$1].savedAt ?? .distantPast)
        } ?? 0
        let create: (() -> Void)? = matching == nil ? { [weak self] in
            self?.close()
            self?.newWorkspace()
        } : nil
        let content = CatalogueContent(entries: entries, height: min(safe.height - 24, 566), wheel: wheel,
                                       close: { [weak self] in self?.close() }, open: { [weak self] id in
            self?.close()
            self?.open(id)
        }, newWorkspace: create, index: first)
        let panel = DesktopPopup(title: "Saved Views", content: content)
        panel.onScroll = { [weak self] event in
            switch wheel.step(event) {
            case .up: self?.close()
            case .down:
                if let id = wheel.target {
                    self?.close()
                    self?.open(id)
                }
            case nil: break
            }
        }
        panel.place(in: safe, above: anchor, below: menu)
        window = panel
        panel.makeKeyAndOrderFront(nil)
    }

    func close() {
        window?.close()
        window = nil
    }

    private func savedTime(_ date: Date?) -> String {
        guard let date else { return "Saved" }
        return "Saved " + DateFormatter.localizedString(from: date, dateStyle: .medium, timeStyle: .short)
    }
}

private struct CatalogueEntry: Identifiable {
    let id: UUID
    let name: String
    let status: String
    let context: String
    let open: Bool
    let attention: Bool
    let items: [DesktopSchematic.Item]
    let icon: String?
    let savedAt: Date?
}

@MainActor
private final class CatalogueSelection {
    var target: UUID?
    private var wheel = WheelNavigation()

    func step(_ event: NSEvent) -> WheelNavigation.Direction? {
        let phase: WheelNavigation.Phase = event.momentumPhase.contains(.ended) ? .momentumEnded
            : event.momentumPhase.isEmpty ? .direct : .momentum
        let delta = DesktopPreferences.enabled(.reverseWheel) ? -event.scrollingDeltaY : event.scrollingDeltaY
        return wheel.scroll(Double(delta), units: event.hasPreciseScrollingDeltas ? .points : .lines,
                            phase: phase, at: event.timestamp)
    }
}

private struct CatalogueContent: View {
    @Environment(\.colorScheme) private var scheme
    @State private var query = ""
    @State private var searching = false
    let entries: [CatalogueEntry]
    let height: CGFloat
    let wheel: CatalogueSelection
    let close: () -> Void
    let open: (UUID) -> Void
    let newWorkspace: (() -> Void)?
    @State var index: Int

    private var matches: [CatalogueEntry] {
        let needle = query.trimmingCharacters(in: .whitespacesAndNewlines)
        return needle.isEmpty ? entries : entries.filter { $0.name.localizedCaseInsensitiveContains(needle) }
    }

    var body: some View {
        let palette = DesktopDesign(scheme)
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 6) {
                Text("Saved Views").font(DesktopFonts.swiftTitle(24)).accessibilityAddTraits(.isHeader)
                Spacer()
                DesktopKeycap("↑↓")
                DesktopKeycap("Return")
                Text("opens").foregroundStyle(Color(nsColor: palette.soft))
            }
            HStack(spacing: 10) {
                Image(systemName: "magnifyingglass")
                    .font(.system(size: 16))
                    .foregroundStyle(Color(nsColor: palette.soft))
                    .accessibilityHidden(true)
                CatalogueSearch(query: $query, focused: $searching, palette: palette,
                                move: move, open: openSelected, close: close)
                    .frame(height: 24)
                    .overlay(alignment: .leading) {
                        if query.isEmpty {
                            Text("Type a view’s name…")
                                .font(DesktopFonts.swiftText(18))
                                .foregroundStyle(Color(nsColor: palette.soft))
                                .padding(.leading, 3)
                                .allowsHitTesting(false)
                                .accessibilityHidden(true)
                        }
                    }
            }
            .padding(.horizontal, 12)
            .frame(height: 42)
            .background(Color(nsColor: palette.ground), in: RoundedRectangle(cornerRadius: 10))
            .overlay(RoundedRectangle(cornerRadius: 10)
                .strokeBorder(Color(nsColor: searching ? palette.goldText : palette.control),
                              lineWidth: searching ? 2 : 1))
            if matches.isEmpty {
                Text(query.isEmpty ? "Nothing is saved yet. Drag across a few windows, then press +."
                     : "No saved view is called “" + query + "”.")
                    .foregroundStyle(Color(nsColor: palette.soft))
                    .padding(.horizontal, 6).padding(.vertical, 16)
            } else {
                ScrollViewReader { scroller in
                    ScrollView {
                        VStack(spacing: 5) {
                            ForEach(Array(matches.enumerated()), id: \.element.id) { row, entry in
                                Button { open(entry.id) } label: { item(entry, selected: row == index, palette: palette) }
                                    .buttonStyle(.plain)
                                    .accessibilityAddTraits(row == index ? .isSelected : [])
                                    .onHover { inside in
                                        if inside {
                                            index = row
                                            wheel.target = entry.id
                                        }
                                    }
                                    .id(entry.id)
                            }
                        }
                    }
                    .frame(height: min(height - (newWorkspace == nil ? 105 : 145), CGFloat(matches.count) * 101))
                    .onChange(of: index) { next in
                        if matches.indices.contains(next) { scroller.scrollTo(matches[next].id) }
                    }
                }
                if matches.indices.contains(index) {
                    Text("Roll in to open " + matches[index].name)
                        .foregroundStyle(Color(nsColor: palette.soft))
                        .accessibilityAddTraits(.updatesFrequently)
                }
            }
            if let newWorkspace {
                Button("New Workspace…", action: newWorkspace)
                    .buttonStyle(DesktopSheetButtonStyle())
            }
        }
        .padding(14).frame(width: 600).fixedSize(horizontal: false, vertical: true)
        .modifier(DesktopPopoverChrome())
        .onAppear { wheel.target = matches.indices.contains(index) ? matches[index].id : nil }
        .onChange(of: query) { _ in index = 0; wheel.target = matches.first?.id }
        .onChange(of: index) { id in wheel.target = matches.indices.contains(id) ? matches[id].id : nil }
    }

    private func item(_ entry: CatalogueEntry, selected: Bool, palette: DesktopDesign) -> some View {
        HStack(spacing: 13) {
            if let icon = entry.icon {
                Image(systemName: icon).font(.system(size: 26))
                    .foregroundStyle(Color(nsColor: palette.goldText))
                    .frame(width: 172, height: 82)
                    .background(Color(nsColor: palette.ground), in: RoundedRectangle(cornerRadius: 6))
                    .accessibilityHidden(true)
            } else {
                DesktopSchematic(items: entry.items).frame(width: 172, height: 82)
            }
            VStack(alignment: .leading, spacing: 4) {
                highlightedName(entry.name, palette: palette).fontWeight(.semibold).lineLimit(1)
                HStack(spacing: 6) {
                    Circle().fill(Color(nsColor: entry.attention ? palette.attention : entry.open ? .systemGreen : palette.control))
                        .frame(width: 8, height: 8).accessibilityHidden(true)
                    Text(entry.status).lineLimit(1)
                }
                .foregroundStyle(Color(nsColor: entry.attention ? palette.attention : palette.soft))
                Text(entry.context).foregroundStyle(Color(nsColor: palette.soft)).lineLimit(1)
            }
            Spacer(minLength: 0)
        }
        .padding(6)
        .background(selected ? Color(nsColor: palette.selection) : .clear, in: RoundedRectangle(cornerRadius: 8))
        .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(selected ? Color(nsColor: palette.goldText) : .clear))
        .contentShape(Rectangle())
        .accessibilityElement(children: .combine)
    }

    private func highlightedName(_ name: String, palette: DesktopDesign) -> Text {
        let clean = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !clean.isEmpty, let range = name.range(of: clean, options: .caseInsensitive) else { return Text(name) }
        return Text(String(name[..<range.lowerBound]))
            + Text(String(name[range])).foregroundColor(Color(nsColor: palette.goldText)).underline()
            + Text(String(name[range.upperBound...]))
    }

    private func move(_ direction: Int) {
        index = max(0, min(index + direction, matches.count - 1))
    }

    private func openSelected() {
        if matches.indices.contains(index) { open(matches[index].id) }
    }
}

private struct CatalogueSearch: NSViewRepresentable {
    @Binding var query: String
    @Binding var focused: Bool
    let palette: DesktopDesign
    let move: (Int) -> Void
    let open: () -> Void
    let close: () -> Void

    func makeNSView(context: Context) -> CatalogueSearchField {
        let field = CatalogueSearchField()
        field.setAccessibilityLabel("Find a saved view by name")
        field.setAccessibilitySubrole(.searchField)
        field.setAccessibilityHelp("Type a view’s name…")
        field.delegate = context.coordinator
        field.isBordered = false
        field.isBezeled = false
        field.drawsBackground = false
        field.focusRingType = .none
        field.font = DesktopFonts.text(18)
        field.reportsFocus = { [weak coordinator = context.coordinator] in coordinator?.setFocused($0) }
        return field
    }

    func updateNSView(_ field: CatalogueSearchField, context: Context) {
        context.coordinator.parent = self
        field.textColor = palette.ink
        (field.currentEditor() as? NSTextView)?.insertionPointColor = palette.ink
        if field.stringValue != query { field.stringValue = query }
    }

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    final class Coordinator: NSObject, NSTextFieldDelegate {
        var parent: CatalogueSearch
        init(_ parent: CatalogueSearch) { self.parent = parent }

        func setFocused(_ focused: Bool) {
            if parent.focused != focused { parent.focused = focused }
        }

        func controlTextDidChange(_ notice: Notification) {
            if let field = notice.object as? NSTextField { parent.query = field.stringValue }
        }

        func controlTextDidEndEditing(_ notice: Notification) { setFocused(false) }

        func control(_ control: NSControl, textView: NSTextView, doCommandBy command: Selector) -> Bool {
            switch command {
            case #selector(NSResponder.moveDown(_:)): parent.move(1)
            case #selector(NSResponder.moveUp(_:)): parent.move(-1)
            case #selector(NSResponder.insertNewline(_:)): parent.open()
            case #selector(NSResponder.cancelOperation(_:)): parent.close()
            default: return false
            }
            return true
        }
    }
}

private final class CatalogueSearchField: NSTextField {
    var reportsFocus: ((Bool) -> Void)?

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            self.window?.makeFirstResponder(self)
        }
    }

    override func becomeFirstResponder() -> Bool {
        guard super.becomeFirstResponder() else { return false }
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            self.reportsFocus?(self.currentEditor() != nil)
        }
        return true
    }
}


@MainActor
final class MinimizedWindowsPanel: ObservableObject {
    @Published private(set) var entries: [MinimizedWindow] = []
    @Published private(set) var selected = 0
    @Published private(set) var previews: [UUID: CGImage] = [:]
    @Published private(set) var loading = false
    private var window: DesktopPopup?
    private var task: Task<Void, Never>?
    private var open: ((MinimizedWindow) -> Void)?

    var isShowing: Bool { window?.isVisible == true }

    func show(in safe: CGRect, compactCount: Int, open: @escaping (MinimizedWindow) -> Void) {
        close()
        self.open = open
        loading = true
        let hidden = NSWorkspace.shared.runningApplications.filter { $0.activationPolicy == .regular && $0.isHidden }.count
        let content = MinimizedWindowsContent(model: self, width: min(640, safe.width - 24),
                                              compactCount: compactCount, hiddenCount: hidden)
        let panel = DesktopPopup(title: "Minimized Windows", content: content)
        window = panel
        panel.onCancel = { [weak self] in self?.close() }
        panel.onResignKey = { [weak self] in self?.close() }
        panel.onKey = { [weak self] event in
            guard let self else { return false }
            switch event.keyCode {
            case 123, 126: self.move(-1)
            case 124, 125: self.move(1)
            case 36, 76: self.choose(self.selected)
            case 53: self.close()
            default: return false
            }
            return true
        }
        panel.place(in: safe, above: nil)
        panel.makeKeyAndOrderFront(nil)
        task = Task { [weak self] in
            let windows = await Task.detached { WindowAccessibility.userMinimizedWindows() }.value
            guard let self, !Task.isCancelled else { return }
            self.entries = windows
            self.loading = false
            let previews = await WindowPreviews.minimized(windows)
            if !Task.isCancelled { self.previews = previews }
        }
    }

    func close() {
        task?.cancel()
        task = nil
        let previous = window
        window = nil
        previous?.onResignKey = nil
        previous?.close()
        entries = []
        previews = [:]
        selected = 0
        loading = false
        open = nil
    }

    private func move(_ amount: Int) {
        guard !entries.isEmpty else { return }
        selected = (selected + amount + entries.count) % entries.count
    }

    fileprivate func choose(_ index: Int) {
        guard entries.indices.contains(index), let open else { return }
        let entry = entries[index]
        close()
        open(entry)
    }
}

private struct MinimizedWindowsContent: View {
    @Environment(\.colorScheme) private var scheme
    @ObservedObject var model: MinimizedWindowsPanel
    let width: CGFloat
    let compactCount: Int
    let hiddenCount: Int

    var body: some View {
        let palette = DesktopDesign(scheme)
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text("Minimized Windows").font(DesktopFonts.swiftTitle(24)).accessibilityAddTraits(.isHeader)
                Spacer()
                DesktopKeycap("← →")
                DesktopKeycap("Return")
            }
            if model.loading {
                Text("Finding minimized windows…")
            } else if model.entries.isEmpty {
                Text("No minimized windows.").font(DesktopFonts.swiftText(18, weight: .semibold))
                Text("Windows minimized with ⌘M or their yellow button appear here.")
                    .foregroundStyle(Color(nsColor: palette.soft))
            } else {
                ScrollViewReader { scroller in
                    ScrollView(.horizontal) {
                        HStack(spacing: 8) {
                            ForEach(Array(model.entries.enumerated()), id: \.element.id) { index, window in
                                let selected = index == model.selected
                                Button { model.choose(index) } label: {
                                    VStack(spacing: 5) {
                                        if let preview = model.previews[window.id] {
                                            Image(decorative: preview, scale: 1).resizable().scaledToFit()
                                                .frame(width: 158, height: 92)
                                        } else if let icon = window.application.icon {
                                            Image(nsImage: icon).resizable().scaledToFit()
                                                .frame(width: 52, height: 52).frame(width: 158, height: 92)
                                                .accessibilityHidden(true)
                                        }
                                        Text(window.title).lineLimit(1)
                                        Text(window.application.localizedName ?? "App").lineLimit(1)
                                            .foregroundStyle(Color(nsColor: palette.soft))
                                    }
                                    .frame(width: 174, height: 152)
                                    .background(Color(nsColor: selected ? palette.selection : palette.card),
                                                in: RoundedRectangle(cornerRadius: 9))
                                    .overlay(RoundedRectangle(cornerRadius: 9)
                                        .strokeBorder(Color(nsColor: selected ? palette.goldText : palette.control),
                                                      lineWidth: selected ? 2 : 1))
                                }
                                .buttonStyle(.plain)
                                .accessibilityAddTraits(selected ? .isSelected : [])
                                .id(window.id)
                            }
                        }
                    }
                    .onChange(of: model.selected) { index in
                        if model.entries.indices.contains(index) { scroller.scrollTo(model.entries[index].id) }
                    }
                }
            }
            if compactCount > 0 || hiddenCount > 0 {
                Text([compactCount > 0 ? "Compact windows are on the Desktop." : nil,
                      hiddenCount > 0 ? "Click a hidden app in the Dock to show it." : nil]
                    .compactMap { $0 }.joined(separator: " "))
                .font(DesktopFonts.swiftText(14))
                .foregroundStyle(Color(nsColor: palette.soft))
            }
            Spacer(minLength: 0)
        }
        .padding(14).frame(width: width, height: compactCount > 0 || hiddenCount > 0 ? 252 : 232)
        .modifier(DesktopPopoverChrome())
    }
}
