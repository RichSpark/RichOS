import AppKit
import ApplicationServices
import OSLog
import RichDesktopCore

/// The input path can withdraw consent while an app is answering an AX request.
/// A new user claim also excludes that window from repair, even at the same frame.
final class DockWritePermit: @unchecked Sendable {
    private let lock = NSLock()
    private var stopped = false
    private var contextLost = false
    private var claimed = Set<WindowIdentity>()

    func cancel() { lock.withLock { stopped = true } }

    // A click can land after the last write but before WindowServer shows
    // the frame that AX already reports. Stop further placement writes and
    // let the worker verify both sources. Repair may still return unchanged
    // peers, but must leave the clicked window alone.
    func claim(_ window: WindowIdentity) {
        lock.withLock { _ = claimed.insert(window) }
    }

    var mayPlace: Bool { lock.withLock { !stopped && claimed.isEmpty } }

    var canRead: Bool { lock.withLock { !contextLost } }

    func leaveContext() {
        lock.withLock {
            stopped = true
            contextLost = true
        }
    }

    var active: Bool { lock.withLock { !stopped } }
    func owns(_ id: WindowIdentity) -> Bool { lock.withLock { !contextLost && !claimed.contains(id) } }
}

struct DockPlacement {
    struct Refusal {
        let id: UUID
        let requested: CGSize
        let observed: CGSize
        let cell: CGSize?
    }

    struct Result {
        var sizes: [UUID: DockSizing] = [:]
        var accepted: [UUID: CGRect]?
        var refusal: Refusal?
        var adjusted: DockChange?
        var unrestored = Set<UUID>()
    }

    let windows: [UUID: NativeWindow]
    /// Native source movement between press and release belongs to this operation.
    let released: [UUID: CGRect]
    let original: [UUID: CGRect]
    let desired: [UUID: CGRect]
    let safe: CGRect
    let tolerance: CGFloat
    let permit: DockWritePermit
    var titleEndpoint: (id: UUID, frame: CGRect)?
    var groups: [DockLayout] = []
    var sizes: [UUID: DockSizing] = [:]
    var allowsRedraw = false
    var returning = false
    var correction: (([Refusal]) -> DockChange?)? = nil

    func matchesNativeFrames(_ frames: [UUID: CGRect]) -> Bool {
        let stack = WindowAccessibility.order()
        return frames.keys == original.keys && frames.allSatisfy { id, frame in
            guard let w = windows[id], w.isCurrent(in: stack) else { return false }
            return stack.first { $0.number == w.identity.number }?.frame == frame
        }
    }

    private var replyBudget: TimeInterval { allowsRedraw ? 1.6 : 0.6 }

    // One check for both forms of delayed presentation. The app and
    // WindowServer can disagree during animation, or both can still show
    // the old frame after an acknowledged move. Wait only while necessary
    // on the placement worker. Never resend the write or accept a guess.
    private func live(_ id: UUID, movingFrom prior: CGRect? = nil) -> CGRect? {
        guard let w = windows[id], permit.canRead, AXIsProcessTrusted() else { return nil }
        var deadline: TimeInterval?
        while true {
            guard permit.canRead, !w.application.isHidden,
                  let frame = WindowAccessibility.eligibleFrame(w.element, childReadBudget: replyBudget),
                  let row = WindowAccessibility.row(w.identity.number),
                  w.isCurrent(in: [row]), AXIsProcessTrusted(), permit.canRead else { return nil }
            let agrees = frame == row.frame
            if agrees && frame != prior { return frame }
            let now = ProcessInfo.processInfo.systemUptime
            if let deadline {
                guard now < deadline else { return agrees ? frame : nil }
            } else {
                deadline = now + replyBudget
            }
            Thread.sleep(forTimeInterval: 0.006)
        }
    }

    /// An app can briefly stop answering after it reports a clamped size.
    /// Only retry reads on the placement worker. Recheck the exact element,
    /// native geometry and ownership on every attempt. Never repeat a write.
    private func rereadForRepair(_ id: UUID, until deadline: TimeInterval) -> CGRect? {
        guard let window = windows[id] else { return nil }
        while ProcessInfo.processInfo.systemUptime < deadline, permit.owns(window.identity),
              AXIsProcessTrusted(), !window.application.isTerminated, !window.application.isHidden,
              WindowAccessibility.row(window.identity.number)?.process == window.identity.process {
            Thread.sleep(forTimeInterval: 0.04)
            if let frame = live(id) { return frame }
        }
        return nil
    }

