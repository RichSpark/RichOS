import AppKit
import ApplicationServices
import CoreFoundation
import ImageIO
import OSLog
import RichDesktopCore

@MainActor
final class DesktopPanels: NSObject {
    enum Action: Hashable {
        case overview, desktop, save, back, forward, undo, members, update, saved, settings

        var title: String {
            switch self {
            case .overview: return "Overview"
            case .desktop: return "Desktop"
            case .save: return "Save This View"
            case .back: return "Back"
            case .forward: return "Forward"
            case .undo: return "Undo Layout Change"
            case .members: return "In This View"
            case .update: return "Update Saved View"
            case .saved: return "Saved Views"
            case .settings: return "Settings"
            }
        }

        var hasName: Bool { self == .overview || self == .desktop || self == .members || self == .update || self == .saved }

        var shortcut: DesktopShortcuts.Command? {
            switch self {
            case .overview: return .overview
            case .desktop: return .desktop
            case .save: return .save
            case .back: return .back
            case .forward: return .forward
            case .saved: return .saved
            case .undo, .members, .update, .settings: return nil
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
            case .members:
                for y in [5.0, 9, 13] {
                    line([CGPoint(x: 3, y: y), CGPoint(x: 3.5, y: y)])
                    line([CGPoint(x: 6.5, y: y), CGPoint(x: 15, y: y)])
                }
            case .update:
                line([CGPoint(x: 3.5, y: 9.5), CGPoint(x: 7.5, y: 13.5), CGPoint(x: 14.5, y: 5)])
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
    private let tuckedLeading = TuckedEnd()
    private let tuckedTrailing = TuckedEnd()
    private var tuckLayout: TuckLayout?
    private var dockAppearanceObserver: NSObjectProtocol?
    private let primary: [Action] = [.overview, .desktop, .save, .back, .forward]
    private var secondary: [Action] {
        (showsUndo ? [.undo] : []) + (showsMembers ? [.members] : []) + (showsUpdate ? [.update] : []) + [.saved, .settings]
    }
    private var showsUndo = false
    private var showsMembers = false
    private var showsUpdate = false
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
    private var dockHoverTap: CFMachPort?
    private var coveredDock: [CGRect] = []
    private var awayFromDock = CGPoint.zero
    private var globalPointerMonitor: Any?
    private var localPointerMonitor: Any?
    private var revealTimer: Timer?
    private var attemptedRevealAtEdge = false
    private let dockLog = Logger(subsystem: "app.richos.richdesktop", category: "dock")
    private var hideAfter: TimeInterval = 0
    private var lastDockFrame: CGRect?
    private var lastPlacement: String?
    private var previousName: String?
    private var nextName: String?
    private var coordinates: DisplayCoordinates?
    private let wallpaperInk = DockWallpaperInk()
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
        super.init()
        dockAppearanceObserver = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.accessibilityDisplayOptionsDidChangeNotification, object: nil, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.draw() }
        }
    }

    deinit {
        if let dockHoverTap { CFMachPortInvalidate(dockHoverTap) }
        if let globalPointerMonitor { NSEvent.removeMonitor(globalPointerMonitor) }
        if let localPointerMonitor { NSEvent.removeMonitor(localPointerMonitor) }
        revealTimer?.invalidate()
        if let dockAppearanceObserver {
            NSWorkspace.shared.notificationCenter.removeObserver(dockAppearanceObserver)
        }
    }

    var invertsWheel: Bool { DesktopPreferences.enabled(.reverseWheel) }
    var sensitivity: Double { DesktopPreferences.threshold }
    var showsLabels: Bool { DesktopPreferences.enabled(.showButtonNames) }
    var seeThrough: Bool { DesktopPreferences.enabled(.seeThroughPanels) }

    func anchor(for action: Action) -> CGRect? {
        for panel in [right, left] where panel.isVisible {
            if let frame = panel.anchor(for: action) { return frame }
        }
        return nil
    }

    func set(coordinates: DisplayCoordinates?, enabled: Set<Action>, selected: Action?, depth: Int, yielded: Bool,
             previous: String? = nil, next: String? = nil, showsUndo: Bool = false, showsMembers: Bool = false,
             showsUpdate: Bool = false) {
        if coordinates?.id != self.coordinates?.id {
            lastDockFrame = nil
            hideAfter = 0
            resetTuck()
        }
        self.coordinates = coordinates
        self.showsUndo = showsUndo
        self.showsMembers = showsMembers
        self.showsUpdate = showsUpdate
        disabled = Set(primary + secondary).subtracting(enabled)
        self.selected = selected
        self.depth = depth
        self.yielded = yielded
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
                self.resetTuck()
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
        guard monitorsDockReveal || tuckLayout != nil else {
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
            MainActor.assumeIsolated { self?.trackPointer() }
        }
        localPointerMonitor = NSEvent.addLocalMonitorForEvents(matching: movement) { [weak self] event in
            self?.trackPointer()
            return event
        }
        trackPointer()
    }

