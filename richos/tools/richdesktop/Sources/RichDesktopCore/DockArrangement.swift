import Foundation

/// One active layout. Window IDs refer to existing workspace members or the current
/// Desktop's verified live attachments. Ordinary floating frames are read from the apps.
public struct DockArrangement: Codable, Equatable, Sendable {
    public var groups: [UUID: DockLayout]
    public var looseSizes: [UUID: CGSize]
    public var filledFrom: [UUID: CGRect]

    public init(groups: [UUID: DockLayout] = [:], looseSizes: [UUID: CGSize] = [:], filledFrom: [UUID: CGRect] = [:]) {
        self.groups = groups
        self.looseSizes = looseSizes
        self.filledFrom = filledFrom
    }

    public func group(of member: UUID) -> UUID? {
        groups.first { $0.value.tree.path(to: member) != nil }?.key
    }

    public var valid: Bool {
        var seen = Set<UUID>()
        for layout in groups.values {
            guard let plan = layout.plan(), plan.frames.count >= 2,
                  seen.isDisjoint(with: plan.frames.keys) else { return false }
            seen.formUnion(plan.frames.keys)
        }
        return filledFrom.keys.allSatisfy { groups[$0] != nil }
    }

    public func frames(scale: CGFloat) -> [UUID: CGRect] {
        groups.values.reduce(into: [:]) { result, layout in
            if let plan = layout.plan(scale: scale) { result.merge(plan.frames) { first, _ in first } }
        }
    }

    /// Remove before computing a destination, including transfers within the same group.
    /// A final survivor keeps its actual frame. Nothing outside this group needs repair.
    public mutating func detach(_ member: UUID, limits: [UUID: CGSize], scale: CGFloat) {
        guard let id = group(of: member), let old = groups[id] else { return }
        if let next = old.removing(member, limits: limits, scale: scale), next.tree.members.count > 1 {
            groups[id] = next
            looseSizes[member] = nil
        } else {
            groups[id] = nil
            filledFrom[id] = nil
            for id in old.tree.members { looseSizes[id] = nil }
        }
    }

    /// Another owner finished a move or resize. Never invent a new frame for
    /// a neighbor in this path. Keep each unaffected branch at its exact size.
    public mutating func releaseChangedMember(_ member: UUID, scale: CGFloat) {
        guard let id = group(of: member), let old = groups[id], let plan = old.plan(scale: scale),
              var path = old.tree.path(to: member) else { return }
        groups[id] = nil
        filledFrom[id] = nil
        looseSizes[member] = nil
        while let side = path.popLast() {
            guard let sibling = plan.nodes[path + [!side]] else { continue }
            if case let .window(single) = sibling.tree {
                looseSizes[single] = nil
            } else {
                groups[groups[id] == nil ? id : UUID()] = sibling
            }
        }
    }

    public func resting() -> DockArrangement {
        var result = self
        for (id, frame) in filledFrom { result.groups[id]?.frame = frame }
        result.filledFrom.removeAll()
        return result
    }

    /// When another owner breaks Fill, return only the members that are
    /// still exactly where Fill put them. A final survivor gets its own
    /// local rectangle. No removed member appears in the placement.
    public func afterBrokenFill(_ id: UUID, keeping keep: Set<UUID>, scale: CGFloat)
        -> (group: DockLayout?, frames: [UUID: CGRect])? {
        guard let normal = filledFrom[id], var local = groups[id],
              keep.isSubset(of: local.tree.members), !keep.isEmpty else { return nil }
        local.frame = normal
        if keep.count == 1, let member = keep.first, let frame = local.plan(scale: scale)?.frames[member] {
            return (nil, [member: frame])
        }
        for member in local.tree.members where !keep.contains(member) {
            guard let smaller = local.removing(member, scale: scale) else { return nil }
            local = smaller
        }
        guard let plan = local.plan(scale: scale) else { return nil }
        return (keep.count > 1 ? local : nil, plan.frames)
    }

    /// Independent copy for a framing. Only links between retained members survive.
    public func subset(_ keep: Set<UUID>, frames: [UUID: CGRect]) -> DockArrangement {
        var result = DockArrangement()
        for (id, group) in groups {
            guard let tree = group.tree.retaining(keep), tree.members.count > 1 else { continue }
            let bounds = tree.members.compactMap { frames[$0] }.reduce(CGRect.null) { $0.union($1) }
            guard !bounds.isNull else { continue }
            result.groups[id] = DockLayout(frame: bounds, tree: tree)
            for member in tree.members { result.looseSizes[member] = looseSizes[member] }
        }
        return result
    }
}

/// Only an already presented preview of this exact choice can authorize a drop.
/// Clearing and returning to the same pad requires a fresh presentation.
public struct DockPreview {
    private var firstVisible: TimeInterval?
    private var confirmed: TimeInterval?

    public init() {}

    /// The callback may have waited on a busy main thread. Its display tick
    /// must be later than the first actual visibility check. A queued release
    /// is compared with the confirmation time on that same monotonic clock.
    public mutating func observe(visible: Bool, tick: TimeInterval, now: TimeInterval) -> Bool {
        guard visible, tick > 0, now >= tick else {
            self = DockPreview()
            return false
        }
        if let firstVisible {
            if tick > firstVisible && confirmed == nil { confirmed = now }
        } else {
            firstVisible = now
        }
        return confirmed != nil
    }

    public func displayed(by release: TimeInterval) -> Bool {
        confirmed.map { $0 <= release } == true
    }
}

/// A change owns only its participating windows and links. A later move of an
/// unrelated window is never part of a rollback or Undo.
public struct DockChange: Equatable, Sendable {
    public let name: String
    public let before: DockArrangement
    public let after: DockArrangement
    public let original: [UUID: CGRect]
    public let result: [UUID: CGRect]
    public let groups: Set<UUID>
    public struct Join: Equatable, Sendable {
        public let moving: UUID
        public let target: UUID
    }
    public var join: Join?

