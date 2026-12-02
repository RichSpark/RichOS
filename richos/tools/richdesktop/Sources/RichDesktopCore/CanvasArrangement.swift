import CoreGraphics
import Foundation

/// An edit owns a value copy. Discarding it leaves the original library and every real window alone.
public struct CanvasArrangement {
    public private(set) var workspace: Workspace
    private var history: [Workspace] = []

    public var canUndo: Bool { !history.isEmpty }

    public init(_ workspace: Workspace) { self.workspace = workspace }

    @discardableResult
    public mutating func group(_ selection: Set<UUID>, named name: String) -> UUID? {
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

    public mutating func move(_ selection: Set<UUID>, by distance: CGVector) {
        change(Self.editFrames(workspace.items) { item, toCanvas in
            guard selection.contains(item.id) else { return item }
            return item.withFrame(item.frame.offsetBy(dx: distance.dx / toCanvas.a, dy: distance.dy / toCanvas.d))
        })
    }

    public mutating func resize(_ id: UUID, to size: CGSize) {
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
        for id in selection {
            items = Self.editLevel(items, containing: [id]) { $0.filter { $0.id != id } }
        }
        change(items)
    }

    public mutating func moveWindow(_ id: UUID, into groupID: UUID?, by distance: CGVector) {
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
        return true
    }
}
