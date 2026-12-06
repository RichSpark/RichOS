import AppKit
import ApplicationServices
import CoreFoundation
import OSLog

@MainActor
final class DesktopPanels: NSObject {
    enum Action: Hashable {
        case overview, desktop, save, back, forward, undo, saved, settings

        var title: String {
            switch self {
            case .overview: return "Overview"
            case .desktop: return "Desktop"
            case .save: return "Save This View"
            case .back: return "Back"
            case .forward: return "Forward"
            case .undo: return "Undo Layout Change"
            case .saved: return "Saved Views"
            case .settings: return "Settings"
            }
        }

        var hasName: Bool { self == .overview || self == .desktop || self == .saved }

        var shortcut: DesktopShortcuts.Command? {
            switch self {
            case .overview: return .overview
            case .desktop: return .desktop
            case .save: return .save
            case .back: return .back
            case .forward: return .forward
            case .saved: return .saved
            case .undo, .settings: return nil
            }
        }

        func icon() -> NSBezierPath {
            let path = NSBezierPath()
            func line(_ points: [CGPoint]) {
                path.move(to: points[0])
                for point in points.dropFirst() { path.line(to: point) }
            }
            func rect(_ x: CGFloat, _ y: CGFloat, _ w: CGFloat, _ h: CGFloat, _ radius: CGFloat) {
                path.appendRoundedRect(CGRect(x: x, y: y, width: w, height: h), xRadius: radius, yRadius: radius)
            }
            switch self {
            case .overview:
                rect(2.4, 3, 6.2, 5.2, 1.1)
                rect(10.2, 3, 5.4, 5.2, 1.1)
                rect(2.4, 9.8, 4.2, 5.2, 1.1)
                rect(8.2, 9.8, 7.4, 5.2, 1.1)
            case .desktop:
                rect(2.2, 3.4, 13.6, 9.4, 1.5)
                line([CGPoint(x: 6.6, y: 15.4), CGPoint(x: 11.4, y: 15.4)])
                line([CGPoint(x: 9, y: 12.8), CGPoint(x: 9, y: 15.4)])
            case .save:
                line([CGPoint(x: 9, y: 3.6), CGPoint(x: 9, y: 14.4)])
                line([CGPoint(x: 3.6, y: 9), CGPoint(x: 14.4, y: 9)])
            case .back:
                line([CGPoint(x: 11, y: 3.8), CGPoint(x: 5.8, y: 9), CGPoint(x: 11, y: 14.2)])
            case .forward:
                line([CGPoint(x: 7, y: 3.8), CGPoint(x: 12.2, y: 9), CGPoint(x: 7, y: 14.2)])
            case .undo:
                line([CGPoint(x: 7, y: 2.5), CGPoint(x: 2.5, y: 7), CGPoint(x: 7, y: 11.5)])
                path.move(to: CGPoint(x: 3, y: 7))
                path.line(to: CGPoint(x: 10, y: 7))
                path.curve(to: CGPoint(x: 11, y: 15.5), controlPoint1: CGPoint(x: 17, y: 7),
                           controlPoint2: CGPoint(x: 18, y: 15.5))
            case .saved:
                path.move(to: CGPoint(x: 5, y: 2.6))
                path.line(to: CGPoint(x: 13, y: 2.6))
                path.curve(to: CGPoint(x: 14, y: 3.6), controlPoint1: CGPoint(x: 13.6, y: 2.6),
                           controlPoint2: CGPoint(x: 14, y: 3))
                path.line(to: CGPoint(x: 14, y: 15.4))
                path.line(to: CGPoint(x: 9, y: 12.2))
                path.line(to: CGPoint(x: 4, y: 15.4))
                path.line(to: CGPoint(x: 4, y: 3.6))
                path.curve(to: CGPoint(x: 5, y: 2.6), controlPoint1: CGPoint(x: 4, y: 3),
                           controlPoint2: CGPoint(x: 4.4, y: 2.6))
                path.close()
            case .settings:
                path.appendOval(in: CGRect(x: 6.6, y: 6.6, width: 4.8, height: 4.8))
                for ray in 0..<8 {
                    let angle = CGFloat(ray) * .pi / 4
                    line([CGPoint(x: 9 + 4.9 * cos(angle), y: 9 + 4.9 * sin(angle)),
                          CGPoint(x: 9 + 7.1 * cos(angle), y: 9 + 7.1 * sin(angle))])
                }
            }
            path.lineWidth = 1.6
            path.lineCapStyle = .round
            path.lineJoinStyle = .round
            return path
        }
    }

    private let left = DockPanel()
    private let right = DockPanel()
    private let ledge = DockPanel()
    private let primary: [Action] = [.overview, .desktop, .save, .back, .forward]
    private let secondary: [Action] = [.undo, .saved, .settings]
    weak var shortcuts: DesktopShortcuts?
    var undoName: String?
    var previewUndo: ((Bool) -> Void)?
    var approach: (() -> Void)?
    private var menuControls: [Action: NSStatusItem] = [:]
    private var dockFrame: CGRect?
    private var autoHides = false
    private var dockEdge = "bottom"
    private var dockRevealDelay: TimeInterval = 0
    private var dockProcess: pid_t?
    private var dockVisible = false
    private var globalPointerMonitor: Any?
    private var localPointerMonitor: Any?
    private var revealTimer: Timer?
    private var attemptedRevealAtEdge = false
    private let dockLog = Logger(subsystem: "app.richos.richdesktop", category: "dock")
    private var hideAfter: TimeInterval = 0
    private var lastDockFrame: CGRect?
    private var compact = false
    private var lastPlacement: String?
    private var previousName: String?
    private var nextName: String?
    private var coordinates: DisplayCoordinates?
    private var refreshing = false
    private var yielded = false
    private var foregroundWindow: CGRect?
    private var disabled: Set<Action> = []
    private var selected: Action?
    private var depth = 0
    private var onAction: (Action) -> Void
    private var onScroll: (NSEvent) -> Void

