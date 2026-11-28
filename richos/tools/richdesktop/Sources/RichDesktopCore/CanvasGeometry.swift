import CoreGraphics
import Foundation

public enum CanvasGeometry {
    public struct Member: Equatable, Sendable {
        public let id: UUID
        public let frame: CGRect
        public let groups: [UUID]

        public init(id: UUID, frame: CGRect, groups: [UUID]) {
            self.id = id
            self.frame = frame
            self.groups = groups
        }
    }

    /// Canvas and native placement coordinates have their origin at the top left.
    /// The first item in an array is the frontmost one.
    public static func members(in items: [CanvasItem]) -> [Member] {
        items.flatMap { flatten($0, inheritedGroups: []) }
    }

    public static func sweep(_ rectangle: CGRect, members: [Member], labels: [UUID: CGRect] = [:]) -> [UUID] {
        return SweepTargets(members: members, labels: labels).touched(by: rectangle)
    }

    public struct SweepTargets {
        private let regions: [(id: UUID, areas: [CGRect])]

        public init(members: [Member], labels: [UUID: CGRect] = [:]) {
            var covered = labels.values.filter(CanvasGeometry.usable)
            regions = members.filter { CanvasGeometry.usable($0.frame) }.map { member in
                let exposed = CanvasGeometry.uncovered(member.frame, by: covered)
                covered.append(member.frame)
                let label = labels[member.id].flatMap { CanvasGeometry.usable($0) ? $0 : nil }
                return (member.id, exposed + [label].compactMap { $0 })
            }
        }

        public func touched(by rectangle: CGRect) -> [UUID] {
            let selection = rectangle.standardized
            guard CanvasGeometry.usable(selection) else { return [] }
            return regions.compactMap { region in
                region.areas.contains { CanvasGeometry.usable($0.intersection(selection)) } ? region.id : nil
            }
        }
    }

    /// Fully obscured members still have a visible label on the canvas. Put labels in free title rows
    /// close to the original windows. Labels never cover each other.
    public static func coveredLabels(for members: [Member], within canvas: CGRect) -> [UUID: CGRect] {
        var labels: [UUID: CGRect] = [:]
        var covered: [CGRect] = []
        guard usable(canvas), canvas.width >= 80, canvas.height >= 22 else { return labels }
        let columnWidth = min(180, canvas.width)
        let rows = Int(canvas.height / 22)
        let columns = Int(canvas.width / columnWidth)
        for member in members where usable(member.frame) {
            defer { covered.append(member.frame) }
            let title = CGRect(x: member.frame.minX, y: member.frame.minY,
                               width: member.frame.width, height: min(22, member.frame.height))
            guard !uncovered(title, by: covered).contains(where: { $0.width >= min(80, title.width) && $0.height == title.height })
            else { continue }
            let x = min(max(title.minX, canvas.minX), canvas.maxX - columnWidth)
            let y = min(max(title.minY, canvas.minY), canvas.maxY - 22)
            let direct = CGRect(x: x, y: y, width: columnWidth, height: 22)
            if labels.values.allSatisfy({ !usable($0.intersection(direct)) }) {
                labels[member.id] = direct
            } else {
                var closest: CGRect?
                var bestDistance = CGFloat.infinity
                for row in 0..<rows {
                    for column in 0..<columns {
                        let candidate = CGRect(x: canvas.minX + CGFloat(column) * columnWidth, y: canvas.minY + CGFloat(row) * 22,
                                               width: columnWidth, height: 22)
                        let distance = hypot(candidate.minX - x, candidate.minY - y)
                        guard distance < bestDistance,
                              labels.values.allSatisfy({ !usable($0.intersection(candidate)) }) else { continue }
                        closest = candidate
                        bestDistance = distance
                    }
                }
                labels[member.id] = closest
            }
        }
        return labels
    }

    /// A selected group uses its local arrangement. A complete group among loose windows
    /// keeps its own miniature while a partial group contributes only touched windows.
    public static func framing(_ selection: Set<UUID>, in canvas: [CanvasItem]) -> [CanvasItem] {
        guard !selection.isEmpty else { return [] }
        let touched = canvas.filter { !selection.isDisjoint(with: $0.windowIDs) }
        if touched.count == 1, case .group(_, _, _, let children) = touched.first {
            return framing(selection, in: children)
        }
        return touched.flatMap { item -> [CanvasItem] in
            if selection.isSuperset(of: item.windowIDs) { return [item] }
            return members(in: [item]).filter { selection.contains($0.id) }.map { .window(id: $0.id, frame: $0.frame) }
        }
    }

    public static func enclosingFrame(_ frames: [CGRect]) -> CGRect {
        frames.filter(usable).reduce(.null) { $0.union($1) }
    }

    public static func fitted(_ frame: CGRect, within area: CGRect, maximumScale: CGFloat = .greatestFiniteMagnitude) -> CGRect {
        guard usable(frame), usable(area), maximumScale.isFinite, maximumScale > 0 else { return .null }
        let scale = min(area.width / frame.width, area.height / frame.height, maximumScale)
        let width = frame.width * scale
        let height = frame.height * scale
        return CGRect(x: area.midX - width / 2, y: area.midY - height / 2, width: width, height: height)
    }

