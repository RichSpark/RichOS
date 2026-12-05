import Foundation

/// A receipt for links between still-running windows. Contains no document
/// names, source URLs or contents. Reading this file never authorizes a move.
public struct RestingDesktop: Codable, Equatable, Sendable {
    public struct Display: Codable, Equatable, Sendable {
        public let id: UUID
        public let frame: CGRect
        public let scale: CGFloat

        public init(id: UUID, frame: CGRect, scale: CGFloat) {
            self.id = id
            self.frame = frame
            self.scale = scale
        }
    }

    public struct Group: Codable, Equatable, Sendable {
        public let display: Display
        public let layout: DockLayout
        public let owners: [UUID: WorkspaceWindow.Attachment]
        public let observed: [UUID: CGRect]
        public let looseSizes: [UUID: CGSize]

        public init(display: Display, layout: DockLayout, owners: [UUID: WorkspaceWindow.Attachment],
                    observed: [UUID: CGRect], looseSizes: [UUID: CGSize]) {
            self.display = display
            self.layout = layout
            self.owners = owners
            self.observed = observed
            self.looseSizes = looseSizes
        }

        /// Even a one-pixel independent move while the companion was away
        /// belongs to the user. Compare with readback, not predicted edges.
        public func matches(display current: Display, owners live: [UUID: WorkspaceWindow.Attachment],
                            frames: [UUID: CGRect], filled: DockLayout? = nil) -> Bool {
            guard current == display, owners.allSatisfy({ live[$0.key] == $0.value }) else { return false }
            // A temporary Fill leaves the observed resting frames untouched.
            if let filled { return filled.matches(frames, scale: display.scale) }
            return observed.allSatisfy { frames[$0.key] == $0.value }
        }
    }

    private var version = 1
    public var groups: [UUID: Group] = [:]
    public init() {}

    /// The first Desktop canvas may precede any live gesture monitoring.
    /// Read the same evidence as resume without activating, moving or relinking anything.
    public func confirmed(on display: Display, owners: [UUID: WorkspaceWindow.Attachment],
                          frames: [UUID: CGRect], active: DockArrangement) -> DockArrangement {
        var result = DockArrangement()
        for (id, group) in groups {
            let filled = active.filledFrom[id] == nil ? nil : active.groups[id]
            guard group.matches(display: display, owners: owners, frames: frames, filled: filled) else { continue }
            // Show the current split at its normal size. Only the native
            // identity and release checks use the full-size rectangles.
            var normal = filled ?? group.layout
            if let frame = active.filledFrom[id] { normal.frame = frame }
            result.groups[id] = normal
            result.looseSizes.merge(group.looseSizes) { _, saved in saved }
        }
        return result
    }

    public var valid: Bool {
        var seen = Set<UUID>()
        var numbers = Set<UInt32>()
        guard version == 1 else { return false }
        for group in groups.values {
            let members = Set(group.layout.tree.members)
            guard members.count >= 2, seen.isDisjoint(with: members),
                  members == Set(group.owners.keys), members == Set(group.observed.keys),
                  group.display.frame.contains(group.layout.frame),
                  group.layout.matches(group.observed, scale: group.display.scale),
                  group.looseSizes.allSatisfy({ members.contains($0.key) && $0.value.width > 0 && $0.value.height > 0 })
            else { return false }
            seen.formUnion(members)
            for owner in group.owners.values {
                guard owner.process > 1, owner.number > 0, numbers.insert(owner.number).inserted else { return false }
            }
        }
        return true
    }

    public static func read(_ file: URL) -> Self {
        guard let data = try? Data(contentsOf: file),
              let record = try? JSONDecoder().decode(Self.self, from: data), record.valid else { return Self() }
        return record
    }

    public func write(_ file: URL) throws {
        guard valid else { throw CocoaError(.fileWriteInvalidFileName) }
        try writePrivateFile(JSONEncoder().encode(self), to: file)
    }
}

func writePrivateFile(_ data: Data, to file: URL, replacing: Bool = true) throws {
    let folder = file.deletingLastPathComponent()
    let manager = FileManager.default
    try manager.createDirectory(at: folder, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
    // Set permissions before publishing, even in an existing shared folder.
    let temp = folder.appendingPathComponent("." + UUID().uuidString)
    guard manager.createFile(atPath: temp.path, contents: data, attributes: [.posixPermissions: 0o600]) else {
        throw CocoaError(.fileWriteUnknown)
    }
    defer { try? manager.removeItem(at: temp) }
    let handle = try FileHandle(forWritingTo: temp)
    defer { try? handle.close() }
    try handle.synchronize()
    guard try Data(contentsOf: temp) == data else { throw CocoaError(.fileWriteUnknown) }
    if replacing {
        guard rename(temp.path, file.path) == 0 else { throw CocoaError(.fileWriteUnknown) }
    } else {
        try manager.linkItem(at: temp, to: file)
    }
}
