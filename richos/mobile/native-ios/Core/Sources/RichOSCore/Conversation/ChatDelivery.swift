import Foundation

extension ConversationReducer {
    /// No local placeholder is a wire address. Followers of a new chat wait behind
    /// its first message until the Mac returns a real thread, even across a restart.
    static func hasDestination(_ s: inout AppState) -> Bool {
        guard s.book?.showingList != true else { return false }
        if s.book?.localID != nil {
            guard s.book?.canCreate == true, let company = s.currentChat?.company_id, !company.isEmpty else {
                s.companyRequired = true
                return false
            }
            return true
        }
        return s.mac?.threadID?.isEmpty == false
    }

    static func enqueue(_ s: inout AppState, _ item: OutboxItem, text: String, duration: Int? = nil,
                        destination: String? = nil) {
        var item = item
        if let local = destination ?? s.book?.localID, let index = s.book?.local.firstIndex(where: { $0.id == local }) {
            item.localChat = local
            if s.book?.local[index].last_at == nil {
                item.creatingCompany = s.book?.local[index].company_id
            }
            if s.book?.local[index].company_id != nil {
                s.book?.local[index].last_at = isoMillis(item.queuedAt)
            }
            s.book?.local[index].last_words = text
            address(&item, thread: nil, text: text, duration: duration)
        }
        s.outbox.append(item)
    }

    /// A share can arrive before the user chooses a company. Only the head can create the chat.
    static func startWaiting(_ s: inout AppState, index: Int, _ effects: inout [Effect]) {
        guard let chat = s.book?.local[index], let company = chat.company_id,
              let first = s.outbox.firstIndex(where: { $0.localChat == chat.id }),
              let message = s.messages.first(where: { $0.id == s.outbox[first].clientID }) else { return }
        s.outbox[first].creatingCompany = company
        address(&s.outbox[first], thread: nil, text: message.text, duration: message.durationMs)
        s.book?.local[index].last_at = isoMillis(s.outbox[first].queuedAt)
        pump(&s, at: 0, &effects)
    }

    static func address(_ item: inout OutboxItem, thread: String?, text: String, duration: Int?) {
        let company = item.creatingCompany
        if let duration {
            item.target = Delivery.voiceTarget(clientID: item.clientID, threadID: thread, seconds: Double(duration) / 1000,
                                               sentAtISO: isoMillis(item.queuedAt), companyID: company)
        } else if let files = item.files, !files.isEmpty {
            let body = PairingWire.attachmentCommitBody(clientID: item.clientID, threadID: thread, text: text.isEmpty ? nil : text,
                files: files.map { ($0.id, $0.sha256) }, sentAtISO: isoMillis(item.queuedAt), companyID: company)
            item.body = String(decoding: body, as: UTF8.self)
        } else {
            item.body = textBody(clientID: item.clientID, threadID: thread, text: text, sentAt: item.queuedAt, companyID: company)
        }
    }

    static func created(_ s: inout AppState, client: String, thread: String, hash: String?, at: Int64, _ effects: inout [Effect]) {
        guard !thread.isEmpty, let first = s.outbox.first(where: { $0.clientID == client }),
              let id = first.localChat, let company = first.creatingCompany, let entry = s.book?.entry(id),
              entry.company_id == company else { return }
        let selected = s.chatID == id
        let messages = selected ? s.messages : s.book?.windows[id]?.messages ?? []
        for i in s.outbox.indices where s.outbox[i].localChat == id {
            guard let bubble = messages.first(where: { $0.id == s.outbox[i].clientID }) else { continue }
            s.outbox[i].localChat = nil
            if bubble.id != client {
                address(&s.outbox[i], thread: thread, text: bubble.text, duration: bubble.durationMs)
            }
        }
        bind(&s, entry: entry, thread: thread, selected: selected, &effects)
        reduce(&s, .deliveryAccepted(clientID: client, at: at, textSHA256: hash), &effects)
    }

    private static func bind(_ s: inout AppState, entry: Chat, thread: String, selected: Bool, _ effects: inout [Effect]) {
        let id = entry.id
        var entry = entry
        entry.id = thread
        var created = s.book?.createdThreads ?? [:]
        created[id] = thread
        s.book?.createdThreads = created
        s.book?.local.removeAll { $0.id == id }
        if s.book?.entry(thread) == nil { s.book?.chats.append(entry) }
        if selected {
            s.book?.localID = nil
            s.mac?.threadID = thread
            refreshThread(&s, &effects)
            s.linkOpen = false
        } else if let held = s.book?.windows.removeValue(forKey: id) {
            s.book?.windows[thread] = held
        }
    }

    /// The sheet can start a chat without navigating the app. If the first receipt
    /// already arrived there, resolve the local address before taking any followers.
    static func prepareShare(_ intake: SharedIntake, in s: inout AppState, _ effects: inout [Effect]) -> Bool {
        guard let company = intake.newCompanyID else { return true }
        guard let id = intake.chatID, !company.isEmpty, s.book?.canCreate == true,
              s.pairing == .paired, s.consentGiven else { return false }
        if let thread = s.book?.createdThreads?[id] {
            return intake.createdThreadID == nil || intake.createdThreadID == thread
        }
        // The company may have been removed after sharing. Keep the original
        // address so the Mac's refusal stays with the message in the outbox.
        let name = s.book?.companies.first(where: { $0.id == company })?.name
        if let index = s.book?.local.firstIndex(where: { $0.id == id }) {
            if let previous = s.book?.local[index].company_id, previous != company { return false }
            s.book?.local[index].company_id = company
            s.book?.local[index].company = name
        } else {
            guard s.book?.entry(id) == nil else { return false }
            s.book?.local.append(Chat(id: id, title: "New chat", titled: false, company_id: company, company: name))
        }
        if let thread = intake.createdThreadID, !thread.isEmpty, var entry = s.book?.entry(id) {
            entry.last_at = isoMillis(intake.createdAt)
            bind(&s, entry: entry, thread: thread, selected: s.chatID == id, &effects)
        }
        return true
    }
}

extension Courier {
    static func creation(_ item: OutboxItem, json: [String: Any]?, hash: String? = nil, at: Int64) -> Result {
        guard let thread = json?["thread_id"] as? String, !thread.isEmpty else {
            return Result(action: .deliveryFailed(clientID: item.clientID, failure: .retryable(reason: "unconfirmed", afterMs: nil), at: at), duplicate: false)
        }
        return Result(action: .chat(.created(client: item.clientID, thread: thread, hash: hash, at: at)), duplicate: json?["duplicate"] as? Bool == true)
    }
}

extension OutboxItem {
    var readyForThread: Bool { state == .waiting && (localChat == nil || creatingCompany != nil) }
}
