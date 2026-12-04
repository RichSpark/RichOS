import CoreGraphics
import Foundation

public struct WindowSource: Codable, Equatable, Sendable {
    public enum Kind: String, Codable, Sendable {
        case application, document, web, richOS, richFiles
    }

    public let kind: Kind
    public let bundleIdentifier: String
    public var url: URL?
    public var bookmark: Data?
    public var suiteState: Data?

    /// Classify a live reference without touching the file system. Durable
    /// capture can add a bookmark off the interaction path.
    public static func reference(for bundle: String, document: URL?) -> Self {
        if let document, document.isFileURL {
            return Self(kind: .document, bundleIdentifier: bundle, url: document)
        }
        if let document, ["https", "http"].contains(document.scheme?.lowercased() ?? "") {
            return Self(kind: .web, bundleIdentifier: bundle, url: document)
        }
        return Self(kind: .application, bundleIdentifier: bundle)
    }

    /// Only compare an already identified window with its owner's fresh
    /// snapshot. Key order is immaterial. Array order, reference identity,
    /// tabs, Shelf contents and conversation state must all agree.
    public func matchesSuiteSnapshot(_ live: WindowSource) -> Bool {
        guard kind == .richFiles || kind == .richOS, kind == live.kind,
              bundleIdentifier == live.bundleIdentifier else { return false }
        func canonical(_ bytes: Data?) -> Data? {
            guard let bytes, let object = try? JSONSerialization.jsonObject(with: bytes) as? [String: Any],
                  !object.isEmpty else { return nil }
            return try? JSONSerialization.data(withJSONObject: object, options: [.sortedKeys])
        }
        guard let saved = canonical(suiteState) else { return false }
        return saved == canonical(live.suiteState)
    }

    public init(kind: Kind, bundleIdentifier: String, url: URL? = nil, bookmark: Data? = nil, suiteState: Data? = nil) {
        self.kind = kind
        self.bundleIdentifier = bundleIdentifier
        self.url = url
        self.bookmark = bookmark
        self.suiteState = suiteState
    }
}

public struct WorkspaceWindow: Codable, Identifiable, Equatable, Sendable {
    public enum Visibility: String, Codable, Sendable {
        case minimized, fullscreen, hidden, offSpace, closed

        public var label: String {
            switch self {
            case .minimized: return "Minimized"
            case .fullscreen: return "Full screen"
            case .hidden: return "Hidden"
            case .offSpace: return "Another Space"
            case .closed: return "Closed"
            }
        }
    }

    public struct Attachment: Codable, Equatable, Sendable {
        public let process: Int32
        public let launched: Date
        public let number: UInt32

        public init(process: Int32, launched: Date, number: UInt32) {
            self.process = process
            self.launched = launched
            self.number = number
        }
    }

    public let id: UUID
    public var label: String
    public var source: WindowSource
    public var nativeSize: CGSize
    public var attachment: Attachment?
    public var visibility: Visibility?

    public init(id: UUID = UUID(), label: String, source: WindowSource, nativeSize: CGSize, attachment: Attachment? = nil,
                visibility: Visibility? = nil) {
        self.id = id
        self.label = label
        self.source = source
        self.nativeSize = nativeSize
        self.attachment = attachment
        self.visibility = visibility
    }
}

public indirect enum CanvasItem: Codable, Identifiable, Equatable, Sendable {
    case window(id: UUID, frame: CGRect)
    case group(id: UUID, name: String, frame: CGRect, items: [CanvasItem])

    public var id: UUID {
        switch self {
        case .window(let id, _), .group(let id, _, _, _): return id
        }
    }

    public var frame: CGRect {
        switch self {
        case .window(_, let frame), .group(_, _, let frame, _): return frame
        }
    }

    public func withFrame(_ frame: CGRect) -> Self {
        switch self {
        case .window(let id, _): return .window(id: id, frame: frame)
        case .group(let id, let name, _, let items): return .group(id: id, name: name, frame: frame, items: items)
        }
    }

    public var windowIDs: [UUID] {
        switch self {
        case .window(let id, _): return [id]
        case .group(_, _, _, let items): return items.flatMap(\.windowIDs)
        }
    }
}

public struct WindowPlacement: Codable, Equatable, Sendable {
    public let windowID: UUID
    public var frame: CGRect
    public var source: WindowSource?