    /// Some text grids expose a cell rectangle through public Accessibility
    /// geometry. Ask only after a real refusal. Never request a string, value,
    /// selection or character. Treat this as a hint until actual sizes agree.
    private func cellHint(_ window: AXUIElement) -> CGSize? {
        let deadline = ProcessInfo.processInfo.systemUptime + 0.045
        var pending = [window]
        for _ in 0..<32 {
            guard permit.active, ProcessInfo.processInfo.systemUptime < deadline, !pending.isEmpty else { return nil }
            let item = pending.removeFirst()
            guard let role = WindowAccessibility.value(item, kAXRoleAttribute) as? String else { continue }
            if role == kAXTextAreaRole {
                var range = CFRange(location: 0, length: 1)
                var bounds: CFTypeRef?
                var rect = CGRect.zero
                guard let parameter = AXValueCreate(.cfRange, &range),
                      AXUIElementCopyParameterizedAttributeValue(item, kAXBoundsForRangeParameterizedAttribute as CFString,
                                                                  parameter, &bounds) == .success,
                      let bounds, CFGetTypeID(bounds) == AXValueGetTypeID(),
                      AXValueGetValue(bounds as! AXValue, .cgRect, &rect),
                      rect.width >= 2, rect.height >= 2 else { return nil }
                return rect.size
            }
            guard [kAXWindowRole, kAXGroupRole, kAXScrollAreaRole, kAXSplitGroupRole].contains(role) else { continue }
            let children = WindowAccessibility.value(item, kAXChildrenAttribute) as? [AXUIElement] ?? []
            pending.append(contentsOf: children.prefix(32))
        }
        return nil
    }

