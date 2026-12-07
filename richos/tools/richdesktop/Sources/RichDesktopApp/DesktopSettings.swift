import AppKit
import SwiftUI

struct DesktopNotice: View {
    @Environment(\.colorScheme) private var scheme
    let message: String
    let size: CGSize
    var actionTitle: String? = nil
    var action: (() -> Void)? = nil
    var secondaryTitle: String? = nil
    var secondaryAction: (() -> Void)? = nil

    var body: some View {
        VStack(spacing: 8) {
            Text(message)
                .font(DesktopFonts.swiftText(16))
                .foregroundStyle(Color(nsColor: DesktopDesign(scheme).ink))
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
            if let actionTitle, let action {
                HStack(spacing: 10) {
                    if let secondaryTitle, let secondaryAction { Button(secondaryTitle, action: secondaryAction) }
                    Button(actionTitle, action: action)
                }
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 10)
        .frame(width: size.width, height: size.height)
        .modifier(DesktopPopoverChrome())
    }
}

@MainActor
extension NSWindow {
    func selectTextForKeyEquivalent(_ event: NSEvent) -> Bool {
        guard event.modifierFlags.intersection(.deviceIndependentFlagsMask) == .command,
              event.charactersIgnoringModifiers?.lowercased() == "a",
              let editor = firstResponder as? NSTextView, editor.isEditable else { return false }
        editor.selectAll(nil)
        return true
    }
}

@MainActor
final class DesktopPopup: NSPanel {
    var onScroll: ((NSEvent) -> Void)?
    var onKey: ((NSEvent) -> Bool)?
    var onCancel: (() -> Void)?
    var onResignKey: (() -> Void)?

    init(title: String, content: some View, takesKeyboard: Bool = false) {
        let style: NSWindow.StyleMask = takesKeyboard ? [.borderless] : [.borderless, .nonactivatingPanel]
        super.init(contentRect: .zero, styleMask: style, backing: .buffered, defer: false)
        self.title = title
        setAccessibilityTitle(title)
        isReleasedWhenClosed = false
        isOpaque = false
        backgroundColor = .clear
        hasShadow = true
        hidesOnDeactivate = false
        level = .floating
        collectionBehavior = [.moveToActiveSpace, .fullScreenNone]
        contentView = NSHostingView(rootView: content)
    }

    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }
    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        selectTextForKeyEquivalent(event) || super.performKeyEquivalent(with: event)
    }
    override func cancelOperation(_ sender: Any?) {
        if let onCancel { onCancel() } else { close() }
    }
    override func resignKey() {
        super.resignKey()
        onResignKey?()
    }
    override func sendEvent(_ event: NSEvent) {
        if event.type == .keyDown, onKey?(event) == true { return }
        if event.type == .scrollWheel, let onScroll { onScroll(event); return }
        super.sendEvent(event)
    }

    override func scrollWheel(with event: NSEvent) {
        if let onScroll { onScroll(event) } else { super.scrollWheel(with: event) }
    }

    func place(in safe: CGRect, above anchor: CGRect?, below menu: CGRect? = nil, alignLeading: Bool = false) {
        guard let contentView else { return }
        let size = contentView.fittingSize
        let idealX = anchor.map { alignLeading ? $0.minX : $0.maxX - size.width }
            ?? menu.map { alignLeading ? $0.minX : $0.maxX - size.width } ?? (safe.midX - size.width / 2)
        let idealY = anchor.map { $0.maxY + 10 }
            ?? menu.map { $0.minY - size.height - 10 } ?? (safe.midY - size.height / 2)
        let x = max(safe.minX + 8, min(idealX, safe.maxX - size.width - 8))
        let y = max(safe.minY + 4, min(idealY, safe.maxY - size.height - 4))
        setFrame(CGRect(origin: CGPoint(x: x, y: y), size: size).integral, display: true)
    }
}

@MainActor
final class DesktopWheelStatus: ObservableObject {
    @Published var text = "ready"
}

struct DesktopKeycap: View {
    @Environment(\.colorScheme) private var scheme
    let text: String

    init(_ text: String) { self.text = text }

    var body: some View {
        let palette = DesktopDesign(scheme)
        Text(text)
            .font(.system(size: 13, weight: .medium, design: .monospaced))
            .foregroundStyle(Color(nsColor: palette.ink))
            .padding(.horizontal, 6)
            .padding(.vertical, 3)
            .background(Color(nsColor: palette.ground), in: RoundedRectangle(cornerRadius: 5))
            .overlay(RoundedRectangle(cornerRadius: 5).strokeBorder(Color(nsColor: palette.control)))
            .fixedSize()
    }
}

