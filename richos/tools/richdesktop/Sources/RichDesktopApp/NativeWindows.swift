import AppKit
import ApplicationServices
import RichDesktopCore

struct WindowIdentity: Hashable {
    let process: pid_t
    let launched: Date
    let number: CGWindowID
}

struct NativeWindow {
    let identity: WindowIdentity
    let application: NSRunningApplication
    let element: AXUIElement
    let title: String
    let document: URL?
    let frame: CGRect

    func currentFrame() -> CGRect? { WindowAccessibility.frame(element) }

    func isCurrent(in order: [WindowOrderEntry]) -> Bool {
        !application.isTerminated && application.launchDate == identity.launched && order.contains {
            $0.number == identity.number && $0.process == identity.process
        }
    }

    func raise() {
        AXUIElementPerformAction(element, kAXRaiseAction as CFString)
    }
}

struct WindowOrderEntry {
    let number: CGWindowID
    let process: pid_t
    let frame: CGRect
}

struct WindowImport {
    let model: WorkspaceWindow
    let item: CanvasItem
}

enum WindowAccessibility {
    static func value(_ element: AXUIElement, _ name: String) -> CFTypeRef? {
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, name as CFString, &value) == .success else { return nil }
        return value
    }

    static func frame(_ window: AXUIElement) -> CGRect? {
        guard let position = value(window, kAXPositionAttribute), CFGetTypeID(position) == AXValueGetTypeID(),
              let size = value(window, kAXSizeAttribute), CFGetTypeID(size) == AXValueGetTypeID() else { return nil }
        var point = CGPoint.zero
        var extent = CGSize.zero
        guard AXValueGetValue(position as! AXValue, .cgPoint, &point),
              AXValueGetValue(size as! AXValue, .cgSize, &extent),
              point.x.isFinite, point.y.isFinite, extent.width.isFinite, extent.height.isFinite,
              extent.width > 0, extent.height > 0 else { return nil }
        return CGRect(origin: point, size: extent)
    }

    static func move(_ window: AXUIElement, to origin: CGPoint) -> Bool {
        var point = origin
        guard point.x.isFinite, point.y.isFinite,
              let position = AXValueCreate(.cgPoint, &point) else { return false }
        return AXUIElementSetAttributeValue(window, kAXPositionAttribute as CFString, position) == .success
    }

    static func eligible(_ window: AXUIElement) -> Bool {
        guard value(window, kAXRoleAttribute) as? String == kAXWindowRole,
              value(window, kAXSubroleAttribute) as? String == kAXStandardWindowSubrole,
              value(window, kAXMinimizedAttribute) as? Bool != true,
              value(window, "AXFullScreen") as? Bool != true,
              value(window, kAXModalAttribute) as? Bool != true,
              let children = value(window, kAXChildrenAttribute) as? [AXUIElement] else { return false }
        return !children.contains { value($0, kAXRoleAttribute) as? String == kAXSheetRole }
    }

    static func order() -> [WindowOrderEntry] {
        let rows = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]] ?? []
        return rows.compactMap { row in
            guard let number = row[kCGWindowNumber as String] as? CGWindowID,
                  let pid = row[kCGWindowOwnerPID as String] as? pid_t,
                  row[kCGWindowLayer as String] as? Int == Int(CGWindowLevelForKey(.normalWindow)),
                  let bounds = row[kCGWindowBounds as String] as? [String: Any],
                  let frame = CGRect(dictionaryRepresentation: bounds as CFDictionary),
                  frame.width > 0, frame.height > 0 else { return nil }
            return WindowOrderEntry(number: number, process: pid, frame: frame)
        }
    }

    static func focusedStandardWindow(in app: NSRunningApplication, on display: CGRect) -> WindowIdentity? {
        guard let launched = app.launchDate else { return nil }
        let root = AXUIElementCreateApplication(app.processIdentifier)
        AXUIElementSetMessagingTimeout(root, 0.12)
        guard let raw = value(root, kAXFocusedWindowAttribute), CFGetTypeID(raw) == AXUIElementGetTypeID() else { return nil }
        let window = raw as! AXUIElement
        guard eligible(window), let frame = frame(window), frame.intersects(display) else { return nil }
        let windows = order().filter { $0.process == app.processIdentifier && $0.frame == frame }
        guard windows.count == 1, let match = windows.first else { return nil }
        return WindowIdentity(process: app.processIdentifier, launched: launched, number: match.number)
    }

    static func snapshot(on display: CGRect) -> [NativeWindow] {
        guard AXIsProcessTrusted() else { return [] }
        let screenStack = order().filter { $0.frame.intersects(display) && $0.process != ProcessInfo.processInfo.processIdentifier }
        let applications = NSWorkspace.shared.runningApplications.filter {
            $0.activationPolicy == .regular && !$0.isHidden && !$0.isTerminated && $0.bundleIdentifier != nil
        }
        var matches: [CGWindowID: NativeWindow] = [:]

        for app in applications {
            let windowRows = screenStack.filter { $0.process == app.processIdentifier }
            guard !windowRows.isEmpty, let launched = app.launchDate else { continue }
            let root = AXUIElementCreateApplication(app.processIdentifier)
            AXUIElementSetMessagingTimeout(root, 0.12)
            let elements = (value(root, kAXWindowsAttribute) as? [AXUIElement] ?? []).compactMap { element -> (AXUIElement, CGRect)? in
                guard eligible(element), let frame = frame(element) else { return nil }
                return (element, frame)
            }

            // A same-process geometry tie leaves the window unlinked. A title is not a durable identity.
            for row in windowRows {
                let candidates = elements.filter { $0.1 == row.frame }
                guard candidates.count == 1, let (element, frame) = candidates.first,
                      windowRows.filter({ $0.frame == frame }).count == 1 else { continue }
                let label = value(element, kAXTitleAttribute) as? String ?? ""
                let document = (value(element, kAXDocumentAttribute) as? String).flatMap(URL.init(string:)).flatMap { $0.isFileURL ? $0 : nil }
                let identity = WindowIdentity(process: app.processIdentifier, launched: launched, number: row.number)
                matches[row.number] = NativeWindow(identity: identity, application: app, element: element,
                                                   title: label.isEmpty ? (app.localizedName ?? "Window") : label,
                                                   document: document, frame: frame)
            }
        }
        return screenStack.compactMap { matches[$0.number] }
    }

    static func importable(on display: CGRect, includingUnavailable: Bool) -> [WindowImport] {
        let available = snapshot(on: display)
        var candidates = available.compactMap { window -> WindowImport? in
            guard let bundle = window.application.bundleIdentifier else { return nil }
            let source = source(for: bundle, document: window.document)
            let attachment = WorkspaceWindow.Attachment(process: window.identity.process, launched: window.identity.launched,
                                                        number: window.identity.number)
            let model = WorkspaceWindow(label: window.title, source: source, nativeSize: window.frame.size, attachment: attachment)
            let frame = window.frame.offsetBy(dx: -display.minX, dy: -display.minY)
            return WindowImport(model: model, item: .window(id: model.id, frame: frame))
        }
        guard includingUnavailable, AXIsProcessTrusted() else { return candidates }
        let apps = NSWorkspace.shared.runningApplications.filter { $0.activationPolicy == .regular && !$0.isTerminated }
        for app in apps {
            guard let bundle = app.bundleIdentifier else { continue }
            let root = AXUIElementCreateApplication(app.processIdentifier)
            AXUIElementSetMessagingTimeout(root, 0.10)
            for window in value(root, kAXWindowsAttribute) as? [AXUIElement] ?? [] {
                guard value(window, kAXSubroleAttribute) as? String == kAXStandardWindowSubrole,
                      let frame = frame(window), frame.intersects(display),
                      !available.contains(where: { CFEqual($0.element, window) }) else { continue }
                let state: WorkspaceWindow.Visibility
                if value(window, kAXMinimizedAttribute) as? Bool == true { state = .minimized }
                else if value(window, "AXFullScreen") as? Bool == true { state = .fullscreen }
                else if app.isHidden { state = .hidden }
                else { continue }
                let title = value(window, kAXTitleAttribute) as? String ?? app.localizedName ?? "Window"
                let document = (value(window, kAXDocumentAttribute) as? String).flatMap(URL.init(string:))
                let source = source(for: bundle, document: document)
                let model = WorkspaceWindow(label: title, source: source, nativeSize: frame.size, visibility: state)
                let iconRect = CGRect(x: frame.minX - display.minX, y: frame.minY - display.minY, width: 132, height: 88)
                candidates.append(WindowImport(model: model, item: .window(id: model.id, frame: iconRect)))
            }
        }
        return candidates
    }

    private static func source(for bundle: String, document: URL?) -> WindowSource {
        if let document, document.isFileURL {
            let bookmark = try? document.bookmarkData(options: [.minimalBookmark], includingResourceValuesForKeys: [.fileResourceIdentifierKey])
            return WindowSource(kind: .document, bundleIdentifier: bundle, url: document, bookmark: bookmark)
        }
        if let document, ["https", "http"].contains(document.scheme?.lowercased() ?? "") {
            return WindowSource(kind: .web, bundleIdentifier: bundle, url: document)
        }
        return WindowSource(kind: .application, bundleIdentifier: bundle)
    }
}

struct DisplayCoordinates: Equatable {
    let id: CGDirectDisplayID
    let appKitFrame: CGRect
    let appKitSafeFrame: CGRect
    let nativeFrame: CGRect

    @MainActor init?(screen: NSScreen) {
        guard let display = screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber else { return nil }
        id = display.uint32Value
        appKitFrame = screen.frame
        appKitSafeFrame = screen.visibleFrame
        nativeFrame = CGDisplayBounds(id)
    }

    var nativeSafeFrame: CGRect {
        CGRect(x: nativeFrame.minX + (appKitSafeFrame.minX - appKitFrame.minX),
               y: nativeFrame.minY + (appKitFrame.maxY - appKitSafeFrame.maxY),
               width: appKitSafeFrame.width, height: appKitSafeFrame.height)
    }

    func appKitRect(fromNative frame: CGRect) -> CGRect {
        CGRect(x: appKitFrame.minX + frame.minX - nativeFrame.minX,
               y: appKitFrame.maxY - (frame.maxY - nativeFrame.minY),
               width: frame.width, height: frame.height)
    }
}