    /// Only named canvas edits need to remember free group membership.
    /// These value copies share unchanged storage and live only in Undo.
    public struct CanvasEdit: Equatable, Sendable {
        public let before: Workspace
        public let after: Workspace
        public init(before: Workspace, after: Workspace) {
            self.before = before
            self.after = after
        }
    }
    public var canvas: CanvasEdit?

    public init(name: String, before: DockArrangement, after: DockArrangement,
                original: [UUID: CGRect], result: [UUID: CGRect]) {
        self.name = name
        self.before = before
        self.after = after
        self.original = original
        self.result = result
        groups = Set(before.groups.keys).union(after.groups.keys).filter {
            before.groups[$0] != after.groups[$0] || before.filledFrom[$0] != after.filledFrom[$0]
        }
    }

    /// An original window may extend beyond the display. Undo still has to
    /// put its title within reach, just like temporary return and repair.
    public func canRestore(on safe: CGRect) -> Bool {
        original.values.allSatisfy { FocusLayout.hasReachableTitle(in: $0, area: safe, occupied: []) }
    }

    public func reversed(in current: DockArrangement, frames: [UUID: CGRect], tolerance: CGFloat) -> DockArrangement? {
        guard result.keys == original.keys,
              groups.allSatisfy({ current.groups[$0] == after.groups[$0] && current.filledFrom[$0] == after.filledFrom[$0] }),
              result.allSatisfy({ id, target in
                  current.group(of: id) == after.group(of: id) && frames[id]?.dockMatches(target, tolerance: tolerance) == true
              }) else { return nil }
        var restored = current
        for id in groups {
            restored.groups[id] = before.groups[id]
            restored.filledFrom[id] = before.filledFrom[id]
        }
        for id in original.keys { restored.looseSizes[id] = before.looseSizes[id] }
        return restored.valid ? restored : nil
    }
}

/// One history per active layout. Only verified operations enter it. A failed
/// reversal leaves the entry in place. Back to Size retires just that group's
/// Fill and the adjustments made inside it.
public struct DockHistory {
    private var entries: [DockChange] = []
    public init() {}
    public var last: DockChange? { entries.last }

    public mutating func record(_ change: DockChange, returningFromFill: UUID? = nil) {
        if let id = returningFromFill { retireFill(id); return }
        entries.append(change)
        if entries.count > 50 { entries.removeFirst(entries.count - 50) }
    }

    public mutating func retireFill(_ id: UUID) {
        guard let start = entries.lastIndex(where: {
            $0.before.filledFrom[id] == nil && $0.after.filledFrom[id] != nil
        }) else {
            entries.removeAll { $0.before.filledFrom[id] != nil && $0.groups == [id] }
            return
        }
        let kept = entries[start...].filter { $0.groups != [id] }
        entries.replaceSubrange(start..., with: kept)
    }

    public mutating func consume(_ entry: DockChange) {
        if entries.last == entry { entries.removeLast() }
    }
}

extension DockLayout {
    /// Each intended boundary must map to one actual boundary. Two neighbors
    /// individually within a pixel can otherwise leave a gap or overlap.
    public func matches(_ actual: [UUID: CGRect], scale: CGFloat) -> Bool {
        guard scale > 0, let plan = plan(scale: scale) else { return false }
        var xs: [CGFloat: CGFloat] = [:], ys: [CGFloat: CGFloat] = [:]
        func agrees(_ expected: CGFloat, _ value: CGFloat, _ edges: inout [CGFloat: CGFloat]) -> Bool {
            if let previous = edges[expected] { return previous == value }
            edges[expected] = value
            return true
        }
        return plan.frames.allSatisfy { id, expected in
            guard let frame = actual[id], frame.dockMatches(expected, tolerance: 1 / scale) else { return false }
            return agrees(expected.minX, frame.minX, &xs) && agrees(expected.maxX, frame.maxX, &xs) &&
                agrees(expected.minY, frame.minY, &ys) && agrees(expected.maxY, frame.maxY, &ys)
        }
    }
}

extension CGRect {
    /// Repair only fields still at the last native result of this operation.
    /// A later move and a later resize are independent user choices.
    public func repairing(from applied: CGRect, to original: CGRect, inside safe: CGRect) -> CGRect? {
        let repaired = CGRect(origin: origin == applied.origin ? original.origin : origin,
                              size: size == applied.size ? original.size : size)
        guard repaired != self, FocusLayout.hasReachableTitle(in: repaired, area: safe, occupied: []) else { return nil }
        return repaired
    }

    public func dockMatches(_ other: CGRect, tolerance: CGFloat) -> Bool {
        abs(minX - other.minX) <= tolerance && abs(minY - other.minY) <= tolerance &&
        abs(maxX - other.maxX) <= tolerance && abs(maxY - other.maxY) <= tolerance
    }
}

/// A position write can own only the position. Likewise a size reply, even
/// one rounded by the app, never grants permission to restore a new origin.
/// Without an answer, only an exact, independently observed result qualifies.
public enum DockFrameWrite {
    case move(CGPoint)
    case resize(CGSize)

    public func attributable(from prior: CGRect, observed: CGRect, answered: Bool, tolerance: CGFloat) -> CGRect {
        var owned = prior
        switch self {
        case .move(let point):
            let limit = answered ? tolerance : 0
            if abs(observed.minX - point.x) <= limit && abs(observed.minY - point.y) <= limit {
                owned.origin = observed.origin
            }
        case .resize(let size):
            if answered || observed.size == size { owned.size = observed.size }
        }
        return owned
    }
}