    init(onAction: @escaping (Action) -> Void, onScroll: @escaping (NSEvent) -> Void) {
        self.onAction = onAction
        self.onScroll = onScroll
        super.init()
    }

    deinit {
        if let globalPointerMonitor { NSEvent.removeMonitor(globalPointerMonitor) }
        if let localPointerMonitor { NSEvent.removeMonitor(localPointerMonitor) }
        revealTimer?.invalidate()
    }

    var invertsWheel: Bool { DesktopPreferences.enabled(.reverseWheel) }
    var sensitivity: Double { DesktopPreferences.threshold }
    var showsLabels: Bool { DesktopPreferences.enabled(.showButtonNames) }
    var seeThrough: Bool { DesktopPreferences.enabled(.seeThroughPanels) }
    var previewsEnabled: Bool { DesktopPreferences.enabled(.windowPreviews) }

    var reservedHeight: CGFloat { compact && !yielded ? 58 : 0 }

    func anchor(for action: Action) -> CGRect? {
        for panel in [right, left] where panel.isVisible {
            if let frame = panel.anchor(for: action) { return frame }
        }
        return nil
    }

    func set(coordinates: DisplayCoordinates?, enabled: Set<Action>, selected: Action?, depth: Int, yielded: Bool,
             previous: String? = nil, next: String? = nil, foregroundWindow: CGRect? = nil) {
        if coordinates?.id != self.coordinates?.id {
            lastDockFrame = nil
            hideAfter = 0
        }
        self.coordinates = coordinates
        disabled = Set(primary + secondary).subtracting(enabled)
        self.selected = selected
        self.depth = depth
        self.yielded = yielded
        self.foregroundWindow = foregroundWindow
        previousName = previous
        nextName = next
        updateRevealMonitoring()
        draw()
    }

    func refreshDock() {
        guard !refreshing else { return }
        refreshing = true
        Task { [weak self] in
            let info = await Task.detached { DockGeometry.read() }.value
            guard let self else { return }
            self.refreshing = false
            let dockChanged = self.autoHides != info.autoHides || self.dockEdge != info.edge ||
                self.dockProcess != info.process || self.dockRevealDelay != info.revealDelay
            if dockChanged {
                self.hideAfter = 0
                self.dockVisible = false
                self.attemptedRevealAtEdge = false
                self.stopRevealProbe()
            }
            if self.dockEdge != info.edge || self.dockProcess != info.process {
                self.lastDockFrame = nil
            }
            self.dockFrame = info.frame
            self.autoHides = info.autoHides
            self.dockEdge = info.edge
            self.dockRevealDelay = info.revealDelay
            self.dockProcess = info.process
            self.updateRevealMonitoring()
            self.updateDockVisibility()
            if dockChanged { self.trackDockReveal() }
            self.draw()
        }
    }

    private var monitorsDockReveal: Bool {
        autoHides && !yielded && coordinates != nil && dockProcess != nil
    }

    private var pointerAtDockEdge: Bool {
        guard let screen = coordinates?.appKitFrame else { return false }
        let point = NSEvent.mouseLocation
        guard screen.insetBy(dx: -1, dy: -1).contains(point) else { return false }
        switch dockEdge {
        case "left": return point.x <= screen.minX + 2
        case "right": return point.x >= screen.maxX - 2
        default: return point.y <= screen.minY + 2
        }
    }

    private func updateRevealMonitoring() {
        guard monitorsDockReveal else {
            if let globalPointerMonitor { NSEvent.removeMonitor(globalPointerMonitor) }
            if let localPointerMonitor { NSEvent.removeMonitor(localPointerMonitor) }
            globalPointerMonitor = nil
            localPointerMonitor = nil
            stopRevealProbe()
            attemptedRevealAtEdge = false
            dockVisible = false
            return
        }
        guard globalPointerMonitor == nil else { return }
        let movement: NSEvent.EventTypeMask = [.mouseMoved, .leftMouseDragged, .rightMouseDragged, .otherMouseDragged]
        globalPointerMonitor = NSEvent.addGlobalMonitorForEvents(matching: movement) { [weak self] _ in
            MainActor.assumeIsolated { self?.trackDockReveal() }
        }
        localPointerMonitor = NSEvent.addLocalMonitorForEvents(matching: movement) { [weak self] event in
            self?.trackDockReveal()
            return event
        }
        trackDockReveal()
    }

