import AppKit
import OSLog
import RichDesktopCore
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

    /// Keep the actual elements across the visit. Rediscovery by geometry can
    /// lose a document while WindowServer is catching up with the last move.
    /// A different intervening window must never be raised over by accident.
    func current() -> [NativeWindow]? {
        let byNumber = Dictionary(uniqueKeysWithValues: parent.map { ($0.identity.number, $0) })
        let deadline = ProcessInfo.processInfo.systemUptime + 0.35
        while true {
            let rows = WindowAccessibility.order().filter { $0.process != getpid() && $0.frame.intersects(display) }
            var live: [NativeWindow] = []
            for row in rows.prefix(parent.count) {
                guard let w = byNumber[row.number], row.process == w.identity.process else {
                    Self.trace.notice("Order return found an intervening window")
                    return nil
                }
                guard w.isCurrent(in: rows), !w.application.isHidden, WindowAccessibility.eligible(w.element),
                      let frame = w.currentFrame() else {
                    Self.trace.notice("Order return lost a retained document")
                    return nil
                }
                if !frame.dockMatches(row.frame, tolerance: 1) { break }
                live.append(w)
            }
            if live.count == parent.count { return live }
            // AX can have answered the final frame write while the compositor
            // is still moving that window. Observe both again on the placement
            // queue. No raises are allowed until all live identities agree.
            guard rows.count >= parent.count, ProcessInfo.processInfo.systemUptime < deadline else {
                Self.trace.notice("Order return could not reconcile native and accessibility frames")
                return nil
            }
            Thread.sleep(forTimeInterval: 0.012)
        }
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
            let rows = WindowAccessibility.order().filter { $0.process != getpid() && $0.frame.intersects(display) }
            return rows.prefix(ids.count).compactMap { row in
                ids.first { $0.number == row.number && $0.process == row.process }
            }
        }
        var expected = stack()
        guard expected.count == ids.count else { return false }
        for w in sequence {
            guard valid(), NSRunningApplication.current.isActive, expected == stack(),
                  w.isCurrent(in: WindowAccessibility.order()), WindowAccessibility.eligible(w.element) else { return false }
            let prior = expected
            w.raise()
            expected = [w.identity] + prior.filter { $0 != w.identity }
            let deadline = ProcessInfo.processInfo.systemUptime + 0.12
            var observed = stack()
            while observed == prior && observed != expected && valid() && ProcessInfo.processInfo.systemUptime < deadline {
                Thread.sleep(forTimeInterval: 0.006)
                observed = stack()
            }
            guard observed == expected else { return false }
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
