import Foundation

/// The field names match the shared corpus. Legacy threads carry only id, title and sometimes a company.
public struct Company: Codable, Equatable, Identifiable, Sendable {
    public var id: String
    public var name: String
}

public struct Chat: Codable, Equatable, Identifiable, Sendable {
    public var id: String
    public var title: String
    public var titled: Bool?
    public var company_id: String?
    public var company: String?
    public var last_at: String?
    public var state: String?
    public var questions: Int?
    public var pinned: Bool?
    public var archived: Bool?
    public var later_until: String?
    public var last_words: String?

    public var name: String { titled == false || title.isEmpty ? "New chat" : title }
    public var companyName: String { company ?? "No company" }
    // A question takes priority over working in the Mac's single state field.
    var limitsPageReads: Bool { state == "working" || state == "needs_you" }
    public var needsAttention: Bool { state == "new" || state == "needs_you" }
    public var visible: Bool { archived != true && later_until == nil }
    public static func precedes(_ a: Self, _ b: Self) -> Bool {
        if (a.state == "needs_you") != (b.state == "needs_you") { return a.state == "needs_you" }
        if (a.pinned == true) != (b.pinned == true) { return a.pinned == true }
        return (a.last_at ?? "") > (b.last_at ?? "")
    }
}

public struct ChatFrame: Codable, Equatable, Sendable {
    public var companies: [Company]?
    public var chats: [Chat]
    public var gone: [String]?
}

public struct RecentChat: Codable, Equatable, Sendable {
    public var thread_id: String
    public var messages: [StreamRow]
    public var more: Bool
}

public struct MacJob: Codable, Equatable, Identifiable, Sendable {
    public var id: String
    public var thread_id: String
    public var company: String?
    public var state: String
    public var question: String?
    public var okay: OkayCard?
    public var answered: JobAnswer?
    public var changed_at: String
    public var ended: Bool { state == "done" || state == "stopped" }
}

public struct OkayCard: Codable, Equatable, Identifiable, Sendable {
    public var id: String
    public var kind: String
    public var title: String
    public var rows: [[String]]
    public var foot: String?
    public var choices: [OkayChoice]
    public var preview: Bool?
}

public struct OkayChoice: Codable, Equatable, Identifiable, Sendable {
    public var id: String
    public var label: String
    public var covers: String?
    public var length: Int?
    public var unit: String?
    public var minutes: Bounds?
    public var hours: Bounds?

    public struct Bounds: Codable, Equatable, Sendable {
        public var min: Int
        public var max: Int
    }

    public func accepts(length: Int?, unit: String?) -> Bool {
        guard id == "time" else { return length == nil && unit == nil }
        guard let length, let bounds = unit == "hours" ? hours : unit == "minutes" ? minutes : nil else { return false }
        return length >= bounds.min && length <= bounds.max
    }
}

public struct JobAnswer: Codable, Equatable, Sendable {
    public var okay_id: String
    public var answer: String
    public var by: String
    public var at: String
}

struct JobFrame: Decodable {
    var thread_id: String
    var job: MacJob?
}