    private func trackDockReveal() {
        guard monitorsDockReveal else { return }
        guard pointerAtDockEdge else {
            attemptedRevealAtEdge = false
            stopRevealProbe()
            return
        }
        guard !attemptedRevealAtEdge, !dockVisible else { return }
        attemptedRevealAtEdge = true
        updateDockVisibility()
        guard !dockVisible else { return }

        // One brief, display-rate burst per edge visit. A custom long Dock delay
        // moves the burst closer to the expected reveal without polling through the wait.
        let wait = dockRevealDelay > 0.35 ? dockRevealDelay - 0.1 : 0
        let deadline = ProcessInfo.processInfo.systemUptime + wait + 0.5
        let timer = Timer(timeInterval: 1.0 / 120, repeats: true) { [weak self] timer in
            MainActor.assumeIsolated {
                guard let self else { timer.invalidate(); return }
                self.sampleDockReveal(until: deadline)
            }
        }
        if wait > 0 { timer.fireDate = Date(timeIntervalSinceNow: wait) }
        revealTimer = timer
        RunLoop.main.add(timer, forMode: .common)
        dockLog.debug("Dock edge probe scheduled after \(wait, privacy: .public) seconds")
    }

    private func sampleDockReveal(until deadline: TimeInterval) {
        guard pointerAtDockEdge else { trackDockReveal(); return }
        guard ProcessInfo.processInfo.systemUptime < deadline else {
            stopRevealProbe()
            dockLog.debug("Dock edge probe expired")
            return
        }
        updateDockVisibility()
    }

    private func stopRevealProbe() {
        revealTimer?.invalidate()
        revealTimer = nil
    }

    private func updateDockVisibility() {
        guard monitorsDockReveal, let dockProcess else { return }
        let visible = DockGeometry.isVisible(process: dockProcess)
        guard visible != dockVisible else { return }
        dockVisible = visible
        // Give the pointer time to reach an accessory panel after leaving the Dock.
        hideAfter = ProcessInfo.processInfo.systemUptime + 0.7
        draw()
        if visible {
            if revealTimer != nil {
                stopRevealProbe()
                dockLog.debug("Dock edge probe observed reveal")
            }
            refreshDock()
        }
    }

    func showBoundary(_ message: String) {
        if left.isVisible { left.showBoundary(message) }
        else if ledge.isVisible { ledge.showBoundary(message) }
    }

    func dismiss() {
        left.orderOut(nil)
        right.orderOut(nil)
        ledge.orderOut(nil)
        updateMenuControls(visible: false)
    }

    private func updateMenuControls(visible: Bool) {
        if visible && menuControls.isEmpty {
            for action in (primary + secondary).reversed() {
                let item = NSStatusBar.system.statusItem(withLength: 23)
                if let button = item.button {
                    let image = NSImage(size: NSSize(width: 18, height: 18), flipped: true) { _ in
                        NSColor.black.setStroke()
                        action.icon().stroke()
                        return true
                    }
                    image.isTemplate = true
                    button.image = image
                    button.setAccessibilityLabel(action.title)
                    button.target = self
                    button.action = #selector(chooseMenuControl(_:))
                }
                menuControls[action] = item
            }
        }
        for (action, item) in menuControls {
            if item.isVisible != visible { item.isVisible = visible }
            guard visible, let button = item.button else { continue }
            button.isEnabled = !disabled.contains(action)
            button.toolTip = hint(action)
        }
    }

    private func hint(_ action: Action) -> String {
        let text: String
        switch action {
        case .undo: text = undoName ?? action.title
        case .back: text = previousName.map { "Back to " + $0 } ?? "Back: nothing earlier"
        case .forward: text = nextName.map { "Forward to " + $0 } ?? "Forward: nothing later"
        default: text = action.title
        }
        guard !disabled.contains(action), let command = action.shortcut,
              shortcuts?.isRegistered(command) == true, let label = shortcuts?.binding(command)?.label else { return text }
        return text + "  " + label
    }

    @objc private func chooseMenuControl(_ sender: NSStatusBarButton) {
        guard let action = menuControls.first(where: { $0.value.button === sender })?.key,
              !disabled.contains(action) else { return }
        onAction(action)
    }

    private struct Placement {
        let leading: CGRect
        var trailing: CGRect? = nil
        var labels = false

        func clears(_ window: CGRect?) -> Bool {
            guard let window else { return true }
            return !leading.intersects(window) && trailing?.intersects(window) != true
        }
    }

    private func splitPanels(_ display: DisplayCoordinates, dock: CGRect, labels: Bool) -> Placement? {
        let screen = display.appKitFrame
        let safe = display.appKitSafeFrame
        let leftWidth = DockGlass.width(actions: primary, labels: labels, depth: true, compact: false)
        let rightWidth = DockGlass.width(actions: secondary, labels: labels, depth: false, compact: false)
        let gap: CGFloat = 10
        if dock.height > dock.width {
            let onLeft = dock.midX < screen.midX
            let low = onLeft ? max(safe.minX, dock.maxX + gap) : safe.minX
            let high = onLeft ? safe.maxX : min(safe.maxX, dock.minX - gap)
            let total = leftWidth + gap + rightWidth
            guard high - low >= total + 16 else { return nil }
            let leftX = (low + high - total) / 2
            let rightX = leftX + leftWidth + gap
            let y = screen.minY + 8
            return Placement(leading: CGRect(x: leftX, y: y, width: leftWidth, height: 52).integral,
                             trailing: CGRect(x: rightX, y: y, width: rightWidth, height: 52).integral,
                             labels: labels)
        }
        let leftX = dock.minX - leftWidth - gap
        let rightX = dock.maxX + gap
        guard dockRow(dock, on: screen),
              leftX >= screen.minX + 8, rightX + rightWidth <= screen.maxX - 8 else { return nil }
        return Placement(leading: panelInDockRow(dock, x: leftX, width: leftWidth),
                         trailing: panelInDockRow(dock, x: rightX, width: rightWidth),
                         labels: labels)
    }

