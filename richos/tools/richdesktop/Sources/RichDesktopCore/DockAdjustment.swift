import Foundation

extension CGRect {
    /// Some apps clamp an AX size to the space below the current title bar.
    /// Use the same safe intermediate origin for forward placement and repair.
    public func roomToResize(to target: CGRect, inside safe: CGRect) -> CGPoint {
        // At a flush lower edge AppKit can take a point off a growing window.
        // Leave room during the size write, then set its exact final position.
        let room = safe.insetBy(dx: 1, dy: 1)
        let resized = CGRect(origin: origin, size: target.size)
        // An oversized native window cannot fit anywhere before shrinking.
        // Moving it first can make the app clamp the size during a position write.
        if (width > safe.width || height > safe.height), target.width <= width, target.height <= height,
           safe.contains(resized) { return origin }
        // An app may accept only part of a shrink. Keep both sizes on the
        // display even when the native drag ended with a side off screen.
        if safe.contains(self), room.contains(resized) { return origin }
        let width = max(self.width, target.width), height = max(self.height, target.height)
        return CGPoint(x: max(safe.minX, min(target.minX, room.maxX - width)),
                       y: max(safe.minY, min(target.minY, room.maxY - height)))
    }
}

extension DockLayout {
    public func translated(by delta: CGPoint, inside safe: CGRect, scale: CGFloat) -> DockLayout? {
        guard scale > 0, delta.x.isFinite, delta.y.isFinite, frame.width <= safe.width, frame.height <= safe.height else { return nil }
        var result = self
        let x = ((frame.minX + delta.x) * scale).rounded() / scale
        let y = ((frame.minY + delta.y) * scale).rounded() / scale
        result.frame.origin = CGPoint(x: max(safe.minX, min(x, safe.maxX - frame.width)),
                                      y: max(safe.minY, min(y, safe.maxY - frame.height)))
        return result
    }

    /// Infer only unambiguous single edges or corners from a native resize.
    /// Moving both ends of one axis is external movement, never a linked edit.
    public func resizing(_ member: UUID, from start: CGRect, to end: CGRect, inside safe: CGRect,
                         limits: [UUID: CGSize] = [:], scale: CGFloat) -> DockLayout? {
        let tolerance = 1 / scale
        let moves: [(DockSide, CGFloat, CGFloat)] = [
            (.left, start.minX, end.minX), (.right, start.maxX, end.maxX),
            (.above, start.minY, end.minY), (.below, start.maxY, end.maxY)
        ]
        var result = self
        var axes = Set<Bool>()
        for (side, old, new) in moves where abs(old - new) > tolerance {
            guard axes.insert(side.horizontal).inserted,
                  let next = result.adjusting(member, side: side, to: new, inside: safe, limits: limits, scale: scale) else { return nil }
            result = next
        }
        return axes.isEmpty ? nil : result
    }