    public init(windowID: UUID, frame: CGRect, source: WindowSource? = nil) {
        self.windowID = windowID
        self.frame = frame
        self.source = source
    }
}

public struct SavedView: Codable, Identifiable, Equatable, Sendable {
    public let id: UUID
    public var name: String
    public var placements: [WindowPlacement]
    public var savedAt: Date?
    public var layout: SavedLayout?

    public init(id: UUID = UUID(), name: String, placements: [WindowPlacement], savedAt: Date? = nil, layout: SavedLayout? = nil) {
        self.id = id
        self.name = name
        self.layout = layout
        self.placements = placements
        self.savedAt = savedAt
    }
}

public struct Workspace: Codable, Identifiable, Equatable, Sendable {
    public let id: UUID
    public var name: String
    public var windows: [WorkspaceWindow]
    /// Front-to-back order. Group children use their own coordinates and stacking order.
    public var items: [CanvasItem]
    public var savedViews: [SavedView]
    public var arranged: Bool?
    public var arrangement: DockArrangement?

    public init(id: UUID = UUID(), name: String, windows: [WorkspaceWindow], items: [CanvasItem], savedViews: [SavedView] = [],
                arranged: Bool? = nil) {
        self.id = id
        self.name = name
        self.windows = windows
        self.items = items
        self.savedViews = savedViews
        self.arranged = arranged
    }

    /// Roll back geometry only. References and attachments can have been
    /// repaired since the edit, and a later saved view may still use an
    /// added window. A restored native size controls whether it opens live.
    public func restoringCanvas(_ before: Workspace) -> Workspace {
        guard before.id == id else { return self }
        var next = self
        next.items = before.items
        next.arrangement = before.arrangement
        next.arranged = before.arranged
        let sizes = Dictionary(uniqueKeysWithValues: before.windows.map { ($0.id, $0.nativeSize) })
        let saved = Set(savedViews.flatMap { $0.placements.map(\.windowID) })
        next.windows = windows.compactMap { current in
            guard let size = sizes[current.id] else { return saved.contains(current.id) ? current : nil }
            var member = current
            member.nativeSize = size
            return member
        }
        return next
    }

    /// A linked arrangement stays editable after Arrange scales it or
    /// puts it inside a free group. Ordinary miniatures keep their existing
    /// behavior. Test the canvas geometry before fitting it to the display.
    public var liveCanvasMembers: [UUID] {
        let linked = Set(arrangement?.groups.values.flatMap { $0.tree.members } ?? [])
        let sizes = Dictionary(uniqueKeysWithValues: windows.map { ($0.id, $0.nativeSize) })
        return CanvasGeometry.members(in: items).compactMap { member in
            if linked.contains(member.id) { return member.id }
            guard member.groups.isEmpty, let size = sizes[member.id],
                  abs(member.frame.width - size.width) <= 1,
                  abs(member.frame.height - size.height) <= 1 else { return nil }
            return member.id
        }
    }

    public func savedMatches(selection: Set<UUID>) -> [SavedView] {
        savedViews.filter { Set($0.placements.map(\.windowID)) == selection }
    }
}

public struct SavedPlace: Codable, Identifiable, Equatable, Sendable {
    public enum Kind: String, Codable, Sendable {
        case desktop, overview

        public var title: String { self == .desktop ? "Desktop" : "Overview" }
    }

    public let id: UUID
    public let name: String
    public let kind: Kind
    public let savedAt: Date

    public init(id: UUID = UUID(), name: String, kind: Kind, savedAt: Date = Date()) {
        self.id = id
        self.name = name
        self.kind = kind
        self.savedAt = savedAt
    }
}

public struct WorkspaceLibrary: Codable, Equatable, Sendable {
    public static let currentVersion = 2
    public var version = 1
    public var workspaces: [Workspace]
    public var savedPlaces: [SavedPlace]?
    public var desktopViews: [DesktopFraming]?

    public init(workspaces: [Workspace] = [], savedPlaces: [SavedPlace]? = nil) {
        self.workspaces = workspaces
        self.savedPlaces = savedPlaces
    }
}

/// One companion owns the file. A failed write leaves the previous library intact.
public struct WorkspaceStore: Sendable {
    public enum StoreError: Error, Equatable {
        case unsupportedVersion(Int)
        case invalidLibrary, changedOnDisk, backupMismatch
    }

    public let file: URL

    public init(file: URL) { self.file = file }
}
