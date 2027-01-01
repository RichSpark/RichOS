import Foundation

/// The active window stays in AppState so the transcript, recorder and composer use the
/// same state whether the Mac has one chat or hundreds.
struct ChatWindow: Codable, Equatable, Sendable {
    var messages: [Message] = []
    var draft = ""
    var attachments: [OutboxFile] = []
    var recordings: [KeptRecording] = []
    var anchor: ReadingAnchor?
    var following = true
    var beginning = false
    var hasWork: Bool { !draft.isEmpty || !attachments.isEmpty || !recordings.isEmpty || messages.contains { $0.delivery != nil } }
}

public struct ChatBook: Codable, Equatable, Sendable {
    public var capabilities: [String] = []
    public var companies: [Company] = []
    public var chats: [Chat] = []
    public var showingList = true
    public var filter: String?
    public var localID: String?
    public var local: [Chat] = []
    public var job: MacJob?
    public var stopping: String?
    public var answerTitle: String?
    var windows: [String: ChatWindow] = [:]
    // A share saved before the Mac named a new chat may arrive just after it did.
    var createdThreads: [String: String]?
    var loaded: Set<String> = []
    var visited: [String] = []
    public var canCreate: Bool { capabilities.contains("chats") }
    public var hasJobs: Bool { capabilities.contains("jobs") }

    public func entry(_ id: String?) -> Chat? {
        local.first { $0.id == id } ?? chats.first { $0.id == id }
    }

    public func list(search: String = "") -> [Chat] {
        let term = search.trimmingCharacters(in: .whitespacesAndNewlines)
        return (local + chats).filter { chat in
            if !term.isEmpty {
                return chat.name.localizedCaseInsensitiveContains(term)
            }
            return chat.visible && (filter == nil || chat.company_id == filter)
        }.sorted(by: Chat.precedes)
    }

    var newest: [String] {
        chats.filter(\.visible).sorted { ($0.last_at ?? "") > ($1.last_at ?? "") }.prefix(20).map(\.id)
    }

    /// A directory update can outrun its cached transcript. Keep the old words while the page is due.
    @discardableResult
    mutating func apply(_ frame: ChatFrame, replacing: Bool = false) -> Set<String> {
        let previous = Dictionary(chats.map { ($0.id, $0) }, uniquingKeysWith: { _, last in last })
        var due = Set<String>()
        for chat in frame.chats {
            if (chat.last_at ?? "") > (previous[chat.id]?.last_at ?? "") {
                loaded.remove(chat.id)
                // On first pairing the stream itself supplies recent pages just behind hello.
                if !replacing || !previous.isEmpty { due.insert(chat.id) }
            } else if !previous.isEmpty, !loaded.contains(chat.id), replacing || previous[chat.id] != chat {
                due.insert(chat.id)
            }
        }
        if replacing { chats = []; companies = [] }
        if let companies = frame.companies { self.companies = companies }
        let gone = Set(frame.gone ?? [])
        let changed = Set(frame.chats.map(\.id))
        chats.removeAll { gone.contains($0.id) || changed.contains($0.id) }
        chats += frame.chats.filter { !gone.contains($0.id) }
        if let filter, !companies.contains(where: { $0.id == filter }) { self.filter = nil }
        if replacing { loaded.formIntersection(changed) }
        loaded.subtract(gone)
        return due.isEmpty ? [] : due.intersection(newest)
    }

    mutating func trim() {
        let keep = Set(newest + visited + local.map(\.id))
        windows = windows.filter { keep.contains($0.key) || $0.value.hasWork || $0.value.anchor != nil }
        createdThreads = createdThreads?.filter { keep.contains($0.value) }
        loaded = loaded.intersection(keep.union(windows.keys))
    }
}

extension AppState {
    public var chatID: String? { book?.localID ?? mac?.threadID }
    public var currentChat: Chat? { book?.entry(chatID) }
    public var creating: Bool { book?.localID != nil && currentChat?.last_at == nil }
    public var currentJob: MacJob? {
        guard let book, book.hasJobs, book.job?.thread_id == chatID else { return nil }
        return book.job
    }
    public var needsCompany: Bool { creating && currentChat?.company_id == nil }
    public var missingChat: Bool {
        guard let book, let id = chatID else { return false }
        return book.localID == nil && messages.isEmpty && !book.loaded.contains(id)
    }
    var needsRecent: Bool {
        guard let book, book.canCreate else { return false }
        return book.chats.isEmpty || book.newest.contains { $0 != mac?.threadID && !book.loaded.contains($0) }
    }

    var window: ChatWindow {
        get {
            ChatWindow(messages: messages, draft: draft, attachments: pendingAttachments, recordings: keptRecordings,
                       anchor: readingAnchor, following: following, beginning: history.reachedBeginning)
        }
        set {
            messages = newValue.messages
            draft = newValue.draft
            pendingAttachments = newValue.attachments
            keptRecordings = newValue.recordings
            readingAnchor = newValue.anchor
            following = newValue.following
            history = History()
            history.reachedBeginning = newValue.beginning
        }
    }
}

