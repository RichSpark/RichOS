import AppKit
import CoreImage
import CoreMedia
import CoreVideo
import ScreenCaptureKit

@MainActor
enum CaptureFrame {
    enum Failure: Error { case displayUnavailable, windowUnavailable, captureUIUnavailable }

    struct Notifications {
        let existing: Set<CGWindowID>
        static let owner = "com.apple.UserNotificationCenter"

        func excludes(_ id: CGWindowID, owner: String?) -> Bool {
            owner == Self.owner && !existing.contains(id)
        }

        func pauses(visible: Set<CGWindowID>) -> Bool {
            visible.isEmpty || !visible.isSubset(of: existing)
        }

        // macOS provides no requesting app on a UserNotificationCenter window. Keep
        // only those already visible before this session made any capture request.
        static func visibleIDs() -> Set<CGWindowID> {
            let owners = Set(NSRunningApplication.runningApplications(withBundleIdentifier: owner).map(\.processIdentifier))
            guard !owners.isEmpty else { return [] }
            let rows = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID)
                as? [[String: Any]] ?? []
            return Set(rows.compactMap { row in
                guard let pid = row[kCGWindowOwnerPID as String] as? pid_t, owners.contains(pid),
                      (row[kCGWindowAlpha as String] as? NSNumber)?.doubleValue != 0 else { return nil }
                return row[kCGWindowNumber as String] as? CGWindowID
            })
        }
    }

    private static let captureUI = NSHashTable<NSWindow>.weakObjects()

    /// Keep transient capture surfaces out of display reads and window targeting.
    static func excludeFromCapture(_ window: NSWindow) {
        captureUI.add(window)
    }

    private static var captureWindows: [NSWindow] {
        captureUI.allObjects.flatMap { window in
            [window] + window.sheets
        }
    }

    private static func windowID(_ window: NSWindow) -> CGWindowID? {
        guard window.windowNumber > 0 else { return nil }
        return CGWindowID(exactly: window.windowNumber)
    }

    struct WindowTarget {
        let id: CGWindowID
        let frame: CGRect
        let pid: pid_t
        let name: String?
        var bundleID: String? = nil
        var mayHideOnDeactivate = false
    }

    struct WindowSurface {
        let target: WindowTarget
        let layer: Int
        let hasTitle: Bool
    }

    struct WindowGroup {
        fileprivate let members: [WindowTarget]
        fileprivate let popups: [PopupSurface]
        let hasTransient: Bool
        let includesElevated: Bool

        var frame: CGRect { members.reduce(CGRect.null) { $0.union($1.frame) }.integral }
    }

    fileprivate struct PopupSurface {
        let target: WindowTarget
        let cornerRadius: CGFloat
        let useDisplayColors: Bool
    }

    struct WindowScene {
        let targets: [WindowTarget]
        let groups: [CGWindowID: WindowGroup]
    }

    struct WindowImage {
        let image: CGImage
        let frame: CGRect
        let scale: CGFloat
    }

    struct DisplayImage {
        let frame: CGRect
        let image: CGImage

        func crop(_ rect: CGRect) -> CGImage? {
            guard frame.contains(rect) else { return nil }
            let local = rect.offsetBy(dx: -frame.minX, dy: -frame.minY)
            let pixels = local.applying(CGAffineTransform(scaleX: CGFloat(image.width) / frame.width,
                                                         y: CGFloat(image.height) / frame.height))
            return image.cropping(to: pixels.integral)
        }
    }

    // Only the visible part survives if the window was dismissed. Use the
    // original display pixels, including the backdrop of translucent panels.
    static func frozenWindow(in rect: CGRect, displays: [DisplayImage], scale: CGFloat) -> WindowImage? {
        let parts = displays.compactMap { display -> (CGRect, CGImage)? in
            let visible = rect.intersection(display.frame)
            guard !visible.isEmpty, let pixels = display.crop(visible) else { return nil }
            return (visible, pixels)
        }
        guard let first = parts.first else { return nil }
        if parts.count == 1 {
            return WindowImage(image: first.1, frame: first.0, scale: CGFloat(first.1.width) / first.0.width)
        }
        let frame = parts.reduce(CGRect.null) { $0.union($1.0) }
        guard let context = bitmap(width: Int((frame.width * scale).rounded()),
                                   height: Int((frame.height * scale).rounded())) else { return nil }
        for (part, pixels) in parts {
            context.draw(pixels, in: CGRect(x: (part.minX - frame.minX) * scale, y: (frame.maxY - part.maxY) * scale,
                                            width: part.width * scale, height: part.height * scale))
        }
        guard let image = context.makeImage() else { return nil }
        return WindowImage(image: image, frame: frame, scale: scale)
    }

    private static func visibleWindows() -> [WindowSurface] {
        let excluded = Set(captureWindows.compactMap(windowID))
        let rows = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID)
            as? [[String: Any]] ?? []
        var owners: [pid_t: String] = [:]
        return rows.compactMap { row in
            guard let number = row[kCGWindowNumber as String] as? NSNumber, !excluded.contains(number.uint32Value),
                  let pid = row[kCGWindowOwnerPID as String] as? NSNumber,
                  let layer = row[kCGWindowLayer as String] as? NSNumber,
                  !isOwnMenu(pid: pid.int32Value, layer: layer.intValue),
                  let bounds = row[kCGWindowBounds as String] as? NSDictionary,
                  let rect = CGRect(dictionaryRepresentation: bounds as CFDictionary),
                  !rect.isEmpty,
                  (row[kCGWindowAlpha as String] as? NSNumber)?.doubleValue != 0 else { return nil }
            let name = (row[kCGWindowName as String] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
            let owner = row[kCGWindowOwnerName as String] as? String
            let process = pid.int32Value
            if owners[process] == nil {
                owners[process] = NSRunningApplication(processIdentifier: process)?.bundleIdentifier ?? ""
            }
            let target = WindowTarget(id: number.uint32Value, frame: rect, pid: process,
                                      name: name?.isEmpty == false ? name : owner, bundleID: owners[process])
            return WindowSurface(target: target, layer: layer.intValue, hasTitle: name?.isEmpty == false)
        }
    }

    private static func isOwnMenu(pid: pid_t, layer: Int) -> Bool {
        pid == getpid() && layer == NSWindow.Level.popUpMenu.rawValue
    }

    private static var pinIDs: Set<CGWindowID> {
        Set(NSApp.windows.compactMap { ($0 as? ScreenshotPin).flatMap(windowID) })
    }

    // AppKit help tags use the level immediately above the overlay level.
    private static let tooltipLevel = Int(CGWindowLevelForKey(.overlayWindow)) + 1
    private static let helpLevel = Int(CGWindowLevelForKey(.helpWindow))
    private static let menuBarLevel = Int(CGWindowLevelForKey(.mainMenuWindow))
    private static let cursorLevel = Int(CGWindowLevelForKey(.cursorWindow))

    static func selectable(_ windows: [WindowSurface], pins: Set<CGWindowID>,
                           notifications: Notifications = Notifications(existing: [])) -> [WindowTarget] {
        let bars = windows.filter { $0.layer == menuBarLevel && $0.target.bundleID?.isEmpty != false }.map(\.target.frame)
        let dockLevel = Int(CGWindowLevelForKey(.dockWindow))
        let menuBackdrop = Int(CGWindowLevelForKey(.backstopMenu))
        let popupLevel = NSWindow.Level.popUpMenu.rawValue
        return windows.compactMap { surface in
            var target = surface.target
            guard target.frame.width >= 24, target.frame.height >= 24 else { return nil }
            guard !notifications.excludes(target.id, owner: target.bundleID) else { return nil }
            if surface.layer == 0 || pins.contains(target.id) { return target }
            // The Dock also owns a display-sized wallpaper surface above the screen saver.
            guard target.bundleID != "com.apple.dock",
                  surface.layer > Int(CGWindowLevelForKey(.desktopIconWindow)),
                  surface.layer != cursorLevel else { return nil }
            // A tool can choose a system level. WindowServer owns the actual menu bar
            // and its backdrop. AppKit menus and help tags have no window title.
            if surface.layer == menuBarLevel || surface.layer == menuBackdrop {
                guard target.pid != 0, target.bundleID?.isEmpty == false else { return nil }
            }
            if surface.layer == dockLevel, target.bundleID?.isEmpty != false, !surface.hasTitle { return nil }
            if !surface.hasTitle, [popupLevel, tooltipLevel, helpLevel].contains(surface.layer) { return nil }
            // Status items share a level with real floating panels.
            if surface.layer == NSWindow.Level.statusBar.rawValue, bars.contains(where: { $0.contains(target.frame) }) {
                return nil
            }
            // NSPanel defaults to hiding when its owner deactivates. Keep both
            // the panel and any document it overlaps available for window reads.
            target.mayHideOnDeactivate = true
            return target
        }
    }

    static func targets() -> [WindowTarget] {
        selectable(visibleWindows(), pins: pinIDs)
    }

    static func windowScene(menuOwner: pid_t?, notifications: Notifications) -> WindowScene {
        let surfaces = visibleWindows().filter { !notifications.excludes($0.target.id, owner: $0.target.bundleID) }
        let targets = selectable(surfaces, pins: pinIDs, notifications: notifications)
        let screens = NSScreen.screens
        let desktopTop = screens.first?.frame.maxY ?? 0
        let mouse = NSEvent.mouseLocation
        let pointer = CGPoint(x: mouse.x, y: desktopTop - mouse.y)
        return windowScene(surfaces, targets: targets, menuOwner: menuOwner, screens: screens, pointer: pointer)
    }

    static func windowScene(_ surfaces: [WindowSurface], targets: [WindowTarget], menuOwner: pid_t?,
                            screens: [NSScreen], pointer: CGPoint) -> WindowScene {
        let targetIDs = Set(targets.map(\.id))
        let popupLevel = NSWindow.Level.popUpMenu.rawValue
        let desktopTop = screens.first?.frame.maxY ?? 0
        let popups = surfaces.filter {
            $0.layer == popupLevel && $0.target.pid == menuOwner && !targetIDs.contains($0.target.id)
        }.map(\.target)
        let trackingPopup = popups.contains { $0.frame.contains(pointer) }
        let menuBars = surfaces.filter { $0.layer == menuBarLevel && !targetIDs.contains($0.target.id) }.map(\.target.frame)
        // WindowServer orders a submenu above its parent menu. Follow adjacent
        // popup frames back to the root so the whole menu uses the same anchor.
        var popupRoots: [CGWindowID: WindowTarget] = [:]
        for (index, popup) in popups.enumerated().reversed() {
            let parent = popups.dropFirst(index + 1).first { popup.frame.intersects($0.frame) }
            popupRoots[popup.id] = parent.flatMap { popupRoots[$0.id] } ?? popup
        }
        var companions: [CGWindowID: [WindowTarget]] = [:]
        var attached = Set<CGWindowID>()
        var popupSurfaces: [CGWindowID: PopupSurface] = [:]
        for (index, surface) in surfaces.enumerated() where surface.layer != 0 || !surface.hasTitle {
            let window = surface.target
            // Elevated windows and pins are independent targets. Keep menus and help tags attached.
            guard surface.layer == 0 || !targetIDs.contains(window.id) else { continue }
            let below = surfaces.dropFirst(index + 1).filter {
                $0.target.pid == window.pid && targetIDs.contains($0.target.id)
            }
            let documents = below.filter(\.hasTitle)
            let possibleParents = documents.isEmpty ? below : documents
            let isTooltip = surface.layer == tooltipLevel || surface.layer == helpLevel
            let root = popupRoots[window.id]
            let parent: WindowTarget?
            if let root {
                let anchor = root.frame.origin
                // A menu-bar dropdown can start over a maximized background
                // window. Its top edge is flush with the system menu bar.
                let fromMenuBar = menuBars.contains {
                    anchor.x >= $0.minX && anchor.x < $0.maxX && abs(anchor.y - $0.maxY) <= 2
                }
                // A hover card follows the document under the pointer. A
                // context menu follows its opening position even if another
                // window is key or a submenu has opened over that window.
                if fromMenuBar {
                    parent = possibleParents.first?.target
                } else {
                    let hovered = trackingPopup ? nil : possibleParents.first { $0.target.frame.contains(pointer) }
                    // AppKit leaves a small inset when it fits a menu to an edge.
                    let fitsAtBottom = screens.contains { screen in
                        anchor.x >= screen.frame.minX && anchor.x < screen.frame.maxX &&
                            [screen.visibleFrame, screen.frame].contains {
                                abs(root.frame.maxY - (desktopTop - $0.minY)) <= 8
                            }
                    }
                    let anchored = fitsAtBottom
                        ? documentAtBottom(of: root.frame, among: possibleParents)
                        : possibleParents.first { $0.target.frame.contains(anchor) }
                    parent = (hovered ?? anchored ?? possibleParents.first)?.target
                }
            } else if isTooltip, let hovered = possibleParents.first(where: { $0.target.frame.contains(pointer) }) {
                parent = hovered.target
            } else if surface.layer == 0, window.pid == menuOwner, let front = possibleParents.first,
                      overlap(front.target.frame, window.frame) > 0 {
                // A popover can extend farther into a neighbor than its parent.
                parent = front.target
            } else {
                parent = possibleParents.map(\.target).max {
                    overlap($0.frame, window.frame) < overlap($1.frame, window.frame)
                }.flatMap { overlap($0.frame, window.frame) > 0 ? $0 : nil }
            }
            if let parent {
                companions[parent.id, default: []].append(window)
                attached.insert(window.id)
                if surface.layer == popupLevel || isTooltip {
                    // The display capture omits the cursor. Other surfaces in
                    // front of the popup make its display pixels unsafe to copy.
                    let obscured = surfaces.prefix(index).contains {
                        $0.layer != cursorLevel &&
                            (root == nil || popupRoots[$0.target.id]?.id != root?.id) &&
                            overlap($0.target.frame, window.frame) > 0
                    }
                    popupSurfaces[window.id] = PopupSurface(target: window, cornerRadius: isTooltip ? 2 : 8,
                                                          useDisplayColors: !obscured)
                }
            }
        }

        // Even a nonactivating selector takes the keyboard. Quick access panels
        // can close then, so submit them and their composites with the display.
        let elevated = Set(targets.filter(\.mayHideOnDeactivate).map(\.id))
        var groups: [CGWindowID: WindowGroup] = [:]
        for target in targets {
            // Independent windows must cover some of the selected window. The
            // companions of an overlapping window cannot extend this test.
            let overlapping = surfaces.prefix(while: { $0.target.id != target.id }).map(\.target).filter {
                $0.pid == target.pid && !attached.contains($0.id) && overlap($0.frame, target.frame) > 0
            }
            let owned = companions[target.id] ?? []
            let includesElevated = target.mayHideOnDeactivate || overlapping.contains { elevated.contains($0.id) }
            let transient = !owned.isEmpty || includesElevated
            if transient || !overlapping.isEmpty {
                groups[target.id] = WindowGroup(members: [target] + overlapping + owned,
                                                popups: owned.compactMap { popupSurfaces[$0.id] },
                                                hasTransient: transient, includesElevated: includesElevated)
            }
        }
        return WindowScene(targets: targets, groups: groups)
    }

    private static func documentAtBottom(of menu: CGRect, among parents: [WindowSurface]) -> WindowSurface? {
        // AppKit moves a context menu upward to fit the work area. Find the
        // documents along the menu's opening side, in WindowServer order.
        let intersecting = parents.filter {
            let frame = $0.target.frame
            return menu.minX >= frame.minX && menu.minX < frame.maxX &&
                frame.maxY > menu.minY && frame.minY < menu.maxY
        }
        guard let lowest = intersecting.max(by: {
            min($0.target.frame.maxY, menu.maxY) < min($1.target.frame.maxY, menu.maxY)
        }) else { return nil }
        let start = max(lowest.target.frame.minY, menu.minY)
        // In a stack of overlapping documents, prefer the front document
        // above the lowest one. A separate window higher up stays separate.
        return intersecting.first { max($0.target.frame.minY, menu.minY) >= start }
    }

    private static func overlap(_ first: CGRect, _ second: CGRect) -> CGFloat {
        let intersection = first.intersection(second)
        return intersection.isEmpty ? 0 : intersection.width * intersection.height
    }

    static func read(displayID: CGDirectDisplayID, size: CGSize, pointer: Bool = false,
                     excluding window: NSWindow? = nil, notifications: Notifications = Notifications(existing: [])) async throws -> CGImage {
        let (filter, config, _) = try await displayRequest(displayID: displayID, size: size, pointer: pointer,
                                                          excluding: window, notifications: notifications)
        return try await read(filter: filter, configuration: config)
    }

    static func readInitialDisplay(displayID: CGDirectDisplayID, size: CGSize, groups: [CGWindowID: WindowGroup],
                                   notifications: Notifications)
        async throws -> (CGImage, [CGWindowID: PendingWindowImage]) {
        let transient = groups.filter { $0.value.hasTransient }
        // Keep desktop surfaces in the display compositor's backdrop. The
        // group filter only needs the windows it can remove from that backdrop.
        let (filter, config, content) = try await displayRequest(displayID: displayID, size: size,
                                                                pointer: false, excluding: nil,
                                                                withoutDesktopWindows: !transient.isEmpty,
                                                                notifications: notifications)
        guard !transient.isEmpty else { return (try await read(filter: filter, configuration: config), [:]) }
        // Give the selector frame priority in ScreenCaptureKit. Queue the
        // transient requests before the selector can take focus.
        var initial = submit(filter: filter, config: config).makeAsyncIterator()
        let pending = transient.compactMapValues {
            try? request($0, displayID: displayID, pointer: false, content: content)
        }
        guard let image = try await initial.next() else { throw Failure.displayUnavailable }
        return (image, pending)
    }

    fileprivate static func configuration(displayID: CGDirectDisplayID, size: CGSize, pointer: Bool = false,
                                          excluding window: NSWindow? = nil)
        async throws -> (SCContentFilter, SCStreamConfiguration) {
        let (filter, config, _) = try await displayRequest(displayID: displayID, size: size, pointer: pointer, excluding: window)
        return (filter, config)
    }

    private static func displayRequest(displayID: CGDirectDisplayID, size: CGSize, pointer: Bool,
                                       excluding window: NSWindow?, withoutDesktopWindows: Bool = false,
                                       notifications: Notifications = Notifications(existing: []))
        async throws -> (SCContentFilter, SCStreamConfiguration, SCShareableContent) {
        // AppKit can order a window in before ScreenCaptureKit lists it. Give the window
        // server a bounded chance to publish it before accepting any pixels.
        for attempt in 0..<5 {
            let content = try await SCShareableContent.excludingDesktopWindows(withoutDesktopWindows, onScreenWindowsOnly: false)
            guard let display = content.displays.first(where: { $0.displayID == displayID }) else {
                throw Failure.displayUnavailable
            }
            var windows = captureWindows
            if let window { windows += [window] + window.sheets }
            let visible = Set(windows.filter { $0.isVisible && $0.isOnActiveSpace }.compactMap(windowID))
            let ids = Set(windows.compactMap(windowID))
            let excluded = content.windows.filter { window in
                if ids.contains(window.windowID) { return true }
                guard let owner = window.owningApplication else { return false }
                // AppKit owns the File menu's popup window, which can still be closing after the action.
                if isOwnMenu(pid: owner.processID, layer: window.windowLayer) { return true }
                // The macOS capture reminder can appear without taking foreground focus.
                return notifications.excludes(window.windowID, owner: owner.bundleIdentifier)
            }
            if visible.isSubset(of: Set(excluded.map(\.windowID))) {
                return (SCContentFilter(display: display, excludingWindows: excluded),
                        configuration(size: size, pointer: pointer), content)
            }
            if attempt < 4 { try await Task.sleep(for: .milliseconds(50)) }
        }
        throw Failure.captureUIUnavailable
    }

    static func read(windowID: CGWindowID, scale: CGFloat, pointer: Bool) async throws -> WindowImage {
        let content = try await SCShareableContent.excludingDesktopWindows(true, onScreenWindowsOnly: false)
        guard !captureWindows.contains(where: { Self.windowID($0) == windowID }),
              let window = content.windows.first(where: { $0.windowID == windowID && $0.isOnScreen }) else {
            throw Failure.windowUnavailable
        }
        let filter = SCContentFilter(desktopIndependentWindow: window)
        var size = window.frame.size
        var actualScale = scale
        if #available(macOS 14.0, *) {
            size = filter.contentRect.size
            actualScale = CGFloat(filter.pointPixelScale)
        }
        guard size.width > 0, size.height > 0, actualScale > 0 else { throw Failure.windowUnavailable }
        let pixels = CGSize(width: (size.width * actualScale).rounded(), height: (size.height * actualScale).rounded())
        let config = configuration(size: pixels, pointer: pointer)
        if #available(macOS 14.0, *) {
            config.ignoreShadowsSingleWindow = true
            config.ignoreGlobalClipSingleWindow = true
        }
        if #available(macOS 14.2, *) { config.includeChildWindows = false }
        let image = try await read(filter: filter, configuration: config)
        return WindowImage(image: image, frame: CGRect(origin: window.frame.origin, size: size), scale: actualScale)
    }

    static func read(_ group: WindowGroup, displayID: CGDirectDisplayID, pointer: Bool) async throws -> WindowImage {
        let content = try await SCShareableContent.excludingDesktopWindows(true, onScreenWindowsOnly: false)
        return try await request(group, displayID: displayID, pointer: pointer, content: content).image()
    }

    struct PendingWindowImage {
        fileprivate let parts: [WindowPart]
        fileprivate let popups: [PopupPart]
        fileprivate let scale: CGFloat
        var frame: CGRect { parts.reduce(CGRect.null) { $0.union($1.frame) } }

        func image(displays: [DisplayImage] = []) async throws -> WindowImage {
            if let part = parts.first, parts.count == 1, popups.isEmpty {
                return WindowImage(image: try await part.image(), frame: part.frame, scale: scale)
            }
            let frame = self.frame
            guard let context = bitmap(width: Int((frame.width * scale).rounded()),
                                       height: Int((frame.height * scale).rounded())) else {
                throw Failure.displayUnavailable
            }
            func draw(_ image: CGImage, in partFrame: CGRect) {
                context.draw(image, in: CGRect(x: ((partFrame.minX - frame.minX) * scale).rounded(),
                                               y: ((frame.maxY - partFrame.maxY) * scale).rounded(),
                                               width: CGFloat(image.width), height: CGFloat(image.height)))
            }
            // A popup can vanish before ScreenCaptureKit reads either window
            // filter. Its display pixels are already frozen in the selector.
            var popupColors: [(image: CGImage, frame: CGRect)] = []
            for popup in popups {
                let shape = try? await popup.snapshot?.image()
                if let shape { draw(shape, in: popup.frame) }
                if popup.useDisplayColors,
                   let pixels = displays.lazy.compactMap({ $0.crop(popup.frame) }).first,
                   let colors = popupAppearance(pixels, shape: shape, size: popup.frame.size,
                                                cornerRadius: popup.cornerRadius, scale: scale) {
                    popupColors.append((colors, popup.frame))
                }
            }
            for part in parts {
                draw(try await part.image(), in: part.frame)
            }
            for (image, frame) in popupColors { draw(image, in: frame) }
            guard let image = context.makeImage() else { throw Failure.displayUnavailable }
            return WindowImage(image: image, frame: frame, scale: scale)
        }
    }

    fileprivate struct PopupPart {
        let frame: CGRect
        let snapshot: WindowPart?
        let cornerRadius: CGFloat
        let useDisplayColors: Bool
    }

    fileprivate struct WindowPart {
        let frame: CGRect
        let colors: AsyncThrowingStream<CGImage, Error>
        let shape: AsyncThrowingStream<CGImage, Error>?

        func image() async throws -> CGImage {
            var color = colors.makeAsyncIterator()
            guard let appearance = try await color.next() else { throw Failure.displayUnavailable }
            guard let shape else { return appearance }
            var alpha = shape.makeAsyncIterator()
            guard let mask = try await alpha.next() else { throw Failure.displayUnavailable }
            return try applyAppearance(appearance, to: mask)
        }
    }

    private static func request(_ group: WindowGroup, displayID: CGDirectDisplayID, pointer: Bool,
                                content: SCShareableContent) throws -> PendingWindowImage {
        let ids = Set(group.members.map(\.id))
        let windows = content.windows.filter { ids.contains($0.windowID) && $0.isOnScreen }
        let popupIDs = Set(group.popups.map(\.target.id))
        guard ids.subtracting(popupIDs).isSubset(of: Set(windows.map(\.windowID))) else {
            throw Failure.windowUnavailable
        }
        let parts = content.displays.compactMap { display -> (SCDisplay, CGRect)? in
            let rect = group.frame.intersection(display.frame)
            return rect.isEmpty ? nil : (display, rect)
        }
        guard let preferred = parts.first(where: { $0.0.displayID == displayID }) ?? parts.first else {
            throw Failure.displayUnavailable
        }
        guard let screen = NSScreen.screens.first(where: {
            ($0.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber)?.uint32Value == preferred.0.displayID
        }) else { throw Failure.displayUnavailable }
        let scale = screen.backingScaleFactor
        if group.members.count == 1, let window = windows.first {
            // A standalone panel needs one image, with no display mask or compositing pass.
            let part = requestIsolated(window, frame: window.frame, scale: scale, pointer: pointer)
            return PendingWindowImage(parts: [part], popups: [], scale: scale)
        }
        let excluded = content.windows.filter { !ids.contains($0.windowID) && $0.isOnScreen }
        let capturePID = getpid()
        let captureApp = content.applications.first { $0.processID == capturePID }
        // The selector can be created after these requests are submitted.
        // Exclude its process, with exceptions for selected RichGlance windows.
        let exceptions = excluded.filter { $0.owningApplication?.processID != capturePID }
            + windows.filter { $0.owningApplication?.processID == capturePID }
        // WindowServer lists the newest submenu first. Paint the menu stack
        // from its root forward beneath the display composite.
        let popups = group.popups.reversed().map { popup in
            let frame = popup.target.frame
            let snapshot = windows.first(where: { $0.windowID == popup.target.id }).map { window in
                requestIsolated(window, frame: frame, scale: scale, pointer: false)
            }
            return PopupPart(frame: frame, snapshot: snapshot, cornerRadius: popup.cornerRadius,
                             useDisplayColors: popup.useDisplayColors)
        }
        let requested = parts.map { display, rect in
            requestPart(display: display, rect: rect, scale: scale, windows: windows,
                        captureApp: captureApp, exceptions: exceptions, pointer: pointer)
        }
        return PendingWindowImage(parts: requested, popups: popups, scale: scale)
    }

    private static func requestIsolated(_ window: SCWindow, frame: CGRect, scale: CGFloat, pointer: Bool) -> WindowPart {
        let size = CGSize(width: (frame.width * scale).rounded(), height: (frame.height * scale).rounded())
        let config = configuration(size: size, pointer: pointer)
        if #available(macOS 14.0, *) {
            config.ignoreShadowsSingleWindow = true
            config.ignoreGlobalClipSingleWindow = true
        }
        if #available(macOS 14.2, *) { config.includeChildWindows = false }
        let filter = SCContentFilter(desktopIndependentWindow: window)
        return WindowPart(frame: frame, colors: submit(filter: filter, config: config), shape: nil)
    }

    private static func requestPart(display: SCDisplay, rect: CGRect, scale: CGFloat, windows: [SCWindow],
                                    captureApp: SCRunningApplication?, exceptions: [SCWindow], pointer: Bool) -> WindowPart {
        let size = CGSize(width: (rect.width * scale).rounded(), height: (rect.height * scale).rounded())
        let source = rect.offsetBy(dx: -display.frame.minX, dy: -display.frame.minY)
        let shape = SCContentFilter(display: display, including: windows)
        let colorConfig = configuration(size: size, pointer: pointer)
        let maskConfig = configuration(size: size, pointer: false)
        colorConfig.sourceRect = source
        maskConfig.sourceRect = source
        if #available(macOS 14.2, *) {
            colorConfig.includeChildWindows = false
            maskConfig.includeChildWindows = false
        }
        // A window-less RichGlance process might not be enumerated yet.
        // The include-only capture is safe even if it creates a window later.
        guard let captureApp else {
            return WindowPart(frame: rect, colors: submit(filter: shape, config: colorConfig), shape: nil)
        }
        let appearance = SCContentFilter(display: display, excludingApplications: [captureApp], exceptingWindows: exceptions)
        if #available(macOS 14.2, *) { appearance.includeMenuBar = false }
        // The display compositor supplies the backdrop for translucent AppKit menus.
        // The include-only pass supplies the alpha of just the selected windows.
        return WindowPart(frame: rect, colors: submit(filter: appearance, config: colorConfig),
                          shape: submit(filter: shape, config: maskConfig))
    }

    private static func submit(filter: SCContentFilter, config: SCStreamConfiguration) -> AsyncThrowingStream<CGImage, Error> {
        let (images, result) = AsyncThrowingStream<CGImage, Error>.makeStream(bufferingPolicy: .bufferingNewest(1))
        if #available(macOS 14.0, *) {
            SCScreenshotManager.captureImage(contentFilter: filter, configuration: config) { image, error in
                if let image { result.yield(image) }
                result.finish(throwing: error)
            }
        } else {
            let task = Task {
                do {
                    result.yield(try await firstCompleteFrame(filter: filter, config: config))
                    result.finish()
                } catch {
                    result.finish(throwing: error)
                }
            }
            result.onTermination = { _ in task.cancel() }
        }
        return images
    }

    nonisolated private static func bitmap(width: Int, height: Int) -> CGContext? {
        guard let colorSpace = CGColorSpace(name: CGColorSpace.sRGB) else { return nil }
        return CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4,
                         space: colorSpace,
                         bitmapInfo: CGBitmapInfo.byteOrder32Little.rawValue | CGImageAlphaInfo.premultipliedFirst.rawValue)
    }

    nonisolated private static func popupAppearance(_ pixels: CGImage, shape: CGImage?,
                                                    size: CGSize, cornerRadius: CGFloat, scale: CGFloat) -> CGImage? {
        if let shape, let appearance = try? applyAppearance(pixels, to: shape, opaqueOnly: true) {
            return appearance
        }
        // Some AppKit popups have no ScreenCaptureKit window once tracking
        // stops. Keep the rounded corners of the frozen popup transparent.
        let width = Int((size.width * scale).rounded())
        let height = Int((size.height * scale).rounded())
        guard let context = bitmap(width: width, height: height) else { return nil }
        let rect = CGRect(x: 0, y: 0, width: width, height: height)
        let radius = min(cornerRadius * scale, rect.height / 2, rect.width / 2)
        context.addPath(CGPath(roundedRect: rect, cornerWidth: radius, cornerHeight: radius, transform: nil))
        context.clip()
        context.draw(pixels, in: rect)
        return context.makeImage()
    }

    nonisolated private static func applyAppearance(_ appearance: CGImage, to shape: CGImage,
                                                    opaqueOnly: Bool = false) throws -> CGImage {
        let width = shape.width
        let height = shape.height
        guard opaqueOnly || (appearance.width == width && appearance.height == height),
              let colors = bitmap(width: width, height: height),
              let result = bitmap(width: width, height: height),
              let source = colors.data?.assumingMemoryBound(to: UInt32.self),
              let pixels = result.data?.assumingMemoryBound(to: UInt32.self) else { throw Failure.displayUnavailable }
        let area = CGRect(x: 0, y: 0, width: width, height: height)
        colors.setBlendMode(.copy)
        colors.draw(appearance, in: area)
        result.setBlendMode(.copy)
        result.draw(shape, in: area)
        // Preserve the isolated shadows and rounded edges. Copy the display's
        // composited colors verbatim where a selected window covers the pixel.
        let opaqueAlpha: UInt32 = 0xff00_0000
        var hasOpaquePixels = false
        for index in 0..<(width * height) {
            if pixels[index] & opaqueAlpha == opaqueAlpha {
                pixels[index] = source[index]
                hasOpaquePixels = true
            } else if opaqueOnly {
                pixels[index] = 0
            }
        }
        if opaqueOnly && !hasOpaquePixels { throw Failure.windowUnavailable }
        guard let image = result.makeImage() else { throw Failure.displayUnavailable }
        return image
    }

    private static func configuration(size: CGSize, pointer: Bool) -> SCStreamConfiguration {
        let config = SCStreamConfiguration()
        config.width = Int(size.width)
        config.height = Int(size.height)
        config.showsCursor = pointer
        config.capturesAudio = false
        config.pixelFormat = kCVPixelFormatType_32BGRA
        config.colorSpaceName = CGColorSpace.sRGB
        return config
    }

    private static func read(filter: SCContentFilter, configuration config: SCStreamConfiguration) async throws -> CGImage {
        if #available(macOS 14.0, *) {
            return try await SCScreenshotManager.captureImage(contentFilter: filter, configuration: config)
        }
        return try await firstCompleteFrame(filter: filter, config: config)
    }

    private static func firstCompleteFrame(filter: SCContentFilter, config: SCStreamConfiguration) async throws -> CGImage {
        let frames = LegacyFrameOutput()
        let stream = SCStream(filter: filter, configuration: config, delegate: frames)
        try stream.addStreamOutput(frames, type: .screen, sampleHandlerQueue: frames.queue)
        try await stream.startCapture()
        DispatchQueue.global().asyncAfter(deadline: .now() + 3) { [continuation = frames.continuation] in
            continuation.finish()
        }
        var iterator = frames.images.makeAsyncIterator()
        let image = await iterator.next()
        try? await stream.stopCapture()
        guard let image else { throw Failure.displayUnavailable }
        return image
    }
}

