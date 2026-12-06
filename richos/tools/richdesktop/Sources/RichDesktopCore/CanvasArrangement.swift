import CoreGraphics
import Foundation

/// An edit owns a value copy. Discarding it leaves the original library and every real window alone.
public struct CanvasArrangement: Codable {
    public private(set) var workspace: Workspace
    private var history: [Workspace] = []

    public var canUndo: Bool { !history.isEmpty }

    public init(_ workspace: Workspace) { self.workspace = workspace }

    /// Links are edited on live windows. On the canvas each linked set
    /// travels together, including when enclosed in a named free group.
    public func units(_ selection: Set<UUID>) -> Set<UUID> {
        var result = selection
        guard let links = workspace.arrangement else { return result }
        for group in links.groups.values {
            let ids = Set(group.tree.members)
            if !selection.isDisjoint(with: ids) { result.formUnion(ids) }
        }
        return result
    }

    @discardableResult
    public mutating func group(_ selected: Set<UUID>, named name: String) -> UUID? {
        let selection = units(selected)
        guard selection.count >= 2 else { return nil }
        let id = UUID()
        let updated = Self.editLevel(workspace.items, containing: selection) { items in
            let members = items.filter { selection.contains($0.id) }
            guard let index = items.firstIndex(where: { selection.contains($0.id) }) else { return items }
            let bounds = CanvasGeometry.enclosingFrame(members.map(\.frame))
            let small = CGRect(x: bounds.midX - bounds.width / 4, y: bounds.midY - bounds.height / 4,
                               width: bounds.width / 2, height: bounds.height / 2)
            var result = items.filter { !selection.contains($0.id) }
            result.insert(.group(id: id, name: name, frame: small, items: members), at: index)
            return result
        }
        return change(updated) ? id : nil
    }

    public mutating func ungroup(_ id: UUID) {
        change(Self.editLevel(workspace.items, containing: [id]) { items in
            items.flatMap { item -> [CanvasItem] in
                guard item.id == id, case .group(_, _, let frame, let children) = item else { return [item] }
                let original = CanvasGeometry.enclosingFrame(children.map(\.frame))
                let dx = frame.midX - original.midX
                let dy = frame.midY - original.midY
                return children.map { $0.withFrame($0.frame.offsetBy(dx: dx, dy: dy)) }
            }
        })
    }

    public mutating func rename(_ id: UUID, to name: String) {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        alter(id) { item in
            guard case .group(_, _, let frame, let children) = item else { return item }
            return .group(id: id, name: trimmed, frame: frame, items: children)
        }
    }

    public mutating func move(_ selected: Set<UUID>, by distance: CGVector) {
        let selection = units(selected)
        change(Self.editFrames(workspace.items) { item, toCanvas in
            guard selection.contains(item.id) else { return item }
            return item.withFrame(item.frame.offsetBy(dx: distance.dx / toCanvas.a, dy: distance.dy / toCanvas.d))
        })
    }

    public mutating func resize(_ id: UUID, to size: CGSize) {
        if let links = workspace.arrangement, let key = links.group(of: id), var group = links.groups[key],
           let member = CanvasGeometry.members(in: workspace.items).first(where: { $0.id == id }) {
            group.frame.size = CGSize(width: group.frame.width * max(24, size.width) / member.frame.width,
                                      height: group.frame.height * max(24, size.height) / member.frame.height)
            guard let frames = group.plan()?.frames else { return }
            change(Self.editFrames(workspace.items) { item, transform in
                guard let frame = frames[item.id] else { return item }
                return item.withFrame(frame.applying(transform.inverted()))
            })
            return
        }
        let native = workspace.windows.first(where: { $0.id == id })?.nativeSize
        change(Self.editFrames(workspace.items) { item, toCanvas in
            guard item.id == id else { return item }
            let clamped = CGSize(width: max(24, size.width), height: max(24, size.height))
            let nearNative = native.map { abs($0.width - clamped.width) <= 12 && abs($0.height - clamped.height) <= 12 } ?? false
            let snapped = nearNative ? native ?? clamped : clamped
            let local = CGSize(width: snapped.width / toCanvas.a, height: snapped.height / toCanvas.d)
            return item.withFrame(CGRect(origin: item.frame.origin, size: local))
        })
    }