    private func trackPointer() {
        trackDockReveal()
        trackTuck()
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
        resetTuck()
        left.orderOut(nil)
        right.orderOut(nil)
        ledge.orderOut(nil)
        updateMenuControls(visible: false)
    }

    private func updateMenuControls(visible: Bool) {
        if visible && menuControls.isEmpty {
            for action in (primary + [.undo, .members, .update, .saved, .settings]).reversed() {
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
            let show = visible && (primary.contains(action) || secondary.contains(action))
            if item.isVisible != show { item.isVisible = show }
            guard show, let button = item.button else { continue }
            button.isEnabled = !disabled.contains(action)
            button.toolTip = hint(action)
        }
    }

    private func hint(_ action: Action) -> String {
        let text: String
        switch action {
        case .undo: text = undoName ?? "Nothing to undo"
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

    private struct Axis {
        let vertical: Bool

        func start(_ frame: CGRect) -> CGFloat { vertical ? -frame.maxY : frame.minX }
        func end(_ frame: CGRect) -> CGFloat { vertical ? -frame.minY : frame.maxX }
        func cross(_ frame: CGRect) -> CGFloat { vertical ? frame.width : frame.height }

        func frame(at start: CGFloat, length: CGFloat, alignedTo dock: CGRect) -> CGRect {
            if vertical { return CGRect(x: dock.minX, y: -start - length, width: dock.width, height: length) }
            return CGRect(x: start, y: dock.minY, width: length, height: dock.height)
        }
    }

    private struct TuckLayout: Equatable {
        struct End: Equatable {
            let closed: CGRect
            let open: CGRect
            let enter: CGRect
            let keep: CGRect
        }

        let leading: End
        let trailing: End
        let vertical: Bool
    }

    @MainActor
    private final class TuckedEnd {
        var open = false
        var pending: Timer?

        deinit { pending?.invalidate() }

        func reset() {
            pending?.invalidate()
            pending = nil
            open = false
        }
    }

    private func length(_ actions: [Action], depth: Bool, labels: Bool, axis: Axis,
                        dock: CGRect, tucked: Bool = false) -> CGFloat {
        DockGlass.length(actions: actions, labels: labels, depth: depth, vertical: axis.vertical,
                         thickness: axis.cross(dock)) + (tucked ? 16 : 0)
    }

    private func makeTuck(on edge: CGRect, at dock: CGRect, along axis: Axis) -> TuckLayout {
        let start = axis.start(edge), end = axis.end(edge)
        func frames(_ actions: [Action], leading: Bool) -> TuckLayout.End {
            let span = length(actions, depth: leading, labels: false, axis: axis, dock: dock, tucked: true)
            let closed = axis.frame(at: leading ? start - span + 16 : end - 16, length: span, alignedTo: dock)
            let open = axis.frame(at: leading ? start + 8 : end - 8 - span, length: span, alignedTo: dock)
            let enterStart = leading ? start - 60 : end - 20
            let enter = axis.frame(at: enterStart, length: 80, alignedTo: dock)
            let enterZone = axis.vertical ? enter.insetBy(dx: -4, dy: 0) : enter.insetBy(dx: 0, dy: -4)
            let keepZone = open.union(enterZone).insetBy(dx: axis.vertical ? -16 : -18,
                                                        dy: axis.vertical ? -18 : -16)
            return TuckLayout.End(closed: closed, open: open, enter: enterZone, keep: keepZone)
        }
        return TuckLayout(leading: frames(primary, leading: true), trailing: frames(secondary, leading: false),
                          vertical: axis.vertical)
    }

    private func resetTuck() {
        guard tuckLayout != nil else { return }
        tuckLayout = nil
        tuckedLeading.reset()
        tuckedTrailing.reset()
        stopDockHoverRouting()
        updateRevealMonitoring()
    }

    private func stopDockHoverRouting() {
        if let dockHoverTap { CFMachPortInvalidate(dockHoverTap) }
        dockHoverTap = nil
        coveredDock = []
    }

    private func routeDockHover(under layout: TuckLayout, at dock: CGRect, on display: DisplayCoordinates) {
        coveredDock = [(tuckedLeading, layout.leading), (tuckedTrailing, layout.trailing)].compactMap { state, end in
            let overlap = end.open.intersection(dock)
            guard state.open, !overlap.isEmpty else { return nil }
            return display.nativeRect(fromAppKit: overlap)
        }
        guard !coveredDock.isEmpty, let dockProcess else { stopDockHoverRouting(); return }
        let nativeDock = display.nativeRect(fromAppKit: dock)
        // The Dock can resolve a label by its long axis after a pointer has
        // entered it. Leave the icon run as well as the Dock's thickness.
        awayFromDock = CGPoint(x: dockEdge == "left" ? nativeDock.maxX + 32 : nativeDock.minX - 32,
                               y: nativeDock.minY - 32)
        guard dockHoverTap == nil else { return }

        // The Dock receives hover copies even below an open control. Give only
        // the Dock an off-Dock location so its old label clears as well.
        guard let tap = CGEvent.tapCreateForPid(pid: dockProcess, place: .headInsertEventTap, options: .defaultTap,
                eventsOfInterest: 1 << CGEventType.mouseMoved.rawValue, callback: { _, type, event, context in
                    MainActor.assumeIsolated {
                        guard let context else { return Unmanaged.passUnretained(event) }
                        let panels = Unmanaged<DesktopPanels>.fromOpaque(context).takeUnretainedValue()
                        if type == .mouseMoved, panels.coveredDock.contains(where: { $0.contains(event.location) }) {
                            event.location = panels.awayFromDock
                        } else if type == .tapDisabledByTimeout, let tap = panels.dockHoverTap {
                            CGEvent.tapEnable(tap: tap, enable: true)
                        }
                        return Unmanaged.passUnretained(event)
                    }
                }, userInfo: Unmanaged.passUnretained(self).toOpaque()),
              let source = CFMachPortCreateRunLoopSource(nil, tap, 0) else {
            dockLog.notice("Dock hover routing unavailable")
            return
        }
        dockHoverTap = tap
        CFRunLoopAddSource(CFRunLoopGetMain(), source, .commonModes)
    }

    private func trackTuck() {
        guard let layout = tuckLayout else { return }
        let point = NSEvent.mouseLocation
        for (state, bounds, panel) in [(tuckedLeading, layout.leading, left), (tuckedTrailing, layout.trailing, right)] {
            let want = panel.usingKeyboard || (state.open ? bounds.keep : bounds.enter).contains(point)
            if want == state.open {
                state.pending?.invalidate()
                state.pending = nil
            } else if state.pending == nil {
                let timer = Timer(timeInterval: want ? 0.07 : 0.42, repeats: false) { [weak self, weak state] _ in
                    MainActor.assumeIsolated {
                        guard let self, let state, self.tuckLayout != nil else { return }
                        state.pending = nil
                        state.open = want
                        self.draw()
                    }
                }
                state.pending = timer
                RunLoop.main.add(timer, forMode: .common)
            }
        }
    }

    private func recordPlacement(_ mode: String) {
        guard mode != lastPlacement else { return }
        lastPlacement = mode
        dockLog.info("Dock controls layout: \(mode, privacy: .public)")
    }

    private func draw() {
        guard !yielded, let coordinates else { dismiss(); return }
        let screen = coordinates.appKitFrame
        let dock = dockFrame.flatMap { frame -> CGRect? in
            let rect = coordinates.appKitRect(fromNative: frame)
            let intersection = rect.intersection(screen)
            guard !intersection.isNull, intersection.width >= 18, intersection.height >= 18,
                  screen.contains(CGPoint(x: rect.midX, y: rect.midY)) else { return nil }
            return rect
        }
        if let dock { lastDockFrame = dock }
        if autoHides {
            let now = ProcessInfo.processInfo.systemUptime
            let pointer = NSEvent.mouseLocation
            let pointerOnPanels = [left, right].contains { $0.isVisible && $0.frame.insetBy(dx: -14, dy: -14).contains(pointer) }
            let pointerOnDock = dock?.insetBy(dx: -14, dy: -14).contains(pointer) == true
            if dockVisible || (hideAfter > now && (pointerOnPanels || pointerOnDock)) { hideAfter = now + 0.7 }
            if !dockVisible, now >= hideAfter, !left.usingKeyboard, !right.usingKeyboard {
                resetTuck()
                left.orderOut(nil)
                right.orderOut(nil)
                updateMenuControls(visible: lastDockFrame == nil)
                let resting = lastDockFrame.map { $0.minX - 90 } ?? (screen.midX - 164)
                show(ledge, at: CGRect(x: max(screen.minX + 8, resting), y: screen.minY + 2,
                                       width: 76, height: 13).integral,
                     actions: [], labels: false, depth: depth)
                return
            }
        }

        ledge.orderOut(nil)
        guard let dock = dock ?? (autoHides ? lastDockFrame : nil) else {
            resetTuck()
            left.orderOut(nil)
            right.orderOut(nil)
            updateMenuControls(visible: true)
            recordPlacement("menu bar controls: Dock unavailable")
            return
        }
        updateMenuControls(visible: false)
        let axis = Axis(vertical: dockEdge != "bottom")
        let usable = axis.vertical
            ? CGRect(x: screen.minX, y: screen.minY, width: screen.width,
                     height: coordinates.appKitSafeFrame.maxY - screen.minY)
            : screen
        for labels in showsLabels && !axis.vertical ? [true, false] : [false] {
            let l = length(primary, depth: true, labels: labels, axis: axis, dock: dock)
            let r = length(secondary, depth: false, labels: labels, axis: axis, dock: dock)
            let start = axis.start(dock) - 10 - l, end = axis.end(dock) + 10
            guard start >= axis.start(usable) + 8, end + r <= axis.end(usable) - 8 else { continue }
            let leading = axis.frame(at: start, length: l, alignedTo: dock)
            let trailing = axis.frame(at: end, length: r, alignedTo: dock)
            resetTuck()
            recordPlacement(labels ? "split with names" : "split icons")
            show(left, at: leading, actions: primary, labels: labels, depth: depth, vertical: axis.vertical)
            show(right, at: trailing, actions: secondary, labels: labels, depth: nil, vertical: axis.vertical)
            if seeThrough && !NSWorkspace.shared.accessibilityDisplayShouldReduceTransparency {
                wallpaperInk.update(on: coordinates)
                left.applyWallpaperInk(wallpaperInk)
                right.applyWallpaperInk(wallpaperInk)
            }
            return
        }

        let layout = makeTuck(on: usable, at: dock, along: axis)
        tuckLayout = layout
        recordPlacement("tucked in at the ends of the Dock")
        show(left, at: tuckedLeading.open ? layout.leading.open : layout.leading.closed,
             actions: primary, labels: false, depth: depth, vertical: layout.vertical, tucked: true, leading: true)
        show(right, at: tuckedTrailing.open ? layout.trailing.open : layout.trailing.closed,
             actions: secondary, labels: false, depth: nil, vertical: layout.vertical, tucked: true, leading: false)
        routeDockHover(under: layout, at: dock, on: coordinates)
        updateRevealMonitoring()
        trackTuck()
    }

    private func show(_ panel: DockPanel, at frame: CGRect, actions: [Action], labels: Bool, depth: Int?,
                      vertical: Bool = false, tucked: Bool = false, leading: Bool = false) {
        panel.update(actions: actions, labels: labels, depth: depth,
                     thickness: vertical ? frame.width : frame.height, seeThrough: seeThrough && !tucked,
                     vertical: vertical, tucked: tucked, leading: leading,
                     selected: selected, disabled: disabled, hint: hint, onAction: onAction, onScroll: onScroll)
        panel.approach = actions.contains(.overview) ? approach : nil
        panel.configureUndo(name: undoName, preview: previewUndo)
        panel.place(at: frame, tucked: tucked)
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
    private var targetFrame: CGRect?
    private var allowsTucking = false
    private(set) var usingKeyboard = false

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
        hint.level = level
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
        targetFrame = nil
        super.orderOut(sender)
    }

    override func constrainFrameRect(_ frameRect: NSRect, to screen: NSScreen?) -> NSRect {
        allowsTucking ? frameRect : super.constrainFrameRect(frameRect, to: screen)
    }

    func place(at frame: CGRect, tucked: Bool) {
        let animate = tucked && allowsTucking && isVisible && !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        allowsTucking = tucked
        let targetLevel = tucked ? NSWindow.Level(rawValue: Int(CGWindowLevelForKey(.dockWindow)) + 1) : .floating
        if level != targetLevel { level = targetLevel }
        if targetFrame != frame {
            targetFrame = frame
            if animate {
                NSAnimationContext.runAnimationGroup { context in
                    context.duration = 0.18
                    animator().setFrame(frame, display: true)
                }
            } else {
                setFrame(frame, display: true)
            }
        }
        if !isVisible { orderFrontRegardless() }
    }

    func anchor(for action: DesktopPanels.Action) -> CGRect? {
        guard let button = glass.button(for: action) else { return nil }
        return convertToScreen(button.convert(button.bounds, to: nil))
    }

    func applyWallpaperInk(_ wallpaper: DockWallpaperInk) {
        glass.layoutSubtreeIfNeeded()
        glass.applyWallpaperInk { rect in
            wallpaper.useDarkInk(in: convertToScreen(rect), light: DesktopDesign(effectiveAppearance).light)
        }
    }

    func update(actions: [DesktopPanels.Action], labels: Bool, depth: Int?, thickness: CGFloat, seeThrough: Bool,
                vertical: Bool, tucked: Bool, leading: Bool, selected: DesktopPanels.Action?, disabled: Set<DesktopPanels.Action>, hint: (DesktopPanels.Action) -> String,
                onAction: @escaping (DesktopPanels.Action) -> Void, onScroll: @escaping (NSEvent) -> Void) {
        glass.update(actions: actions, labels: labels, depth: depth, thickness: thickness, seeThrough: seeThrough,
                     vertical: vertical, tucked: tucked, leading: leading, selected: selected, disabled: disabled,
                     hint: hint, onAction: onAction, onScroll: onScroll)
    }
}

private final class DockGlass: NSView {
    private let tint = DockTint()
    private let controls = NSStackView()
    private var buttons: [DesktopPanels.Action: DockButton] = [:]
    private let depthMarks = DockDepth()
    private var showDepth = false
    private var glassRadius: CGFloat = 0
    private var seenActions: [DesktopPanels.Action]?
    private var stackVertical = false
    private var stackTucked = false
    private var stackLeading = false
    private var seeThrough = false
    private var hoverTracking: NSTrackingArea?
    var approach: (() -> Void)?
    private var handleScroll: ((NSEvent) -> Void)?
    static func length(actions: [DesktopPanels.Action], labels: Bool, depth: Bool, vertical: Bool,
                       thickness: CGFloat) -> CGFloat {
        let divider = actions.contains(.save)
        let items = actions.count + (divider ? 1 : 0) + (depth ? 1 : 0)
        let buttons = vertical ? CGFloat(actions.count) * controlSize(thickness)
            : actions.reduce(0) { $0 + DockButton.width(for: $1, labels: labels) }
        return 18 + CGFloat((divider ? 9 : 0) + max(0, items - 1) * 4)
            + (depth ? (vertical ? 29 : 22) : 0) + buttons
    }

    private static func controlSize(_ thickness: CGFloat) -> CGFloat { min(38, max(1, thickness - 6)) }

    init() {
        super.init(frame: .zero)
        wantsLayer = true
        layer?.masksToBounds = true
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

    func applyWallpaperInk(_ sample: (CGRect) -> Bool?) {
        for button in buttons.values {
            button.darkWallpaperInk = sample(button.convert(button.bounds, to: nil))
        }
    }

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override func scrollWheel(with event: NSEvent) { handleScroll?(event) }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let hoverTracking { removeTrackingArea(hoverTracking) }
        let area = NSTrackingArea(rect: .zero, options: [.activeAlways, .inVisibleRect, .mouseEnteredAndExited], owner: self)
        hoverTracking = area
        addTrackingArea(area)
    }

    override func mouseEntered(with event: NSEvent) { approach?() }
    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        applyMaterial()
    }

    func update(actions: [DesktopPanels.Action], labels: Bool, depth: Int?, thickness: CGFloat, seeThrough: Bool,
                vertical: Bool, tucked: Bool, leading: Bool, selected: DesktopPanels.Action?, disabled: Set<DesktopPanels.Action>, hint: (DesktopPanels.Action) -> String,
                onAction: @escaping (DesktopPanels.Action) -> Void, onScroll: @escaping (NSEvent) -> Void) {
        let ledge = actions.isEmpty
        let controlSize = Self.controlSize(thickness)
        if seenActions != actions || showDepth != (depth != nil) || stackVertical != vertical ||
            stackTucked != tucked || stackLeading != leading {
            for arranged in controls.arrangedSubviews { controls.removeArrangedSubview(arranged); arranged.removeFromSuperview() }
            buttons = [:]
            controls.orientation = vertical ? .vertical : .horizontal
            let tab = TuckTab(vertical: vertical)
            if tucked && !leading { controls.addArrangedSubview(tab) }
            depthMarks.horizontal = ledge
            if depth != nil { controls.addArrangedSubview(depthMarks) }
            for action in actions {
                if action == .save { controls.addArrangedSubview(DockDivider(vertical: vertical)) }
                let button = DockButton(action: action, perform: onAction)
                controls.addArrangedSubview(button)
                buttons[action] = button
            }
            if tucked && leading { controls.addArrangedSubview(tab) }
            seenActions = actions
            showDepth = depth != nil
            stackVertical = vertical
            stackTucked = tucked
            stackLeading = leading
        }
        if let depth {
            depthMarks.depth = depth
            depthMarks.heightLimit = vertical ? 29 : controlSize
        }
        for case let divider as DockDivider in controls.arrangedSubviews {
            divider.heightLimit = controlSize
        }
        for (action, button) in buttons {
            button.update(labels: labels, height: controlSize, vertical: vertical, selected: action == selected,
                          available: !disabled.contains(action), hint: hint(action))
        }
        let radius: CGFloat = min(thickness / 2, ledge ? 6 : 16)
        if glassRadius != radius {
            glassRadius = radius
            layer?.cornerRadius = radius
        }
        self.seeThrough = seeThrough
        handleScroll = depth == nil ? nil : onScroll
        applyMaterial()
    }

    private func applyMaterial() {
        let reduced = NSWorkspace.shared.accessibilityDisplayShouldReduceTransparency
        let solid = reduced || !seeThrough
        let palette = DesktopDesign(effectiveAppearance)
        tint.layer?.backgroundColor = palette.glass(solid: solid, reduceTransparency: solid).cgColor
        layer?.borderColor = palette.glassEdge(solid: solid).cgColor
        layer?.borderWidth = 1
        window?.hasShadow = solid
        for button in buttons.values {
            button.outlinedInk = !solid
            if solid { button.darkWallpaperInk = nil }
        }
    }
}

private final class DockTint: NSView {
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
}

private final class TuckTab: NSView {
    private let vertical: Bool

    init(vertical: Bool) {
        self.vertical = vertical
        super.init(frame: .zero)
    }

    required init?(coder: NSCoder) { nil }
    override var intrinsicContentSize: NSSize {
        vertical ? NSSize(width: 20, height: 12) : NSSize(width: 12, height: 20)
    }

    override func draw(_ dirtyRect: NSRect) {
        DesktopDesign(effectiveAppearance).gold.setFill()
        let mark = vertical ? CGRect(x: bounds.midX - 9, y: bounds.midY - 1.5, width: 18, height: 3)
            : CGRect(x: bounds.midX - 1.5, y: bounds.midY - 9, width: 3, height: 18)
        NSBezierPath(roundedRect: mark, xRadius: 1.5, yRadius: 1.5).fill()
    }
}

private final class DockDivider: NSView {
    private let vertical: Bool

    init(vertical: Bool) {
        self.vertical = vertical
        super.init(frame: .zero)
    }

    required init?(coder: NSCoder) { nil }

    var heightLimit: CGFloat = 24 {
        didSet { if heightLimit != oldValue { invalidateIntrinsicContentSize() } }
    }
    override var intrinsicContentSize: NSSize {
        vertical ? NSSize(width: min(24, heightLimit), height: 9) : NSSize(width: 9, height: min(24, heightLimit))
    }
    override func draw(_ dirtyRect: NSRect) {
        DesktopDesign(effectiveAppearance).glassEdge(solid: true).setFill()
        if vertical { CGRect(x: 0, y: 4, width: bounds.width, height: 1).fill() }
        else { CGRect(x: 4, y: 0, width: 1, height: bounds.height).fill() }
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
    private var vertical = false
    private var controlHeight: CGFloat = 38
    private var isSelected = false
    var outlinedInk = false {
        didSet { if outlinedInk != oldValue { needsDisplay = true } }
    }
    var darkWallpaperInk: Bool? {
        didSet { if darkWallpaperInk != oldValue { needsDisplay = true } }
    }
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
        NSSize(width: vertical ? controlHeight : Self.width(for: command, labels: showsName), height: controlHeight)
    }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    func update(labels: Bool, height: CGFloat, vertical: Bool, selected: Bool, available: Bool, hint: String) {
        if showsName != labels || controlHeight != height || self.vertical != vertical {
            showsName = labels
            self.vertical = vertical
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
        let sampledInk = isSelected ? nil : darkWallpaperInk
        let ink = sampledInk.map {
            $0 ? NSColor(srgbRed: 0.047, green: 0.075, blue: 0.133, alpha: 1)
               : NSColor(srgbRed: 0.933, green: 0.945, blue: 0.965, alpha: 1)
        } ?? palette.ink
        let opacity: CGFloat = isEnabled ? 1 : 0.45
        let outline = outlinedInk && !isSelected
            ? ((sampledInk ?? palette.light) ? NSColor.white : .black).withAlphaComponent(0.9 * opacity)
            : nil
        if let outline {
            outline.setStroke()
            icon.lineWidth += 1.2
            icon.stroke()
            icon.lineWidth -= 1.2
        }
        (isSelected ? palette.goldText : ink.withAlphaComponent(opacity)).setStroke()
        icon.stroke()
        if named {
            let title = command.title as NSString
            var attributes: [NSAttributedString.Key: Any] = [.font: Self.font, .foregroundColor: ink]
            if let outline {
                attributes[.strokeWidth] = -3
                attributes[.strokeColor] = outline
            }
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

@MainActor
private final class DockWallpaperInk {
    private typealias Settings = [String: Any]

    private struct Picture: Equatable {
        let url: URL
        let modified: Date?
        let display: DisplayCoordinates
        let appearance: NSAppearance.Name?
        let scaling: UInt
        let clips: Bool
        let fill: NSColor
    }

    private let width = 160
    private let height = 100
    private let wallpaperIndex = FileManager.default.homeDirectoryForCurrentUser
        .appendingPathComponent("Library/Application Support/com.apple.wallpaper/Store/Index.plist")
    private var wallpaperIndexDate: Date?
    private var wallpaperSettings: Settings?
    private var picture: Picture?
    private var colors: [UInt8] = []

    func update(on display: DisplayCoordinates) {
        let workspace = NSWorkspace.shared
        guard let screen = NSScreen.screens.first(where: { $0.frame == display.appKitFrame }),
              let url = workspace.desktopImageURL(for: screen), url.isFileURL else {
            picture = nil
            colors = []
            return
        }
        let options = workspace.desktopImageOptions(for: screen) ?? [:]
        let appearance = NSApp.effectiveAppearance.bestMatch(from: [.aqua, .darkAqua])
        let (file, variant) = wallpaperFile(url, on: display, appearance: appearance)
        let next = Picture(url: file, modified: try? file.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate,
                           display: display, appearance: variant,
                           scaling: (options[.imageScaling] as? NSNumber)?.uintValue ?? NSImageScaling.scaleProportionallyUpOrDown.rawValue,
                           clips: options[.allowClipping] as? Bool ?? true, fill: options[.fillColor] as? NSColor ?? .black)
        guard next != picture else { return }
        picture = next
        colors = rasterize(next)
    }

    private func wallpaperFile(_ url: URL, on display: DisplayCoordinates,
                               appearance: NSAppearance.Name?) -> (URL, NSAppearance.Name?) {
        guard ["heic", "heif"].contains(url.pathExtension.lowercased()) else { return (url, nil) }
        let date = try? wallpaperIndex.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate
        if date != wallpaperIndexDate {
            wallpaperIndexDate = date
            wallpaperSettings = (try? Data(contentsOf: wallpaperIndex)).flatMap {
                (try? PropertyListSerialization.propertyList(from: $0, format: nil)) as? Settings
            }
        }
        let identifier = RestingDesktop.Display(coordinates: display)?.id.uuidString ?? ""
        let screens = wallpaperSettings?["Displays"] as? [String: Settings]
        let shared = wallpaperSettings?["AllSpacesAndDisplays"] as? Settings
        func choice(_ location: Settings?) -> Settings? {
            let desktop = (location?["Desktop"] ?? location?["Linked"]) as? Settings
            let content = desktop?["Content"] as? Settings
            guard let choices = content?["Choices"] as? [Settings], choices.count == 1 else { return nil }
            return choices.first
        }
        guard let selected = choice(screens?[identifier]) ?? choice(shared),
              let provider = selected["Provider"] as? String else { return (url, appearance) }
        if provider == "com.apple.wallpaper.choice.image",
           let files = selected["Files"] as? [Settings], files.count == 1,
           let path = files.first?["relative"] as? String,
           URL(string: path)?.standardizedFileURL == url.standardizedFileURL {
            // A HEIC installed as a Photo uses its primary image.
            return (url, nil)
        }
        // AppKit can report the unrelated default picture URL for Sonoma.
        let sonoma = URL(fileURLWithPath: "/System/Library/Desktop Pictures/Sonoma.heic")
        guard provider == "com.apple.wallpaper.choice.sonoma",
              url == sonoma || url.path == "/System/Library/CoreServices/DefaultDesktop.heic",
              FileManager.default.isReadableFile(atPath: sonoma.path) else { return (url, appearance) }
        let configuration: Settings? = (selected["Configuration"] as? Data).flatMap {
            (try? PropertyListSerialization.propertyList(from: $0, format: nil)) as? Settings
        }
        switch configuration?["style"] as? Int {
        case 2: return (sonoma, .aqua)
        case 3: return (sonoma, .darkAqua)
        default: return (sonoma, appearance)
        }
    }

    private func rasterize(_ picture: Picture) -> [UInt8] {
        guard let source = appearanceImage(picture) ??
                NSImage(contentsOf: picture.url)?.cgImage(forProposedRect: nil, context: nil, hints: nil),
              let colorSpace = CGColorSpace(name: CGColorSpace.sRGB),
              let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8,
                                      bytesPerRow: width * 4, space: colorSpace,
                                      bitmapInfo: CGBitmapInfo.byteOrder32Big.rawValue |
                                        CGImageAlphaInfo.premultipliedLast.rawValue),
              let data = context.data?.assumingMemoryBound(to: UInt8.self) else { return [] }
        let extent = picture.display.appKitFrame.size
        let size = CGSize(width: CGFloat(source.width) / picture.display.scale,
                          height: CGFloat(source.height) / picture.display.scale)
        let widthScale = extent.width / size.width
        let heightScale = extent.height / size.height
        let fitted: CGSize
        switch NSImageScaling(rawValue: picture.scaling) {
        case .scaleAxesIndependently: fitted = extent
        case .scaleNone: fitted = size
        case .scaleProportionallyDown:
            let ratio = min(1, widthScale, heightScale)
            fitted = CGSize(width: size.width * ratio, height: size.height * ratio)
        default:
            let ratio = picture.clips ? max(widthScale, heightScale) : min(widthScale, heightScale)
            fitted = CGSize(width: size.width * ratio, height: size.height * ratio)
        }
        context.scaleBy(x: CGFloat(width) / extent.width, y: CGFloat(height) / extent.height)
        context.setFillColor(picture.fill.cgColor)
        context.fill(CGRect(origin: .zero, size: extent))
        context.draw(source, in: CGRect(x: (extent.width - fitted.width) / 2, y: (extent.height - fitted.height) / 2,
                                        width: fitted.width, height: fitted.height))
        return Array(UnsafeBufferPointer(start: data, count: width * height * 4))
    }

    private func appearanceImage(_ picture: Picture) -> CGImage? {
        guard let appearance = picture.appearance, let file = CGImageSourceCreateWithURL(picture.url as CFURL, nil),
              CGImageSourceGetCount(file) > 1,
              let metadata = CGImageSourceCopyMetadataAtIndex(file, CGImageSourceGetPrimaryImageIndex(file), nil),
              let encoded = CGImageMetadataCopyStringValueWithPath(metadata, nil, "apple_desktop:apr" as CFString),
              let data = Data(base64Encoded: encoded as String),
              let variants = (try? PropertyListSerialization.propertyList(from: data, format: nil)) as? [String: Int],
              let index = variants[appearance == .darkAqua ? "d" : "l"],
              (0..<CGImageSourceGetCount(file)).contains(index) else { return nil }
        return CGImageSourceCreateImageAtIndex(file, index, nil)
    }

    func useDarkInk(in rect: CGRect, light: Bool) -> Bool? {
        guard let picture, !colors.isEmpty else { return nil }
        let frame = picture.display.appKitFrame
        let patch = rect.intersection(frame)
        guard !patch.isEmpty else { return nil }
        func linear(_ value: UInt8) -> Double {
            let channel = Double(value) / 255
            return channel <= 0.03928 ? channel / 12.92 : pow((channel + 0.055) / 1.055, 2.4)
        }
        var luminance = 0.0
        for offsetX in [0.25, 0.5, 0.75] {
            for offsetY in [0.25, 0.5, 0.75] {
                let x = Int((patch.minX + patch.width * offsetX - frame.minX) * CGFloat(width) / frame.width)
                let y = Int((frame.maxY - patch.minY - patch.height * offsetY) * CGFloat(height) / frame.height)
                let pixel = (min(height - 1, y) * width + min(width - 1, x)) * 4
                luminance += 0.2126 * linear(colors[pixel]) +
                    0.7152 * linear(colors[pixel + 1]) + 0.0722 * linear(colors[pixel + 2])
            }
        }
        let panel = light ? 0.97 : 0.006
        return 0.8 * luminance / 9 + 0.2 * panel > 0.2
    }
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
