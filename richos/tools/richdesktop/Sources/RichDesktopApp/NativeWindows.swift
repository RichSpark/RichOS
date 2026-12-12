import AppKit
import Darwin
import ApplicationServices
import RichDesktopCore

extension NSRunningApplication {
    /// Finder can be registered without an AppKit launch date. Preserve
    /// existing attachment dates when available. Otherwise require the
    /// actual start time of this user's still-running process.
    var windowLaunchDate: Date? {
        if let launchDate { return launchDate }
        guard !isTerminated, processIdentifier > 1 else { return nil }
        var info = proc_bsdinfo()
        let size = Int32(MemoryLayout<proc_bsdinfo>.size)
        guard proc_pidinfo(processIdentifier, PROC_PIDTBSDINFO, 0, &info, size) == size,
              info.pbi_uid == getuid(), info.pbi_start_tvsec > 0, !isTerminated else { return nil }
        return Date(timeIntervalSince1970: Double(info.pbi_start_tvsec) + Double(info.pbi_start_tvusec) / 1_000_000)
    }
}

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

    var displayName: String {
        let app = application.localizedName ?? "Window"
        return title.isEmpty || title == app ? app : app + " · " + title
    }

    func currentFrame() -> CGRect? { WindowAccessibility.frame(element) }

    func isCurrent(in order: [WindowOrderEntry]) -> Bool {
        !application.isTerminated && application.windowLaunchDate == identity.launched && order.contains {
            $0.number == identity.number && $0.process == identity.process
        }
    }

    func raise() {
        AXUIElementPerformAction(element, kAXRaiseAction as CFString)
    }
}

struct WindowOrderEntry: Equatable {
    let number: CGWindowID
    let process: pid_t
    let frame: CGRect
}

enum DesktopWindowAccess: Equatable, Sendable {
    case available, dialog, fullscreen, unavailable

    var reason: String? {
        switch self {
        case .available: nil
        case .dialog: "has a dialog open. Close it first."
        case .fullscreen: "is full screen. Exit full screen first."
        case .unavailable: "could not be controlled."
        }
    }
}

struct MinimizedWindow: Identifiable {
    let id = UUID()
    let application: NSRunningApplication
    let launched: Date
    let element: AXUIElement
    let title: String
    let frame: CGRect?
    let number: CGWindowID?

    func restore() -> Bool {
        guard application.windowLaunchDate == launched,
              WindowAccessibility.value(element, kAXMinimizedAttribute) as? Bool == true else { return false }
        let restored = AXUIElementSetAttributeValue(element, kAXMinimizedAttribute as CFString, kCFBooleanFalse) == .success
        if restored { AXUIElementPerformAction(element, kAXRaiseAction as CFString) }
        return restored
    }
}

struct WindowImport {
    let model: WorkspaceWindow
    let item: CanvasItem
}

enum WindowAccessibility {
    // The visible window list alone does not establish common stage
    // membership. Keep explicit single-document access in preview mode.
    static var stageManagerEnabled: Bool {
        CFPreferencesCopyAppValue("GloballyEnabled" as CFString, "com.apple.WindowManager" as CFString) as? Bool == true
    }