    public mutating func add(_ members: [WorkspaceWindow], items: [CanvasItem]) {
        let known = Set(workspace.items.flatMap(\.windowIDs))
        let additions = items.filter { known.isDisjoint(with: $0.windowIDs) }
        guard !additions.isEmpty else { return }
        let incoming = members.filter { member in !workspace.windows.contains(where: { $0.id == member.id }) }
        history.append(workspace)
        workspace.windows.append(contentsOf: incoming)
        workspace.items.insert(contentsOf: additions, at: 0)
    }

    public mutating func remove(_ selection: Set<UUID>) {
        var items = workspace.items
        for id in units(selection) {
            items = Self.editLevel(items, containing: [id]) { $0.filter { $0.id != id } }
        }
        change(items)
    }

    /// Leaving a live workspace removes just the chosen member. Arrange
    /// still edits a linked unit as a whole. Keep the source record for
    /// saved views and Undo, and never ask the owning app to close anything.
    public static func removingMember(_ id: UUID, from original: Workspace, scale: CGFloat) -> Workspace? {
        guard original.items.contains(where: { $0.windowIDs.contains(id) }) else { return nil }
        var result = original
        var links = original.arrangement ?? DockArrangement()
        var frames: [UUID: CGRect] = [:]
        if let key = links.group(of: id), let old = links.groups[key] {
            guard let next = old.removing(id, scale: scale), let plan = next.plan(scale: scale) else { return nil }
            frames = plan.frames
            links.groups[key] = next.tree.members.count > 1 ? next : nil
            links.filledFrom[key] = nil
            links.looseSizes[id] = nil
            if next.tree.members.count == 1 {
                for survivor in next.tree.members { links.looseSizes[survivor] = nil }
            }
        }
        result.items = editFrames(original.items) { item, transform in
            if item.id == id { return nil }
            guard let frame = frames[item.id] else { return item }
            return item.withFrame(frame.applying(transform.inverted()))
        }
        for index in result.windows.indices {
            if let frame = frames[result.windows[index].id] { result.windows[index].nativeSize = frame.size }
        }
        result.arrangement = links.groups.isEmpty ? nil : links
        return result
    }

    public mutating func moveWindow(_ id: UUID, into groupID: UUID?, by distance: CGVector) {
        if workspace.arrangement?.group(of: id) != nil {
            move([id], by: distance)
            return
        }
        guard id != groupID, let member = CanvasGeometry.members(in: workspace.items).first(where: { $0.id == id })
        else { return }
        let frame = member.frame.offsetBy(dx: distance.dx, dy: distance.dy)
        if let groupID {
            guard case .group? = Self.item(groupID, in: workspace.items) else { return }
            change(Self.editFrames(workspace.items, insertingIn: groupID, insertion: .window(id: id, frame: frame)) { item, _ in
                item.id == id ? nil : item
            })
        } else {
            let without = Self.editFrames(workspace.items) { item, _ in
                item.id == id ? nil : item
            }
            change([.window(id: id, frame: frame)] + without)
        }
    }

    /// Keep each group's old projection while its children move. Fitting again
    /// into the old box would recenter and scale all the siblings on every drop.
    private static func editFrames(_ items: [CanvasItem], toCanvas: CGAffineTransform = .identity,
                                   insertingIn destination: UUID? = nil, insertion: CanvasItem? = nil,
                                   _ edit: (CanvasItem, CGAffineTransform) -> CanvasItem?) -> [CanvasItem] {
        items.compactMap { item in
            guard let result = edit(item, toCanvas) else { return nil }
            guard result == item, case .group(let id, let name, let frame, let children) = item else { return result }
            let bounds = CanvasGeometry.enclosingFrame(children.map(\.frame))
            let fit = CanvasGeometry.fitted(bounds, within: frame)
            guard CanvasGeometry.usable(fit) else { return result }
            let scale = fit.width / bounds.width
            let toParent = CGAffineTransform(a: scale, b: 0, c: 0, d: scale,
                                             tx: fit.minX - bounds.minX * scale, ty: fit.minY - bounds.minY * scale)
            let childToCanvas = toParent.concatenating(toCanvas)
            var revised = editFrames(children, toCanvas: childToCanvas, insertingIn: destination, insertion: insertion, edit)
            if id == destination, let insertion {
                revised.insert(insertion.withFrame(insertion.frame.applying(childToCanvas.inverted())), at: 0)
            }
            if revised == children { return result }
            guard !revised.isEmpty else { return nil }
            let revisedFrame = CanvasGeometry.enclosingFrame(revised.map(\.frame)).applying(toParent)
            return .group(id: id, name: name, frame: revisedFrame, items: revised)
        }
    }