private final class LegacyFrameOutput: NSObject, SCStreamOutput, SCStreamDelegate {
    let queue = DispatchQueue(label: "app.richos.richglance.capture-frame")
    let images: AsyncStream<CGImage>
    let continuation: AsyncStream<CGImage>.Continuation
    private var delivered = false

    override init() {
        (images, continuation) = AsyncStream.makeStream(bufferingPolicy: .bufferingNewest(1))
        super.init()
    }

    func stream(_ stream: SCStream, didOutputSampleBuffer buffer: CMSampleBuffer, of type: SCStreamOutputType) {
        guard !delivered, type == .screen, let pixels = buffer.imageBuffer,
              let attachments = CMSampleBufferGetSampleAttachmentsArray(buffer, createIfNecessary: false) as? [[SCStreamFrameInfo: Any]],
              let status = attachments.first?[.status] as? Int, status == SCFrameStatus.complete.rawValue else { return }
        let frame = CIImage(cvPixelBuffer: pixels)
        guard let image = CIContext().createCGImage(frame, from: frame.extent) else { return }
        delivered = true
        continuation.yield(image)
        continuation.finish()
    }

    func stream(_ stream: SCStream, didStopWithError error: any Error) {
        continuation.finish()
    }
}

@MainActor
final class ScrollFrameStream {
    private let stream: SCStream
    private let output: ScrollFrameOutput
    var images: AsyncThrowingStream<CGImage, Error> { output.images }