    /// Runs only on NativeFocus's serial placement queue. Record every answered
    /// write, including an application's partial acceptance of a requested size.
    func apply(current: () -> Bool) -> Result {
        var result = Result(sizes: sizes)
        var targets = desired
        var last = original.merging(released) { _, moved in moved }
        let ids = original.keys.sorted { a, b in
            // Finish shrinking before growing, with stable order for equal changes.
            func growth(_ id: UUID) -> CGFloat {
                guard let from = last[id], let to = targets[id] else { return 0 }
                return to.width * to.height - from.width * from.height
            }
            return growth(a) == growth(b) ? a.uuidString < b.uuidString : growth(a) < growth(b)
        }
        func allowed() -> Bool { current() && permit.active }
        var failure = "participant or group mismatch"
        func unchanged(_ id: UUID) -> Bool {
            guard allowed() else { failure = "canceled"; return false }
            guard let frame = live(id) else { failure = "participant could not be verified"; return false }
            guard frame == last[id] else { failure = "participant moved independently"; return false }
            return allowed()
        }
        func write(_ field: DockFrameWrite, to id: UUID, window: NativeWindow) -> Bool {
            guard let prior = last[id], unchanged(id), permit.mayPlace else { return false }
            let answered: Bool
            let movingFrom: CGRect?
            switch field {
            case .move(let point):
                answered = WindowAccessibility.move(window.element, to: point)
                movingFrom = answered ? prior : nil
            case .resize(let size):
                answered = WindowAccessibility.resize(window.element, to: size)
                movingFrom = nil
            }
            let first = live(id, movingFrom: movingFrom)
            let immediate = first != nil
            if !answered { failure = "native write did not answer successfully" }
            else if !immediate { failure = "native readback unavailable" }
            // A timeout does not recall an already sent write. A later read
            // can establish an exact repair claim only.
            guard let observed = first ?? rereadForRepair(id, until: ProcessInfo.processInfo.systemUptime + 1.6) else {
                return false
            }
            // AppKit can fit an oversized loose window during the position write itself.
            // Accept only the exact requested final frame, never a different native placement.
            if answered, immediate, !returning, original.count == 1, groups.isEmpty,
               (prior.width > safe.width || prior.height > safe.height), observed == targets[id] {
                last[id] = observed
            } else {
                last[id] = field.attributable(from: prior, observed: observed, answered: answered && immediate,
                                              tolerance: tolerance)
            }
            if answered && immediate && observed != last[id] { failure = "readback changed another field" }
            return answered && immediate && observed == last[id] && allowed()
        }
        func place(_ id: UUID) -> Bool {
            guard var target = targets[id], let w = windows[id], let before = last[id] else { return false }
            if before.size != target.size {
                // A returning oversize window may only accept its former size
                // at its overhanging origin. Moving it inbounds first clamps it.
                let returnsOversized = returning && (target.width > safe.width || target.height > safe.height)
                let atOriginalOrigin = CGRect(origin: target.origin, size: before.size)
                let canMoveFirst = returnsOversized && FocusLayout.hasReachableTitle(in: atOriginalOrigin, area: safe, occupied: [])
                let room = canMoveFirst ? target.origin : before.roomToResize(to: target, inside: safe)
                if room != before.origin && !write(.move(room), to: id, window: w) { return false }
                if last[id]?.size != target.size, !write(.resize(target.size), to: id, window: w) { return false }
                guard let actual = last[id] else { return false }
                // Even a one-point size refusal can leave a gap at a shared
                // seam. Account for it before publishing a linked layout.
                if returning {
                    if returnsOversized, room != target.origin {
                        let staged = CGRect(origin: target.origin, size: actual.size)
                        if !FocusLayout.hasReachableTitle(in: staged, area: safe, occupied: []) {
                            // Keep the recovered window accessible if it still
                            // cannot reach its original overhanging position.
                            target.origin = actual.origin
                        } else if actual.size != target.size {
                            // The safe resize made the old origin reachable.
                            // Finish growing there, where the app has room.
                            guard write(.move(target.origin), to: id, window: w),
                                  write(.resize(target.size), to: id, window: w) else { return false }
                        }
                    }
                    // The caller reports any native limit as an incomplete return.
                    target.size = last[id]?.size ?? actual.size
                } else if actual.size != target.size {
                    guard allowed() else { return false }
                    let cell = cellHint(w.element)
                    result.sizes[id]?.observe(actual.size, requested: target.size, cell: cell)
                    result.refusal = Refusal(id: id, requested: target.size, observed: actual.size, cell: cell)
                    return false
                } else {
                    result.sizes[id]?.observe(actual.size)
                }
            }
            if last[id]?.origin != target.origin && !write(.move(target.origin), to: id, window: w) { return false }
            guard last[id]?.dockMatches(target, tolerance: tolerance) == true else {
                failure = "native position did not reach destination"
                return false
            }
            return true
        }

        // A large explicit layout change can keep an app redrawing after
        // it answers the size request. Even the eligibility read before
        // the next move can then time out. Allow that redraw throughout
        // this transaction on the worker. Never repeat a write on timeout.
        let participants = ids.compactMap { windows[$0]?.element }
        for element in participants { AXUIElementSetMessagingTimeout(element, Float(replyBudget)) }
        defer {
            for element in participants { AXUIElementSetMessagingTimeout(element, 0.18) }
        }
        // Quartz reports the release before the app necessarily processes
        // its final native movement. Read back the exact element on the worker.
        // A magnetic edge can legitimately keep the sampled position. Allow
        // one refresh for delivery in that case. Never write a predicted frame.
        let trace = Logger(subsystem: "app.richos.richdesktop", category: "placement")
        if let end = titleEndpoint, let sampled = released[end.id], sampled != end.frame, allowed() {
            var settled = live(end.id)
            if settled == sampled {
                Thread.sleep(forTimeInterval: 1.0 / 60)
                settled = live(end.id)
            }
            if settled == end.frame, allowed() {
                last[end.id] = end.frame
                trace.notice("Dock picture handoff observed the final native move")
            } else if settled != sampled {
                trace.notice("Dock picture handoff found a different position")
            }
        }
        // The exact AX element hit at press and the corresponding native
        // number must agree after release. This also disambiguates two
        // documents that started at identical frames.
        let stack = WindowAccessibility.order()
        let identified = Set(ids.filter { id in
            guard let identity = windows[id]?.identity else { return false }
            return stack.contains { $0.number == identity.number && $0.process == identity.process && $0.frame == last[id] }
        })
        if identified.count == ids.count, original.keys == desired.keys, last.keys == original.keys, ids.allSatisfy(unchanged) {
            func placeAll() -> Bool {
                // Reuse the same fit calculation before moving any neighbor.
                // A remembered refusal is never itself a successful placement.
                for id in ids where last[id]?.size != targets[id]?.size {
                    guard let size = targets[id]?.size, let answer = result.sizes[id]?.refused(size) else { continue }
                    result.refusal = Refusal(id: id, requested: size, observed: answer, cell: nil)
                    return false
                }
                return ids.allSatisfy(place)
            }
            var placed = placeAll()
            // A join has no correction. Direct adjustments accept one
            // answer. A recalled layout may learn both axes of each member.
            var answers: [Refusal] = []
            while !placed, let refusal = result.refusal, answers.count < ids.count * 2 {
                answers.append(refusal)
                guard let adjusted = correction?(answers), adjusted.result.keys == original.keys,
                      adjusted.result != targets, ids.allSatisfy(unchanged) else { break }
                targets = adjusted.result
                result.adjusted = adjusted
                result.refusal = nil
                placed = placeAll()
                if placed { result.refusal = refusal }
            }
            let finalGroups = result.adjusted.map { change in
                change.after.groups.values.filter { $0.tree.members.allSatisfy { original[$0] != nil } }
            } ?? groups
            if !allowed() { failure = "placement interrupted" }
            if placed, finalGroups.allSatisfy({ $0.matches(last, scale: 1 / tolerance) }),
               ids.allSatisfy(unchanged), allowed() {
                result.accepted = last
                return result
            }
        }

        if identified.count != ids.count {
            trace.notice("Dock picture placement could not verify the released native frames")
        } else if result.refusal == nil {
            trace.notice("Dock picture placement did not verify after handoff: \(failure, privacy: .public)")
        } else {
            trace.notice("The requested size did not fit after native verification")
        }
        result.unrestored = repair(last: last, verified: identified, order: ids.reversed())
        return result
    }

