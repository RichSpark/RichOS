import AppKit
import ApplicationServices

@MainActor
final class DesktopPanels {
    enum Action: Hashable {
        case overview, desktop, save, back, forward, saved, settings

        var title: String {
            switch self {
            case .overview: return "Overview"
            case .desktop: return "Desktop"
            case .save: return "Save This View"
            case .back: return "Back"
            case .forward: return "Forward"
            case .saved: return "Saved Views"
            case .settings: return "Settings"
            }
        }

        var symbol: String {
            switch self {
            case .overview: return "square.grid.2x2"
            case .desktop: return "macwindow"
            case .save: return "plus"
            case .back: return "chevron.left"
            case .forward: return "chevron.right"
            case .saved: return "bookmark"
            case .settings: return "gearshape"
            }
        }
    }

    private let left = DockPanel()
    private let right = DockPanel()
    private let primary: [Action] = [.overview, .desktop, .save, .back, .forward]
    private let secondary: [Action] = [.saved, .settings]
    private let defaults = UserDefaults.standard
    private var dockFrame: CGRect?
    private var coordinates: DisplayCoordinates?
    private var refreshing = false
    private var yielded = false
    private var disabled: Set<Action> = []
    private var selected: Action?
    private var depth = 0
    private var onAction: (Action) -> Void
    private var onScroll: (NSEvent) -> Void

    init(onAction: @escaping (Action) -> Void, onScroll: @escaping (NSEvent) -> Void) {
        self.onAction = onAction
        self.onScroll = onScroll
    }

    var invertsWheel: Bool { defaults.bool(forKey: "InvertWheel") }
    var sensitivity: Double { defaults.object(forKey: "WheelSensitivity") as? Double ?? 1 }
    var showsLabels: Bool { defaults.object(forKey: "ShowPanelLabels") as? Bool ?? true }
    var seeThrough: Bool { defaults.bool(forKey: "SeeThroughPanels") }
    var previewsEnabled: Bool { defaults.bool(forKey: "WindowPreviews") }

    var reservedHeight: CGFloat {
        guard let coordinates, sideBySide(coordinates) == nil else { return 0 }
        return 52
    }

    func set(coordinates: DisplayCoordinates?, enabled: Set<Action>, selected: Action?, depth: Int, yielded: Bool) {
        self.coordinates = coordinates
        disabled = Set(primary + secondary).subtracting(enabled)
        self.selected = selected
        self.depth = depth
        self.yielded = yielded
        draw()
    }

    func refreshDock() {
        guard !refreshing else { return }
        refreshing = true
        Task { [weak self] in
            let bounds = await Task.detached { DockGeometry.frame() }.value
            guard let self else { return }
            self.refreshing = false
            if self.dockFrame != bounds {
                self.dockFrame = bounds
                self.draw()
            }
        }
    }

    func dismiss() {
        left.orderOut(nil)
        right.orderOut(nil)
    }

    func change(_ key: String, to value: Any) {
        defaults.set(value, forKey: key)
        draw()
    }

    private func sideBySide(_ display: DisplayCoordinates) -> (CGRect, CGRect)? {
        guard let dockFrame, dockFrame.intersects(display.nativeFrame) else { return nil }
        let dock = display.appKitRect(fromNative: dockFrame)
        let screen = display.appKitFrame
        let safe = display.appKitSafeFrame
        let restingHeight = safe.minY - screen.minY
        guard restingHeight >= 18, dock.width > dock.height, abs(dock.minY - screen.minY) < 60 else { return nil }
        let leftWidth: CGFloat = showsLabels ? 340 : 236
        let rightWidth: CGFloat = showsLabels ? 168 : 92
        let leftX = dock.minX - leftWidth - 8
        let rightX = dock.maxX + 8
        let y = max(screen.minY + 6, dock.midY - 23)
        guard leftX >= screen.minX + 6, rightX + rightWidth <= screen.maxX - 6 else { return nil }
        return (CGRect(x: leftX, y: y, width: leftWidth, height: 46),
                CGRect(x: rightX, y: y, width: rightWidth, height: 46))
    }