    private init(stream: SCStream, output: ScrollFrameOutput) {
        self.stream = stream
        self.output = output
    }

    static func open(displayID: CGDirectDisplayID, size: CGSize, crop: CGRect) async throws -> ScrollFrameStream {
        let (filter, config) = try await CaptureFrame.configuration(displayID: displayID, size: size)
        try Task.checkCancellation()
        config.minimumFrameInterval = CMTime(value: 1, timescale: 10)
        let output = ScrollFrameOutput(crop: crop, displaySize: size)
        let stream = SCStream(filter: filter, configuration: config, delegate: output)
        try stream.addStreamOutput(output, type: .screen, sampleHandlerQueue: output.queue)
        try await stream.startCapture()
        let opened = ScrollFrameStream(stream: stream, output: output)
        opened.displayID = displayID
        opened.size = size
        return opened
    }

    private var displayID: CGDirectDisplayID = 0
    private var size = CGSize.zero

    /// Refresh the filter before revealing a mark created after the stream opened.
    func refreshExclusions() async throws {
        let (filter, _) = try await CaptureFrame.configuration(displayID: displayID, size: size)
        try Task.checkCancellation()
        try await stream.updateContentFilter(filter)
    }

    /// A fresh viewport through the same pixel pipeline as the frames used for stitching.
    static func snapshot(displayID: CGDirectDisplayID, size: CGSize, crop: CGRect) async throws -> CGImage {
        let captured = try await open(displayID: displayID, size: size, crop: crop)
        let timeout = Task {
            try? await Task.sleep(for: .seconds(3))
            if !Task.isCancelled { captured.output.continuation.finish() }
        }
        var iterator = captured.images.makeAsyncIterator()
        let image = try? await iterator.next()
        timeout.cancel()
        await captured.stop()
        guard let image else { throw CaptureFrame.Failure.displayUnavailable }
        return image
    }