    private func dockRow(_ dock: CGRect, on screen: CGRect) -> Bool {
        dock.width >= dock.height && dock.minY >= screen.minY && dock.minY < screen.minY + 60
    }

    private func panelInDockRow(_ dock: CGRect, x: CGFloat, width: CGFloat) -> CGRect {
        // Align the sides horizontally without rounding either of the Dock's vertical edges.
        let left = floor(x)
        return CGRect(x: left, y: dock.minY, width: ceil(x + width) - left, height: dock.height)
    }

    private var combinedWidth: CGFloat {
        DockGlass.width(actions: primary + secondary, labels: false, depth: true, compact: true)
    }

    private func besideDock(_ display: DisplayCoordinates, dock: CGRect?) -> [Placement] {
        guard let dock else { return [] }
        let labels = showsLabels
        var placements = (labels ? [true, false] : [false]).compactMap {
            splitPanels(display, dock: dock, labels: $0)
        }
        // With unequal gaps, all controls can sometimes fit in the wider gap.
        let screen = display.appKitFrame
        guard dockRow(dock, on: screen) else { return placements }
        let width = combinedWidth
        for x in [dock.minX - width - 10, dock.maxX + 10]
        where x >= screen.minX + 8 && x + width <= screen.maxX - 8 {
            placements.append(Placement(leading: panelInDockRow(dock, x: x, width: width)))
        }
        return placements
    }

    private func recordPlacement(_ mode: String) {
        guard mode != lastPlacement else { return }
        lastPlacement = mode
        dockLog.info("Dock controls layout: \(mode, privacy: .public)")
    }

    private func draw() {
        guard !yielded, let coordinates else { dismiss(); return }
        let screen = coordinates.appKitFrame
        let safe = coordinates.appKitSafeFrame
        let dock = dockFrame.flatMap { frame -> CGRect? in
            let rect = coordinates.appKitRect(fromNative: frame)
            let intersection = rect.intersection(screen)
            guard !intersection.isNull, intersection.width >= 18, intersection.height >= 18,
                  screen.contains(CGPoint(x: rect.midX, y: rect.midY)) else { return nil }
            return rect
        }
        let pointer = NSEvent.mouseLocation
        if let dock { lastDockFrame = dock }
        if autoHides {
            let now = ProcessInfo.processInfo.systemUptime
            let pointerOnPanels = [left, right].contains { $0.isVisible && $0.frame.insetBy(dx: -14, dy: -14).contains(pointer) }
            let pointerOnDock = dock?.insetBy(dx: -14, dy: -14).contains(pointer) == true
            if dockVisible || (hideAfter > now && (pointerOnPanels || pointerOnDock)) { hideAfter = now + 0.7 }
            let usingPanelKeys = hideAfter > 0 && (left.usingKeyboard || right.usingKeyboard)
            if !dockVisible, now >= hideAfter, !usingPanelKeys {
                let placement = besideDock(coordinates, dock: dock ?? lastDockFrame).first
                let restingLeft = placement?.leading.minX ?? (safe.midX - 164)
                left.orderOut(nil)
                right.orderOut(nil)
                compact = false
                updateMenuControls(visible: dockEdge == "bottom" && placement == nil)
                show(ledge, at: CGRect(x: restingLeft + 4, y: screen.minY + 2, width: 76, height: 13).integral,
                     actions: [], labels: false, depth: depth)
                return
            }
        }
        let visibleDock = dock ?? (autoHides ? lastDockFrame : nil)
        let placements = besideDock(coordinates, dock: visibleDock)
        ledge.orderOut(nil)
        if !placements.isEmpty {
            updateMenuControls(visible: false)
            compact = false
            guard let placement = placements.first(where: { $0.clears(foregroundWindow) }) else {
                dismiss()
                return
            }
            if let trailing = placement.trailing {
                recordPlacement(placement.labels ? "split with names" : "split icons")
                show(left, at: placement.leading, actions: primary, labels: placement.labels, depth: depth)
                show(right, at: trailing, actions: secondary, labels: placement.labels, depth: nil)
            } else {
                recordPlacement("combined beside Dock")
                right.orderOut(nil)
                show(left, at: placement.leading, actions: primary + secondary, labels: false, depth: depth)
            }
        } else if dockEdge == "bottom" {
            compact = false
            left.orderOut(nil)
            right.orderOut(nil)
            updateMenuControls(visible: true)
            recordPlacement(visibleDock == nil ? "menu bar controls: Dock row unavailable" : "menu bar controls: no fit in Dock row")
        } else {
            updateMenuControls(visible: false)
            compact = true
            right.orderOut(nil)
            let width = combinedWidth
            let frame = CGRect(x: safe.midX - width / 2, y: safe.minY + 8, width: width, height: 46).integral
            if foregroundWindow?.intersects(frame) == true {
                dismiss()
                return
            }
            recordPlacement("compact at bottom with side Dock")
            show(left, at: frame, actions: primary + secondary, labels: false, depth: depth)
        }
    }

