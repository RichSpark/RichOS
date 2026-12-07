import AppKit
import RichDesktopCore
import SwiftUI

@MainActor
enum WindowPicker {
    static func choose(from options: [WindowImport], across display: CGRect, in safe: CGRect) -> (String, [WindowImport])? {
        let modal = DesktopModal<(String, [WindowImport])>()
        return modal.run(title: "New Workspace", safe: safe) {
            PickerContent(options: options, display: display,
                          maxHeight: safe.height - 32, close: modal.cancel, create: modal.submit)
        }
    }

    static func additions(_ options: [WindowImport], anchor: CGRect?, safe: CGRect,
                          add: @escaping (WindowImport) -> Void) -> DesktopPopup {
        let content = AddWindowsContent(options: options, add: add)
        let popup = DesktopPopup(title: "Add Windows", content: content)
        popup.place(in: safe, above: nil, below: anchor, alignLeading: true)
        popup.makeKeyAndOrderFront(nil)
        return popup
    }
}

@MainActor
final class DesktopModal<Result> {
    private weak var panel: DesktopPopup?
    private var result: Result?

    func run(title: String, safe: CGRect, revealingX: CGFloat? = nil, content: () -> some View) -> Result? {
        if NSApp.modalWindow != nil { return nil }
        let shade = NSPanel(contentRect: safe, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        let palette = DesktopDesign(NSApp.effectiveAppearance)
        shade.backgroundColor = NSColor.black.withAlphaComponent(palette.light ? 0.30 : 0.62)
        shade.isOpaque = false
        shade.level = .floating
        shade.ignoresMouseEvents = true
        shade.hasShadow = false
        shade.collectionBehavior = [.moveToActiveSpace, .fullScreenNone]
        let window = DesktopPopup(title: title, content: content())
        panel = window
        window.level = .modalPanel
        window.onCancel = { [weak self] in self?.cancel() }
        window.place(in: safe, above: nil)
        if let x = revealingX {
            // Leave the revealed document readable and keep its chooser
            // on the opposite side, including on a secondary display.
            let left = x >= safe.midX ? safe.minX + 8 : safe.maxX - window.frame.width - 8
            window.setFrameOrigin(CGPoint(x: left, y: window.frame.minY))
        } else {
            shade.orderFrontRegardless()
        }
        defer {
            window.orderOut(nil)
            shade.orderOut(nil)
        }
        window.makeKeyAndOrderFront(nil)
        NSApp.runModal(for: window)
        return result
    }

    func cancel() {
        guard NSApp.modalWindow === panel else { return }
        NSApp.stopModal()
    }

    func submit(_ result: Result) {
        self.result = result
        cancel()
    }
}

struct DesktopSheetColumns<Leading: View, Trailing: View>: View {
    @Environment(\.colorScheme) private var scheme
    let title: String
    let primary: String
    let verb: String
    let enabled: Bool
    let height: CGFloat
    let cancel: () -> Void
    let submit: () -> Void
    @ViewBuilder let leading: () -> Leading
    @ViewBuilder let trailing: () -> Trailing

    private var palette: DesktopDesign { DesktopDesign(scheme) }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text(title).font(DesktopFonts.swiftTitle(26)).accessibilityAddTraits(.isHeader)
            HStack(alignment: .top, spacing: 20) {
                leading().frame(width: 514, alignment: .topLeading)
                trailing().frame(width: 320, alignment: .topLeading)
            }
            .frame(maxHeight: .infinity, alignment: .topLeading)
            HStack(spacing: 6) {
                DesktopKeycap("Return")
                Text(verb + " ·").foregroundStyle(Color(nsColor: palette.soft))
                DesktopKeycap("Esc")
                Text("cancels").foregroundStyle(Color(nsColor: palette.soft))
                Spacer()
                Button("Cancel", action: cancel).buttonStyle(DesktopSheetButtonStyle()).keyboardShortcut(.cancelAction)
                Button(primary, action: submit).buttonStyle(DesktopSheetButtonStyle(primary: true))
                    .keyboardShortcut(.defaultAction).disabled(!enabled)
            }
        }
        .padding(.horizontal, 22).padding(.vertical, 18)
        .frame(width: 900, height: height)
        .modifier(DesktopPopoverChrome())
    }
}