struct DesktopGroupNameEditor: View {
    @Environment(\.colorScheme) private var scheme
    @FocusState private var focused: Bool
    @State private var name: String
    let original: String
    let changed: (String) -> Void
    let commit: (String) -> Void

    init(draft: String, original: String, changed: @escaping (String) -> Void, commit: @escaping (String) -> Void) {
        _name = State(initialValue: draft)
        self.original = original
        self.changed = changed
        self.commit = commit
    }

    var body: some View {
        let palette = DesktopDesign(scheme)
        let fieldShape = RoundedRectangle(cornerRadius: 8)
        HStack(spacing: 8) {
            TextField("Group Name", text: $name, prompt: Text(original))
                .textFieldStyle(.plain)
                .font(DesktopFonts.swiftText(16, weight: .semibold))
                .frame(width: 210)
                .padding(.horizontal, 10)
                .frame(height: 34)
                .background(Color(nsColor: palette.ground), in: fieldShape)
                .overlay(fieldShape.strokeBorder(Color(nsColor: focused ? palette.goldText : palette.control),
                                                 lineWidth: focused ? 2 : 1).allowsHitTesting(false))
                .focused($focused)
                .onChange(of: name) { value in changed(value) }
                .onSubmit { commit(name) }
            DesktopKeycap("Return")
            Text("names it").foregroundStyle(Color(nsColor: palette.soft))
        }
        .frame(width: 386, height: 48)
        .modifier(DesktopPopoverChrome())
        .onAppear { focused = true }
    }
}

extension DesktopDesign {
    init(_ scheme: ColorScheme) { light = scheme == .light }
}

struct DesktopPopoverChrome: ViewModifier {
    @Environment(\.colorScheme) private var scheme

    func body(content: Content) -> some View {
        let palette = DesktopDesign(scheme)
        let outline = RoundedRectangle(cornerRadius: 13)
        content
            .font(DesktopFonts.swiftText(16))
            .foregroundStyle(Color(nsColor: palette.ink))
            .background(Color(nsColor: palette.card), in: outline)
            .clipShape(outline)
            .overlay(outline.strokeBorder(Color(nsColor: palette.control)).allowsHitTesting(false))
    }
}

struct DesktopSettings: View {
    @Environment(\.colorScheme) private var scheme
    @ObservedObject var wheel: DesktopWheelStatus
    @State private var docking = DesktopPreferences.enabled(.windowDocking)
    @State private var access = AXIsProcessTrusted()
    @State private var wheelUpIn = DesktopPreferences.enabled(.reverseWheel)
    @State private var sensitivity = DesktopPreferences.Sensitivity(threshold: DesktopPreferences.threshold)
    @State private var names = DesktopPreferences.enabled(.showButtonNames)
    @State private var through = DesktopPreferences.enabled(.seeThroughPanels)
    @State private var screenRecording = CGPreflightScreenCaptureAccess()
    @State private var reduceTransparency = NSWorkspace.shared.accessibilityDisplayShouldReduceTransparency
    let width: CGFloat
    let maxHeight: CGFloat
    @ObservedObject var bindings: DesktopShortcuts
    let apply: () -> Void
    let hint: () -> Void
    let commands: () -> Void
    let about: () -> Void

    private var palette: DesktopDesign { DesktopDesign(scheme) }

