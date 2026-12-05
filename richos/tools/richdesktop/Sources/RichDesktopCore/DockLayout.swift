import Foundation

/// All frames are in top-left display coordinates. Split at one shared pixel boundary
/// so preview, placement and the saved layout cannot round neighbors differently.
public enum DockSide: String, CaseIterable, Codable, Sendable {
    case left, right, above, below
    public var horizontal: Bool { self == .left || self == .right }
    var leading: Bool { self == .left || self == .above }
}

public indirect enum DockTree: Codable, Equatable, Sendable {
    case window(UUID)
    case split(horizontal: Bool, share: CGFloat, first: DockTree, second: DockTree)

    public var members: [UUID] {
        switch self {
        case let .window(id): return [id]
        case let .split(_, _, a, b): return a.members + b.members
        }
    }

    public func path(to id: UUID) -> [Bool]? {
        switch self {
        case let .window(key): return key == id ? [] : nil
        case let .split(_, _, a, b):
            if let path = a.path(to: id) { return [false] + path }
            return b.path(to: id).map { [true] + $0 }
        }
    }

    public func retaining(_ keep: Set<UUID>) -> DockTree? {
        switch self {
        case let .window(id): return keep.contains(id) ? self : nil
        case let .split(axis, share, a, b):
            let left = a.retaining(keep), right = b.retaining(keep)
            guard let first = left, let second = right else { return left ?? right }
            return .split(horizontal: axis, share: share, first: first, second: second)
        }
    }

    public func minimum(_ limits: [UUID: CGSize]) -> CGSize {
        switch self {
        case let .window(id): return limits[id] ?? CGSize(width: 1, height: 1)
        case let .split(axis, _, a, b):
            let x = a.minimum(limits), y = b.minimum(limits)
            return CGSize(width: axis ? x.width + y.width : max(x.width, y.width),
                          height: axis ? max(x.height, y.height) : x.height + y.height)
        }
    }

    fileprivate func replacing(_ path: ArraySlice<Bool>, with replacement: DockTree) -> DockTree {
        guard let right = path.first, case let .split(axis, share, a, b) = self else { return replacement }
        return .split(horizontal: axis, share: share,
                      first: right ? a : a.replacing(path.dropFirst(), with: replacement),
                      second: right ? b.replacing(path.dropFirst(), with: replacement) : b)
    }
}

public struct DockLayout: Codable, Equatable, Sendable {
    public var frame: CGRect
    public var tree: DockTree

    public init(frame: CGRect, tree: DockTree) {
        self.frame = frame
        self.tree = tree
    }

    public struct Plan: Sendable {
        public var frames: [UUID: CGRect] = [:]
        public var nodes: [[Bool]: DockLayout] = [:]
    }

    public func plan(limits: [UUID: CGSize] = [:], scale: CGFloat = 1) -> Plan? {
        project(limits: limits, scale: scale, independent: false)
    }

    // Only the temporary packing of separate pieces can overlap. Never
    // return an overlapping split as a valid docking plan.
    func independentFrames(limits: [UUID: CGSize], scale: CGFloat) -> [UUID: CGRect]? {
        project(limits: limits, scale: scale, independent: true)?.frames
    }

    private func project(limits: [UUID: CGSize], scale: CGFloat, independent: Bool) -> Plan? {
        guard scale.isFinite, scale > 0, frame.isFiniteArea else { return nil }
        var result = Plan()
        func place(_ node: DockTree, _ rect: CGRect, _ path: [Bool]) -> Bool {
            guard rect.isFiniteArea else { return false }
            result.nodes[path] = DockLayout(frame: rect, tree: node)
            switch node {
            case let .window(id):
                let m = node.minimum(limits)
                guard result.frames[id] == nil, rect.width >= m.width, rect.height >= m.height else { return false }
                result.frames[id] = rect
                return true
            case let .split(axis, share, a, b):
                guard share.isFinite, share > 0, share < 1 else { return false }
                let start = axis ? rect.minX : rect.minY
                let length = rect.size.extent(axis)
                let low = ceil((start + a.minimum(limits).extent(axis)) * scale)
                let high = floor((start + length - b.minimum(limits).extent(axis)) * scale)
                if low > high {
                    guard independent else { return false }
                    let edge: CGRectEdge = axis ? .minXEdge : .minYEdge
                    let first = rect.divided(atDistance: min(length, low / scale - start), from: edge).slice
                    let second = rect.divided(atDistance: max(0, high / scale - start), from: edge).remainder
                    return place(a, first, path + [false]) && place(b, second, path + [true])
                }
                let edge = min(high, max(low, ((start + share * length) * scale).rounded())) / scale
                let (first, second) = rect.divided(atDistance: edge - start, from: axis ? .minXEdge : .minYEdge)
                return place(a, first, path + [false]) && place(b, second, path + [true])
            }
        }
        return place(tree, frame, []) ? result : nil
    }

