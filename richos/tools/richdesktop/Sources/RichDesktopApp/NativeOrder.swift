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

    static func capture(on display: CGRect, foreground: pid_t?, recent: [NativeWindow] = []) -> NativeOrder? {
        // Entry has just identified the documents for this visit. Avoid a
        // second AX scan of every app only when the entire visible stack
        // still agrees. A missing row, change of order or move forces a scan.
        let rows = WindowAccessibility.order().filter {
            $0.process != ProcessInfo.processInfo.processIdentifier && $0.frame.intersects(display)
        }
        let unchanged = !recent.isEmpty && recent.count == rows.count && zip(recent, rows).allSatisfy { window, row in
            window.frame == row.frame && window.isCurrent(in: [row])
        }
        let stack = unchanged ? recent : WindowAccessibility.snapshot(on: display)
        guard let first = stack.first, foreground == nil || foreground == first.identity.process,
              focused(first) else {
            trace.notice("Order capture skipped because no front document was verified")
            return nil
        }
        return NativeOrder(display: display, parent: stack, key: first)
    }

    private func confirmedFrame(_ window: NativeWindow) -> CGRect? {
        // Returning can immediately follow an expensive redraw. These are
        // worker reads of already captured elements, outside pointer tracking.
        AXUIElementSetMessagingTimeout(window.element, 0.6)
        defer { AXUIElementSetMessagingTimeout(window.element, 0.18) }
        return WindowAccessibility.eligibleFrame(window.element, childReadBudget: 0.6)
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
                guard w.isCurrent(in: rows), !w.application.isHidden,
                      let frame = confirmedFrame(w) else {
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

    enum Plan {
        case preserveUserChoice
        case raise(from: [WindowIdentity], windows: [NativeWindow])
    }

    func repairPlan(foreground: pid_t?) -> Plan? {
        guard let live = current(), let front = live.first else {
            Self.trace.notice("Order return skipped because the live documents changed")
            return nil
        }
        if let foreground {
            guard front.identity.process == foreground, Self.focused(front) else {
                Self.trace.notice("Order return could not verify the front document")
                return nil
            }
            if front.identity != key.identity && !visited.contains(front.identity) {
                return .preserveUserChoice
            }
        }
        guard let ids = DockOrder.raises(from: live.map(\.identity), to: parent.map(\.identity), visited: visited) else {
            Self.trace.notice("Order return preserved an independent stack change")
            return nil
        }
        let byID = Dictionary(uniqueKeysWithValues: parent.map { ($0.identity, $0) })
        return .raise(from: live.map(\.identity), windows: ids.compactMap { byID[$0] })
    }

    /// Only while RichDesktop is active. Raising a passive peer when its app
    /// is already frontmost can silently give that document the keyboard.
    func reorder(from start: [WindowIdentity], raising windows: [NativeWindow], valid: () -> Bool) -> Bool {
        let ids = Set(parent.map(\.identity))
        func stack() -> [WindowIdentity] {
            let rows = WindowAccessibility.order().filter { $0.process != getpid() && $0.frame.intersects(display) }
            return rows.prefix(ids.count).compactMap { row in
                ids.first { $0.number == row.number && $0.process == row.process }
            }
        }
        let own = AXUIElementCreateApplication(getpid())
        AXUIElementSetMessagingTimeout(own, 0.12)
        func ownsKeyboard() -> Bool {
            valid() && WindowAccessibility.value(own, kAXFrontmostAttribute) as? Bool == true
        }
        var expected = start
        for (index, w) in windows.enumerated() {
            guard ownsKeyboard() else {
                Self.trace.notice("Order return lost keyboard ownership before raise \(index)")
                return false
            }
            guard expected == stack(), w.isCurrent(in: WindowAccessibility.order()),
                  confirmedFrame(w) != nil, valid() else {
                Self.trace.notice("Order return observed a changed stack before raise \(index)")
                return false
            }
            let prior = expected
            let status = AXUIElementPerformAction(w.element, kAXRaiseAction as CFString)
            // Some apps complete the raise even when the reply reports an
            // error. Never repeat it. Require exactly the one expected change
            // and retained ownership before proceeding to the next document.
            expected = [w.identity] + prior.filter { $0 != w.identity }
            let deadline = ProcessInfo.processInfo.systemUptime + 0.35
            var observed = stack()
            while observed == prior && observed != expected && valid() && ProcessInfo.processInfo.systemUptime < deadline {
                Thread.sleep(forTimeInterval: 0.006)
                observed = stack()
            }
            guard observed == expected, ownsKeyboard() else {
                if status != .success {
                    Self.trace.notice("Order return raise \(index) failed with AX status \(status.rawValue)")
                }
                if observed == prior {
                    Self.trace.notice("Order return raise \(index) had no effect")
                } else if observed != expected {
                    Self.trace.notice("Order return raise \(index) changed additional positions")
                }
                return false
            }
        }
        guard ownsKeyboard(), expected == parent.map(\.identity), stack() == expected else { return false }
        // The last raise already placed the intended document first.
        // Setting AXFocusedWindow on a background app can leave its editor
        // without keyboard input even when the window reports as focused.
        return true
    }

    func verified() -> Bool {
        key.application.isActive && Self.focused(key) && current()?.map(\.identity) == parent.map(\.identity)
    }
}