struct DesktopSheetButtonStyle: ButtonStyle {
    @Environment(\.colorScheme) private var scheme
    @Environment(\.isEnabled) private var enabled
    var primary = false

    func makeBody(configuration: Configuration) -> some View {
        let palette = DesktopDesign(scheme)
        let shape = RoundedRectangle(cornerRadius: 8)
        configuration.label
            .font(DesktopFonts.swiftText(16, weight: primary ? .semibold : .regular))
            .padding(.horizontal, 14)
            .frame(height: 34)
            .foregroundStyle(Color(nsColor: primary ? palette.onGold : palette.ink))
            .background(Color(nsColor: primary ? palette.gold : palette.raised), in: shape)
            .overlay(shape.strokeBorder(Color(nsColor: primary ? palette.gold : palette.control)))
            .contentShape(shape)
            .opacity(enabled ? (configuration.isPressed ? 0.78 : 1) : 0.43)
    }
}

struct DesktopSheetName: View {
    @Environment(\.colorScheme) private var scheme
    @State private var focused = false
    @Binding var name: String
    let accessibilityName: String

    var body: some View {
        let palette = DesktopDesign(scheme)
        return VStack(alignment: .leading, spacing: 6) {
            Text("Name").fontWeight(.semibold)
            DesktopNameEntry(name: $name, focused: $focused, label: accessibilityName, ink: palette.ink)
                .frame(height: 22)
                .padding(12)
                .background(Color(nsColor: palette.ground), in: RoundedRectangle(cornerRadius: 10))
                .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(
                    Color(nsColor: focused ? palette.goldText : palette.control), lineWidth: focused ? 2 : 1))
        }
    }
}

private struct DesktopNameEntry: NSViewRepresentable {
    @Binding var name: String
    @Binding var focused: Bool
    let label: String
    let ink: NSColor

    func makeNSView(context: Context) -> NSTextField {
        let field = NSTextField()
        field.font = .systemFont(ofSize: 18)
        field.isBezeled = false
        field.isBordered = false
        field.drawsBackground = false
        field.focusRingType = .none
        field.cell?.usesSingleLineMode = true
        field.delegate = context.coordinator
        field.setAccessibilityLabel(label)
        field.stringValue = name
        DispatchQueue.main.async { [weak field] in field?.selectText(nil) }
        return field
    }

    func updateNSView(_ field: NSTextField, context: Context) {
        context.coordinator.parent = self
        field.textColor = ink
        if field.currentEditor() == nil && field.stringValue != name { field.stringValue = name }
    }

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    final class Coordinator: NSObject, NSTextFieldDelegate {
        var parent: DesktopNameEntry
        init(_ parent: DesktopNameEntry) { self.parent = parent }

        func controlTextDidBeginEditing(_ notice: Notification) { parent.focused = true }

        func controlTextDidChange(_ notice: Notification) {
            if let field = notice.object as? NSTextField { parent.name = field.stringValue }
        }

        func controlTextDidEndEditing(_ notice: Notification) { parent.focused = false }
    }
}

struct DesktopSheetRow: View {
    @Environment(\.colorScheme) private var scheme
    let name: String
    let detail: String
    let icon: NSImage?
    let outcome: String
    var selected = true
    var includesCheck = true

