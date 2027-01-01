import Foundation

public enum ChatAction: Codable, Equatable, Sendable {
    case snapshot([String], ChatFrame, String?, MacJob?, complete: Bool = true)
    case legacy([Chat])
    case changes(ChatFrame)
    case activity(String)
    case recent(RecentChat)
    case openPage(RecentChat)
    case retryRecent(afterMs: Int64)
    case list
    case filter(String?)
    case open(String)
    case new(id: String, company: String?)
    case choose(String)
    case created(client: String, thread: String, hash: String?, at: Int64)
    case seen(thread: String, message: String)
    case job(MacJob?)
    case stop(job: String, client: String, at: Int64)
    case okay(id: String, answer: String, length: Int?, unit: String?, client: String, at: Int64)
    case receipt(client: String, result: JobReceipt, at: Int64)
    case preview(id: String, thread: String, data: Data)
}

extension ChatWindow {
    /// Keep local sends and matching bubbles for reconciliation. A reader's older
    /// rows must meet this page at the same message and position. This also proves
    /// the positions in saves from versions without page marks.
    mutating func prepareForPage(_ page: [Message], more: Bool) {
        var keep = Set(page.map(\.id))
        beginning = !more
        if more, !following, let first = page.first, let cursor = first.pageCursor,
           let overlap = messages.firstIndex(where: { $0.id == first.id }), overlap > 0,
           cursor > overlap, messages[...overlap].enumerated().allSatisfy({ index, row in
               if index < overlap && keep.contains(row.id) { return false }
               // A live ID is never a position. The live span must fit exactly
               // between a known page start and this shared row on the new page.
               if row.isPage == false {
                   // The Mac puts a file below its reply even if it arrived first.
                   // Only the page can place that card, never the live order.
                   if row.author == .rich && (row.richFile != nil || row.text.isEmpty) { return false }
                   return messages[0].pageCursor == cursor - overlap
               }
               return row.cursor == cursor - overlap + index
           }) {
            for index in 0..<overlap {
                messages[index].cursor = cursor - overlap + index
                messages[index].isPage = true
                keep.insert(messages[index].id)
            }
            beginning = cursor - overlap == 1
        }
        messages.removeAll { $0.cursor != nil && !keep.contains($0.id) }
    }
}

extension ConversationReducer {
    static func chat(_ s: inout AppState, _ action: ChatAction, _ effects: inout [Effect]) {
        switch action {
        case .snapshot(let capabilities, let frame, let thread, let job, let complete):
            if s.book == nil { s.book = ChatBook() }
            s.book?.capabilities = capabilities
            let due = s.book?.apply(frame, replacing: true) ?? []
            if let thread {
                if s.mac?.threadID == nil { s.mac?.threadID = thread }
                if complete {
                    s.book?.loaded.insert(thread)
                } else {
                    s.book?.loaded.remove(thread)
                }
            }
            refreshPages(s, due, &effects)
            updateJob(&s, job, &effects)
        case .legacy(let threads):
            if s.book?.canCreate == false { s.book?.chats = threads }
        case .changes(let frame):
            let due = s.book?.apply(frame) ?? []
            refreshPages(s, due, &effects)
        case .activity(let id):
            guard id != s.mac?.threadID, s.book?.canCreate == true, s.book?.entry(id) != nil else { return }
            s.book?.loaded.remove(id)
            if s.book?.newest.contains(id) == true { refreshPages(s, [id], &effects) }
        case .openPage(let page):
            let id = page.thread_id
            guard s.mac?.threadID == id else { return }
            let rows = page.messages.filter(\.complete).map(\.pageMessage)
            if let reply = page.messages.last(where: { !$0.complete && $0.role == "rich" }) {
                s.reply = reply.text.isEmpty ? .thinking : .streaming(text: reply.text)
            } else {
                s.reply = nil
            }
            if s.chatID == id {
                var window = s.window
                window.prepareForPage(rows, more: page.more)
                s.window = window
                reduce(&s, .messagesArrived(rows), &effects)
            } else {
                s.book?.windows[id, default: ChatWindow()].prepareForPage(rows, more: page.more)
                mergeHeld(&s, rows, in: id)
            }
        case .recent(let recent):
            let id = recent.thread_id
            guard s.book?.canCreate == true, id != s.chatID, s.book?.entry(id) != nil else { return }
            guard recent.messages.allSatisfy({ $0.threadID == id }) else { return }
            // A team job can stay working long after Rich's last message. Only
            // the rows tell us which words can be saved, including after a partial row.
            let complete = recent.messages.allSatisfy(\.complete)
            let rows = recent.messages.suffix(30).filter(\.complete).map(\.pageMessage)
            if !complete {
                s.book?.loaded.remove(id)
                if s.book?.entry(id)?.limitsPageReads == true, s.book?.newest.contains(id) == true {
                    refreshPages(s, [id], &effects)
                }
                if rows.isEmpty { return }
            }
            var window = s.book?.windows[id] ?? ChatWindow()
            // Even if the shared row cannot prove the order, the reader can
            // find their place again through the normal backfill on opening.
            let overlaps = window.anchor != nil && recent.more && window.messages.contains { $0.id == rows.first?.id }
            window.prepareForPage(rows, more: recent.more)
            if !overlaps, let anchor = window.anchor, !window.messages.contains(where: { $0.lineID == anchor.messageID }) {
                window.anchor = nil
                window.following = true
            }
            s.book?.windows[id] = window
            mergeHeld(&s, rows, in: id)
            if complete { s.book?.loaded.insert(id) }
            s.book?.trim()
        case .list:
            leave(&s, &effects)
            if s.creating, !s.window.hasWork, let id = s.book?.localID {
                s.book?.local.removeAll { $0.id == id }
                s.book?.localID = nil
                if let thread = s.mac?.threadID {
                    s.window = s.book?.windows.removeValue(forKey: thread) ?? ChatWindow()
                }
            }
            s.book?.showingList = true
        case .filter(let company):
            s.book?.filter = company
        case .open(let id):
            guard s.book?.entry(id) != nil else { return }
            select(&s, id, &effects)
        case .new(let id, let company):
            guard let book = s.book, book.canCreate, book.entry(id) == nil, !id.isEmpty else { return }
            let selected = book.companies.count == 1 ? book.companies.first?.id : company
            guard selected == nil || book.companies.contains(where: { $0.id == selected }) else { return }
            let entry = Chat(id: id, title: "New chat", titled: false, company_id: selected,
                             company: book.companies.first { $0.id == selected }?.name)
            s.book?.local.append(entry)
            select(&s, id, &effects)
            s.composerFocused = selected != nil
        case .choose(let id):
            guard s.creating, let company = s.book?.companies.first(where: { $0.id == id }),
                  let i = s.book?.local.firstIndex(where: { $0.id == s.chatID }) else { return }
            s.book?.local[i].company_id = id
            s.book?.local[i].company = company.name
            startWaiting(&s, index: i, &effects)
            s.composerFocused = true
            s.companyRequired = false
        case .created(let client, let thread, let hash, let at):
            created(&s, client: client, thread: thread, hash: hash, at: at, &effects)
        case .seen(let thread, let id):
            guard s.linkOpen, s.book?.showingList == false, s.mac?.threadID == thread,
                  s.chatID == thread, s.messages.contains(where: { $0.id == id && $0.author == .rich && $0.cursor != nil }) else { return }
            effects.append(.seen(thread, id))
        default:
            handleJob(&s, action, &effects)
        }
    }

