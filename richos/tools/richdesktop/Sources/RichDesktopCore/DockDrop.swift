import Foundation

/// A menu choice and its optional direct target refer to the same placement.
/// A nil result is a visible refusal. Releasing there restores the original move.
public struct DockOffer: Equatable, Sendable {
    public let side: DockSide
    public let span: [UUID]
    public let pad: CGRect?
    public let change: DockChange?
    public let checksSize: Bool
}

/// Snapshot from before the native press. All previews use these frames even
/// while the source moves across them. The destination stays still until release.
public struct DockDrop {
    public let source: UUID
    public let layout: DockArrangement
    public let frames: [UUID: CGRect]
    public let safe: CGRect
    public let scale: CGFloat
    public let limits: [UUID: CGSize]
    public let sizing: [UUID: DockSizing]
    private let newGroup = UUID()

    public init(source: UUID, layout: DockArrangement, frames: [UUID: CGRect], safe: CGRect,
                scale: CGFloat, limits: [UUID: CGSize] = [:], sizing: [UUID: DockSizing] = [:]) {
        self.source = source
        self.layout = layout
        self.frames = frames
        self.safe = safe
        self.scale = scale
        self.limits = limits
        self.sizing = sizing
    }

    public func offers(for target: UUID, menu: Bool = false) -> [DockOffer] {
        guard source != target, let moving = frames[source], let anchor = frames[target],
              layout.group(of: source).flatMap({ layout.filledFrom[$0] }) == nil,
              layout.group(of: target).flatMap({ layout.filledFrom[$0] }) == nil else { return [] }
        var base = layout
        base.detach(source, limits: limits, scale: scale)
        let group = base.group(of: target) ?? newGroup
        let destination = base.groups[group] ?? DockLayout(frame: anchor, tree: .window(target))
        guard let nodes = destination.plan(limits: limits, scale: scale)?.nodes else { return [] }
        let size = layout.looseSizes[source] ?? moving.size
        return DockSide.allCases.flatMap { side -> [DockOffer] in
            let spans = destination.spans(at: target, side: side, all: menu)
            let pads = menu ? [] : Self.pads(on: anchor, side: side, count: spans.count)
            return spans.enumerated().compactMap { index, path in
                guard menu || index < pads.count, let span = nodes[path] else { return nil }
                let result = joining(destination, size: size, path: path, side: side)
                let change = result.flatMap { joined -> DockChange? in
                    guard let fitted = fit(joined, side: side) else { return nil }
                    var next = base
                    next.groups[group] = fitted
                    next.looseSizes[source] = size
                    if base.groups[group] == nil {
                        // A swap within a pair only dissolves it while planning this move.
                        next.looseSizes[target] = layout.looseSizes[target] ?? anchor.size
                    }
                    var change = edit(layout.group(of: source) == nil ? "Dock" : "Transfer", to: next)
                    change?.join = .init(moving: source, target: target)
                    return change
                }
                let uncertain = change?.result.contains { id, frame in
                    guard let old = frames[id] else { return false }
                    let facts = sizing[id] ?? DockSizing()
                    return facts.width.untriedShrink(frame.width, from: old.width) ||
                        facts.height.untriedShrink(frame.height, from: old.height)
                } ?? false
                return DockOffer(side: side, span: span.tree.members, pad: menu ? nil : pads[index],
                                 change: change, checksSize: uncertain)
            }
        }
    }

    /// A growing app that spans the entire usable height has no room for
    /// AppKit's one-point bottom clearance during the native size write.
    /// Show that clearance in the picture only when a leaf actually needs
    /// it. Preserve a full-height target and never rule out a tight minimum.
    private func joining(_ destination: DockLayout, size: CGSize, path: [Bool], side: DockSide) -> DockLayout? {
        func join(in bounds: CGRect) -> DockLayout? {
            destination.joining(source, size: size, at: path, side: side, inside: bounds, limits: limits, scale: scale)
        }
        guard let full = join(in: safe) else { return nil }
        guard full.frame.height == safe.height, destination.frame.height < safe.height,
              full.plan(scale: scale)?.frames.contains(where: { member, rect in
                  rect.height == safe.height && (frames[member]?.height ?? rect.height) < rect.height
              }) == true else { return full }
        var room = safe
        room.size.height -= 1
        return join(in: room) ?? full
    }

