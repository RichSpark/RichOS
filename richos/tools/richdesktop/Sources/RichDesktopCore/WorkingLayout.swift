import Foundation

/// One framing, in front-to-back order. The same geometry drives the save
/// preview, recall and a sweep. Only the returned copy can change on a visit.
public struct WorkingLayout: Equatable, Sendable {
    public var placements: [WindowPlacement]
    public var layout: SavedLayout
    public private(set) var previewOnly: Set<UUID> = []
    public private(set) var overlaps = false

    public init(placements: [WindowPlacement], layout: SavedLayout) {
        self.placements = placements
        self.layout = layout
    }

    /// Use the local footprint even if a member is currently filling the
    /// screen. Keep the stack separate from the document receiving typing.
    public static func capture(_ stack: [WindowPlacement], primary: UUID?, links: DockArrangement,
                               area: CGRect, scale: CGFloat) -> Self? {
        guard let first = stack.first, CanvasGeometry.usable(area), scale.isFinite, scale > 0 else { return nil }
        let ids = Set(stack.map(\.windowID))
        guard ids.count == stack.count, stack.allSatisfy({ CanvasGeometry.usable($0.frame) }) else { return nil }
        let normal = links.resting()
        let local = normal.frames(scale: scale)
        var frames: [UUID: CGRect] = [:]
        for item in stack { frames[item.windowID] = local[item.windowID] ?? item.frame }
        let subset = normal.subset(ids, frames: frames)
        let split = subset.frames(scale: scale)
        let selected = stack.map { item in
            var next = item
            next.frame = split[item.windowID] ?? frames[item.windowID] ?? item.frame
            return next
        }
        let key = primary.flatMap { ids.contains($0) ? $0 : nil } ?? first.windowID
        return Self(placements: selected, layout: SavedLayout(area: area, scale: scale, primary: key, arrangement: subset))
    }

    private struct Piece {
        let id: UUID
        let tree: DockTree
        let frame: CGRect
        let minimum: CGSize
        func fits(_ area: CGRect) -> Bool { minimum.width <= area.width && minimum.height <= area.height }
    }