    private func show(_ panel: DockPanel, at frame: CGRect, actions: [Action], labels: Bool, depth: Int?) {
        panel.update(actions: actions, labels: labels, depth: depth, height: frame.height, seeThrough: seeThrough,
                     selected: selected, disabled: disabled, hint: hint,
                     onAction: onAction, onScroll: onScroll)
        panel.approach = actions.contains(.overview) ? approach : nil
        panel.configureUndo(name: undoName, preview: previewUndo)
        if panel.frame != frame { panel.setFrame(frame, display: true) }
        if !panel.isVisible { panel.orderFrontRegardless() }
    }
}

// AppKit may otherwise hand a closing dialog's keyboard to a visible
// handle or Dock button, even while the document still looks active.
class DesktopControlPanel: NSPanel {
    private var requestingKey = false
    override var canBecomeKey: Bool { requestingKey || isKeyWindow }
    override var canBecomeMain: Bool { false }

    func takeKey(raise: Bool = false) {
        requestingKey = true
        defer { requestingKey = false }
        if raise { makeKeyAndOrderFront(nil) }
        else { makeKey() }
    }
}

private final class DockPanel: DesktopControlPanel {
    private let glass = DockGlass()
    var approach: (() -> Void)? { didSet { glass.approach = approach } }
    private var keyboardHint: NSPanel?
    private var boundaryTimer: Timer?
    private(set) var usingKeyboard = false {
        didSet {
            if usingKeyboard != oldValue { glass.keyboardFocus = usingKeyboard }
        }
    }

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

    override func sendEvent(_ event: NSEvent) {
        // A nonactivating panel can keep key status after another app has the pointer.
        // Only actual keyboard navigation holds an auto-hidden panel open.
        switch event.type {
        case .keyDown: usingKeyboard = true
        case .leftMouseDown, .rightMouseDown:
            if !isKeyWindow { takeKey() }
            usingKeyboard = false
            keyboardHint?.orderOut(nil)
        default: break
        }
        super.sendEvent(event)
    }

    override func resignKey() {
        if let button = firstResponder as? DockButton { button.preview?(false) }
        usingKeyboard = false
        keyboardHint?.orderOut(nil)
        super.resignKey()
    }

    func configureUndo(name: String?, preview: ((Bool) -> Void)?) {
        guard let button = glass.button(for: .undo) as? DockButton else { return }
        let title = name ?? DesktopPanels.Action.undo.title
        button.preview = preview
        button.toolTip = title
        button.setAccessibilityLabel(title)
        button.setAccessibilityHelp(name == nil ? "No layout change to undo" : "Show the previous window positions")
    }

    override func makeFirstResponder(_ responder: NSResponder?) -> Bool {
        guard super.makeFirstResponder(responder) else { return false }
        keyboardHint?.orderOut(nil)
        guard let button = responder as? DockButton else { return true }
        DispatchQueue.main.async { [weak self, weak button] in
            guard let self, let button, self.usingKeyboard, self.isKeyWindow, self.firstResponder === button else { return }
            self.showKeyboardHint(for: button)
        }
        return true
    }

    private func showKeyboardHint(for button: DockButton) {
        guard let text = button.toolTip else { return }
        let bounds = convertToScreen(button.convert(button.bounds, to: nil))
        showHint(text, centeredAt: bounds.midX)
    }

    func showBoundary(_ text: String) {
        showHint(text, centeredAt: frame.midX)
        boundaryTimer?.invalidate()
        boundaryTimer = Timer.scheduledTimer(withTimeInterval: 1.5, repeats: false) { [weak self] _ in
            Task { @MainActor in self?.keyboardHint?.orderOut(nil) }
        }
    }

    private func showHint(_ text: String, centeredAt x: CGFloat) {
        guard let screen else { return }
        let hint = keyboardHint ?? NSPanel(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel],
                                          backing: .buffered, defer: false)
        keyboardHint = hint
        let colors = DesktopDesign(effectiveAppearance)
        let label = NSTextField(labelWithString: text)
        label.alignment = .center
        label.font = DesktopFonts.text(16, weight: .medium)
        label.textColor = colors.ink
        let width = min(screen.visibleFrame.width - 16, label.fittingSize.width + 22)
        let rect = CGRect(x: max(screen.visibleFrame.minX + 8, min(x - width / 2,
                                                                 screen.visibleFrame.maxX - width - 8)),
                          y: frame.maxY + 10, width: width, height: 29).integral
        let container = NSView(frame: CGRect(origin: .zero, size: rect.size))
        label.frame = CGRect(x: 5, y: 4, width: rect.width - 10, height: 21)
        container.addSubview(label)
        container.wantsLayer = true
        container.layer?.backgroundColor = colors.card.cgColor
        container.layer?.borderColor = colors.control.cgColor
        container.layer?.borderWidth = 1
        container.layer?.cornerRadius = 8
        hint.contentView = container
        hint.isOpaque = false
        hint.backgroundColor = .clear
        hint.hasShadow = true
        hint.level = .floating
        hint.ignoresMouseEvents = true
        hint.setFrame(rect, display: true)
        hint.orderFrontRegardless()
    }

    override func orderOut(_ sender: Any?) {
        if isVisible { (glass.button(for: .undo) as? DockButton)?.preview?(false) }
        usingKeyboard = false
        boundaryTimer?.invalidate()
        boundaryTimer = nil
        keyboardHint?.orderOut(nil)
        super.orderOut(sender)
    }

    func anchor(for action: DesktopPanels.Action) -> CGRect? {
        guard let button = glass.button(for: action) else { return nil }
        return convertToScreen(button.convert(button.bounds, to: nil))
    }

    func update(actions: [DesktopPanels.Action], labels: Bool, depth: Int?, height: CGFloat, seeThrough: Bool,
                selected: DesktopPanels.Action?, disabled: Set<DesktopPanels.Action>, hint: (DesktopPanels.Action) -> String,
                onAction: @escaping (DesktopPanels.Action) -> Void, onScroll: @escaping (NSEvent) -> Void) {
        glass.update(actions: actions, labels: labels, depth: depth, height: height, seeThrough: seeThrough, selected: selected,
                     disabled: disabled, hint: hint, onAction: onAction, onScroll: onScroll)
    }
}