    func stop() async {
        output.continuation.finish()
        try? await stream.stopCapture()
    }
}

private final class ScrollFrameOutput: NSObject, SCStreamOutput, SCStreamDelegate {
    let queue = DispatchQueue(label: "app.richos.richglance.scroll-frames", qos: .userInitiated)
    let images: AsyncThrowingStream<CGImage, Error>
    let continuation: AsyncThrowingStream<CGImage, Error>.Continuation
    private let crop: CGRect
    private let displaySize: CGSize

    init(crop: CGRect, displaySize: CGSize) {
        (images, continuation) = AsyncThrowingStream.makeStream(bufferingPolicy: .bufferingNewest(1))
        self.crop = crop
        self.displaySize = displaySize
    }

    func stream(_ stream: SCStream, didOutputSampleBuffer buffer: CMSampleBuffer, of type: SCStreamOutputType) {
        guard type == .screen, let pixels = buffer.imageBuffer,
              let attachments = CMSampleBufferGetSampleAttachmentsArray(buffer, createIfNecessary: false) as? [[SCStreamFrameInfo: Any]],
              attachments.first?[.status] as? Int == SCFrameStatus.complete.rawValue else { return }
        guard CGSize(width: CVPixelBufferGetWidth(pixels), height: CVPixelBufferGetHeight(pixels)) == displaySize,
              CVPixelBufferGetPixelFormatType(pixels) == kCVPixelFormatType_32BGRA else {
            continuation.finish(throwing: CaptureFrame.Failure.displayUnavailable)
            return
        }
        if let image = croppedImage(from: pixels) { continuation.yield(image) }
    }