    /// Fill is a visit. Keep the normal footprint and reuse the current
    /// shares on return so deliberate divider changes survive the visit.
    public func togglingFill(_ id: UUID) -> DockChange? {
        guard var group = layout.groups[id] else { return nil }
        var next = layout
        let normal = next.filledFrom.removeValue(forKey: id)
        if let normal {
            group.frame = normal
        } else {
            next.filledFrom[id] = group.frame
            // Reserve only the return button's height and its two-point gap.
            // Covering a title bar would steal the app's native controls.
            group.frame = safe.divided(atDistance: 26, from: .minYEdge).remainder
        }
        guard let fitted = fit(group, side: nil), safe.contains(fitted.frame) else { return nil }
        next.groups[id] = fitted
        return edit(normal == nil ? "Fill" : "Back to Size", to: next)
    }

    /// Adjust the picture before offering a known refusal again. Each window
    /// gets one pass. If two constraints conflict there is no valid picture.
    private func fit(_ joined: DockLayout, side: DockSide?) -> DockLayout? {
        guard var next = joined.realized(limits: limits, scale: scale) else { return nil }
        for id in joined.tree.members {
            guard let facts = sizing[id], let size = next.plan(scale: scale)?.frames[id]?.size else { continue }
            let proposed = facts.proposal(size)
            for horizontal in [true, false] {
                let delta = horizontal ? proposed.width - size.width : proposed.height - size.height
                if delta == 0 { continue }
                let leading = id == source && side?.horizontal == horizontal && side?.leading == true
                if let adjusted = next.growing(id, horizontal: horizontal, by: delta, leading: leading,
                                               inside: safe, limits: limits, scale: scale) {
                    next = adjusted
                } else {
                    // The display is full. Give the observed size room at the
                    // adjoining split before blocking this choice. This bound
                    // applies only to this picture. One refusal is no proof of
                    // a universal minimum for future layouts.
                    guard delta > 0 else { return nil }
                    var local = limits
                    var minimum = local[id] ?? CGSize(width: 1, height: 1)
                    if horizontal { minimum.width = max(minimum.width, proposed.width) }
                    else { minimum.height = max(minimum.height, proposed.height) }
                    local[id] = minimum
                    guard let adjusted = next.realized(limits: local, scale: scale) else { return nil }
                    next = adjusted
                }
            }
        }
        guard let plan = next.plan(scale: scale), plan.frames.allSatisfy({ id, rect in
            sizing[id].map { $0.proposal(rect.size) == rect.size } ?? true
        }) else { return nil }
        return next
    }

    public func detached(at frame: CGRect) -> DockChange? {
        guard layout.group(of: source) != nil else { return nil }
        var next = layout
        next.detach(source, limits: limits, scale: scale)
        return edit("Undock", to: next, floating: [source: frame])
    }

    /// Include surviving singles for identity checks even when their frames stay put.
    public func edit(_ name: String, to next: DockArrangement, floating: [UUID: CGRect] = [:]) -> DockChange? {
        guard next.valid else { return nil }
        let changed = Set(layout.groups.keys).union(next.groups.keys).filter {
            layout.groups[$0] != next.groups[$0] || layout.filledFrom[$0] != next.filledFrom[$0]
        }
        var ids = Set(floating.keys)
        var desired = floating
        for id in changed {
            ids.formUnion(layout.groups[id]?.tree.members ?? [])
            if let group = next.groups[id] {
                guard let plan = group.plan(limits: limits, scale: scale),
                      plan.frames == group.plan(scale: scale)?.frames,
                      safe.contains(group.frame) else { return nil }
                ids.formUnion(plan.frames.keys)
                desired.merge(plan.frames) { _, new in new }
            }
        }
        let before = frames.filter { ids.contains($0.key) }
        guard !ids.isEmpty, before.count == ids.count else { return nil }
        return DockChange(name: name, before: layout, after: next, original: before,
                          result: desired.merging(before) { proposed, _ in proposed })
    }

    /// Reserve the middle for ordinary overlap. Broader spans sit closer to
    /// the outside. On small targets omit extra choices from the pointer path.
    static func pads(on r: CGRect, side: DockSide, count: Int) -> [CGRect] {
        let small = r.width < 440 || r.height < 330
        let w: CGFloat = small ? 66 : 84, h: CGFloat = small ? 44 : 56
        let depth = side.horizontal ? w : h
        let room = (side.horizontal ? r.width - w : r.height - h) / 2 - 14
        let n = min(count, max(0, Int((room + 7) / (depth + 7))))
        return (0..<n).map { index in
            let inset = 14 + CGFloat(n - index - 1) * (depth + 7)
            var pad = CGRect(x: r.midX - w / 2, y: r.midY - h / 2, width: w, height: h)
            switch side {
            case .left: pad.origin.x = r.minX + inset
            case .right: pad.origin.x = r.maxX - inset - w
            case .above: pad.origin.y = r.minY + inset
            case .below: pad.origin.y = r.maxY - inset - h
            }
            return pad
        }
    }
}