private final class DockGlass: NSVisualEffectView {
    private let tint = DockTint()
    private let controls = NSStackView()
    private var buttons: [DesktopPanels.Action: DockButton] = [:]
    private let depthMarks = DockDepth()
    private var showDepth = false
    private var glassRadius: CGFloat = 0
    private var seenActions: [DesktopPanels.Action]?
    private var seeThrough = false
    private var hovering = false
    private var hoverTracking: NSTrackingArea?
    var approach: (() -> Void)?
    private var handleScroll: ((NSEvent) -> Void)?
    var keyboardFocus = false { didSet { applyMaterial() } }

    static func width(actions: [DesktopPanels.Action], labels: Bool, depth: Bool, compact: Bool) -> CGFloat {
        let dividers = (actions.contains(.save) ? 1 : 0) + (compact ? 1 : 0)
        let items = actions.count + dividers + (depth ? 1 : 0)
        return (compact ? 12 : 18) + CGFloat(dividers * 9 + max(0, items - 1) * 4)
            + (depth ? 22 : 0) + actions.reduce(0) { $0 + DockButton.width(for: $1, labels: labels) }
    }

    init() {
        super.init(frame: .zero)
        material = .popover
        blendingMode = .behindWindow
        state = .active
        wantsLayer = true
        layer?.masksToBounds = true
        // The native effect covers its own background layer. Tint above the blur.
        tint.wantsLayer = true
        tint.translatesAutoresizingMaskIntoConstraints = false
        addSubview(tint)
        controls.spacing = 4
        controls.translatesAutoresizingMaskIntoConstraints = false
        addSubview(controls)
        NSLayoutConstraint.activate([
            tint.topAnchor.constraint(equalTo: topAnchor),
            tint.bottomAnchor.constraint(equalTo: bottomAnchor),
            tint.leadingAnchor.constraint(equalTo: leadingAnchor),
            tint.trailingAnchor.constraint(equalTo: trailingAnchor),
            controls.centerXAnchor.constraint(equalTo: centerXAnchor),
            controls.centerYAnchor.constraint(equalTo: centerYAnchor)
        ])
    }

    required init?(coder: NSCoder) { nil }

    func button(for action: DesktopPanels.Action) -> NSButton? { buttons[action] }

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override func scrollWheel(with event: NSEvent) { handleScroll?(event) }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let hoverTracking { removeTrackingArea(hoverTracking) }
        let area = NSTrackingArea(rect: .zero, options: [.activeAlways, .inVisibleRect, .mouseEnteredAndExited], owner: self)
        hoverTracking = area
        addTrackingArea(area)
    }

    override func mouseEntered(with event: NSEvent) { hovering = true; applyMaterial(); approach?() }
    override func mouseExited(with event: NSEvent) { hovering = false; applyMaterial() }
    override func updateLayer() { super.updateLayer(); applyMaterial() }

    func update(actions: [DesktopPanels.Action], labels: Bool, depth: Int?, height: CGFloat, seeThrough: Bool,
                selected: DesktopPanels.Action?, disabled: Set<DesktopPanels.Action>, hint: (DesktopPanels.Action) -> String,
                onAction: @escaping (DesktopPanels.Action) -> Void, onScroll: @escaping (NSEvent) -> Void) {
        let ledge = actions.isEmpty
        let compact = actions.contains(.overview) && actions.contains(.undo)
        let controlHeight = min(38, max(1, height - 6))
        if seenActions != actions || showDepth != (depth != nil) {
            for arranged in controls.arrangedSubviews { controls.removeArrangedSubview(arranged); arranged.removeFromSuperview() }
            buttons = [:]
            depthMarks.horizontal = ledge
            if depth != nil { controls.addArrangedSubview(depthMarks) }
            for action in actions {
                if action == .save || (compact && action == .undo) { controls.addArrangedSubview(DockDivider()) }
                let button = DockButton(action: action, perform: onAction)
                controls.addArrangedSubview(button)
                buttons[action] = button
            }
            seenActions = actions
            showDepth = depth != nil
        }
        if let depth {
            depthMarks.depth = depth
            depthMarks.heightLimit = controlHeight
        }
        for case let divider as DockDivider in controls.arrangedSubviews {
            divider.heightLimit = controlHeight
        }
        for (action, button) in buttons {
            button.update(labels: labels, height: controlHeight, selected: action == selected,
                          available: !disabled.contains(action), hint: hint(action))
        }
        let radius: CGFloat = min(height / 2, ledge ? 6 : compact ? 14 : 16)
        if glassRadius != radius {
            glassRadius = radius
            layer?.cornerRadius = radius
            let mask = NSImage(size: NSSize(width: radius * 2 + 1, height: radius * 2 + 1), flipped: false) { bounds in
                NSColor.black.setFill()
                NSBezierPath(roundedRect: bounds, xRadius: radius, yRadius: radius).fill()
                return true
            }
            mask.capInsets = NSEdgeInsets(top: radius, left: radius, bottom: radius, right: radius)
            mask.resizingMode = .stretch
            maskImage = mask
        }
        self.seeThrough = seeThrough
        handleScroll = depth == nil ? nil : onScroll
        applyMaterial()
    }

    private func applyMaterial() {
        let reduced = NSWorkspace.shared.accessibilityDisplayShouldReduceTransparency
        let solid = reduced || !seeThrough || hovering || keyboardFocus
        let palette = DesktopDesign(effectiveAppearance)
        tint.layer?.backgroundColor = palette.glass(solid: solid, reduceTransparency: reduced).cgColor
        layer?.borderColor = palette.glassEdge(solid: solid).cgColor
        layer?.borderWidth = 1
        window?.hasShadow = solid
    }
}