    /// Local, nearest enclosing span and entire arrangement. Aligned ancestors
    /// must touch the chosen side. The menu can include intermediate spans.
    public func spans(at id: UUID, side: DockSide, all: Bool = false) -> [[Bool]] {
        guard var path = tree.path(to: id), let nodes = plan()?.nodes else { return [] }
        var spans = [path]
        while let right = path.popLast(), let parent = nodes[path],
              case let .split(axis, _, _, _) = parent.tree {
            if axis == side.horizontal {
                if right == side.leading { break }
            } else { spans.append(path) }
        }
        return all || spans.count <= 3 ? spans : [spans[0], spans[1], spans.last!]
    }

    public func joining(_ id: UUID, size: CGSize, at path: [Bool], side: DockSide, inside safe: CGRect,
                        limits: [UUID: CGSize] = [:], scale: CGFloat = 1) -> DockLayout? {
        guard safe.isFiniteArea, let nodes = plan(limits: limits, scale: scale)?.nodes,
              let target = nodes[path], !tree.members.contains(id) else { return nil }
        let axis = side.horizontal
        let minNew = DockTree.window(id).minimum(limits)
        let extra = max(size.extent(axis), minNew.extent(axis))
        let total = target.frame.size.extent(axis) + extra
        guard extra.isFinite, extra > 0 else { return nil }
        var branch = DockTree.split(horizontal: axis, share: (side.leading ? extra : total - extra) / total,
                                    first: side.leading ? .window(id) : target.tree,
                                    second: side.leading ? target.tree : .window(id))
        var ancestor = path
        while let right = ancestor.popLast(), let parent = nodes[ancestor],
              case let .split(along, ratio, a, b) = parent.tree {
            var share = ratio
            if along == axis, let first = nodes[ancestor + [false]] {
                share = (first.frame.size.extent(axis) + (right ? 0 : extra)) / (parent.frame.size.extent(axis) + extra)
            }
            branch = .split(horizontal: along, share: share, first: right ? a : branch, second: right ? branch : b)
        }
        var bounds = frame
        if axis { bounds.size.width += extra } else { bounds.size.height += extra }
        let minSize = branch.minimum(limits)
        guard minSize.width <= safe.width, minSize.height <= safe.height else { return nil }
        let wanted = bounds.size
        bounds.size.width = min(safe.width, max(bounds.width, minSize.width))
        bounds.size.height = min(safe.height, max(bounds.height, minSize.height))
        if side == .left && target.frame.minX == frame.minX { bounds.origin.x -= bounds.width - frame.width }
        if side == .above && target.frame.minY == frame.minY { bounds.origin.y -= bounds.height - frame.height }
        if bounds.size != wanted {
            branch = branch.fitting(from: wanted, to: bounds.size, limits: limits)
        }
        bounds.origin.x = min(safe.maxX - bounds.width, max(safe.minX, bounds.minX))
        bounds.origin.y = min(safe.maxY - bounds.height, max(safe.minY, bounds.minY))
        let result = DockLayout(frame: bounds, tree: branch)
        return result.plan(limits: limits, scale: scale) == nil ? nil : result
    }

    /// Change a single cell by growing its ancestors. Keep parallel siblings
    /// at their lengths. Perpendicular siblings share the new outer boundary.
    func growing(_ member: UUID, horizontal: Bool, by delta: CGFloat, leading: Bool,
                 inside safe: CGRect, limits: [UUID: CGSize], scale: CGFloat) -> DockLayout? {
        guard var path = tree.path(to: member), let nodes = plan(scale: scale)?.nodes else { return nil }
        var branch = DockTree.window(member)
        while let right = path.popLast(), let parent = nodes[path],
              case let .split(axis, ratio, a, b) = parent.tree {
            var share = ratio
            if axis == horizontal, let first = nodes[path + [false]] {
                share = (first.frame.size.extent(axis) + (right ? 0 : delta)) / (parent.frame.size.extent(axis) + delta)
            }
            branch = .split(horizontal: axis, share: share, first: right ? a : branch, second: right ? branch : b)
        }
        var r = frame
        if horizontal {
            r.size.width += delta
            if leading { r.origin.x -= delta }
        } else {
            r.size.height += delta
            if leading { r.origin.y -= delta }
        }
        guard r.isFiniteArea, r.width <= safe.width, r.height <= safe.height else { return nil }
        r.origin.x = min(safe.maxX - r.width, max(safe.minX, r.minX))
        r.origin.y = min(safe.maxY - r.height, max(safe.minY, r.minY))
        return DockLayout(frame: r, tree: branch).realized(limits: limits, scale: scale)
    }

