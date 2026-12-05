import Foundation

/// Placements stay front to back in SavedView. This rectangle gives those
/// logical coordinates a display-relative origin even on a different Mac.
public struct SavedLayout: Codable, Equatable, Sendable {
    public var area: CGRect
    public var scale: CGFloat
    public var primary: UUID
    public var arrangement: DockArrangement

    public init(area: CGRect, scale: CGFloat, primary: UUID, arrangement: DockArrangement) {
        self.area = area
        self.scale = scale
        self.primary = primary
        self.arrangement = arrangement.resting()
    }
}

/// A Desktop framing owns just its selected members. It needs no workspace.
public struct DesktopFraming: Codable, Equatable, Identifiable, Sendable {
    public var id: UUID { view.id }
    public var windows: [WorkspaceWindow]
    public var view: SavedView

    /// Reuse the member, source and catalog paths without inserting a
    /// synthetic workspace into the user's library or Overview.
    public var workspace: Workspace {
        var result = Workspace(id: id, name: "Desktop", windows: windows,
                               items: view.placements.map { .window(id: $0.windowID, frame: $0.frame) },
                               savedViews: [view])
        result.arrangement = view.layout?.arrangement
        return result
    }

    public init(windows: [WorkspaceWindow], view: SavedView) {
        self.windows = windows
        self.view = view
    }
}

extension WorkspaceLibrary {
    public var destinations: [Workspace] { workspaces + (desktopViews ?? []).map(\.workspace) }

    /// Source repair and verified reattachment can update either owner.
    /// A Desktop framing keeps only its own references and named snapshot.
    @discardableResult
    public mutating func updateMembers(in id: UUID, _ edit: (inout Workspace) -> Bool) -> Bool {
        if let index = workspaces.firstIndex(where: { $0.id == id }) {
            return edit(&workspaces[index])
        }
        guard let index = desktopViews?.firstIndex(where: { $0.id == id }),
              var projected = desktopViews?[index].workspace, edit(&projected),
              let view = projected.savedViews.first, view.id == id else { return false }
        desktopViews?[index] = DesktopFraming(windows: projected.windows, view: view)
        return true
    }

    public var needsNewFormat: Bool {
        desktopViews != nil || workspaces.contains { workspace in
            workspace.arrangement != nil || workspace.savedViews.contains { $0.layout != nil }
        }
    }

    fileprivate var valid: Bool {
        var names = Set<UUID>()
        func unique(_ id: UUID) -> Bool { names.insert(id).inserted }
        func validItems(_ items: [CanvasItem], ids: inout Set<UUID>) -> Bool {
            for item in items {
                guard CanvasGeometry.usable(item.frame), ids.insert(item.id).inserted else { return false }
                if case let .group(_, _, _, children) = item, !validItems(children, ids: &ids) { return false }
            }
            return true
        }
        func validLinks(_ links: DockArrangement, members: Set<UUID>) -> Bool {
            links.valid && links.filledFrom.isEmpty &&
                links.groups.values.allSatisfy { Set($0.tree.members).isSubset(of: members) } &&
                links.looseSizes.allSatisfy { members.contains($0.key) && $0.value.width > 0 && $0.value.height > 0 }
        }
        func validView(_ view: SavedView, members: Set<UUID>) -> Bool {
            let ids = Set(view.placements.map(\.windowID))
            guard unique(view.id), ids.count == view.placements.count,
                  view.placements.allSatisfy({ CanvasGeometry.usable($0.frame) }) else { return false }
            // Legacy views can retain references to removed workspace items.
            guard let layout = view.layout else { return true }
            guard ids.isSubset(of: members), ids.contains(layout.primary), CanvasGeometry.usable(layout.area),
                  layout.scale.isFinite, layout.scale > 0, validLinks(layout.arrangement, members: ids) else { return false }
            let frames = Dictionary(uniqueKeysWithValues: view.placements.map { ($0.windowID, $0.frame) })
            return layout.arrangement.groups.values.allSatisfy { $0.matches(frames, scale: layout.scale) }
        }
        guard version != 1 || !needsNewFormat else { return false }
        for place in savedPlaces ?? [] where !unique(place.id) { return false }
        for workspace in workspaces {
            let members = Set(workspace.windows.map(\.id))
            var items = Set<UUID>()
            guard unique(workspace.id), members.count == workspace.windows.count,
                  validItems(workspace.items, ids: &items),
                  Set(workspace.items.flatMap(\.windowIDs)).isSubset(of: members),
                  workspace.savedViews.allSatisfy({ validView($0, members: members) }) else { return false }
            if let links = workspace.arrangement, !validLinks(links, members: members) { return false }
        }
        for framing in desktopViews ?? [] {
            let members = Set(framing.windows.map(\.id))
            guard members.count == framing.windows.count, framing.view.layout != nil,
                  members == Set(framing.view.placements.map(\.windowID)),
                  validView(framing.view, members: members) else { return false }
        }
        return true
    }
}

