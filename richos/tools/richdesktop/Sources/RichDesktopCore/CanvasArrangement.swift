import CoreGraphics
import Foundation

/// An edit owns a value copy. Discarding it leaves the original library and every real window alone.
public struct CanvasArrangement {
    public private(set) var workspace: Workspace
    private var previous: Workspace?

    public var canUndo: Bool { previous != nil }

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

    public mutating func move(_ id: UUID, by distance: CGVector) {
        alter(id) { $0.withFrame($0.frame.offsetBy(dx: distance.dx, dy: distance.dy)) }
    }

    public mutating func resize(_ id: UUID, to size: CGSize) {
        let native = workspace.windows.first(where: { $0.id == id })?.nativeSize
        alter(id) {
            let clamped = CGSize(width: max(24, size.width), height: max(24, size.height))
            let nearNative = native.map { abs($0.width - clamped.width) <= 12 && abs($0.height - clamped.height) <= 12 } ?? false
            return $0.withFrame(CGRect(origin: $0.frame.origin, size: nearNative ? native ?? clamped : clamped))
        }
    }

    public mutating func add(_ members: [WorkspaceWindow], items: [CanvasItem]) {
        let known = Set(workspace.items.flatMap(\.windowIDs))
        let additions = items.filter { known.isDisjoint(with: $0.windowIDs) }
        guard !additions.isEmpty else { return }
        let incoming = members.filter { member in !workspace.windows.contains(where: { $0.id == member.id }) }
        previous = workspace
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

    public mutating func moveWindow(_ id: UUID, into groupID: UUID?) {
        guard id != groupID, let window = Self.item(id, in: workspace.items),
              case .window = window else { return }
        let without = Self.editLevel(workspace.items, containing: [id]) { $0.filter { $0.id != id } }
        if let groupID {
            let updated = Self.editLevel(without, containing: [groupID]) { items in
                items.map { item in
                    guard case .group(groupID, let name, let frame, let children) = item else { return item }
                    let bounds = CanvasGeometry.enclosingFrame(children.map(\.frame))
                    let origin = bounds.isNull ? CGPoint.zero : CGPoint(x: bounds.maxX + 16, y: bounds.minY)
                    return .group(id: groupID, name: name, frame: frame,
                                  items: [window.withFrame(CGRect(origin: origin, size: window.frame.size))] + children)
                }
            }
            if updated != without { change(updated) }
        } else {
            guard !workspace.items.contains(where: { $0.id == id }),
                  let transformed = CanvasGeometry.members(in: workspace.items).first(where: { $0.id == id }) else { return }
            change([window.withFrame(CGRect(origin: transformed.frame.origin, size: window.frame.size))] + without)
        }
    }

    public mutating func undo() {
        guard let previous else { return }
        workspace = previous
        self.previous = nil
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
        previous = workspace
        workspace.items = updated
        return true
    }
}
