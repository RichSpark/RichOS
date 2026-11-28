import Darwin
import Foundation

/// The suite ships the same wire type in RichDesktop and RichFiles. Notifications carry a
/// request identifier. Session and shelf data travel through owner-only files.
public enum SuiteWindowRequest {
    public static let notice = Notification.Name("app.richos.richdesktop.richfiles-window.v1")
    private static let maximumBytes = 2 * 1024 * 1024

    public struct Request: Codable, Sendable {
        public enum Operation: String, Codable, Sendable { case capture, restore }
        public let id: UUID
        public let operation: Operation
        public let windowNumber: Int?
        public let member: UUID?
        public let includeShelf: Bool
        public let session: Data?
        public let until: Date

        public init(operation: Operation, windowNumber: Int? = nil, member: UUID? = nil,
                    includeShelf: Bool = false, session: Data? = nil) {
            id = UUID()
            self.operation = operation
            self.windowNumber = windowNumber
            self.member = member
            self.includeShelf = includeShelf
            self.session = session
            until = Date().addingTimeInterval(8)
        }
    }

    public struct Reply: Codable, Sendable {
        public let accepted: Bool
        public let windowNumber: Int?
        public let session: Data?

        public init(accepted: Bool, windowNumber: Int? = nil, session: Data? = nil) {
            self.accepted = accepted
            self.windowNumber = windowNumber
            self.session = session
        }
    }

    public static func start(_ request: Request) throws {
        let root = try directory(create: true)
        try write(request, to: root.appendingPathComponent(request.id.uuidString + ".request"))
    }

    public static func take(_ id: UUID) throws -> Request {
        let root = try directory(create: false)
        let requestURL = root.appendingPathComponent(id.uuidString + ".request")
        let request: Request = try read(requestURL)
        guard request.id == id, request.until > Date(), request.until.timeIntervalSinceNow <= 8 else {
            throw CocoaError(.fileReadCorruptFile)
        }
        // Taking the file gives a request at most one owner, even across overlapping notices.
        try FileManager.default.removeItem(at: requestURL)
        return request
    }

    public static func respond(_ reply: Reply, to request: Request) throws {
        guard request.until > Date() else { return }
        let root = try directory(create: false)
        try write(reply, to: root.appendingPathComponent(request.id.uuidString + ".reply"))
    }

    public static func reply(for request: Request) -> Reply? {
        guard let root = try? directory(create: false) else { return nil }
        return try? read(root.appendingPathComponent(request.id.uuidString + ".reply"))
    }

    public static func finish(_ request: Request) {
        guard let root = try? directory(create: false) else { return }
        for suffix in [".request", ".reply"] {
            try? FileManager.default.removeItem(at: root.appendingPathComponent(request.id.uuidString + suffix))
        }
    }

    private static func directory(create: Bool) throws -> URL {
        let root = FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Application Support/RichDesktop/WindowRequests", isDirectory: true)
        if create {
            try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true,
                                                    attributes: [.posixPermissions: 0o700])
        }
        var info = stat()
        guard lstat(root.path, &info) == 0, info.st_mode & S_IFMT == S_IFDIR, info.st_uid == getuid(),
              info.st_mode & 0o077 == 0 else { throw CocoaError(.fileReadNoPermission) }
        return root
    }

    private static func write<T: Encodable>(_ value: T, to url: URL) throws {
        let bytes = try JSONEncoder().encode(value)
        guard bytes.count <= maximumBytes else { throw CocoaError(.fileWriteOutOfSpace) }
        try bytes.write(to: url, options: [.atomic])
    }

    private static func read<T: Decodable>(_ url: URL) throws -> T {
        let fd = open(url.path, O_RDONLY | O_CLOEXEC | O_NONBLOCK | O_NOFOLLOW)
        guard fd >= 0 else { throw CocoaError(.fileReadNoSuchFile) }
        let file = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        defer { try? file.close() }
        var flags = stat()
        guard fstat(fd, &flags) == 0, flags.st_mode & S_IFMT == S_IFREG, flags.st_uid == getuid(),
              flags.st_size > 0, flags.st_size <= maximumBytes,
              let bytes = try file.read(upToCount: maximumBytes + 1), bytes.count == flags.st_size else {
            throw CocoaError(.fileReadCorruptFile)
        }
        return try JSONDecoder().decode(T.self, from: bytes)
    }
}
