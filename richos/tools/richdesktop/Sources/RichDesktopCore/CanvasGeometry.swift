import CoreGraphics
import Foundation

public enum CanvasGeometry {
    /// The bottom-right handle scales the whole selection around its fixed
    /// upper-left corner. A horizontal or vertical pull alone can shrink it.
    public static func scaled(_ frame: CGRect, in unit: CGRect, by drag: CGVector, minimumScale: CGFloat) -> CGRect {
        guard usable(unit) else { return frame }
        let x = drag.dx / unit.width, y = drag.dy / unit.height
        let factor = max(minimumScale, 1 + (abs(x) >= abs(y) ? x : y))
        return CGRect(x: unit.minX + (frame.minX - unit.minX) * factor,
                      y: unit.minY + (frame.minY - unit.minY) * factor,
                      width: frame.width * factor, height: frame.height * factor)
    }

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

        private let border: CGFloat

        public init(members: [Member], labels: [UUID: CGRect] = [:], border: CGFloat = 0) {
            self.border = border
            var covered = labels.values.filter(CanvasGeometry.usable)
            regions = members.filter { CanvasGeometry.usable($0.frame) }.map { member in
                let inside = member.frame.insetBy(dx: border, dy: border)
                let exposed = CanvasGeometry.usable(inside) ? CanvasGeometry.uncovered(inside, by: covered) : []
                covered.append(member.frame)
                let label = labels[member.id].flatMap { CanvasGeometry.usable($0) ? $0 : nil }
                return (member.id, exposed + [label].compactMap { $0 })
            }
        }

        public func touched(by rectangle: CGRect) -> [UUID] {
            let selection = rectangle.standardized
            guard CanvasGeometry.usable(selection) else { return [] }
            return regions.compactMap { region in
                region.areas.contains { area in
                    let overlap = area.intersection(selection)
                    return !overlap.isNull && overlap.width > border / 2 && overlap.height > border / 2
                } ? region.id : nil
            }
        }
    }

    public struct CoveredLabel {
        public let frame: CGRect
        public let coveringWindow: UUID?
    }

    public static func titleFrame(in tile: CGRect) -> CGRect {
        CGRect(x: tile.minX + 8, y: tile.minY + 3, width: max(0, tile.width - 16), height: 19)
    }

    /// Place a readable tag when a window's title is covered or cannot fit on its card.
    public static func coveredLabels(for members: [Member], within canvas: CGRect,
                                     titleWidths: [UUID: CGFloat] = [:],
                                     visibleLabelFrames: [UUID: [CGRect]] = [:],
                                     titlesNeedingTags: Set<UUID> = [],
                                     tagWidth: (UUID, UUID?) -> CGFloat = { _, _ in 240 }) -> [UUID: CoveredLabel] {
        var labels: [UUID: CoveredLabel] = [:]
        guard usable(canvas), canvas.width >= 80, canvas.height >= 24 else { return labels }
        var front: [Member] = []
        var occupied: [CGRect] = []
        var displaced: [(member: Member, cover: Member?)] = []

        for member in members where usable(member.frame) {
            defer { front.append(member) }
            var title = titleFrame(in: member.frame)
            title.size.width = min(title.width, titleWidths[member.id] ?? title.width)
            let footprints = ([title] + visibleLabelFrames[member.id, default: []]).filter(usable)
            let cover = front.first { window in
                footprints.contains { usable(window.frame.intersection($0)) }
            }
            if cover != nil || titlesNeedingTags.contains(member.id) {
                displaced.append((member, cover))
            } else {
                occupied += footprints
            }
        }

        let height: CGFloat = 24
        for (member, cover) in displaced {
            let width = min(canvas.width, max(80, tagWidth(member.id, cover?.id)))
            let overlap = cover.map { member.frame.intersection($0.frame) }
            let anchor = overlap.flatMap { usable($0) ? $0 : nil } ?? member.frame
            let x = min(max(anchor.minX, canvas.minX), canvas.maxX - width)
            let y = min(max(anchor.minY, canvas.minY), canvas.maxY - height)
            let direct = CGRect(x: x, y: y, width: width, height: height)
            if let frame = nearestFreeFrame(to: direct, within: canvas, avoiding: occupied) {
                labels[member.id] = CoveredLabel(frame: frame, coveringWindow: cover?.id)
                occupied.append(frame)
            }
        }
        return labels
    }

    static func nearestFreeFrame(to desired: CGRect, within canvas: CGRect,
                                 avoiding occupied: [CGRect]) -> CGRect? {
        func isFree(_ frame: CGRect) -> Bool {
            occupied.allSatisfy { !usable($0.intersection(frame)) }
        }
        if isFree(desired) { return desired }

        // A closest available frame is either aligned with the anchor or flush
        // with an obstacle or canvas edge on each axis.
        var xs = [desired.minX, canvas.minX, canvas.maxX - desired.width]
        var ys = [desired.minY, canvas.minY, canvas.maxY - desired.height]
        for frame in occupied {
            xs += [frame.minX - desired.width, frame.maxX]
            ys += [frame.minY - desired.height, frame.maxY]
        }
        var closest: CGRect?
        var bestDistance = CGFloat.infinity
        for y in ys where y >= canvas.minY && y <= canvas.maxY - desired.height {
            for x in xs where x >= canvas.minX && x <= canvas.maxX - desired.width {
                let distance = hypot(x - desired.minX, y - desired.minY)
                guard distance < bestDistance else { continue }
                let candidate = CGRect(origin: CGPoint(x: x, y: y), size: desired.size)
                guard isFree(candidate) else { continue }
                closest = candidate
                bestDistance = distance
            }
        }
        return closest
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

    public static func uncovered(_ frame: CGRect, by obstacles: [CGRect]) -> [CGRect] {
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

    public static func hasReachableTitle(in frame: CGRect, area: CGRect, occupied: [CGRect]) -> Bool {
        let height = min(titleStripHeight, frame.height)
        let width = min(reachableTitleWidth, frame.width)
        let strip = CGRect(x: frame.minX, y: frame.minY, width: frame.width, height: height).intersection(area)
        return CanvasGeometry.uncovered(strip, by: occupied).contains { $0.height >= height && $0.width >= width }
    }
}