    static func refreshPages(_ s: AppState, _ due: Set<String>, _ effects: inout [Effect]) {
        guard s.linkOpen, s.book?.canCreate == true else { return }
        for id in due.sorted() where id != s.mac?.threadID { effects.append(.loadRecent(id)) }
    }

    static func leave(_ s: inout AppState, _ effects: inout [Effect]) {
        VoiceReducer.keepForPolicy(&s, &effects)
        if s.playback != nil { effects.append(.stopAudio); s.playback = nil }
        for (id, file) in s.fileFetches where file.state == .coming { effects.append(.stopRichFile(id: id)) }
        s.requestedPreviews = []
        s.fileFetches = [:]
        s.composerFocused = false
        s.companyRequired = false
        s.attachMenuOpen = false
        s.attachNotice = nil
        s.focusedMessageID = nil
        s.notifiedReply = nil
        s.toast = nil
    }

    static func select(_ s: inout AppState, _ id: String, _ effects: inout [Effect]) {
        leave(&s, &effects)
        s.book?.showingList = false
        guard s.chatID != id else { return }
        let local = s.book?.local.contains { $0.id == id } == true
        if let old = s.chatID {
            // The saved window has complete messages only, never the live reply.
            if s.reply != nil { s.book?.loaded.remove(old) }
            var held = s.window
            if held.following {
                // A local draft keeps this stream. Offline switches can also
                // resume it with just the tail, without a new page boundary.
                var start = max(0, held.messages.count - 30)
                if old == s.mac?.threadID, local || s.connectionNotice == .phoneOffline {
                    while start > 0 && held.messages[start].pageCursor == nil { start -= 1 }
                }
                let tail = Set(held.messages[start...].map(\.id))
                held.messages.removeAll { $0.delivery == nil && !tail.contains($0.id) }
                if held.messages.count < s.messages.count { held.beginning = false }
            }
            if s.creating && !held.hasWork {
                s.book?.local.removeAll { $0.id == old }
            } else {
                s.book?.windows[old] = held
            }
        }
        s.window = s.book?.windows.removeValue(forKey: id) ?? ChatWindow()
        s.book?.localID = local ? id : nil
        s.book?.visited.removeAll { $0 == id }
        s.book?.visited.insert(id, at: 0)
        if let visits = s.book?.visited, visits.count > 20 { s.book?.visited = Array(visits.prefix(20)) }
        s.book?.trim()
        if !local, s.mac?.threadID != id {
            s.mac?.threadID = id
            refreshThread(&s, &effects)
        }
    }

    static func refreshThread(_ s: inout AppState, _ effects: inout [Effect]) {
        s.reply = nil
        guard s.connectionNotice != .phoneOffline, s.connectionNotice != .incompatible else { return }
        effects += [.disconnect, .connect]
    }
}