    var body: some View {
        ScrollViewReader { proxy in
        ScrollView {
            HStack(alignment: .top, spacing: 10) {
                VStack(alignment: .leading, spacing: 0) {
                    heading("Window docking")
                    row("Link neighboring windows") {
                        Toggle("Window docking", isOn: Binding(get: { docking }, set: { value in
                            docking = value
                            change(.windowDocking, NSNumber(value: value))
                        })).labelsHidden().toggleStyle(.switch)
                    }
                    note("Drag a title bar onto an edge picture, or choose Dock… in the menu. Turning this off pauses links. When you turn it back on, only unchanged groups reconnect. Saved Views stay available.")
                    if docking {
                        note("Accessibility lets RichDesktop identify, move and resize windows and handle Esc during a drag. Screen Recording is optional for thumbnails.")
                        if access {
                            Label("Accessibility allowed", systemImage: "checkmark.circle")
                                .font(.system(size: 14)).padding(.bottom, 8)
                        } else {
                            HStack {
                                Button("Open System Settings") {
                                    if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility") {
                                        NSWorkspace.shared.open(url)
                                    }
                                }
                                Button("Check Again") {
                                    access = AXIsProcessTrusted()
                                    apply()
                                }
                            }.font(.system(size: 16)).padding(.vertical, 6)
                            note("Turn on RichDesktop under Accessibility. Check again here, then retry your action.")
                        }
                    }
                    separator
                    heading("Moving between views")
                    row("Rolling the wheel up") {
                        segments("Rolling the wheel up", choices: [(false, "Steps out"), (true, "Steps in")], value: wheelUpIn) {
                            wheelUpIn = $0
                            change(.reverseWheel, NSNumber(value: $0))
                        }
                    }
                    row("Roll needed for a step") {
                        segments("Roll needed for a step", choices: [(.more, "Light"), (.standard, "Normal"), (.less, "Firm")],
                                 value: sensitivity) {
                            sensitivity = $0
                            change(.wheelSensitivity, NSNumber(value: $0.threshold))
                        }
                    }
                    note("The wheel steps when the pointer is on the bar left of the Dock, on open canvas or on a window drawn small. In Overview it enters the workspace under the pointer. Over a window you can read, or a list, it scrolls as usual. A free-spinning wheel that keeps turning after one flick still moves one level.")
                    row("The wheel right now") {
                        Text(wheel.text).fontWeight(.semibold).multilineTextAlignment(.trailing)
                    }
                    separator
                    Button(action: hint) {
                        Label("Show the wheel hint again", systemImage: "computermouse")
                            .padding(.horizontal, 10).padding(.vertical, 7)
                    }
                    .buttonStyle(.borderless)
                    .tint(Color(nsColor: palette.ink))
                    separator
                    heading("The panels beside the Dock")
                    row("Names on the buttons") {
                        segments("Names on the buttons", choices: [(true, "Shown"), (false, "Hidden")], value: names) {
                            names = $0
                            change(.showButtonNames, NSNumber(value: $0))
                        }
                    }
                    note("Hidden leaves the icons. Each name still appears when the pointer or the keyboard is on its button.")
                    row("How they look") {
                        segments("How they look", choices: [(false, "Solid"), (true, "Semi-transparent")], value: through) {
                            through = $0
                            change(.seeThroughPanels, NSNumber(value: $0))
                            if $0 { screenRecording = CGPreflightScreenCaptureAccess() }
                        }
                    }
                    note("The desktop shows through sharply. Names and icons follow the brightness behind them.")
                    if !screenRecording {
                        if UserDefaults.standard.bool(forKey: CompactWindowCovers.permissionOfferedKey) {
                            row("Screen Recording for compact window edges") {
                                Button("Allow…") { screenRecording = CGRequestScreenCaptureAccess() }
                            }
                        } else if through {
                            row("Screen Recording for adaptive labels") {
                                Button("Allow…") { screenRecording = CGRequestScreenCaptureAccess() }
                            }
                        }
                    }
                    row("Reduce Transparency (macOS)") { Text(reduceTransparency ? "On" : "Off") }
                    if reduceTransparency { note("The panels are solid while Reduce Transparency is on.") }
                    heading("About")
                    row(DesktopBuild.current.displayName) { Button("About…", action: about) }
                    note("Version " + DesktopBuild.current.version)
                }
                .frame(maxWidth: .infinity, alignment: .topLeading)

                Rectangle().fill(Color(nsColor: palette.line)).frame(width: 1)

                VStack(alignment: .leading, spacing: 0) {
                    Button("Show RichDesktop Menu", action: commands)
                        .help("Open all commands here, even when the menu bar icon is hidden.")
                        .padding(.bottom, 10)
                    heading("Shortcuts")
                    shortcuts
                }
                .frame(maxWidth: .infinity, alignment: .topLeading)
            }
            .padding(8)
        }
        .onChange(of: bindings.recording) { command in
            if let command {
                proxy.scrollTo(command == .canvasStepOut ? .stepOut : command)
            }
        }
        }
        .frame(width: width, height: min(760, maxHeight))
        .onReceive(NSWorkspace.shared.notificationCenter.publisher(
            for: NSWorkspace.accessibilityDisplayOptionsDidChangeNotification)) { _ in
                reduceTransparency = NSWorkspace.shared.accessibilityDisplayShouldReduceTransparency
            }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            screenRecording = CGPreflightScreenCaptureAccess()
        }
        .modifier(DesktopPopoverChrome())
    }

    private var shortcuts: some View {
        VStack(alignment: .leading, spacing: 6) {
            note("Click a shortcut to change it. It works at once.")
            if bindings.voiceOverActive {
                note("VoiceOver keeps Control-Option while it is on. Change an unavailable one to keys it leaves free, or choose Show RichDesktop Menu above.")
            }
            shortcutGroup("Getting around", rows: [[.overview], [.desktop], [.stepOut, .canvasStepOut], [.stepIn], [.back], [.forward]])
            shortcutGroup("Finding and saving", rows: [[.saved], [.save], [.minimized], [.findProject]])
            shortcutGroup("Arranging windows", rows: [[.dock], [.fill], [.layoutUndo]])
            shortcutGroup("On the Desktop: press, then drag", rows: [[.desktopSweep], [.desktopResize]])
            if bindings.defaultsUndo != nil {
                HStack {
                    Text("All shortcuts are back to their defaults.")
                    Spacer(minLength: 0)
                    Button("Undo") { bindings.undoReset() }
                }
                .padding(.vertical, 6)
            } else if bindings.changedCount > 0 {
                HStack {
                    Text(bindings.changedCount == 1 ? "1 shortcut changed" : "\(bindings.changedCount) shortcuts changed")
                    Spacer(minLength: 0)
                    Button("Put All Back to Defaults") { bindings.resetAll() }
                }
                .padding(.vertical, 6)
            }
            if let refusal = bindings.refusal, bindings.recording == nil {
                (Text(refusal.lead).bold() + Text(" " + refusal.detail))
                    .foregroundStyle(Color(nsColor: palette.attention))
            }
        }
        .padding(.horizontal, 10)
        .onChange(of: bindings.refusal?.lead) { lead in
            guard let lead else { return }
            NSAccessibility.post(element: NSApp as Any, notification: .announcementRequested, userInfo: [
                .announcement: lead + " " + (bindings.refusal?.detail ?? ""),
                .priority: NSAccessibilityPriorityLevel.high.rawValue,
            ])
        }
    }

    private func shortcutGroup(_ title: String, rows: [[DesktopShortcuts.Command]]) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(title).font(.system(size: 14, weight: .semibold))
                .foregroundStyle(Color(nsColor: palette.soft))
                .accessibilityAddTraits(.isHeader)
                .padding(.top, 8).padding(.bottom, 4).padding(.horizontal, 9)
            ForEach(rows, id: \.self) { shortcutRow($0) }
        }
    }

    private func shortcutRow(_ commands: [DesktopShortcuts.Command]) -> some View {
        let primary = commands[0]
        let editing = bindings.recording.map(commands.contains) == true
        let afterDrag = primary == .desktopSweep || primary == .desktopResize
        let backTo = commands.map { $0.standard.label }.joined(separator: " and ")
        return VStack(alignment: .leading, spacing: 5) {
            HStack(spacing: 6) {
                Text(primary.title).fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 4)
                if !editing && commands.contains(where: bindings.isCustom) {
                    Button { bindings.resetRow(commands) } label: {
                        Image(systemName: "arrow.counterclockwise")
                    }
                    .buttonStyle(.borderless)
                    .help("Back to " + backTo)
                    .accessibilityLabel("Back to " + backTo)
                }
                ForEach(commands, id: \.self) { shortcutKeycap($0) }
                if afterDrag {
                    Text("then drag").font(.system(size: 14)).foregroundStyle(Color(nsColor: palette.soft))
                }
            }
            if afterDrag {
                Text(primary == .desktopSweep ? "Open what you drag around as a live view."
                     : "Drag a side to change just the width or height, a corner to change both or drag inside the window. Below the app’s minimum, it becomes an icon.")
                    .foregroundStyle(Color(nsColor: palette.soft))
                    .fixedSize(horizontal: false, vertical: true)
            }
            if editing, let command = bindings.recording { shortcutEditor(command) }
        }
        .padding(.horizontal, 9).padding(.vertical, 5)
        .background(Color(nsColor: palette.selection).opacity(editing || commands.contains(where: bindings.flash.contains) ? 1 : 0),
                    in: RoundedRectangle(cornerRadius: 8))
        .overlay(alignment: .leading) {
            if editing {
                Capsule().fill(Color(nsColor: palette.goldText)).frame(width: 3)
            }
        }
        .background {
            if editing { DesktopShortcutRegion(bindings: bindings) }
        }
        .animation(.easeOut(duration: 0.15), value: bindings.flash)
        .id(primary)
    }

    private func shortcutKeycap(_ command: DesktopShortcuts.Command) -> some View {
        let active = bindings.recording == command
        let current = bindings.binding(command)
        let warned = bindings.conflict?.owner == command || bindings.unavailable(command)
        let printed = active ? (bindings.typed.isEmpty ? "Type shortcut" : bindings.typed)
                             : (current?.label ?? "Off")
        let spokenTitle = command.spokenTitle
        return HStack(spacing: 4) {
            Button { bindings.record(command) } label: {
                Text(printed)
                    .font(.system(size: 14, weight: .medium, design: .monospaced))
                    .foregroundStyle(Color(nsColor: palette.ink))
                    .padding(.horizontal, 7).padding(.vertical, 4)
                    .frame(minWidth: active ? 120 : 30)
                    .background(Color(nsColor: active ? palette.card : palette.ground), in: RoundedRectangle(cornerRadius: 5))
                    .overlay(RoundedRectangle(cornerRadius: 5).strokeBorder(
                        Color(nsColor: active ? palette.goldText : warned ? palette.attention : palette.control),
                        style: StrokeStyle(lineWidth: active || bindings.conflict?.owner == command ? 2 : 1,
                                           dash: !active && (current == nil || bindings.unavailable(command)) ? [4, 3] : [])))
                    .contentShape(Rectangle())
                    .fixedSize()
            }
            .buttonStyle(.plain)
            .accessibilityLabel(active ? spokenTitle + ": Type shortcut" :
                spokenTitle + " shortcut: " + (current?.spoken ?? "Off") + ". Press to change.")
            if bindings.unavailable(command) && !active {
                Text("Unavailable").font(.system(size: 13)).foregroundStyle(Color(nsColor: palette.attention))
            }
        }
    }

    private func shortcutEditor(_ command: DesktopShortcuts.Command) -> some View {
        VStack(alignment: .leading, spacing: 7) {
            if let conflict = bindings.conflict {
                (Text(conflict.shortcut.label + " is " + conflict.owner.spokenTitle + "’s shortcut.").bold()
                    .foregroundColor(Color(nsColor: palette.attention)) +
                 Text(" Use it here and " + conflict.owner.spokenTitle + " has none."))
                    .fixedSize(horizontal: false, vertical: true)
                HStack {
                    Button("Use Here") { bindings.takeConflict() }.buttonStyle(.borderedProminent)
                        .tint(Color(nsColor: palette.goldText))
                    Button("Try Another") { bindings.tryAnother() }
                }
            } else {
                if let refusal = bindings.refusal {
                    (Text(refusal.lead).bold().foregroundColor(Color(nsColor: palette.attention)) + Text(" " + refusal.detail))
                        .fixedSize(horizontal: false, vertical: true)
                } else if bindings.recording == .canvasStepOut {
                    Text("Press one key. This shortcut works only while the RichDesktop canvas has the keyboard. Esc cancels.")
                        .fixedSize(horizontal: false, vertical: true)
                } else {
                    Text("Press the keys you want. Esc cancels.")
                }
                HStack {
                    Button("Turn Off") { bindings.turnOff() }
                    if bindings.isCustom(command) {
                        Button("Back to " + command.standard.label) { bindings.resetRow([command]) }
                    }
                    Button("Cancel") { bindings.cancelRecording() }
                }
            }
        }
        .padding(.top, 3)
    }

    private func heading(_ title: String) -> some View {
        Text(title.uppercased())
            .font(.system(size: 11, weight: .bold))
            .tracking(1.25)
            .foregroundStyle(Color(nsColor: palette.goldText))
            .padding(.horizontal, 10).padding(.vertical, 7)
            .accessibilityLabel(title)
            .accessibilityAddTraits(.isHeader)
    }

    private func note(_ text: String) -> some View {
        Text(text).foregroundStyle(Color(nsColor: palette.soft))
            .lineSpacing(3)
            .fixedSize(horizontal: false, vertical: true)
            .padding(.horizontal, 10).padding(.vertical, 4)
    }

    private var separator: some View {
        Rectangle().fill(Color(nsColor: palette.line)).frame(height: 1).padding(.vertical, 5).padding(.horizontal, 10)
    }

    private func row<Control: View>(_ title: String, @ViewBuilder control: () -> Control) -> some View {
        HStack(spacing: 10) {
            Text(title)
            Spacer(minLength: 0)
            control()
        }
        .padding(.horizontal, 10).padding(.vertical, 6)
    }

    private func segments<Value: Hashable>(_ title: String, choices: [(Value, String)], value: Value,
                                          select: @escaping (Value) -> Void) -> some View {
        let outline = RoundedRectangle(cornerRadius: 8)
        return HStack(spacing: 0) {
            ForEach(choices, id: \.0) { choice, label in
                if choice != choices.first?.0 {
                    Rectangle().fill(Color(nsColor: palette.control)).frame(width: 1, height: 32)
                }
                Button { select(choice) } label: {
                    Text(label)
                        .fontWeight(value == choice ? .semibold : .regular)
                        .foregroundStyle(Color(nsColor: value == choice ? palette.onGold : palette.ink))
                        .padding(.horizontal, 12)
                        .frame(height: 32)
                        .background(value == choice ? Color(nsColor: palette.gold) : .clear)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityAddTraits(value == choice ? .isSelected : [])
            }
        }
        .clipShape(outline)
        .overlay(outline.strokeBorder(Color(nsColor: palette.control)).allowsHitTesting(false))
        .fixedSize(horizontal: true, vertical: true)
        .accessibilityElement(children: .contain)
        .accessibilityLabel(title)
    }

    private func change(_ key: DesktopPreferences.Key, _ value: NSNumber) {
        DesktopPreferences.set(key, value)
        apply()
    }
}