private final class DockTint: NSView {
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
}

private final class DockDivider: NSView {
    var heightLimit: CGFloat = 24 {
        didSet { if heightLimit != oldValue { invalidateIntrinsicContentSize() } }
    }
    override var intrinsicContentSize: NSSize { NSSize(width: 9, height: min(24, heightLimit)) }
    override func draw(_ dirtyRect: NSRect) {
        DesktopDesign(effectiveAppearance).glassEdge(solid: true).setFill()
        CGRect(x: 4, y: 0, width: 1, height: bounds.height).fill()
    }
}

private final class DockDepth: NSView {
    var depth = 0 {
        didSet {
            setAccessibilityValue("\(depth + 1) of 4")
            needsDisplay = true
        }
    }
    var horizontal = false { didSet { invalidateIntrinsicContentSize() } }
    var heightLimit: CGFloat = 29 {
        didSet { if heightLimit != oldValue { invalidateIntrinsicContentSize() } }
    }
    override var intrinsicContentSize: NSSize {
        horizontal ? NSSize(width: 56, height: 7) : NSSize(width: 22, height: min(29, heightLimit))
    }

    override init(frame: NSRect) {
        super.init(frame: frame)
        setAccessibilityElement(true)
        setAccessibilityRole(.staticText)
        setAccessibilityLabel("Workspace Depth")
    }

    required init?(coder: NSCoder) { nil }

    override func draw(_ dirtyRect: NSRect) {
        let palette = DesktopDesign(effectiveAppearance)
        let activeMark = horizontal ? palette.edgeTabDepthMark : palette.goldText
        let scale: CGFloat = horizontal ? 1 : min(1, bounds.height / 29)
        var x: CGFloat = 0
        var y = bounds.maxY - scale
        for (index, width) in [17.0, 13, 9, 5].enumerated() {
            let height: CGFloat = (index == depth ? 5 : 3) * scale
            let frame = horizontal
                ? CGRect(x: x, y: bounds.midY - height / 2, width: width, height: height)
                : CGRect(x: bounds.midX - width / 2, y: y - height, width: width, height: height)
            (index == depth ? activeMark : palette.ink.withAlphaComponent(0.62)).setFill()
            NSBezierPath(roundedRect: frame, xRadius: 2, yRadius: 2).fill()
            x += width + 4
            y -= height + 4 * scale
        }
    }
}

private final class DockButton: NSButton {
    private let command: DesktopPanels.Action
    private let perform: (DesktopPanels.Action) -> Void
    private var showsName = false
    private var controlHeight: CGFloat = 38
    private var isSelected = false
    private var hovering = false
    private var tracking: NSTrackingArea?
    private static let font = DesktopFonts.text(16, weight: .medium)

    static func width(for action: DesktopPanels.Action, labels: Bool) -> CGFloat {
        guard labels, action.hasName else { return 38 }
        let textWidth = (action.title as NSString).size(withAttributes: [.font: font]).width
        return ceil(textWidth) + 52 + (action == .saved ? 12 : 0)
    }

    init(action: DesktopPanels.Action, perform: @escaping (DesktopPanels.Action) -> Void) {
        self.command = action
        self.perform = perform
        super.init(frame: .zero)
        isBordered = false
        setAccessibilityLabel(action.title)
        target = self
        self.action = #selector(invoke)
    }

    required init?(coder: NSCoder) { nil }
    override var isFlipped: Bool { true }
    override var intrinsicContentSize: NSSize {
        NSSize(width: Self.width(for: command, labels: showsName), height: controlHeight)
    }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    func update(labels: Bool, height: CGFloat, selected: Bool, available: Bool, hint: String) {
        if showsName != labels || controlHeight != height {
            showsName = labels
            controlHeight = height
            invalidateIntrinsicContentSize()
        }
        isSelected = selected
        isEnabled = available
        if toolTip != hint { toolTip = hint }
        setAccessibilityHelp(hint)
        needsDisplay = true
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let tracking { removeTrackingArea(tracking) }
        let area = NSTrackingArea(rect: .zero, options: [.activeAlways, .inVisibleRect, .mouseEnteredAndExited], owner: self)
        tracking = area
        addTrackingArea(area)
    }

    var preview: ((Bool) -> Void)?

    override func becomeFirstResponder() -> Bool {
        guard super.becomeFirstResponder() else { return false }
        if isEnabled { preview?(true) }
        return true
    }

