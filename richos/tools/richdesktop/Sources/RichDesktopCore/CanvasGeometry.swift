import CoreGraphics
import Foundation

public enum CanvasGeometry {
    public struct Member: Equatable, Sendable {
        public let id: UUID
        public let frame: CGRect
        public let groups: [UUID]
    }

    /// Canvas and native placement coordinates have their origin at the top left.
    /// The first item in an array is the frontmost one.
    public static func members(in items: [CanvasItem]) -> [Member] {
        items.flatMap { flatten($0, inheritedGroups: []) }
    }

    public static func sweep(_ rectangle: CGRect, members: [Member]) -> [UUID] {
        let selection = rectangle.standardized
        guard usable(selection) else { return [] }
        var covered: [CGRect] = []
        var result: [UUID] = []
        for member in members where usable(member.frame) {
            let exposed = uncovered(member.frame, by: covered)
            if exposed.contains(where: { $0.intersects(selection) }) {
                result.append(member.id)
            }
            covered.append(member.frame)
        }
        return result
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
        var xs = [frame.minX, area.minX, right]
        var ys = [frame.minY, area.minY, bottom]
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
