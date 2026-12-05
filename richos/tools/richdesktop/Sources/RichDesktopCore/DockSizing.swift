import Foundation

/// Evidence belongs to one live window. A refused request records the answer
/// for that dimension only. A successful read at that size supersedes it.
public struct DockSizing: Equatable, Sendable {
    public struct Dimension: Equatable, Sendable {
        private var achieved: [CGFloat] = []
        fileprivate var refusals: [CGFloat: CGFloat] = [:]
        private var cell: CGFloat?
        fileprivate var hasRefusals: Bool { !refusals.isEmpty }

        func untriedShrink(_ value: CGFloat, from current: CGFloat) -> Bool {
            value < min(current, achieved.min() ?? current) && step == nil
        }

        public var step: CGFloat? {
            guard let cell, cell > 1, let origin = achieved.first, achieved.count >= 2,
                  !refusals.isEmpty, achieved.allSatisfy({
                      abs(($0 - origin).truncatingRemainder(dividingBy: cell)) < 0.001
                  }) else { return nil }
            return cell
        }

        mutating func observe(_ actual: CGFloat, requested: CGFloat?, increment: CGFloat?) {
            guard actual.isFinite, actual > 0 else { return }
            if let increment, increment.isFinite, increment > 1 { cell = increment }
            if !achieved.contains(actual) { achieved.append(actual) }
            if achieved.count > 32 { achieved.removeFirst() }
            refusals[actual] = nil
            if let requested, requested != actual {
                // A font or toolbar change can make yesterday's exact
                // answer impossible. Retire it both as a successful request
                // and as a proposed substitute for an earlier refusal.
                achieved.removeAll { $0 == requested }
                refusals = refusals.mapValues { $0 == requested ? actual : $0 }
                if refusals.count >= 64, refusals[requested] == nil, let old = refusals.keys.min() { refusals[old] = nil }
                refusals[requested] = actual
            }
        }

        /// A confirmed cell measurement plus consistent real placements can
        /// predict a new value. Without it reuse demonstrated sizes only.
        public func proposal(_ value: CGFloat) -> CGFloat {
            if achieved.contains(value) { return value }
            if let accepted = refusals[value] { return accepted }
            if let step, let origin = achieved.first {
                let rounded = origin + ((value - origin) / step).rounded() * step
                if rounded > 0 { return refusals[rounded] ?? rounded }
            }
            if let floor = refusals.filter({ $0.key >= value && $0.value > $0.key }).min(by: { $0.key < $1.key }) {
                return floor.value
            }
            return value
        }
    }

    public private(set) var width = Dimension()
    public private(set) var height = Dimension()
    public init() {}

    public mutating func observe(_ actual: CGSize, requested: CGSize? = nil, cell: CGSize? = nil) {
        width.observe(actual.width, requested: requested?.width, increment: cell?.width)
        height.observe(actual.height, requested: requested?.height, increment: cell?.height)
    }

    public var hasRefusals: Bool { width.hasRefusals || height.hasRefusals }

    /// Only reuse an exact refusal when opening a view. A nearby size or
    /// a predicted grid point is not evidence that this request will fail.
    public func refused(_ size: CGSize) -> CGSize? {
        let answer = CGSize(width: width.refusals[size.width] ?? size.width,
                            height: height.refusals[size.height] ?? size.height)
        return answer == size ? nil : answer
    }

    public var correctionLimit: CGSize {
        CGSize(width: min(width.step ?? 24, 24), height: min(height.step ?? 24, 24))
    }

    public func proposal(_ size: CGSize) -> CGSize {
        CGSize(width: width.proposal(size.width), height: height.proposal(size.height))
    }
}

extension DockLayout {
    /// The first enclosing seam on this side owns an inner-edge drag. If none
    /// exists the opposite outer edge stays fixed. Apply each corner axis once.
    public func seam(of member: UUID, on side: DockSide) -> [Bool]? {
        guard var path = tree.path(to: member), let nodes = plan()?.nodes else { return nil }
        while let second = path.popLast() {
            if case let .split(horizontal, _, _, _)? = nodes[path]?.tree,
               horizontal == side.horizontal && second == side.leading { return path }
        }
        return nil
    }

    public func adjusting(_ member: UUID, side: DockSide, to coordinate: CGFloat, inside safe: CGRect,
                          limits: [UUID: CGSize] = [:], scale: CGFloat = 1) -> DockLayout? {
        guard coordinate.isFinite, tree.path(to: member) != nil else { return nil }
        if let path = seam(of: member, on: side) {
            return dividing(path, at: CGPoint(x: coordinate, y: coordinate), limits: limits, scale: scale)?
                .realized(limits: limits, scale: scale)
        }
        let minimum = tree.minimum(limits)
        let value = (coordinate * scale).rounded() / scale
        var r = frame
        switch side {
        case .left:
            r.origin.x = max(safe.minX, min(frame.maxX - minimum.width, value))
            r.size.width = frame.maxX - r.minX
        case .right: r.size.width = max(minimum.width, min(safe.maxX, value) - frame.minX)
        case .above:
            r.origin.y = max(safe.minY, min(frame.maxY - minimum.height, value))
            r.size.height = frame.maxY - r.minY
        case .below: r.size.height = max(minimum.height, min(safe.maxY, value) - frame.minY)
        }
        guard safe.contains(r) else { return nil }
        return DockLayout(frame: r, tree: tree).realized(limits: limits, scale: scale)
    }

    /// Persist clamped shares so the very same layout can be replayed without
    /// carrying live window limits into another session.
    public func realized(limits: [UUID: CGSize], scale: CGFloat) -> DockLayout? {
        guard let plan = plan(limits: limits, scale: scale) else { return nil }
        if plan.frames == self.plan(scale: scale)?.frames { return self }
        func rebuild(_ node: DockTree, _ path: [Bool]) -> DockTree {
            guard case let .split(axis, _, first, second) = node,
                  let parent = plan.nodes[path]?.frame, let child = plan.nodes[path + [false]]?.frame else { return node }
            let share = axis ? child.width / parent.width : child.height / parent.height
            return .split(horizontal: axis, share: share, first: rebuild(first, path + [false]),
                          second: rebuild(second, path + [true]))
        }
        return DockLayout(frame: frame, tree: rebuild(tree, []))
    }

    /// One observed answer can settle one active axis. No retries, no moving
    /// the opposite edge and no adjustment to an unrelated split.
    public func settling(_ member: UUID, side: DockSide, observed: CGFloat, step: CGFloat?, inside safe: CGRect,
                         limits: [UUID: CGSize] = [:], scale: CGFloat = 1) -> DockLayout? {
        guard let r = plan(scale: scale)?.frames[member] else { return nil }
        let requested = side.horizontal ? r.width : r.height
        guard observed > 0, abs(observed - requested) <= min(24, step ?? 24) else { return nil }
        let edge: CGFloat
        switch side {
        case .left: edge = r.maxX - observed
        case .right: edge = r.minX + observed
        case .above: edge = r.maxY - observed
        case .below: edge = r.minY + observed
        }
        guard let next = adjusting(member, side: side, to: edge, inside: safe, limits: limits, scale: scale),
              let actual = next.plan(scale: scale)?.frames[member],
              abs((side.horizontal ? actual.width : actual.height) - observed) <= 1 / scale else { return nil }
        return next
    }
}
