import Foundation

/// Raising a window puts it ahead of the other documents while the navigation
/// panel owns focus. Keep the longest already ordered suffix. Only the missing
/// prefix has to move, in reverse order. Reject independent bystander changes.
public enum DockOrder {
    /// During native tracking a click-through query can name a lower app.
    /// Use it to veto a menu or other non-document surface. Only the first
    /// visible document may be offered, even when it is ineligible.
    public static func destination<ID: Hashable>(covering: [ID], hit: ID?, moving: ID, overlays: Set<ID>) -> ID? {
        guard let hit, covering.contains(hit) || overlays.contains(hit) else { return nil }
        return covering.first { $0 != moving && !overlays.contains($0) }
    }

    /// A partially covered pad can cross a document boundary without the
    /// pointer leaving its rectangle. A hidden edge underneath does not count.
    public static func crossesDocument(from start: CGPoint, to end: CGPoint, frontToBack: [CGRect]) -> Bool {
        frontToBack.firstIndex { $0.contains(start) } != frontToBack.firstIndex { $0.contains(end) }
    }

    /// Only the prefix through the deepest member can be affected by a
    /// deliberate group raise. Keep intervening peers in order. A dialog
    /// behind the entire group should never become part of the operation.
    public static func raiseDepth<ID: Hashable>(_ members: [ID], in stack: [ID]) -> Int? {
        let ids = Set(members)
        guard ids.count == members.count, let last = stack.lastIndex(where: ids.contains) else { return nil }
        let prefix = stack[...last]
        let present = Set(prefix)
        guard present.isSuperset(of: ids), present.count == prefix.count else { return nil }
        return prefix.count
    }

    public static func raises<ID: Hashable>(from live: [ID], to parent: [ID], visited: Set<ID>) -> [ID]? {
        guard Set(parent).count == parent.count, live.count == parent.count, Set(live) == Set(parent),
              live.filter({ !visited.contains($0) }) == parent.filter({ !visited.contains($0) }) else { return nil }
        var count = parent.count
        for id in live.reversed() where count > 0 {
            if id == parent[count - 1] { count -= 1 }
        }
        return Array(parent.prefix(count).reversed())
    }
}