    /// Apply the verified net change to the named canvas. Keep independent
    /// groups which were outside the live visit. Reparent only the moved
    /// leaf of a join. Existing free groups keep their names and projection.
    public static func applying(_ change: DockChange, to original: Workspace,
                                origin: CGPoint, scale: CGFloat, live: [UUID: CGRect] = [:]) -> Workspace {
        var workspace = original
        let normal = change.after.resting()
        let local = normal.frames(scale: scale)
        let members = CanvasGeometry.members(in: workspace.items)
        if let join = change.join,
           let moving = members.first(where: { $0.id == join.moving }),
           let target = members.first(where: { $0.id == join.target }),
           moving.groups.last != target.groups.last {
            var editor = CanvasArrangement(workspace)
            editor.workspace.arrangement = nil
            editor.moveWindow(join.moving, into: target.groups.last, by: .zero)
            workspace.items = editor.workspace.items
        }
        let affected = Set(change.result.keys)
        var frames: [UUID: CGRect] = [:]
        // Before the first split, loose windows open at the fitted canvas
        // positions. The linked canvas uses display-relative positions.
        // Carry across exactly the loose windows already shown there.
        if original.arrangement == nil, !normal.groups.isEmpty {
            for id in original.liveCanvasMembers {
                frames[id] = live[id]?.offsetBy(dx: -origin.x, dy: -origin.y)
            }
        }
        for (id, actual) in change.result {
            frames[id] = (local[id] ?? actual).offsetBy(dx: -origin.x, dy: -origin.y)
        }
        workspace.items = editFrames(workspace.items) { item, transform in
            guard let frame = frames[item.id] else { return item }
            return item.withFrame(frame.applying(transform.inverted()))
        }
        for index in workspace.windows.indices {
            if let frame = frames[workspace.windows[index].id] { workspace.windows[index].nativeSize = frame.size }
        }
        var links = workspace.arrangement ?? DockArrangement()
        links.groups = links.groups.filter { affected.isDisjoint(with: $0.value.tree.members) }
        for id in affected { links.looseSizes[id] = normal.looseSizes[id] }
        for (id, group) in normal.groups where !affected.isDisjoint(with: group.tree.members) {
            links.groups[id] = DockLayout(frame: group.frame.offsetBy(dx: -origin.x, dy: -origin.y), tree: group.tree)
        }
        workspace.arrangement = links.groups.isEmpty ? nil : links
        return workspace
    }

    public mutating func undo() {
        guard let previous = history.popLast() else { return }
        workspace = previous
    }

    private mutating func alter(_ id: UUID, transform: (CanvasItem) -> CanvasItem) {
        change(Self.editLevel(workspace.items, containing: [id]) { items in
            items.map { $0.id == id ? transform($0) : $0 }
        })
    }

    private static func item(_ id: UUID, in items: [CanvasItem]) -> CanvasItem? {
        for item in items {
            if item.id == id { return item }
            if case .group(_, _, _, let children) = item, let found = self.item(id, in: children) { return found }
        }
        return nil
    }

    private static func editLevel(_ items: [CanvasItem], containing selection: Set<UUID>,
                                  edit: ([CanvasItem]) -> [CanvasItem]) -> [CanvasItem] {
        if selection.isSubset(of: Set(items.map(\.id))) { return edit(items) }
        return items.compactMap { item in
            guard case .group(let id, let name, let frame, let children) = item else { return item }
            let updated = editLevel(children, containing: selection, edit: edit)
            return updated.isEmpty ? nil : .group(id: id, name: name, frame: frame, items: updated)
        }
    }

    @discardableResult
    private mutating func change(_ updated: [CanvasItem]) -> Bool {
        guard updated != workspace.items else { return false }
        history.append(workspace)
        workspace.items = updated
        if let links = workspace.arrangement {
            let frames = Dictionary(uniqueKeysWithValues: CanvasGeometry.members(in: updated).map { ($0.id, $0.frame) })
            let retained = links.subset(Set(frames.keys), frames: frames)
            workspace.arrangement = retained.groups.isEmpty ? nil : retained
        }
        return true
    }
}