    private func draw() {
        guard !yielded, let coordinates else { dismiss(); return }
        if let (leftFrame, rightFrame) = sideBySide(coordinates) {
            show(left, at: leftFrame, actions: primary, labels: showsLabels, depth: depth)
            show(right, at: rightFrame, actions: secondary, labels: showsLabels, depth: nil)
        } else {
            right.orderOut(nil)
            let safe = coordinates.appKitSafeFrame
            let width: CGFloat = 310
            show(left, at: CGRect(x: safe.midX - width / 2, y: safe.minY + 6, width: width, height: 44),
                 actions: primary + secondary, labels: false, depth: depth)
        }
    }

    private func show(_ panel: DockPanel, at frame: CGRect, actions: [Action], labels: Bool, depth: Int?) {
        panel.update(actions: actions, labels: labels, depth: depth, seeThrough: seeThrough, selected: selected,
                     disabled: disabled, onAction: onAction, onScroll: onScroll)
        if panel.frame != frame { panel.setFrame(frame, display: true) }
        if !panel.isVisible { panel.orderFrontRegardless() }
    }
}

private final class DockPanel: NSPanel {
    private let glass = DockGlass()

    init() {
        super.init(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        isOpaque = false
        hidesOnDeactivate = false
        hasShadow = true
        backgroundColor = .clear
        level = .floating
        collectionBehavior = [.moveToActiveSpace, .fullScreenNone]
        contentView = glass
    }

    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }

    func update(actions: [DesktopPanels.Action], labels: Bool, depth: Int?, seeThrough: Bool,
                selected: DesktopPanels.Action?, disabled: Set<DesktopPanels.Action>,
                onAction: @escaping (DesktopPanels.Action) -> Void, onScroll: @escaping (NSEvent) -> Void) {
        glass.update(actions: actions, labels: labels, depth: depth, seeThrough: seeThrough, selected: selected,
                     disabled: disabled, onAction: onAction, onScroll: onScroll)
    }
}

private final class DockGlass: NSVisualEffectView {
    private let controls = NSStackView()
    private var buttons: [DesktopPanels.Action: DockButton] = [:]
    private var depthLabel = NSTextField(labelWithString: "")
    private var showDepth = false
    private var seenActions: [DesktopPanels.Action] = []
    private var seeThrough = false
    private var hovering = false
    private var hoverTracking: NSTrackingArea?
    private var handleScroll: ((NSEvent) -> Void)?

    init() {
        super.init(frame: .zero)
        material = .hudWindow
        blendingMode = .behindWindow
        state = .active
        wantsLayer = true
        layer?.cornerRadius = 14
        layer?.masksToBounds = true
        controls.spacing = 4
        controls.translatesAutoresizingMaskIntoConstraints = false
        addSubview(controls)
        NSLayoutConstraint.activate([controls.centerXAnchor.constraint(equalTo: centerXAnchor),
                                     controls.centerYAnchor.constraint(equalTo: centerYAnchor)])
        depthLabel.setAccessibilityLabel("Workspace Depth")
        depthLabel.font = NSFont.monospacedSystemFont(ofSize: 12, weight: .medium)
    }