    /// The user can claim a window after the worker verified its last write
    /// but before the main actor receives the result. Use the same field-level
    /// ownership checks in that interval as for an interrupted placement.
    func repairAfterCancellation(_ last: [UUID: CGRect]) -> Set<UUID> {
        repair(last: last, verified: Set(last.keys), order: Array(last.keys))
    }

    private func repair(last: [UUID: CGRect], verified identified: Set<UUID>, order: [UUID]) -> Set<UUID> {
        // Share one wait budget across all fields and participants.
        let deadline = ProcessInfo.processInfo.systemUptime + 1.6
        func read(_ id: UUID) -> CGRect? {
            live(id) ?? rereadForRepair(id, until: deadline)
        }
        var unrestored = Set<UUID>()
        for id in order {
            guard identified.contains(id), let before = original[id], let applied = last[id], let w = windows[id], permit.owns(w.identity),
                  let now = read(id) else { unrestored.insert(id); continue }
            if let repair = now.repairing(from: applied, to: before, inside: safe) {
                let restoreOrigin = repair.origin != now.origin
                let restoreSize = repair.size != now.size
                var expected = now
                if restoreSize && restoreOrigin {
                    let room = now.roomToResize(to: before, inside: safe)
                    if room != now.origin, read(id) == now, permit.owns(w.identity) {
                        _ = WindowAccessibility.move(w.element, to: room)
                        if let moved = read(id), moved.origin == room { expected.origin = room }
                    }
                }
                if restoreSize, read(id) == expected, permit.owns(w.identity) {
                    _ = WindowAccessibility.resize(w.element, to: before.size)
                }
                if restoreOrigin, read(id)?.origin == expected.origin, permit.owns(w.identity) {
                    _ = WindowAccessibility.move(w.element, to: before.origin)
                }
            }
            if read(id)?.dockMatches(before, tolerance: tolerance) != true { unrestored.insert(id) }
        }
        return unrestored
    }
}