    public func dividing(_ path: [Bool], at point: CGPoint, limits: [UUID: CGSize] = [:],
                         scale: CGFloat = 1) -> DockLayout? {
        guard let node = plan(limits: limits, scale: scale)?.nodes[path],
              case let .split(axis, _, a, b) = node.tree else { return nil }
        let length = node.frame.size.extent(axis)
        let requested = axis ? point.x - node.frame.minX : point.y - node.frame.minY
        let offset = min(length - b.minimum(limits).extent(axis), max(a.minimum(limits).extent(axis), requested))
        let split = DockTree.split(horizontal: axis, share: offset / length, first: a, second: b)
        let result = DockLayout(frame: frame, tree: tree.replacing(path[...], with: split))
        return result.plan(limits: limits, scale: scale) == nil ? nil : result
    }

    public func removing(_ id: UUID, limits: [UUID: CGSize] = [:], scale: CGFloat = 1) -> DockLayout? {
        guard var path = tree.path(to: id) else { return self }
        guard let nodes = plan(limits: limits, scale: scale)?.nodes, let removed = nodes[path],
              let right = path.popLast(), let parent = nodes[path],
              case let .split(axis, _, a, b) = parent.tree else { return nil }
        if path.isEmpty { return nodes[[!right]] }
        let amount = removed.frame.size.extent(axis)
        var branch = right ? a : b
        while let after = path.popLast(), let ancestor = nodes[path],
              case let .split(along, ratio, left, right) = ancestor.tree {
            var share = ratio
            if along == axis, let first = nodes[path + [false]] {
                share = (first.frame.size.extent(axis) - (after ? 0 : amount)) / (ancestor.frame.size.extent(axis) - amount)
            }
            branch = .split(horizontal: along, share: share, first: after ? left : branch, second: after ? branch : right)
        }
        var bounds = frame
        let minimum = branch.minimum(limits)
        if axis {
            bounds.size.width = max(minimum.width, frame.width - amount)
            if removed.frame.minX == frame.minX { bounds.origin.x = frame.maxX - bounds.width }
        } else {
            bounds.size.height = max(minimum.height, frame.height - amount)
            if removed.frame.minY == frame.minY { bounds.origin.y = frame.maxY - bounds.height }
        }
        return DockLayout(frame: bounds, tree: branch)
    }
}

private extension DockTree {
    /// Shrink each branch in proportion to its spare room above the observed minimum.
    func fitting(from old: CGSize, to size: CGSize, limits: [UUID: CGSize]) -> DockTree {
        guard case let .split(axis, ratio, a, b) = self else { return self }
        let length = old.extent(axis), next = size.extent(axis)
        let low = a.minimum(limits).extent(axis), high = b.minimum(limits).extent(axis)
        let slack = length - low - high
        let first = slack > 0 ? low + max(0, next - low - high) * min(1, max(0, (length * ratio - low) / slack)) : low
        func part(_ size: CGSize, _ value: CGFloat) -> CGSize {
            axis ? CGSize(width: value, height: size.height) : CGSize(width: size.width, height: value)
        }
        return .split(horizontal: axis, share: first / next,
                      first: a.fitting(from: part(old, length * ratio), to: part(size, first), limits: limits),
                      second: b.fitting(from: part(old, length * (1 - ratio)), to: part(size, next - first), limits: limits))
    }
}

private extension CGSize {
    func extent(_ horizontal: Bool) -> CGFloat { horizontal ? width : height }
}

private extension CGRect {
    var isFiniteArea: Bool {
        minX.isFinite && minY.isFinite && maxX.isFinite && maxY.isFinite && width > 0 && height > 0
    }
}
