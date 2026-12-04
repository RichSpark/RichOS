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

    // An existing sheet can sit below the documents being borrowed.
    // Never raise across it. Remember that part of the stack only to
    // prove it stayed exactly as it was, including the sheet itself.
    private(set) var fixedTail: ArraySlice<WindowOrderEntry> = []

    static func focused(_ w: NativeWindow) -> Bool {
        let app = AXUIElementCreateApplication(w.identity.process)
        AXUIElementSetMessagingTimeout(app, 0.12)
        guard let value = WindowAccessibility.value(app, kAXFocusedWindowAttribute) else { return false }
        return CFEqual(value, w.element)
    }

    static func capture(on display: CGRect, foreground: pid_t?, recent: [NativeWindow] = []) -> NativeOrder? {
        let stack = WindowAccessibility.snapshot(on: display, reusing: recent)
        guard let first = stack.first, foreground == nil || foreground == first.identity.process,
              focused(first) else {
            trace.notice("Order capture skipped because no front document was verified")
            return nil
        }
        var result = NativeOrder(display: display, parent: stack, key: first)
        let numbers = Set(stack.map(\.identity.number))
        let rows = result.documentRows()
        if let start = rows.firstIndex(where: { !numbers.contains($0.number) }), start > 0,
           let end = rows.lastIndex(where: { numbers.contains($0.number) }), start < end,
           rows.filter({ numbers.contains($0.number) }).map(\.number) == stack.map(\.identity.number) {
            result.fixedTail = rows[start...end]
        }
        return result
    }

    private func documentRows() -> [WindowOrderEntry] {
        let rows = WindowAccessibility.order().filter { $0.process != getpid() && $0.frame.intersects(display) }
        guard !fixedTail.isEmpty else { return rows }
        guard rows.count >= fixedTail.endIndex, rows[fixedTail.indices] == fixedTail else { return [] }
        let numbers = Set(parent.map(\.identity.number))
        return Array(rows.prefix(fixedTail.startIndex)) + fixedTail.filter { numbers.contains($0.number) }
    }

    static func confirmedFrame(_ window: NativeWindow) -> CGRect? {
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
            let rows = documentRows()
            var live: [NativeWindow] = []
            for row in rows.prefix(parent.count) {
                guard let w = byNumber[row.number], row.process == w.identity.process else {
                    Self.trace.notice("Order return found an intervening window")
                    return nil
                }
                guard w.isCurrent(in: rows), !w.application.isHidden,
                      let frame = Self.confirmedFrame(w) else {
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
        guard fixedTail.isEmpty || ids.count <= fixedTail.startIndex else { return nil }
        let byID = Dictionary(uniqueKeysWithValues: parent.map { ($0.identity, $0) })
        return .raise(from: live.map(\.identity), windows: ids.compactMap { byID[$0] })
    }

    /// Only while RichDesktop is active. Raising a passive peer when its app
    /// is already frontmost can silently give that document the keyboard.
    func reorder(from start: [WindowIdentity], raising windows: [NativeWindow], valid: () -> Bool) -> Bool {
        let ids = Set(parent.map(\.identity))
        func stack() -> [WindowIdentity] {
            return documentRows().prefix(ids.count).compactMap { row in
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
                  Self.confirmedFrame(w) != nil, valid() else {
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
            // WindowServer can publish an intermediate order during a raise.
            // Observe only. The next write still requires the exact stack,
            // unchanged input ownership and a fresh identity check.
            while observed != expected && valid() && ProcessInfo.processInfo.systemUptime < deadline {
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