    var body: some View {
        let palette = DesktopDesign(scheme)
        HStack(spacing: 10) {
            if includesCheck {
                Image(systemName: selected ? "checkmark.square.fill" : "square")
                    .font(.system(size: 20))
                    .foregroundStyle(Color(nsColor: selected ? palette.goldText : palette.control))
                    .accessibilityHidden(true)
            }
            if let icon {
                Image(nsImage: icon).resizable().interpolation(.high).frame(width: 34, height: 34)
                    .accessibilityHidden(true)
            }
            VStack(alignment: .leading, spacing: 3) {
                Text(name).fontWeight(.semibold).lineLimit(1)
                Text(detail).foregroundStyle(Color(nsColor: palette.soft)).lineLimit(1)
            }
            Spacer(minLength: 5)
            if !outcome.isEmpty {
                HStack(spacing: 6) {
                    Circle().fill(Color(nsColor: selected ? (outcome == "Needs You" ? palette.attention : palette.good) : palette.control)).frame(width: 9, height: 9)
                        .accessibilityHidden(true)
                    Text(outcome).fixedSize()
                }
            }
        }
        .padding(.vertical, 7).padding(.horizontal, 4)
        .frame(minHeight: 55)
        .contentShape(Rectangle())
        .accessibilityElement(children: .combine)
    }
}

struct DesktopSchematic: View {
    struct Item: Identifiable {
        let id: UUID
        let frame: CGRect
        let icon: NSImage?
        var selected = true
    }

    @Environment(\.colorScheme) private var scheme
    let items: [Item]
    var display: CGRect?

    var body: some View {
        let palette = DesktopDesign(scheme)
        GeometryReader { proxy in
            let base = display ?? CanvasGeometry.enclosingFrame(items.map(\.frame))
            let area = CGRect(origin: .zero, size: proxy.size).insetBy(dx: 7, dy: 7)
            let fit = CanvasGeometry.fitted(base, within: area, maximumScale: 2)
            if !fit.isNull && base.width > 0 {
                let scale = fit.width / base.width
                ForEach(Array(items.reversed())) { item in
                    let frame = item.frame
                    let w = max(1, frame.width * scale)
                    let h = max(1, frame.height * scale)
                    RoundedRectangle(cornerRadius: 4).fill(Color(nsColor: palette.card))
                        .overlay(RoundedRectangle(cornerRadius: 4).strokeBorder(Color(nsColor: palette.control)))
                        .overlay {
                            if let icon = item.icon, w > 21 && h > 21 {
                                Image(nsImage: icon).resizable().frame(width: 20, height: 20)
                            }
                        }
                        .frame(width: w, height: h)
                        .position(x: fit.minX + (frame.midX - base.minX) * scale,
                                  y: fit.minY + (frame.midY - base.minY) * scale)
                        .opacity(item.selected ? 1 : 0.30)
                }
            }
        }
        .background(Color(nsColor: palette.world), in: RoundedRectangle(cornerRadius: 7))
        .clipShape(RoundedRectangle(cornerRadius: 7))
        .overlay(RoundedRectangle(cornerRadius: 7).strokeBorder(Color(nsColor: palette.control)))
        .accessibilityHidden(true)
    }
}

private struct PickerContent: View {
    @Environment(\.colorScheme) private var scheme
    @State private var name = "New Workspace"
    @State private var selected: Set<UUID>
    let options: [WindowImport]
    let display: CGRect
    let maxHeight: CGFloat
    let close: () -> Void
    let create: ((String, [WindowImport])) -> Void

    init(options: [WindowImport], display: CGRect, maxHeight: CGFloat, close: @escaping () -> Void,
         create: @escaping ((String, [WindowImport])) -> Void) {
        self.options = options
        self.display = display
        self.maxHeight = maxHeight
        self.close = close
        self.create = create
        _selected = State(initialValue: Set(options.map(\.model.id)))
    }

