import Foundation

/// Raising a window puts it ahead of the other documents while the navigation
/// panel owns focus. Keep the longest already ordered suffix. Only the missing
/// prefix has to move, in reverse order. Reject independent bystander changes.
public enum DockOrder {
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