extension WorkspaceStore {
    public var backup: URL { file.deletingPathExtension().appendingPathExtension("before-docking.json") }

    private func contents() throws -> Data? {
        do { return try Data(contentsOf: file) }
        catch let error as CocoaError where error.code == .fileReadNoSuchFile { return nil }
    }

    private func decode(_ data: Data) throws -> WorkspaceLibrary {
        struct Header: Decodable { let version: Int }
        let decoder = JSONDecoder()
        let version = try decoder.decode(Header.self, from: data).version
        guard (1...WorkspaceLibrary.currentVersion).contains(version) else { throw StoreError.unsupportedVersion(version) }
        let library = try decoder.decode(WorkspaceLibrary.self, from: data)
        guard library.valid else { throw StoreError.invalidLibrary }
        // Codable ignores unfamiliar keys. Refuse a file if re-encoding
        // would silently drop one, including inside a source or a split.
        let original = try JSONSerialization.jsonObject(with: data)
        let retained = try JSONSerialization.jsonObject(with: JSONEncoder().encode(library))
        guard Self.retainsFields(original, retained) else { throw StoreError.invalidLibrary }
        return library
    }

    private static func retainsFields(_ input: Any, _ output: Any) -> Bool {
        if let fields = input as? [String: Any] {
            guard let saved = output as? [String: Any] else { return false }
            return fields.allSatisfy { key, value in
                if value is NSNull { return true }
                return saved[key].map { retainsFields(value, $0) } ?? false
            }
        }
        if let values = input as? [Any] {
            guard let saved = output as? [Any], saved.count == values.count else { return false }
            // Codable writes UUID-keyed dictionaries as alternating keys
            // and values. The next encoder can enumerate them in any order.
            if values.first is String, values.count.isMultiple(of: 2) {
                var byKey: [String: Any] = [:]
                for i in stride(from: 0, to: saved.count, by: 2) {
                    guard let key = saved[i] as? String, byKey[key] == nil else { return false }
                    byKey[key] = saved[i + 1]
                }
                return stride(from: 0, to: values.count, by: 2).allSatisfy { i in
                    guard let key = values[i] as? String, let value = byKey[key] else { return false }
                    return retainsFields(values[i + 1], value)
                }
            }
            return zip(values, saved).allSatisfy { retainsFields($0, $1) }
        }
        return true
    }

    public func load() throws -> WorkspaceLibrary {
        try contents().map(decode) ?? WorkspaceLibrary()
    }

    /// Re-read before replacing, including on retry after a failed upgrade.
    /// Never downgrade on deletion of the last layout. Keep one verified
    /// byte-for-byte backup and never replace it with a different library.
    @discardableResult
    public func save(_ proposed: WorkspaceLibrary, replacing expected: WorkspaceLibrary? = nil) throws -> WorkspaceLibrary {
        guard (1...WorkspaceLibrary.currentVersion).contains(proposed.version) else {
            throw StoreError.unsupportedVersion(proposed.version)
        }
        let bytes = try contents()
        let previous = try bytes.map(decode) ?? WorkspaceLibrary()
        if let expected, previous != expected { throw StoreError.changedOnDisk }
        var next = proposed
        next.version = max(previous.version, proposed.needsNewFormat ? WorkspaceLibrary.currentVersion : proposed.version)
        guard next.valid else { throw StoreError.invalidLibrary }
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        let data = try encoder.encode(next)
        guard try decode(data) == next else { throw StoreError.invalidLibrary }
        if previous.version == 1, next.version > 1 {
            let old = try bytes ?? encoder.encode(previous)
            if !FileManager.default.fileExists(atPath: backup.path) {
                try writePrivateFile(old, to: backup, replacing: false)
            }
            guard try Data(contentsOf: backup) == old else { throw StoreError.backupMismatch }
        }
        guard try contents() == bytes else { throw StoreError.changedOnDisk }
        try writePrivateFile(data, to: file)
        return next
    }
}