/// A title drag must first move the original window with the pointer. After
/// that, native edge resistance can change the grab offset. Follow successive
/// positions only while the motion still agrees or meets a screen constraint.
public struct DockMotion {
    /// Mouse-up may precede delivery of the last native move. The only
    /// additional position the gesture can own is the exact end of the
    /// original title drag. A nearby independent move is never close enough.
    public static func endpoint(from start: CGPoint, to release: CGPoint, original: CGRect, scale: CGFloat) -> CGRect {
        func pixel(_ value: CGFloat) -> CGFloat { (value * scale).rounded() / scale }
        return CGRect(x: pixel(original.minX + release.x - start.x),
                      y: pixel(original.minY + release.y - start.y),
                      width: original.width, height: original.height)
    }

    private var last: (pointer: CGPoint, origin: CGPoint)?

    public init() {}

    public mutating func follows(from start: CGPoint, to point: CGPoint, original: CGRect, now: CGRect, safe: CGRect,
                                 display: CGRect? = nil, above: CGRect? = nil) -> Bool {
        guard original.size == now.size, hypot(now.minX - original.minX, now.minY - original.minY) >= 3 else { return false }
        func tracks(_ pointer: CGFloat, _ window: CGFloat, _ lower: CGFloat, _ upper: CGFloat, _ position: CGFloat) -> Bool {
            if abs(pointer - window) <= 12 { return true }
            return last != nil && ((pointer > window && abs(position - upper) <= 2) ||
                                   (pointer < window && abs(position - lower) <= 2))
        }
        let dx = point.x - start.x, dy = point.y - start.y
        let distance = hypot(dx, dy)
        guard distance >= 3 else { return false }
        let x = now.minX - original.minX, y = now.minY - original.minY
        // WindowServer can coalesce samples and native magnetic edges can
        // consume part of the travel. Accept bounded lag along the drag only
        // when the pointer is still on the title strip of the pressed window.
        let along = (x * dx + y * dy) / distance
        let across = abs(x * dy - y * dx) / distance
        let onTitle = now.contains(point) && point.y - now.minY <= 42
        // A long native drag can move ahead as well as fall behind when
        // edges attract. Require the same direction, a close endpoint and
        // the actual title under the pointer. Never infer a drag from a jump.
        let following = onTitle && along >= 3 && abs(distance - along) <= max(48, distance / 8) &&
            across <= max(12, distance / 12)
        let direct = abs(x - dx) <= 12 && abs(y - dy) <= 12
        if !direct && !following {
            guard let last else { return false }
            let stationaryChange = point == last.pointer && now.origin != last.origin
            func constrained(by bounds: CGRect) -> Bool {
                // Native tracking can finish the free axis a frame after the
                // pointer stops at a display limit. Recognize the exact end
                // of this established title drag, never a nearby later move.
                let desired = CGPoint(x: original.minX + dx, y: original.minY + dy)
                let limited = CGPoint(x: min(max(desired.x, bounds.minX), bounds.maxX - now.width),
                                      y: min(max(desired.y, bounds.minY), bounds.maxY - now.height))
                if desired != limited, bounds.contains(now),
                   abs(now.minX - limited.x) <= 0.5, abs(now.minY - limited.y) <= 0.5 { return true }
                // AppKit can hold a document one point inside the usable
                // edge. The free axis may finish after the pointer stops.
                // Require the very same held coordinate and the exact free
                // endpoint. A later independent move on either axis fails.
                if bounds.contains(now) {
                    if limited.y != desired.y, now.minY == last.origin.y, abs(now.minY - limited.y) <= 2,
                       abs(now.minX - desired.x) <= 0.5 { return true }
                    if limited.x != desired.x, now.minX == last.origin.x, abs(now.minX - limited.x) <= 2,
                       abs(now.minY - desired.y) <= 0.5 { return true }
                }
                guard !stationaryChange else { return false }
                let clamped = abs(now.maxY - bounds.maxY) <= 2 || abs(now.minY - bounds.minY) <= 2 ||
                    abs(now.maxX - bounds.maxX) <= 2 || abs(now.minX - bounds.minX) <= 2
                // At the Dock, macOS can hold the bottom edge and resist
                // horizontal travel at the same time. A coalesced pointer
                // sample can then run ahead of BOTH axes. Require a prior
                // verified move, progress only along that sample and the
                // same constrained edge. A later move at rest still fails.
                func held(_ from: CGFloat, _ to: CGFloat, _ travel: CGFloat, _ end: CGFloat) -> Bool {
                    let progress = to - from
                    return abs(to - end) <= 64 && progress >= min(0, travel) && progress <= max(0, travel)
                }
                if abs(now.minY - limited.y) <= 2, limited.y != desired.y,
                   abs(last.origin.y - limited.y) <= 2,
                   held(last.origin.x, now.minX, point.x - last.pointer.x, limited.x) { return true }
                if abs(now.minX - limited.x) <= 2, limited.x != desired.x,
                   abs(last.origin.x - limited.x) <= 2,
                   held(last.origin.y, now.minY, point.y - last.pointer.y, limited.y) { return true }
                return clamped &&
                    tracks(point.x - last.pointer.x, now.minX - last.origin.x, bounds.minX, bounds.maxX - now.width, now.minX) &&
                    tracks(point.y - last.pointer.y, now.minY - last.origin.y, bounds.minY, bounds.maxY - now.height, now.minY)
            }
            // Other windows can hold just one axis against a magnetic edge.
            // Only continue an established drag while the same title is under
            // the pointer, one moving axis tracks and the other merely lags.
            func resists(_ travel: CGFloat, _ actual: CGFloat) -> Bool {
                actual >= min(0, travel) - 12 && actual <= max(0, travel) + 12
            }
            let resisted = !stationaryChange && onTitle && ((abs(y) >= 3 && abs(y - dy) <= 12 && resists(dx, x)) ||
                                       (abs(x) >= 3 && abs(x - dx) <= 12 && resists(dy, y)))
            // Native edge attraction can carry the top border just past the
            // pointer. Keep an established title drag only when the original
            // grab offset is exact on the other axis. Never accept a new
            // displacement under a stationary pointer on this evidence.
            let atTopEdge = now.insetBy(dx: 0, dy: -8).contains(point) && point.y <= now.minY + 42
            // When macOS holds the title directly below a stationary
            // neighbor, the pointer can already be on that neighbor's pad.
            // Use the actual shared edge, not a wider title hit area.
            let pinned = above.map { $0.contains(point) && abs(now.minY - $0.maxY) <= 2 && dy < y && y <= 0 } == true
            let attracted = !stationaryChange && abs(x - dx) <= 0.5 && ((atTopEdge && abs(y - dy) <= 24) || pinned)
            // AppKit can hold the bottom at the Dock, then let the same
            // document slide behind it with a shifted grab point. Continue
            // only from that edge, with the original horizontal grab intact
            // and matching downward travel. A move at rest is never evidence.
            let heldBottom = safe.maxY - original.height
            let verticalTravel = point.y - last.pointer.y
            let progress = now.minY - last.origin.y
            let pastDock = !stationaryChange && now.contains(point) && last.origin.y >= heldBottom - 2 &&
                now.minY > heldBottom && abs(x - dx) <= 1 && dy >= y && dy - y <= 64 &&
                progress >= 0 && abs(progress - verticalTravel) <= 12 &&
                display.map { $0.contains(now) } == true
            guard attracted || resisted || pastDock || constrained(by: safe) || display.map(constrained) == true else { return false }
        }
        last = (point, now.origin)
        return true
    }
}

/// Keep the maximum excursion, including a return over a target after Escape.
public struct DockPull {
    private let origin: CGPoint
    private let linked: Bool
    private var canceledAt: CGPoint?
    public private(set) var pulled = false
    public private(set) var freely = false
    public var canceled: Bool { canceledAt != nil }
    public var restore: Bool { canceled ? !freely : linked && !pulled }

    public init(at origin: CGPoint, linked: Bool) {
        self.origin = origin
        self.linked = linked
    }

    public mutating func cancel(at point: CGPoint) {
        if canceledAt == nil { canceledAt = point }
    }

    public mutating func move(to point: CGPoint) {
        if let canceledAt {
            if !linked && hypot(point.x - canceledAt.x, point.y - canceledAt.y) >= 30 { freely = true }
        } else if hypot(point.x - origin.x, point.y - origin.y) >= (linked ? 24 : 30) { pulled = true }
    }
}