    override func resignFirstResponder() -> Bool {
        guard super.resignFirstResponder() else { return false }
        preview?(false)
        return true
    }

    override func mouseEntered(with event: NSEvent) {
        hovering = true
        needsDisplay = true
        if isEnabled { preview?(true) }
    }

    override func mouseExited(with event: NSEvent) {
        hovering = false
        needsDisplay = true
        preview?(false)
    }

    override func draw(_ dirtyRect: NSRect) {
        let palette = DesktopDesign(effectiveAppearance)
        let named = command.hasName && showsName
        let radius = min(10, max(0, (bounds.height - 1) / 2))
        let button = NSBezierPath(roundedRect: bounds.insetBy(dx: 0.5, dy: 0.5), xRadius: radius, yRadius: radius)
        if isSelected {
            palette.selection.setFill()
            button.fill()
            palette.selectedEdge.setStroke()
            button.stroke()
        } else if (hovering || isHighlighted) && isEnabled {
            palette.hover.setFill()
            button.fill()
        }
        let focused = window?.isKeyWindow == true && window?.firstResponder === self
        if focused {
            palette.goldText.setStroke()
            button.lineWidth = 2
            button.stroke()
        }
        let icon = command.icon()
        let iconSize = min(18, max(1, bounds.height - 2))
        let scale = iconSize / 18
        let transform = AffineTransform(m11: scale, m12: 0, m21: 0, m22: scale,
                                        tX: named ? 13 : (bounds.width - iconSize) / 2,
                                        tY: (bounds.height - iconSize) / 2)
        icon.transform(using: transform)
        (isSelected ? palette.goldText : palette.ink.withAlphaComponent(isEnabled ? 1 : 0.36)).setStroke()
        icon.stroke()
        if named {
            let title = command.title as NSString
            let attributes: [NSAttributedString.Key: Any] = [.font: Self.font, .foregroundColor: palette.ink]
            let top = (bounds.height - title.size(withAttributes: attributes).height) / 2
            title.draw(at: CGPoint(x: 38, y: top), withAttributes: attributes)
        }
        if command == .saved && isSelected {
            palette.gold.setFill()
            let frame = named ? CGRect(x: bounds.maxX - 19, y: bounds.midY - 4, width: 8, height: 8)
                              : CGRect(x: bounds.maxX - 10, y: 3, width: 7, height: 7)
            NSBezierPath(ovalIn: frame).fill()
        }
    }

    @objc private func invoke() { perform(command) }
}

private enum DockGeometry {
    struct Snapshot: Sendable {
        let frame: CGRect?
        let autoHides: Bool
        let edge: String
        let revealDelay: TimeInterval
        let process: pid_t?
    }

    static func isVisible(process: pid_t) -> Bool {
        let level = CGWindowLevelForKey(.dockWindow)
        let windows = CGWindowListCopyWindowInfo(.optionOnScreenOnly, kCGNullWindowID) as? [[String: Any]] ?? []
        return windows.contains { window in
            window[kCGWindowOwnerPID as String] as? pid_t == process &&
                window[kCGWindowLayer as String] as? Int32 == level &&
                (window[kCGWindowAlpha as String] as? Double ?? 0) > 0
        }
    }

    static func read() -> Snapshot {
        let domain = "com.apple.dock" as CFString
        CFPreferencesAppSynchronize(domain)
        let autoHides = CFPreferencesCopyAppValue("autohide" as CFString, domain) as? Bool ?? false
        let edge = CFPreferencesCopyAppValue("orientation" as CFString, domain) as? String ?? "bottom"
        let delay = CFPreferencesCopyAppValue("autohide-delay" as CFString, domain) as? Double ?? 0
        let process = NSRunningApplication.runningApplications(withBundleIdentifier: "com.apple.dock").first?.processIdentifier
        return Snapshot(frame: process.flatMap { frame(process: $0, edge: edge) }, autoHides: autoHides,
                        edge: edge, revealDelay: delay.isFinite ? max(0, delay) : 0,
                        process: process)
    }

    private static func frame(process: pid_t, edge: String) -> CGRect? {
        guard AXIsProcessTrusted() else { return nil }
        let root = AXUIElementCreateApplication(process)
        AXUIElementSetMessagingTimeout(root, 0.08)
        let children = WindowAccessibility.value(root, kAXChildrenAttribute) as? [AXUIElement] ?? []
        let lists = children.filter { WindowAccessibility.value($0, kAXRoleAttribute) as? String == kAXListRole }
        let rows: [CGRect] = lists.compactMap { list in
            let icons = WindowAccessibility.value(list, kAXChildrenAttribute) as? [AXUIElement] ?? []
            let bounds = icons.compactMap { WindowAccessibility.frame($0) }.reduce(CGRect.null) { $0.union($1) }
            guard !bounds.isNull else { return nil }
            if edge != "bottom" { return bounds.insetBy(dx: -6, dy: -4) }
            // Magnified tiles extend upward from the painted lower edge. The list keeps
            // the backing plate's height, even while the tiles grow.
            guard let height = WindowAccessibility.frame(list)?.height, height.isFinite, height > 0 else { return nil }
            return CGRect(x: bounds.minX - 6, y: bounds.maxY - height, width: bounds.width + 12, height: height)
        }
        return rows.isEmpty ? nil : rows.reduce(CGRect.null) { $0.union($1) }
    }
}