    /// Recall uses the saved display as the reference. A fresh sweep zooms
    /// the selected bounds. Drop missing leaves only from the working copy.
    public func fit(_ members: Set<UUID>, in area: CGRect, scale: CGFloat,
                    limits: [UUID: CGSize], zoom: Bool) -> Self? {
        guard CanvasGeometry.usable(area), scale.isFinite, scale > 0,
              var visit = Self.capture(placements.filter { members.contains($0.windowID) }, primary: layout.primary,
                                       links: layout.arrangement, area: layout.area, scale: layout.scale) else { return nil }
        var links = visit.layout.arrangement
        var pieces: [Piece] = []
        var seen = Set<UUID>()
        for item in visit.placements {
            let id = links.group(of: item.windowID) ?? item.windowID
            guard seen.insert(id).inserted else { continue }
            let group = links.groups[id]
            let tree = group?.tree ?? .window(id)
            pieces.append(Piece(id: id, tree: tree, frame: group?.frame ?? item.frame, minimum: tree.minimum(limits)))
        }

        // If a linked unit cannot fit even by itself, keep its members
        // independently reachable for this visit. Preserve the saved tree.
        let broken = pieces.filter { links.groups[$0.id] != nil && !$0.fits(area) }
        if !broken.isEmpty {
            for piece in broken {
                links.groups[piece.id] = nil
                for id in piece.tree.members { links.looseSizes[id] = nil }
            }
            visit.layout.arrangement = links
            return visit.fit(members, in: area, scale: scale, limits: limits, zoom: zoom)
        }
        for piece in pieces where !piece.fits(area) { visit.previewOnly.insert(piece.id) }
        pieces.removeAll { visit.previewOnly.contains($0.id) }
        guard !pieces.isEmpty else { return visit }
        let bounds = pieces.reduce(CGRect.null) { $0.union($1.frame) }
        let origin = zoom ? bounds : layout.area
        guard CanvasGeometry.usable(origin) else { return nil }
        let factor = min(area.width / origin.width, area.height / origin.height)
        let unit = zoom ? factor : min(1, factor)
        func pixel(_ n: CGFloat) -> CGFloat { (n * scale).rounded() / scale }
        var targets: [UUID: CGRect] = [:]
        for piece in pieces {
            let r = piece.frame
            let w = min(area.width, max(piece.minimum.width, pixel(r.width * unit)))
            let h = min(area.height, max(piece.minimum.height, pixel(r.height * unit)))
            let x = area.midX + (r.midX - origin.midX) * unit - w / 2
            let y = area.midY + (r.midY - origin.midY) * unit - h / 2
            targets[piece.id] = CGRect(x: max(area.minX, min(area.maxX - w, pixel(x))),
                                       y: max(area.minY, min(area.maxY - h, pixel(y))), width: w, height: h)
        }
        let crowded = pieces.indices.contains { i in
            pieces[..<i].contains { !targets[pieces[i].id]!.intersection(targets[$0.id]!).isEmpty }
        }
        if crowded {
            if let separate = Self.separate(pieces, area: area, scale: scale) {
                targets = separate
            } else {
                visit.overlaps = true
            }
        }
        for piece in pieces {
            guard let frame = targets[piece.id], links.groups[piece.id] != nil else { continue }
            let group = DockLayout(frame: frame, tree: piece.tree)
            guard let plan = group.plan(limits: limits, scale: scale) else { return nil }
            // A smaller display can clamp a split. Record the *actual*
            // divider in the visit so the next gesture starts exactly there.
            func fitted(_ tree: DockTree, _ path: [Bool]) -> DockTree {
                guard case let .split(axis, share, left, right) = tree,
                      let whole = plan.nodes[path]?.frame, let first = plan.nodes[path + [false]]?.frame else { return tree }
                let actual = axis ? first.width / whole.width : first.height / whole.height
                let length = axis ? whole.width : whole.height
                return .split(horizontal: axis, share: abs(share - actual) * length * scale <= 0.5 ? share : actual,
                              first: fitted(left, path + [false]), second: fitted(right, path + [true]))
            }
            links.groups[piece.id] = DockLayout(frame: frame, tree: fitted(piece.tree, []))
            targets.merge(plan.frames) { _, new in new }
        }
        for i in visit.placements.indices {
            if let frame = targets[visit.placements[i].windowID] { visit.placements[i].frame = frame }
        }
        visit.layout = SavedLayout(area: area, scale: scale, primary: visit.layout.primary, arrangement: links)
        return visit
    }

    /// Try rows and columns in spatial order. Each row gets its own
    /// minimum height and each member its own minimum width. A temporary
    /// packing never creates a permanent link between independent pieces.
    private static func separate(_ pieces: [Piece], area: CGRect, scale: CGFloat) -> [UUID: CGRect]? {
        var best: (cost: CGFloat, frames: [UUID: CGRect])?
        for horizontal in [true, false] {
            let sorted = pieces.sorted { horizontal ? $0.frame.midY < $1.frame.midY : $0.frame.midX < $1.frame.midX }
            for count in 1...pieces.count {
                var rows: [[Piece]] = []
                for i in 0..<count {
                    let section = sorted[(i * sorted.count / count)..<((i + 1) * sorted.count / count)]
                    rows.append(section.sorted { horizontal ? $0.frame.midX < $1.frame.midX : $0.frame.midY < $1.frame.midY })
                }
                func chain(_ trees: [DockTree], axis: Bool) -> DockTree {
                    if trees.count == 1 { return trees[0] }
                    let mid = trees.count / 2
                    return .split(horizontal: axis, share: CGFloat(mid) / CGFloat(trees.count),
                                  first: chain(Array(trees[..<mid]), axis: axis),
                                  second: chain(Array(trees[mid...]), axis: axis))
                }
                let tree = chain(rows.map { chain($0.map { .window($0.id) }, axis: horizontal) }, axis: !horizontal)
                let limits = Dictionary(uniqueKeysWithValues: pieces.map { ($0.id, $0.minimum) })
                guard let plan = DockLayout(frame: area, tree: tree).plan(limits: limits, scale: scale) else { continue }
                let cost = pieces.reduce(CGFloat.zero) { sum, piece in
                    let frame = plan.frames[piece.id]!
                    return sum + abs(log((frame.width / frame.height) / (piece.frame.width / piece.frame.height)))
                }
                if best == nil || cost < best!.cost { best = (cost, plan.frames) }
            }
        }
        return best?.frames
    }
}