    required init?(coder: NSCoder) { nil }

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override func scrollWheel(with event: NSEvent) { handleScroll?(event) }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let hoverTracking { removeTrackingArea(hoverTracking) }
        let area = NSTrackingArea(rect: .zero, options: [.activeAlways, .inVisibleRect, .mouseEnteredAndExited], owner: self)
        hoverTracking = area
        addTrackingArea(area)
    }

    override func mouseEntered(with event: NSEvent) { hovering = true; applyMaterial() }
    override func mouseExited(with event: NSEvent) { hovering = false; applyMaterial() }
    override func updateLayer() { super.updateLayer(); applyMaterial() }

    func update(actions: [DesktopPanels.Action], labels: Bool, depth: Int?, seeThrough: Bool,
                selected: DesktopPanels.Action?, disabled: Set<DesktopPanels.Action>,
                onAction: @escaping (DesktopPanels.Action) -> Void, onScroll: @escaping (NSEvent) -> Void) {
        if seenActions != actions || showDepth != (depth != nil) {
            for arranged in controls.arrangedSubviews { controls.removeArrangedSubview(arranged); arranged.removeFromSuperview() }
            buttons = [:]
            if depth != nil { controls.addArrangedSubview(depthLabel) }
            for action in actions {
                let button = DockButton(action: action, perform: onAction)
                controls.addArrangedSubview(button)
                buttons[action] = button
            }
            seenActions = actions
            showDepth = depth != nil
        }
        if let depth {
            depthLabel.stringValue = (0..<4).map { $0 == depth ? "▰" : "·" }.joined()
            depthLabel.setAccessibilityValue("\(depth + 1) of 4")
        }
        for (action, button) in buttons {
            let namesShown = labels && [.overview, .desktop, .saved].contains(action)
            button.title = namesShown ? action.title : ""
            button.imagePosition = namesShown ? .imageLeading : .imageOnly
            button.contentTintColor = action == selected ? .systemYellow : .labelColor
            button.isEnabled = !disabled.contains(action)
        }
        self.seeThrough = seeThrough
        handleScroll = onScroll
        applyMaterial()
    }

    private func applyMaterial() {
        let reduce = NSWorkspace.shared.accessibilityDisplayShouldReduceTransparency
        let solid = reduce || !seeThrough || hovering || window?.isKeyWindow == true
        let color = effectiveAppearance.bestMatch(from: [.aqua, .darkAqua]) == .aqua ? NSColor.white : NSColor.black
        layer?.backgroundColor = color.withAlphaComponent(reduce ? 1 : solid ? 0.80 : 0.18).cgColor
        layer?.borderColor = NSColor.separatorColor.cgColor
        layer?.borderWidth = 1
    }
}

private final class DockButton: NSButton {
    private let command: DesktopPanels.Action
    private let perform: (DesktopPanels.Action) -> Void

    init(action: DesktopPanels.Action, perform: @escaping (DesktopPanels.Action) -> Void) {
        self.command = action
        self.perform = perform
        super.init(frame: .zero)
        bezelStyle = .texturedRounded
        isBordered = false
        image = NSImage(systemSymbolName: action.symbol, accessibilityDescription: action.title)
        toolTip = action.title
        setAccessibilityLabel(action.title)
        target = self
        self.action = #selector(invoke)
        widthAnchor.constraint(greaterThanOrEqualToConstant: 33).isActive = true
        heightAnchor.constraint(equalToConstant: 34).isActive = true
    }

    required init?(coder: NSCoder) { nil }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    @objc private func invoke() { perform(command) }
}

private enum DockGeometry {
    static func frame() -> CGRect? {
        guard AXIsProcessTrusted(),
              let dock = NSRunningApplication.runningApplications(withBundleIdentifier: "com.apple.dock").first else { return nil }
        let root = AXUIElementCreateApplication(dock.processIdentifier)
        AXUIElementSetMessagingTimeout(root, 0.08)
        let children = WindowAccessibility.value(root, kAXChildrenAttribute) as? [AXUIElement] ?? []
        let lists = children.filter { WindowAccessibility.value($0, kAXRoleAttribute) as? String == kAXListRole }
        var frames: [CGRect] = []
        for list in lists {
            let icons = WindowAccessibility.value(list, kAXChildrenAttribute) as? [AXUIElement] ?? []
            frames += icons.compactMap { WindowAccessibility.frame($0) }
        }
        return frames.isEmpty ? nil : frames.reduce(CGRect.null) { $0.union($1) }.insetBy(dx: -6, dy: -4)
    }
}