    private static func flatten(_ item: CanvasItem, inheritedGroups: [UUID]) -> [Member] {
        guard usable(item.frame) else { return [] }
        switch item {
        case .window(let id, let frame):
            return [Member(id: id, frame: frame, groups: inheritedGroups)]
        case .group(let id, _, let frame, let items):
            let bounds = enclosingFrame(items.map(\.frame))
            let fit = fitted(bounds, within: frame)
            guard usable(fit) else { return [] }
            let scale = fit.width / bounds.width
            return items.flatMap { child -> [Member] in
                let rect = child.frame
                let mapped = CGRect(x: fit.minX + (rect.minX - bounds.minX) * scale,
                                    y: fit.minY + (rect.minY - bounds.minY) * scale,
                                    width: rect.width * scale, height: rect.height * scale)
                return flatten(child.withFrame(mapped), inheritedGroups: inheritedGroups + [id])
            }
        }
    }

    static func usable(_ frame: CGRect) -> Bool {
        !frame.isNull && !frame.isInfinite && frame.minX.isFinite && frame.minY.isFinite && frame.width > 0 && frame.height > 0
    }

    static func uncovered(_ frame: CGRect, by obstacles: [CGRect]) -> [CGRect] {
        obstacles.reduce([frame]) { remaining, obstacle in
            remaining.flatMap { area -> [CGRect] in
                let cut = area.intersection(obstacle)
                guard usable(cut) else { return [area] }
                return [
                    CGRect(x: area.minX, y: area.minY, width: area.width, height: cut.minY - area.minY),
                    CGRect(x: area.minX, y: cut.maxY, width: area.width, height: area.maxY - cut.maxY),
                    CGRect(x: area.minX, y: cut.minY, width: cut.minX - area.minX, height: cut.height),
                    CGRect(x: cut.maxX, y: cut.minY, width: area.maxX - cut.maxX, height: cut.height),
                ].filter(usable)
            }
        }
    }
}

public enum FocusLayout {
    public struct Result: Equatable, Sendable {
        public let live: [WindowPlacement]
        public let previews: [UUID]
    }

    public static let titleStripHeight: CGFloat = 22
    public static let reachableTitleWidth: CGFloat = 80

    /// Native sizes are kept. Candidates are sorted by preferred focus and stacking order.
    public static func place(_ candidates: [WindowPlacement], in area: CGRect) -> Result {
        guard CanvasGeometry.usable(area) else { return Result(live: [], previews: candidates.map(\.windowID)) }
        var live: [WindowPlacement] = []
        var previews: [UUID] = []

        for candidate in candidates {
            let frame = candidate.frame
            let occupied = live.map(\.frame)
            if let reachable = frameFor(frame, area: area, occupied: occupied, allowOverhang: live.isEmpty) {
                live.append(WindowPlacement(windowID: candidate.windowID, frame: reachable))
            } else {
                previews.append(candidate.windowID)
            }
        }
        return Result(live: live, previews: previews)
    }

    private static func frameFor(_ frame: CGRect, area: CGRect, occupied: [CGRect], allowOverhang: Bool) -> CGRect? {
        guard CanvasGeometry.usable(frame), allowOverhang || (frame.width <= area.width && frame.height <= area.height) else { return nil }
        let bottom = max(area.minY, area.maxY - frame.height)
        let right = max(area.minX, area.maxX - frame.width)
        var xs = [frame.minX.rounded(), area.minX, right]
        var ys = [frame.minY.rounded(), area.minY, bottom]
        for prior in occupied {
            xs.append(contentsOf: [prior.minX - reachableTitleWidth, prior.maxX + reachableTitleWidth - frame.width])
            ys.append(contentsOf: [prior.minY - titleStripHeight, prior.maxY])
        }

        var best: CGRect?
        var bestDistance = CGFloat.infinity
        for x in xs {
            for y in ys {
                let candidate = CGRect(x: min(max(x, area.minX), right), y: min(max(y, area.minY), bottom),
                                       width: frame.width, height: frame.height)
                let distance = hypot(candidate.minX - frame.minX, candidate.minY - frame.minY)
                guard distance < bestDistance, hasReachableTitle(in: candidate, area: area, occupied: occupied) else { continue }
                bestDistance = distance
                best = candidate
            }
        }
        return best
    }

    private static func hasReachableTitle(in frame: CGRect, area: CGRect, occupied: [CGRect]) -> Bool {
        let height = min(titleStripHeight, frame.height)
        let width = min(reachableTitleWidth, frame.width)
        let strip = CGRect(x: frame.minX, y: frame.minY, width: frame.width, height: height).intersection(area)
        return CanvasGeometry.uncovered(strip, by: occupied).contains { $0.height >= height && $0.width >= width }
    }
}