extension AppState {
    public var waitingChatIDs: Set<String> {
        var waiting = Set<String>()
        if messages.contains(where: { $0.delivery == .waiting }), let chatID { waiting.insert(chatID) }
        for (id, window) in book?.windows ?? [:] where window.messages.contains(where: { $0.delivery == .waiting }) {
            waiting.insert(id)
        }
        return waiting
    }
}

extension OutboxItem {
    public var thread: String? {
        guard let body, let fields = try? JSONSerialization.jsonObject(with: Data(body.utf8)) as? [String: Any] else { return nil }
        return fields["thread_id"] as? String
    }
}

extension MacJob {
    public var timestamp: Int64 { Self.milliseconds(changed_at) }
    public static func milliseconds(_ iso: String) -> Int64 {
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        guard let date = f.date(from: iso) ?? ISO8601DateFormatter().date(from: iso) else { return 0 }
        return Int64((date.timeIntervalSince1970 * 1000).rounded())
    }
}

/// Only the list the sheet can display. No transcript, mutable draft or outbox bodies.
public struct ShareDirectory: Codable, Equatable, Sendable {
    public var companies: [Company]
    public var chats: [Chat]
    public var local: [Chat]
    public var lastID: String?
    public var waiting: Set<String>

    public struct Destination: Equatable, Sendable {
        public var id: String?
        public var title: String
        public var companyID: String?
        public var companyName: String
        public var local: Bool
        public var startsChat: Bool
        public var canSend: Bool { local ? companyID?.isEmpty == false : id?.isEmpty == false }
    }

    /// Shares made since the app last wrote the list, oldest first. Only a receipt
    /// for the last open draft may replace its local ID with a Mac thread.
    public mutating func includeShare(id: String, company: String?, created: String?, waiting pending: Bool, at: Int64) {
        let thread = created ?? id
        if pending { waiting.insert(thread) }
        guard let company, let name = companies.first(where: { $0.id == company })?.name else { return }
        var entry = local.first { $0.id == id } ?? Chat(id: id, title: "New chat", titled: false)
        entry.company_id = company
        entry.company = name
        entry.last_at = ConversationReducer.isoMillis(at)
        local.removeAll { $0.id == id }
        if let created {
            if lastID == id { lastID = created }
            entry.id = created
            if !chats.contains(where: { $0.id == created }) { chats.append(entry) }
        } else {
            local.append(entry)
        }
    }

    public var destination: Destination {
        guard let lastID, let chat = (local + chats).first(where: { $0.id == lastID && $0.visible }) else {
            return newChat(in: nil)
        }
        return address(chat)
    }

    public func address(_ chat: Chat) -> Destination {
        let draft = local.contains { $0.id == chat.id }
        return Destination(id: chat.id, title: chat.name, companyID: chat.company_id,
                           companyName: draft && chat.company_id == nil ? "Choose a company" : chat.companyName,
                           local: draft, startsChat: draft && chat.last_at == nil)
    }

    public func newChat(in id: String?, draft: String? = nil) -> Destination {
        let company = companies.count == 1 && id == nil ? companies.first : companies.first { $0.id == id }
        return Destination(id: draft, title: "New chat", companyID: company?.id,
                           companyName: company?.name ?? "Choose a company", local: true, startsChat: true)
    }

    /// Check only the address shown on the sheet. An answer in another chat
    /// while the user writes a caption must not make them share again.
    public func stillAddresses(_ target: Destination) -> Bool {
        guard target.canSend else { return false }
        if !target.local {
            return chats.contains { $0.id == target.id && $0.company_id == target.companyID }
        }
        guard companies.contains(where: { $0.id == target.companyID }) else { return false }
        guard let id = target.id else { return true }
        guard let draft = local.first(where: { $0.id == id }) else { return false }
        return (draft.company_id == nil || draft.company_id == target.companyID)
            && (draft.last_at == nil) == target.startsChat
    }

    public func list(company: String?, search: String?) -> [Chat] {
        var book = ChatBook()
        book.chats = chats
        book.local = local
        book.filter = search == nil ? company : nil
        let rows = book.list(search: search ?? "")
        return search == nil ? rows : rows.sorted { ($0.last_at ?? "") > ($1.last_at ?? "") }
    }
}

extension AppState {
    public var shareDirectory: ShareDirectory? {
        guard let book, book.canCreate else { return nil }
        var local = book.local
        var last = chatID
        // The pen alone leaves no conversation. Keep the last real destination,
        // including a previous local draft, without substituting another company.
        if let id = book.localID, creating, !window.hasWork {
            local.removeAll { $0.id == id }
            let previous = book.visited.dropFirst().first
            if let previous, local.contains(where: { $0.id == previous }) {
                last = previous
            } else {
                last = previous.flatMap { book.createdThreads?[$0] } ?? mac?.threadID
            }
        }
        return ShareDirectory(companies: book.companies, chats: book.chats, local: local,
                              lastID: last, waiting: outbox.isEmpty ? [] : waitingChatIDs)
    }
}
