import AppKit
import OSLog
import RichDesktopCore

/// One visit's original documents. The key is checked independently from
/// stacking. App activation alone does not identify a document.
struct NativeOrder {
    private static let trace = Logger(subsystem: "app.richos.richdesktop", category: "placement")
    let display: CGRect
    let parent: [NativeWindow]
    let key: NativeWindow
    var visited = Set<WindowIdentity>()

    static func focused(_ w: NativeWindow) -> Bool {
        let app = AXUIElementCreateApplication(w.identity.process)
        AXUIElementSetMessagingTimeout(app, 0.12)
        guard let value = WindowAccessibility.value(app, kAXFocusedWindowAttribute) else { return false }
        return CFEqual(value, w.element)
    }

    static func capture(on display: CGRect, foreground: pid_t?) -> NativeOrder? {
        let stack = WindowAccessibility.snapshot(on: display)
        guard let first = stack.first, foreground == nil || foreground == first.identity.process,
              focused(first) else {
            trace.notice("Order capture skipped because no front document was verified")
            return nil
        }
        return NativeOrder(display: display, parent: stack, key: first)
    }

    func current() -> [NativeWindow]? {
        let live = WindowAccessibility.snapshot(on: display)
        guard live.count == parent.count, live.allSatisfy({ window in
            parent.contains { $0.identity == window.identity && CFEqual($0.element, window.element) }
        }) else { return nil }
        return live
    }

    func repairPlan(foreground: pid_t?) -> [NativeWindow]? {
        guard let live = current(), let front = live.first else {
            Self.trace.notice("Order return skipped because the live documents changed")
            return nil
        }
        guard foreground == nil || (front.identity.process == foreground && Self.focused(front) &&
                                    (front.identity == key.identity || visited.contains(front.identity))) else {
            Self.trace.notice("Order return preserved an independent or unverified front document")
            return nil
        }
        guard let ids = DockOrder.raises(from: live.map(\.identity), to: parent.map(\.identity), visited: visited) else {
            Self.trace.notice("Order return preserved an independent stack change")
            return nil
        }
        let byID = Dictionary(uniqueKeysWithValues: parent.map { ($0.identity, $0) })
        return ids.compactMap { byID[$0] }
    }

    /// Only while RichDesktop is active. Raising a passive peer when its app
    /// is already frontmost can silently give that document the keyboard.
    func reorder(_ sequence: [NativeWindow], valid: () -> Bool) -> Bool {
        let ids = Set(parent.map(\.identity))
        func stack() -> [WindowIdentity] {
            WindowAccessibility.order().compactMap { row in
                ids.first { $0.number == row.number && $0.process == row.process }
            }
        }
        var expected = stack()
        guard expected.count == ids.count else { return false }
        for w in sequence {
            guard valid(), NSRunningApplication.current.isActive, expected == stack(),
                  w.isCurrent(in: WindowAccessibility.order()), WindowAccessibility.eligible(w.element) else { return false }
            w.raise()
            expected = [w.identity] + expected.filter { $0 != w.identity }
            guard stack() == expected else { return false }
        }
        guard valid(), NSRunningApplication.current.isActive, expected == parent.map(\.identity) else { return false }
        let app = AXUIElementCreateApplication(key.identity.process)
        AXUIElementSetMessagingTimeout(app, 0.15)
        AXUIElementSetAttributeValue(app, kAXFocusedWindowAttribute as CFString, key.element)
        return true
    }

    func verified() -> Bool {
        key.application.isActive && Self.focused(key) && current()?.map(\.identity) == parent.map(\.identity)
    }
}