    /// Use only axes the user actually resized. For an outer resize preserve
    /// the opposite anchor and the split ratios. The resulting movement of
    /// every edge must still fit the single-step correction budget.
    public func settlingResize(from old: DockLayout, member: UUID, observed: CGSize,
                               inside safe: CGRect, scale: CGFloat, step: CGSize? = nil) -> DockLayout? {
        guard let proposed = plan(scale: scale), let cell = proposed.frames[member] else { return nil }
        var adjusted = self
        for axis in [true, false] {
            let requested = axis ? cell.width : cell.height
            let answer = axis ? observed.width : observed.height
            let bound = min(24, axis ? step?.width ?? 24 : step?.height ?? 24)
            guard answer != requested else { continue }
            guard answer > 0, abs(answer - requested) <= bound else { return nil }
            let low = axis ? frame.minX : frame.minY, high = axis ? frame.maxX : frame.maxY
            let lowMoved = low != (axis ? old.frame.minX : old.frame.minY)
            let highMoved = high != (axis ? old.frame.maxX : old.frame.maxY)
            if lowMoved != highMoved {
                // Inverting an already rounded split can miss the cell by one
                // pixel. Find the nearest exact boundary in the small allowed
                // interval, using only the preview calculator. No native probes.
                let sign: CGFloat = answer > requested ? 1 : -1
                guard bound.isFinite, scale.isFinite, scale > 0, scale <= 8 else { return nil }
                var match: DockLayout?
                for pixels in 0...Int(bound * scale) {
                    let length = high - low + sign * CGFloat(pixels) / scale
                    var candidate = adjusted
                    if axis {
                        candidate.frame.origin.x = lowMoved ? high - length : low
                        candidate.frame.size.width = length
                    } else {
                        candidate.frame.origin.y = lowMoved ? high - length : low
                        candidate.frame.size.height = length
                    }
                    guard safe.contains(candidate.frame),
                          let actual = candidate.plan(scale: scale)?.frames[member] else { continue }
                    if (axis ? actual.width : actual.height) == answer {
                        match = candidate
                        break
                    }
                }
                guard let match else { return nil }
                adjusted = match
            } else {
                guard let before = old.plan(scale: scale)?.frames[member] else { return nil }
                let left = axis ? cell.minX != before.minX : cell.minY != before.minY
                let right = axis ? cell.maxX != before.maxX : cell.maxY != before.maxY
                guard left != right else { return nil }
                let side: DockSide = axis ? (left ? .left : .right) : (left ? .above : .below)
                guard let next = adjusted.settling(member, side: side, observed: answer, step: bound,
                                                   inside: safe, scale: scale) else { return nil }
                adjusted = next
            }
        }
        guard let actual = adjusted.plan(scale: scale)?.frames[member],
              abs(actual.width - observed.width) <= 1 / scale,
              abs(actual.height - observed.height) <= 1 / scale else { return nil }
        return adjusted
    }

    /// Use the same bounded alignment for the picture and a newly learned
    /// answer at release. If different members need incompatible positions,
    /// leave the existing layout alone.
    public func aligned(from old: DockLayout, divider: [Bool]? = nil, sizing: [UUID: DockSizing],
                        inside safe: CGRect, scale: CGFloat) -> DockLayout? {
        var next = self
        for id in tree.members {
            guard let facts = sizing[id], let cell = next.plan(scale: scale)?.frames[id] else { continue }
            let size = facts.proposal(cell.size)
            if size == cell.size { continue }
            let corrected: DockLayout?
            if let divider {
                corrected = next.settlingDivider(divider, member: id, observed: size,
                                                step: facts.correctionLimit, inside: safe, scale: scale)
            } else {
                corrected = next.settlingResize(from: old, member: id, observed: size,
                                               inside: safe, scale: scale, step: facts.correctionLimit)
            }
            guard let corrected else { return nil }
            next = corrected
        }
        guard let plan = next.plan(scale: scale), plan.frames.allSatisfy({ id, frame in
            sizing[id].map { $0.proposal(frame.size) == frame.size } ?? true
        }) else { return nil }
        return next
    }

    /// A shared edge can move to accommodate one app's observed answer. Keep
    /// the opposite edge of that cell fixed. Never retry a second correction.
    public func settlingDivider(_ path: [Bool], member: UUID, observed: CGSize, step: CGSize?,
                                inside safe: CGRect, scale: CGFloat) -> DockLayout? {
        guard let node = plan(scale: scale)?.nodes[path], case let .split(axis, _, a, b) = node.tree,
              let before = plan(scale: scale)?.frames[member], a.members.contains(member) || b.members.contains(member)
        else { return nil }
        let first = a.members.contains(member)
        let side: DockSide = axis ? (first ? .right : .left) : (first ? .below : .above)
        guard seam(of: member, on: side) == path,
              abs(axis ? before.height - observed.height : before.width - observed.width) <= 1 / scale else { return nil }
        return settling(member, side: side, observed: axis ? observed.width : observed.height,
                        step: axis ? step?.width : step?.height, inside: safe, scale: scale)
    }
}