    static func value(_ element: AXUIElement, _ name: String) -> CFTypeRef? {
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, name as CFString, &value) == .success else { return nil }
        return value
    }

    static func frame(_ window: AXUIElement) -> CGRect? {
        guard let position = value(window, kAXPositionAttribute), let size = value(window, kAXSizeAttribute) else { return nil }
        return frame(position: position, size: size)
    }

    private static func frame(position: CFTypeRef, size: CFTypeRef) -> CGRect? {
        guard CFGetTypeID(position) == AXValueGetTypeID(), CFGetTypeID(size) == AXValueGetTypeID() else { return nil }
        var point = CGPoint.zero
        var extent = CGSize.zero
        guard AXValueGetValue(position as! AXValue, .cgPoint, &point),
              AXValueGetValue(size as! AXValue, .cgSize, &extent),
              point.x.isFinite, point.y.isFinite, extent.width.isFinite, extent.height.isFinite,
              extent.width > 0, extent.height > 0 else { return nil }
        return CGRect(origin: point, size: extent)
    }

    private static func sameGeometry(_ lhs: CGRect, _ rhs: CGRect) -> Bool {
        abs(lhs.minX - rhs.minX) <= 1 && abs(lhs.minY - rhs.minY) <= 1
            && abs(lhs.width - rhs.width) <= 1 && abs(lhs.height - rhs.height) <= 1
    }

    static func move(_ window: AXUIElement, to origin: CGPoint) -> Bool {
        var point = origin
        guard !stageManagerEnabled, point.x.isFinite, point.y.isFinite,
              let position = AXValueCreate(.cgPoint, &point) else { return false }
        return AXUIElementSetAttributeValue(window, kAXPositionAttribute as CFString, position) == .success
    }

    static func resize(_ window: AXUIElement, to size: CGSize) -> Bool {
        var value = size
        guard !stageManagerEnabled, size.width.isFinite, size.height.isFinite, size.width > 0, size.height > 0,
              let extent = AXValueCreate(.cgSize, &value) else { return false }
        return AXUIElementSetAttributeValue(window, kAXSizeAttribute as CFString, extent) == .success
    }

    static func eligible(_ window: AXUIElement) -> Bool {
        eligibleFrame(window) != nil
    }

    /// One app round trip for the window itself. A failed read must never
    /// look like a negative flag. Some apps omit optional window attributes.
    static func eligibleFrame(_ window: AXUIElement, childReadBudget: TimeInterval? = nil,
                              ownerDeadline: TimeInterval? = nil) -> CGRect? {
        let names = [kAXRoleAttribute, kAXSubroleAttribute, kAXPositionAttribute, kAXSizeAttribute,
                     kAXChildrenAttribute, kAXMinimizedAttribute, "AXFullScreen", kAXModalAttribute]
        var result: CFArray?
        guard AXUIElementCopyMultipleAttributeValues(window, names as CFArray, [], &result) == .success,
              let fields = result as? [AnyObject], fields.count == names.count,
              fields[0] as? String == kAXWindowRole, fields[1] as? String == kAXStandardWindowSubrole,
              let rect = frame(position: fields[2], size: fields[3]),
              let children = fields[4] as? [AXUIElement] else { return nil }
        for flag in fields.dropFirst(5) {
            if let enabled = flag as? Bool {
                if enabled { return nil }
            } else if CFGetTypeID(flag) != CFNullGetTypeID() {
                var error = AXError.failure
                guard CFGetTypeID(flag) == AXValueGetTypeID(),
                      AXValueGetValue(flag as! AXValue, .axError, &error),
                      error == .attributeUnsupported || error == .noValue else { return nil }
            }
        }
        // The system-wide hit test uses a short timeout. AX returns fresh
        // child elements here, so the window's placement timeout does not
        // cover their role queries. Share one redraw allowance across the
        // whole sheet check on placement and background window reads.
        let deadline = ownerDeadline ?? childReadBudget.map { ProcessInfo.processInfo.systemUptime + $0 }
        for child in children {
            if let deadline {
                let remaining = deadline - ProcessInfo.processInfo.systemUptime
                guard remaining > 0 else { return nil }
                AXUIElementSetMessagingTimeout(child, Float(remaining))
            }
            guard let role = value(child, kAXRoleAttribute) as? String, role != kAXSheetRole else { return nil }
        }
        return rect
    }

    private static func entry(_ row: [String: Any]) -> WindowOrderEntry? {
        guard let number = row[kCGWindowNumber as String] as? CGWindowID,
              let pid = row[kCGWindowOwnerPID as String] as? pid_t,
              row[kCGWindowLayer as String] as? Int == Int(CGWindowLevelForKey(.normalWindow)),
              let bounds = row[kCGWindowBounds as String] as? [String: Any],
              let frame = CGRect(dictionaryRepresentation: bounds as CFDictionary),
              frame.width > 0, frame.height > 0 else { return nil }
        return WindowOrderEntry(number: number, process: pid, frame: frame)
    }

    static func row(_ number: CGWindowID) -> WindowOrderEntry? {
        let rows = CGWindowListCopyWindowInfo(.optionIncludingWindow, number) as? [[String: Any]]
        guard let row = rows?.first, row[kCGWindowIsOnscreen as String] as? Bool == true else { return nil }
        return entry(row)
    }

    static func order() -> [WindowOrderEntry] {
        let rows = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]] ?? []
        return rows.compactMap(entry)
    }

    static func windowNumbers() -> Set<CGWindowID>? {
        guard let rows = CGWindowListCopyWindowInfo(.optionAll, kCGNullWindowID) as? [[String: Any]] else { return nil }
        return Set(rows.compactMap { $0[kCGWindowNumber as String] as? CGWindowID })
    }

    static func desktopAccess(to row: WindowOrderEntry) -> DesktopWindowAccess {
        guard Self.row(row.number) == row else { return .unavailable }
        let deadline = ProcessInfo.processInfo.systemUptime + 0.15
        func setDeadline(on element: AXUIElement) -> Bool {
            let remaining = deadline - ProcessInfo.processInfo.systemUptime
            guard remaining > 0 else { return false }
            AXUIElementSetMessagingTimeout(element, Float(remaining))
            return true
        }
        let root = AXUIElementCreateApplication(row.process)
        guard setDeadline(on: root), let all = value(root, kAXWindowsAttribute) as? [AXUIElement] else { return .unavailable }
        var matches: [AXUIElement] = []
        for element in all {
            guard setDeadline(on: element) else { return .unavailable }
            if let geometry = frame(element), sameGeometry(row.frame, geometry) { matches.append(element) }
        }
        guard matches.count == 1, let window = matches.first, setDeadline(on: window) else { return .unavailable }
        if value(window, "AXFullScreen") as? Bool == true { return .fullscreen }
        if value(window, kAXModalAttribute) as? Bool == true || value(window, kAXRoleAttribute) as? String == kAXSheetRole {
            return .dialog
        }
        for child in value(window, kAXChildrenAttribute) as? [AXUIElement] ?? [] {
            guard setDeadline(on: child) else { return .unavailable }
            if value(child, kAXRoleAttribute) as? String == kAXSheetRole { return .dialog }
        }
        if let raw = value(root, kAXFocusedWindowAttribute), CFGetTypeID(raw) == AXUIElementGetTypeID() {
            let focused = raw as! AXUIElement
            if setDeadline(on: focused), value(focused, kAXModalAttribute) as? Bool == true,
               value(focused, kAXSubroleAttribute) as? String == kAXDialogSubrole { return .dialog }
        }
        return eligibleFrame(window, ownerDeadline: deadline) == nil ? .unavailable : .available
    }

    static func focusedStandardWindow(in app: NSRunningApplication, on display: CGRect) -> WindowIdentity? {
        guard let launched = app.windowLaunchDate else { return nil }
        let root = AXUIElementCreateApplication(app.processIdentifier)
        AXUIElementSetMessagingTimeout(root, 0.12)
        guard let raw = value(root, kAXFocusedWindowAttribute), CFGetTypeID(raw) == AXUIElementGetTypeID() else { return nil }
        let window = raw as! AXUIElement
        guard let frame = eligibleFrame(window), frame.intersects(display) else { return nil }
        let windows = order().filter { $0.process == app.processIdentifier && sameGeometry($0.frame, frame) }
        guard windows.count == 1, let match = windows.first else { return nil }
        return WindowIdentity(process: app.processIdentifier, launched: launched, number: match.number)
    }

    // Text input can add WindowServer surfaces over the focused editor.
    // They may stay above the backdrop, but are never document candidates.
    // Check the owner's complete AX window list before excluding any row.
    static func inputSurfaces(over focused: WindowIdentity) -> Set<WindowIdentity> {
        let stack = order().filter { $0.process == focused.process }
        guard let index = stack.firstIndex(where: { $0.number == focused.number }), index > 0 else { return [] }
        let document = stack[index].frame
        let app = AXUIElementCreateApplication(focused.process)
        AXUIElementSetMessagingTimeout(app, 0.12)
        guard let windows = value(app, kAXWindowsAttribute) as? [AXUIElement] else { return [] }
        let frames = windows.compactMap(frame)
        guard frames.count == windows.count, frames.contains(where: { sameGeometry($0, document) }) else { return [] }
        return Set(stack[..<index].compactMap { row in
            guard document.contains(CGPoint(x: row.frame.midX, y: row.frame.midY)),
                  !frames.contains(where: { sameGeometry($0, row.frame) }) else { return nil }
            return WindowIdentity(process: focused.process, launched: focused.launched, number: row.number)
        })
    }

    static func hasAttachedTransient(_ members: [NativeWindow], in application: NSRunningApplication) -> Bool {
        let selected = members.filter { $0.identity.process == application.processIdentifier }
        guard !selected.isEmpty else { return false }
        for window in selected {
            let children = value(window.element, kAXChildrenAttribute) as? [AXUIElement] ?? []
            if children.contains(where: { value($0, kAXRoleAttribute) as? String == kAXSheetRole }) {
                return true
            }
        }
        let root = AXUIElementCreateApplication(application.processIdentifier)
        AXUIElementSetMessagingTimeout(root, 0.10)
        guard let raw = value(root, kAXFocusedWindowAttribute), CFGetTypeID(raw) == AXUIElementGetTypeID() else { return false }
        let focused = raw as! AXUIElement
        let role = value(focused, kAXRoleAttribute) as? String
        let modal = value(focused, kAXModalAttribute) as? Bool == true
        return role == kAXSheetRole || modal && value(focused, kAXSubroleAttribute) as? String == kAXDialogSubrole
    }

    static func userMinimizedWindows(owners: Set<pid_t>? = nil) -> [MinimizedWindow] {
        guard AXIsProcessTrusted() else { return [] }
        let rows = (CGWindowListCopyWindowInfo([.optionAll, .excludeDesktopElements], kCGNullWindowID)
                    as? [[String: Any]] ?? []).compactMap(entry)
        let apps = NSWorkspace.shared.runningApplications.filter {
            $0.activationPolicy == .regular && $0.processIdentifier != ProcessInfo.processInfo.processIdentifier &&
                (owners?.contains($0.processIdentifier) ?? true)
        }
        var result: [MinimizedWindow] = []
        for app in apps {
            guard !app.isHidden, let launched = app.windowLaunchDate else { continue }
            let root = AXUIElementCreateApplication(app.processIdentifier)
            AXUIElementSetMessagingTimeout(root, 0.10)
            let own = rows.filter { $0.process == app.processIdentifier }
            for window in value(root, kAXWindowsAttribute) as? [AXUIElement] ?? [] {
                guard value(window, kAXMinimizedAttribute) as? Bool == true else { continue }
                let title = (value(window, kAXTitleAttribute) as? String).flatMap { $0.isEmpty ? nil : $0 }
                    ?? app.localizedName ?? "Window"
                let geometry = frame(window)
                let matches = geometry.map { rect in own.filter { sameGeometry(rect, $0.frame) } } ?? []
                let number = matches.count == 1 ? matches.first?.number : nil
                result.append(MinimizedWindow(application: app, launched: launched, element: window,
                                              title: title, frame: geometry, number: number))
            }
        }
        return result
    }

    static func savedVisibility(_ members: [WorkspaceWindow],
                                known: [WindowIdentity: NativeWindow]) -> [UUID: WorkspaceWindow.Visibility] {
        guard AXIsProcessTrusted(), !members.isEmpty else { return [:] }
        let owners = Set(members.compactMap { $0.attachment?.process })
        let minimized = Set(userMinimizedWindows(owners: owners).compactMap { entry -> WindowIdentity? in
            guard let number = entry.number else { return nil }
            return WindowIdentity(process: entry.application.processIdentifier, launched: entry.launched, number: number)
        })
        let all = windowNumbers()
        let visible = Set(order().map(\.number))
        var result: [UUID: WorkspaceWindow.Visibility] = [:]
        for member in members {
            guard let app = NSRunningApplication.runningApplications(withBundleIdentifier: member.source.bundleIdentifier).first else {
                result[member.id] = .closed
                continue
            }
            if app.isHidden {
                result[member.id] = .hidden
                continue
            }
            guard let attachment = member.attachment else { continue }
            if attachment.launched != app.windowLaunchDate || attachment.process != app.processIdentifier ||
                all?.contains(attachment.number) == false {
                result[member.id] = .closed
            } else if let window = known[attachment.identity], let state = visibility(of: window) {
                result[member.id] = state
            } else if minimized.contains(attachment.identity) {
                result[member.id] = .minimized
            } else if all?.contains(attachment.number) == true && !visible.contains(attachment.number) {
                result[member.id] = .offSpace
            }
        }
        return result
    }

    static func restoreMinimized(_ item: WorkspaceWindow) -> Bool {
        guard let owner = NSRunningApplication.runningApplications(withBundleIdentifier: item.source.bundleIdentifier).first else { return false }
        let root = AXUIElementCreateApplication(owner.processIdentifier)
        AXUIElementSetMessagingTimeout(root, 0.10)
        let windows = value(root, kAXWindowsAttribute) as? [AXUIElement] ?? []
        let exact = windows.filter { window in
            guard value(window, kAXMinimizedAttribute) as? Bool == true else { return false }
            if let original = item.source.url {
                return (value(window, kAXDocumentAttribute) as? String).flatMap(URL.init(string:)) == original
            }
            guard let attach = item.attachment, attach.process == owner.processIdentifier, attach.launched == owner.windowLaunchDate,
                  let bounds = frame(window) else { return false }
            let rows = CGWindowListCopyWindowInfo([.optionAll, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]] ?? []
            let sameGeometry = rows.filter { row in
                guard row[kCGWindowOwnerPID as String] as? pid_t == attach.process,
                      let dictionary = row[kCGWindowBounds as String] as? [String: Any] else { return false }
                return CGRect(dictionaryRepresentation: dictionary as CFDictionary) == bounds
            }
            return sameGeometry.count == 1 && sameGeometry.first?[kCGWindowNumber as String] as? CGWindowID == attach.number
        }
        guard exact.count == 1, let window = exact.first else { return false }
        return AXUIElementSetAttributeValue(window, kAXMinimizedAttribute as CFString, kCFBooleanFalse) == .success
    }

    static func visibility(of window: NativeWindow) -> WorkspaceWindow.Visibility? {
        if window.application.isTerminated || window.application.windowLaunchDate != window.identity.launched { return .closed }
        if window.application.isHidden { return .hidden }
        if value(window.element, kAXMinimizedAttribute) as? Bool == true { return .minimized }
        if value(window.element, "AXFullScreen") as? Bool == true { return .fullscreen }
        var role: CFTypeRef?
        let status = AXUIElementCopyAttributeValue(window.element, kAXRoleAttribute as CFString, &role)
        if status == .invalidUIElement { return .closed }
        return status == .success ? .offSpace : nil
    }

    static func restoreMinimized(_ window: NativeWindow) -> Bool {
        guard visibility(of: window) == .minimized else { return false }
        return AXUIElementSetAttributeValue(window.element, kAXMinimizedAttribute as CFString, kCFBooleanFalse) == .success
    }

    static func visibleStack(on display: CGRect) -> [WindowOrderEntry] {
        let owner = ProcessInfo.processInfo.processIdentifier
        return order().filter { $0.frame.intersects(display) && $0.process != owner }
    }

    /// An icon can be on a different display from the exact window it represents.
    static func restoredWindows(_ windows: [NativeWindow], addingTo snapshot: [NativeWindow],
                                lookup: (CGWindowID) -> WindowOrderEntry? = row,
                                readFrame: (NativeWindow) -> CGRect? = { window in
        guard !window.application.isHidden, !window.application.isTerminated,
              window.application.windowLaunchDate == window.identity.launched else { return nil }
        return eligibleFrame(window.element)
    }) -> [NativeWindow] {
        let present = Set(snapshot.map(\.identity))
        let restored = windows.compactMap { window -> NativeWindow? in
            guard !present.contains(window.identity), let row = lookup(window.identity.number),
                  row.number == window.identity.number, row.process == window.identity.process,
                  let frame = readFrame(window), sameGeometry(frame, row.frame) else { return nil }
            return NativeWindow(identity: window.identity, application: window.application, element: window.element,
                                title: window.title, document: window.document, frame: row.frame)
        }
        return snapshot + restored
    }

    static func visibleMatches(in stack: [WindowOrderEntry], applications: [NSRunningApplication],
                                       timeout: Float, excluding pressed: NativeWindow? = nil,
                                       includeSources: Bool = true, boundOwnerReads: Bool = false) -> [CGWindowID: NativeWindow] {
        let rowsByProcess = Dictionary(grouping: stack, by: \.process)
        var matches: [CGWindowID: NativeWindow] = [:]
        for app in applications {
            guard let windowRows = rowsByProcess[app.processIdentifier], let launched = app.windowLaunchDate else { continue }
            let root = AXUIElementCreateApplication(app.processIdentifier)
            AXUIElementSetMessagingTimeout(root, timeout)
            // A timeout on the application alone leaves newly returned
            // windows and children on the short hit-test timeout. Share
            // one allowance across that owner on background reads.
            let deadline = boundOwnerReads ? ProcessInfo.processInfo.systemUptime + Double(timeout) : nil
            let elements = (value(root, kAXWindowsAttribute) as? [AXUIElement] ?? []).compactMap { element -> (AXUIElement, CGRect)? in
                if let pressed, CFEqual(pressed.element, element) { return nil }
                if let deadline {
                    let remaining = deadline - ProcessInfo.processInfo.systemUptime
                    guard remaining > 0 else { return nil }
                    AXUIElementSetMessagingTimeout(element, Float(remaining))
                }
                guard let frame = eligibleFrame(element, ownerDeadline: deadline) else { return nil }
                return (element, frame)
            }

            // A same-process geometry tie leaves the window unlinked. A title is not a durable identity.
            for row in windowRows {
                let candidates = elements.filter { sameGeometry($0.1, row.frame) }
                guard candidates.count == 1, let (element, frame) = candidates.first,
                      windowRows.filter({ sameGeometry($0.frame, frame) }).count == 1 else { continue }
                // A drag needs identity and geometry only. Keep document
                // lookups out of ordinary title-bar clicks and movements.
                let label = includeSources && pressed == nil ? (value(element, kAXTitleAttribute) as? String ?? "") : ""
                let document = (includeSources && pressed == nil ? value(element, kAXDocumentAttribute) as? String : nil).flatMap(URL.init(string:))
                    .flatMap { $0.isFileURL || ["https", "http"].contains($0.scheme?.lowercased() ?? "") ? $0 : nil }
                let identity = WindowIdentity(process: app.processIdentifier, launched: launched, number: row.number)
                matches[row.number] = NativeWindow(identity: identity, application: app, element: element,
                                                   title: label.isEmpty ? (app.localizedName ?? "Window") : label,
                                                   document: document, frame: frame)
            }
        }
        return matches
    }

    private static func visibleApplications() -> [NSRunningApplication] {
        NSWorkspace.shared.runningApplications.filter {
            $0.activationPolicy == .regular && !$0.isHidden && !$0.isTerminated && $0.bundleIdentifier != nil
        }
    }

    /// For an all-icon sweep the picture holds the original, reachable
    /// frames. Match the parking frames in WindowServer order instead.
    static func parkedStack(_ rows: [WindowOrderEntry], windows: [NativeWindow],
                            frames: [WindowIdentity: CGRect]) -> [NativeWindow]? {
        guard !frames.isEmpty, rows.count == frames.count, windows.count == rows.count else { return nil }
        var remaining = frames
        var ordered: [NativeWindow] = []
        for row in rows {
            guard let window = windows.first(where: { $0.identity.number == row.number }),
                  window.isCurrent(in: [row]), !window.application.isHidden,
                  remaining.removeValue(forKey: window.identity) == row.frame else { return nil }
            ordered.append(NativeWindow(identity: window.identity, application: window.application,
                                        element: window.element, title: window.title, document: window.document,
                                        frame: row.frame))
        }
        return ordered
    }

    /// Reuse exact retained elements only while the complete native stack
    /// still matches the picture. Placement checks each participating element
    /// for eligibility and its current frame again before any write. Order
    /// repair independently verifies retained bystanders before touching them.
    static func snapshot(on display: CGRect, reusing recent: [NativeWindow],
                         parked: [WindowIdentity: CGRect] = [:]) -> [NativeWindow] {
        guard !recent.isEmpty, AXIsProcessTrusted() else { return snapshot(on: display) }
        let rows = visibleStack(on: display)
        if let ordered = parkedStack(rows, windows: recent, frames: parked) { return ordered }
        guard rows.count == recent.count, zip(recent, rows).allSatisfy({ window, row in
            !window.application.isHidden && window.frame == row.frame && window.isCurrent(in: [row])
        }) else { return snapshot(on: display, retaining: recent) }
        return recent
    }

    static func snapshot(on display: CGRect, excluding pressed: NativeWindow? = nil,
                         retaining known: [NativeWindow] = []) -> [NativeWindow] {
        guard AXIsProcessTrusted() else { return [] }
        // A native drag has already identified its own row and AX element
        // by hit testing. Remove both before matching the stationary windows.
        // Any remaining tie still fails closed.
        let stack = visibleStack(on: display).filter { $0.number != pressed?.identity.number }
        var matches = visibleMatches(in: stack, applications: visibleApplications(), timeout: 0.12, excluding: pressed)
        // Exactly overlapping folders can defeat discovery by geometry.
        // Fill a missing row only from its previously verified live element.
        // Emit every match in the same WindowServer order, including ties.
        for window in known {
            let number = window.identity.number
            guard matches[number] == nil, !window.application.isHidden,
                  let row = stack.first(where: { $0.number == number }), window.isCurrent(in: [row]),
                  let frame = eligibleFrame(window.element), sameGeometry(frame, row.frame),
                  !matches.values.contains(where: { CFEqual($0.element, window.element) }) else { continue }
            matches[number] = NativeWindow(identity: window.identity, application: window.application, element: window.element,
                                          title: window.title, document: window.document, frame: row.frame)
        }
        return stack.compactMap { matches[$0.number] }
    }

    private static func discoverVisibleWindows(on display: CGRect) -> [NativeWindow] {
        let span = DesktopTiming.Span()
        let apps = visibleApplications()
        let processes = Set(apps.map(\.processIdentifier))
        let stack = visibleStack(on: display).filter { processes.contains($0.process) }
        var matches = visibleMatches(in: stack, applications: apps, timeout: 0.12)
        DesktopTiming.record(.windowImport, span: span, outcome: matches.count == stack.count ? .complete : .issues,
                             total: stack.count, confirmed: matches.count)

        // An initial AX read can be incomplete even though WindowServer has the windows.
        // Recheck only their owners once, with current geometry and time for an app that is still launching.
        let currentApps = visibleApplications()
        let currentProcesses = Set(currentApps.map(\.processIdentifier))
        let current = visibleStack(on: display).filter { currentProcesses.contains($0.process) }
        let currentRows = Dictionary(grouping: current, by: \.process)
        func currentMatch(for row: WindowOrderEntry) -> NativeWindow? {
            guard let match = matches[row.number], match.identity.process == row.process,
                  !match.application.isTerminated, match.application.windowLaunchDate == match.identity.launched,
                  sameGeometry(match.frame, row.frame),
                  currentRows[row.process]?.filter({ sameGeometry(match.frame, $0.frame) }).count == 1 else { return nil }
            return match
        }
        let unresolved = current.filter { currentMatch(for: $0) == nil }
        if !unresolved.isEmpty {
            let retry = DesktopTiming.Span()
            let owners = Set(unresolved.map(\.process))
            let retryRows = current.filter { owners.contains($0.process) }
            let retried = visibleMatches(in: retryRows, applications: currentApps.filter { owners.contains($0.processIdentifier) },
                                         timeout: 0.75, boundOwnerReads: true)
            matches.merge(retried) { _, latest in latest }
            let recovered = unresolved.filter { retried[$0.number] != nil }.count
            DesktopTiming.record(.windowImportRetry, span: retry, outcome: recovered == unresolved.count ? .complete : .issues,
                                 total: unresolved.count, confirmed: recovered)
        }
        return current.compactMap { currentMatch(for: $0) }
    }

    static func importable(on display: CGRect) -> [WindowImport] {
        guard AXIsProcessTrusted() else { return [] }
        let available = discoverVisibleWindows(on: display)
        var candidates = available.compactMap { window -> WindowImport? in
            guard let bundle = window.application.bundleIdentifier else { return nil }
            let source = source(for: bundle, document: window.document)
            let attachment = WorkspaceWindow.Attachment(process: window.identity.process, launched: window.identity.launched,
                                                        number: window.identity.number)
            let model = WorkspaceWindow(label: window.title, source: source, nativeSize: window.frame.size, attachment: attachment)
            let frame = window.frame.offsetBy(dx: -display.minX, dy: -display.minY)
            return WindowImport(model: model, item: .window(id: model.id, frame: frame))
        }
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

    static func source(for bundle: String, document: URL?) -> WindowSource {
        var source = WindowSource.reference(for: bundle, document: document)
        if source.kind == .document {
            source.bookmark = try? source.url?.bookmarkData(options: [.minimalBookmark], includingResourceValuesForKeys: [.fileResourceIdentifierKey])
        }
        return source
    }
}

struct DisplayCoordinates: Equatable {
    let id: CGDirectDisplayID
    // A change in backing scale invalidates pixel rounding even when
    // the logical display and usable rectangles stay exactly the same.
    let scale: CGFloat
    let appKitFrame: CGRect
    let appKitSafeFrame: CGRect
    let nativeFrame: CGRect

    @MainActor init?(screen: NSScreen) {
        guard let display = screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber else { return nil }
        id = display.uint32Value
        scale = screen.backingScaleFactor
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

    func nativeRect(fromAppKit frame: CGRect) -> CGRect {
        CGRect(x: nativeFrame.minX + frame.minX - appKitFrame.minX,
               y: nativeFrame.minY + appKitFrame.maxY - frame.maxY,
               width: frame.width, height: frame.height)
    }
}