struct DesktopWheelHint: View {
    @Environment(\.colorScheme) private var scheme
    let reverse: Bool
    let overview: Bool
    let close: () -> Void

    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: "computermouse").font(.system(size: 20))
                .foregroundStyle(Color(nsColor: DesktopDesign(scheme).goldText))
                .accessibilityHidden(true)
            (Text(overview ? "Roll the mouse wheel over Desktop or a workspace to enter it. " : "Roll here to zoom out. ").fontWeight(.semibold)
             + Text(reverse ? "Down steps out and up steps in." : "Up steps out and down steps in."))
            Button(action: close) {
                Image(systemName: "xmark").frame(width: 28, height: 28).contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Close this hint")
        }
        .padding(.leading, 12).padding(.trailing, 8).padding(.vertical, 7)
        .fixedSize(horizontal: true, vertical: true)
        .modifier(DesktopPopoverChrome())
    }
}

private struct DesktopShortcutRegion: NSViewRepresentable {
    let bindings: DesktopShortcuts
    func makeNSView(context: Context) -> NSView { Region(frame: .zero) }
    func updateNSView(_ view: NSView, context: Context) { bindings.recordingRegion = view }

    private final class Region: NSView {
        override func hitTest(_ point: NSPoint) -> NSView? { nil }
    }
}


