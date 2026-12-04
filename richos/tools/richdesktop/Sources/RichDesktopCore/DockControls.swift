import Foundation
import CoreGraphics

/// Keep ordinary captions short. When an app appears twice, use document
/// names. Number indistinguishable stationary peers in front-to-back order.
/// Captions are presentation only and never decide window identity.
public func dockCaptions(_ windows: [(app: String, title: String)], moving: Int) -> [String] {
    let apps = windows.map(\.app)
    let names = windows.map { window -> String in
        guard apps.firstIndex(of: window.app) != apps.lastIndex(of: window.app) else { return window.app }
        let title = window.title.split(whereSeparator: \.isWhitespace).joined(separator: " ")
        return title.isEmpty ? window.app : title
    }
    return names.indices.map { index in
        let name = names[index]
        let peers = names.indices.filter { names[$0] == name }
        guard peers.count > 1 else { return name }
        if index == moving { return "Moving · " + name }
        let stationary = peers.filter { $0 != moving }
        guard stationary.count > 1, let rank = stationary.firstIndex(of: index) else { return name }
        return "\(rank + 1) · " + name
    }
}

/// Include every pad and outline, plus room for the nearby caption. Clip
/// at the usable bounds so AppKit never shifts the picture below a menu bar.
public func dockPictureBounds(anchor: CGRect, shapes: [CGRect], display: CGRect) -> CGRect {
    let area = shapes.reduce(anchor) { $0.union($1) }
    return area.insetBy(dx: -320, dy: -100).integral.intersection(display)
}

/// Keep action labels clear of every drop target, including neighboring spans.
/// If a cell is crowded its optional name can yield to the action and pads.
public func dockCaption(size: CGSize, near point: CGPoint, inside area: CGRect, avoiding obstacles: [CGRect]) -> CGRect? {
    guard size.width > 0, size.height > 0, size.width <= area.width, size.height <= area.height else { return nil }
    let x = min(area.maxX - size.width, max(area.minX, point.x - size.width / 2))
    let y = min(area.maxY - size.height, max(area.minY, point.y - size.height / 2))
    let preferred = CGRect(origin: CGPoint(x: x, y: y), size: size)
    let exclusions = obstacles.map { $0.insetBy(dx: -5, dy: -5) }
    if !exclusions.contains(where: { $0.intersects(preferred) }) { return preferred }
    var best: CGRect?
    var distance = CGFloat.infinity
    // Two pads can force a diagonal move. The closest free rectangle
    // touches an obstacle on each displaced axis, possibly different ones.
    let xs = [x] + exclusions.flatMap { [$0.maxX, $0.minX - size.width] }
    let ys = [y] + exclusions.flatMap { [$0.maxY, $0.minY - size.height] }
    for left in xs {
        for bottom in ys {
            let candidate = CGRect(origin: CGPoint(x: left, y: bottom), size: size)
            let d = hypot(left - x, bottom - y)
            if d < distance, area.contains(candidate), !exclusions.contains(where: { $0.intersects(candidate) }) {
                best = candidate
                distance = d
            }
        }
    }
    return best
}

extension DockLayout {
    public struct Seam: Equatable, Sendable {
        public let path: [Bool]
        public let horizontalMove: Bool
        public let frame: CGRect
    }

    /// Each strip is an actual input region. Never put a transparent rectangular
    /// window over a hole in a divider. A covering app owns the whole hole.
    public func seams(avoiding covers: [CGRect], scale: CGFloat) -> [Seam] {
        guard let plan = plan(scale: scale) else { return [] }
        var result: [Seam] = []
        for (path, node) in plan.nodes {
            guard case let .split(horizontal, _, _, _) = node.tree,
                  let first = plan.nodes[path + [false]]?.frame else { continue }
            let r = node.frame
            let strip = horizontal
                ? CGRect(x: first.maxX - 4, y: r.minY + 3, width: 8, height: r.height - 6)
                : CGRect(x: r.minX + 3, y: first.maxY - 4, width: r.width - 6, height: 8)
            guard strip.width > 0, strip.height > 0 else { continue }
            // Remove the whole cross-section at an obstacle, even when only
            // one edge is covered. This keeps every grip centered on its seam.
            let masks = covers.filter { $0.intersects(strip) }.map { cover in
                horizontal ? CGRect(x: strip.minX, y: cover.minY, width: strip.width, height: cover.height)
                           : CGRect(x: cover.minX, y: strip.minY, width: cover.width, height: strip.height)
            }
            for piece in CanvasGeometry.uncovered(strip, by: masks) where (horizontal ? piece.height : piece.width) >= 16 {
                result.append(Seam(path: path, horizontalMove: horizontal, frame: piece))
            }
        }
        return result.sorted { a, b in
            if a.frame.minY != b.frame.minY { return a.frame.minY < b.frame.minY }
            return a.frame.minX < b.frame.minX
        }
    }

    /// At a crossing take the axis of the first decisive movement. Keep that
    /// choice in the gesture until release.
    public static func seam(at press: CGPoint, movingTo point: CGPoint, among seams: [Seam]) -> Seam? {
        let hits = seams.filter { $0.frame.contains(press) }
        guard hits.count > 1 else { return hits.first }
        let x = abs(point.x - press.x), y = abs(point.y - press.y)
        guard max(x,y) >= 3, abs(x-y) >= 1 else { return nil }
        return hits.first { $0.horizontalMove == (x > y) }
    }

    /// Keep the grip outside app-owned chrome. Prefer the center above the
    /// arrangement, then slide along the same edge before trying another edge.
    public func handle(inside safe: CGRect, avoiding covers: [CGRect], size: CGSize = CGSize(width: 76, height: 24)) -> CGRect? {
        let top = CGRect(x: frame.minX, y: frame.minY - size.height - 2, width: frame.width, height: size.height)
        let bottom = top.offsetBy(dx: 0, dy: frame.height + size.height + 4)
        let left = CGRect(x: frame.minX - size.width - 2, y: frame.minY, width: size.width, height: frame.height)
        let right = left.offsetBy(dx: frame.width + size.width + 4, dy: 0)
        for edge in [top, bottom, right, left] {
            let strip = edge.intersection(safe)
            guard !strip.isNull else { continue }
            let spaces = CanvasGeometry.uncovered(strip, by: covers)
            let candidates = spaces.filter { $0.width >= size.width && $0.height >= size.height }.map { space in
                CGRect(x: max(space.minX, min(space.maxX - size.width, edge.midX - size.width / 2)),
                       y: max(space.minY, min(space.maxY - size.height, edge.midY - size.height / 2)),
                       width: size.width, height: size.height)
            }
            if let closest = candidates.min(by: {
                hypot($0.midX - edge.midX, $0.midY - edge.midY) < hypot($1.midX - edge.midX, $1.midY - edge.midY)
            }) { return closest }
        }
        return nil
    }
}