    var body: some View {
        let palette = DesktopDesign(scheme)
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        DesktopSheetColumns(title: "New Workspace", primary: "Create Workspace", verb: "creates it",
                            enabled: !trimmed.isEmpty,
                            height: min(maxHeight, max(394, min(644, 240 + CGFloat(options.count) * 57))),
                            cancel: close, submit: {
            let name = name.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !name.isEmpty else { return }
            create((name, options.filter { selected.contains($0.model.id) }))
        }) {
            VStack(alignment: .leading, spacing: 10) {
                DesktopSheetName(name: $name, accessibilityName: "Workspace Name")
                HStack(spacing: 10) {
                    Text("Windows on this display").fontWeight(.semibold)
                    if !options.isEmpty {
                        Text(selected.count == options.count ? "all \(options.count) come in unless you leave one out"
                             : "\(selected.count) selected")
                            .foregroundStyle(Color(nsColor: palette.soft)).lineLimit(1)
                    }
                }
                if options.isEmpty {
                    Text("You can create an empty workspace and add windows later.")
                        .foregroundStyle(Color(nsColor: palette.soft)).lineSpacing(3)
                } else {
                    ScrollView {
                        VStack(spacing: 2) {
                            ForEach(options, id: \.model.id) { option in
                                let member = option.model
                                let on = selected.contains(member.id)
                                Button {
                                    if on { selected.remove(member.id) } else { selected.insert(member.id) }
                                } label: {
                                    DesktopSheetRow(name: member.label, detail: member.ownerAndVisibility,
                                                    icon: member.applicationIcon,
                                                    outcome: on ? importOutcome(member.visibility) : "Left out", selected: on)
                                }
                                .buttonStyle(.plain)
                                .accessibilityRepresentation {
                                    Toggle(member.label, isOn: Binding(get: { selected.contains(member.id) }, set: { checked in
                                        if checked { selected.insert(member.id) } else { selected.remove(member.id) }
                                    }))
                                    .toggleStyle(.checkbox)
                                    .accessibilityHint(member.ownerAndVisibility)
                                }
                            }
                        }
                    }
                }
            }
        } trailing: {
            VStack(alignment: .leading, spacing: 8) {
                Text("The Desktop as it is now").fontWeight(.semibold)
                DesktopSchematic(items: options.filter { $0.model.visibility == nil }.map {
                    DesktopSchematic.Item(id: $0.model.id, frame: $0.item.frame, icon: $0.model.applicationIcon,
                                          selected: selected.contains($0.model.id))
                }, display: CGRect(origin: .zero, size: display.size)).frame(height: 184)
                Text("Each window keeps its place and its size. The canvas opens with all of them drawn small, so you can drag across a few at once. Nothing is closed and nothing moves.")
                    .foregroundStyle(Color(nsColor: palette.soft)).lineSpacing(3)
            }
        }
    }

    private func importOutcome(_ visibility: WorkspaceWindow.Visibility?) -> String {
        switch visibility {
        case .minimized, .hidden: return "Comes in as an icon"
        case .fullscreen, .offSpace: return "Keeps its place"
        default: return "Comes in"
        }
    }
}

private struct AddWindowsContent: View {
    @Environment(\.colorScheme) private var scheme
    let options: [WindowImport]
    let add: (WindowImport) -> Void

    var body: some View {
        let palette = DesktopDesign(scheme)
        VStack(alignment: .leading, spacing: 6) {
            Text("WINDOWS ON THIS DISPLAY THAT ARE NOT IN THIS WORKSPACE")
                .font(.system(size: 11, weight: .bold)).tracking(1.2).foregroundStyle(Color(nsColor: palette.goldText))
                .accessibilityAddTraits(.isHeader)
            if options.isEmpty {
                Text("No other windows are open on this display.").foregroundStyle(Color(nsColor: palette.soft))
            } else {
                ScrollView {
                    VStack(spacing: 2) {
                        ForEach(options, id: \.model.id) { option in
                            HStack(spacing: 8) {
                                DesktopSheetRow(name: option.model.label, detail: option.model.ownerAndVisibility,
                                                icon: option.model.applicationIcon, outcome: "", includesCheck: false)
                                Button("Add") { add(option) }.buttonStyle(DesktopSheetButtonStyle())
                                    .accessibilityLabel("Add " + option.model.label)
                            }
                        }
                    }
                }
                .frame(height: min(320, 55 * CGFloat(options.count)))
            }
        }
        .padding(14).frame(width: 520)
        .modifier(DesktopPopoverChrome())
    }
}