struct DesktopBuild {
    let version: String
    let build: String
    let short: String

    static var current: Self {
        let info = Bundle.main.infoDictionary ?? [:]
        let short = info["CFBundleShortVersionString"] as? String ?? "Unknown"
        return Self(version: info["RichOSSuiteVersion"] as? String ?? short,
                    build: info["CFBundleVersion"] as? String ?? "Unknown", short: short)
    }

    var displayName: String {
        let suffix = version.components(separatedBy: "-nightly.").dropFirst().first
        if let number = suffix?.split(separator: ".").last, Int(number) != nil {
            return "RichDesktop " + short + " · Nightly " + number
        }
        return "RichDesktop " + short
    }
}

struct DesktopAbout: View {
    @Environment(\.colorScheme) private var scheme
    @State private var copied = false
    let build: DesktopBuild
    let close: () -> Void

    var body: some View {
        let palette = DesktopDesign(scheme)
        VStack(spacing: 12) {
            Image(nsImage: NSApp.applicationIconImage).resizable().frame(width: 72, height: 72)
                .accessibilityHidden(true)
            Text("RichDesktop").font(DesktopFonts.swiftTitle(26))
            Text("Part of RichOS").foregroundStyle(Color(nsColor: palette.soft))
            Grid(alignment: .leading, horizontalSpacing: 20, verticalSpacing: 8) {
                GridRow { Text("Version"); Text(build.version).textSelection(.enabled) }
                GridRow { Text("Build"); Text(build.build).textSelection(.enabled) }
            }
            HStack {
                Button(copied ? "Copied" : "Copy Version") {
                    NSPasteboard.general.clearContents()
                    copied = NSPasteboard.general.setString("RichDesktop " + build.version + " (" + build.build + ")",
                                                          forType: .string)
                }
                Button("Done", action: close).keyboardShortcut(.defaultAction)
            }
        }
        .padding(18).frame(width: 400)
        .modifier(DesktopPopoverChrome())
    }
}