    private func croppedImage(from pixels: CVPixelBuffer) -> CGImage? {
        let (x, y, width, height) = (Int(crop.minX), Int(crop.minY), Int(crop.width), Int(crop.height))
        guard x >= 0, y >= 0, width > 0, height > 0,
              x + width <= CVPixelBufferGetWidth(pixels), y + height <= CVPixelBufferGetHeight(pixels),
              CVPixelBufferLockBaseAddress(pixels, .readOnly) == kCVReturnSuccess else { return nil }
        defer { CVPixelBufferUnlockBaseAddress(pixels, .readOnly) }
        guard let source = CVPixelBufferGetBaseAddress(pixels) else { return nil }
        let inputStride = CVPixelBufferGetBytesPerRow(pixels)
        let outputStride = width * 4
        // ScreenCaptureKit already delivers sRGB BGRA. Copy its pixels verbatim so a new
        // stream cannot round them differently in a separate Core Image context.
        var data = Data(count: outputStride * height)
        data.withUnsafeMutableBytes { destination in
            guard let base = destination.baseAddress else { return }
            for row in 0..<height {
                base.advanced(by: row * outputStride).copyMemory(
                    from: source.advanced(by: (y + row) * inputStride + x * 4), byteCount: outputStride)
            }
        }
        guard let provider = CGDataProvider(data: data as CFData),
              let colorSpace = CGColorSpace(name: CGColorSpace.sRGB) else { return nil }
        return CGImage(width: width, height: height, bitsPerComponent: 8, bitsPerPixel: 32,
                       bytesPerRow: outputStride, space: colorSpace,
                       bitmapInfo: [.byteOrder32Little, CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedFirst.rawValue)],
                       provider: provider, decode: nil, shouldInterpolate: false, intent: .defaultIntent)
    }

    func stream(_ stream: SCStream, didStopWithError error: any Error) {
        continuation.finish(throwing: error)
    }
}