extension WorkspaceWindow {
    var applicationURL: URL? { NSWorkspace.shared.urlForApplication(withBundleIdentifier: source.bundleIdentifier) }
    var ownerName: String {
        if let url = applicationURL,
           let bundle = Bundle(url: url), let name = bundle.object(forInfoDictionaryKey: "CFBundleName") as? String { return name }
        return applicationURL?.deletingPathExtension().lastPathComponent ?? source.bundleIdentifier
    }

    var ownerAndVisibility: String { ownerName + (visibility.map { " · " + $0.label.lowercased() } ?? "") }
    var applicationIcon: NSImage? { applicationURL.map { NSWorkspace.shared.icon(forFile: $0.path) } }
}

@MainActor
enum ReconnectWindow {
    enum Action {
        case reveal(NativeWindow)
        case use(NativeWindow)
    }

    static func choose(_ choices: [NativeWindow], application: String, safe: CGRect,
                       revealed: NativeWindow?) -> Action? {
        let modal = DesktopModal<Action>()
        return modal.run(title: "Reconnect Window", safe: safe, revealingX: revealed?.frame.midX) {
            ReconnectContent(choices: choices, application: application, revealed: revealed?.identity,
                             cancel: modal.cancel, choose: modal.submit)
        }
    }
}

private struct ReconnectContent: View {
    @Environment(\.colorScheme) private var scheme
    let choices: [NativeWindow]
    let application: String
    let revealed: WindowIdentity?
    let cancel: () -> Void
    let choose: (ReconnectWindow.Action) -> Void

    var body: some View {
        let palette = DesktopDesign(scheme)
        VStack(alignment: .leading, spacing: 10) {
            Text("Reconnect Window").font(DesktopFonts.swiftTitle(26)).accessibilityAddTraits(.isHeader)
            Text(choices.isEmpty ? "No separate matching window is available. Show it on this display and separate any overlapping copies." : "Reveal a window to check it, then choose which one belongs here.")
                .foregroundStyle(Color(nsColor: palette.soft))
            if !choices.isEmpty {
                ScrollView {
                    VStack(spacing: 2) {
                        ForEach(Array(choices.enumerated()), id: \.element.identity) { index, window in
                            let label = "\(index + 1). " + window.title
                            HStack(spacing: 8) {
                                DesktopSheetRow(name: label,
                                    detail: "\(application) · \(Int(window.frame.width)) × \(Int(window.frame.height))",
                                    icon: window.application.icon, outcome: revealed == window.identity ? "Shown" : "", includesCheck: false)
                                Button("Reveal") { choose(.reveal(window)) }.buttonStyle(DesktopSheetButtonStyle())
                                    .accessibilityLabel("Reveal · " + label)
                                Button("Use This Window") { choose(.use(window)) }.buttonStyle(DesktopSheetButtonStyle())
                                    .accessibilityLabel("Use This Window · " + label)
                            }
                        }
                    }
                }
                .frame(height: min(312, CGFloat(choices.count) * 57))
            }
            HStack(spacing: 6) {
                DesktopKeycap("Esc")
                Text("cancels").foregroundStyle(Color(nsColor: palette.soft))
                Spacer()
                Button("Cancel", action: cancel).buttonStyle(DesktopSheetButtonStyle()).keyboardShortcut(.cancelAction)
            }
        }
        .padding(20).frame(width: 550).fixedSize(horizontal: false, vertical: true)
        .modifier(DesktopPopoverChrome())
    }
}
