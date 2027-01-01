import Foundation
import RichOSFixtures
import Testing
@testable import RichOSCore

// The Android walk uses Random(seed). Use the same XorWow sequence for repeatable cases.
private struct WalkRandom {
    var x, y, z, w, v, add: UInt32
    init(_ seed: Int) {
        x = UInt32(seed); y = 0; z = 0; w = 0; v = ~x; add = x << 10
        for _ in 0..<64 { _ = next() }
    }
    mutating func next() -> UInt32 {
        let t = x ^ (x >> 2)
        x = y; y = z; z = w; w = v
        v = t ^ (t << 1) ^ v ^ (v << 4)
        add &+= 362437
        return v &+ add
    }
    mutating func coin() -> Bool { next() >> 31 == 1 }
    mutating func int(_ n: Int) -> Int {
        if n.nonzeroBitCount == 1 { return Int(next() >> (32 - n.trailingZeroBitCount)) }
        while true {
            let x = Int(next() >> 1)
            if x - x % n + n - 1 <= Int32.max { return x % n }
        }
    }
    mutating func delay(_ n: Int) -> Int {
        let hi = UInt64(next()) << 32
        let lo = UInt64(bitPattern: Int64(Int32(bitPattern: next())))
        return Int(((hi &+ lo) >> 1) % UInt64(n))
    }
}

private final class ChatWalk {
    static let ids = ["thr_a", "thr_b"] + (3...20).map { "thr_\($0)" }
    static func at(_ n: Int) -> String { String(format: "2027-01-01T00:00:%02d.000Z", n) }
    static func row(_ id: String, _ n: Int) -> StreamRow {
        StreamRow(id: "\(id)-\(n)", threadID: id, cursor: n, role: "rich", text: "m\(n)", complete: true)
    }
    static let base = Dictionary(uniqueKeysWithValues: ids.map { id in (id, (1...4).map { row(id, $0) }) })
    var mac = base
    var phone: AppState
    var model = ThreadModel(selectedThread: "thr_a")
    var now = ContinuousClock.now
    var pages = RecentPages()
    var told: [String: StreamRow] = [:]
    var reads = [String: Int](), budget = [String: Int]()
    var sampled = Set<String>()
    var flight: (end: ContinuousClock.Instant, read: RecentPages.Read, lastAt: String?, result: Action)?
    var liveIssue: String?
    var teamJob: String?
    var jobState = "working"
    var fail = false, trace = [String](), dropped: String?
    var random: WalkRandom
    let seed: Int, target: String, other: String, anchor: ReadingAnchor
    init(_ seed: Int, _ state: AppState) {
        self.seed = seed
        phone = state
        var r = WalkRandom(seed)
        fail = r.coin()
        let index = r.int(20)
        target = Self.ids[index]
        other = Self.ids.enumerated().filter { $0.offset != index }[r.int(19)].element
        anchor = ReadingAnchor(messageID: target + "-2", offset: Double(r.int(40)))
        random = r
    }
    var selected: String { phone.mac!.threadID! }
    func note(_ line: String) { trace.append(line) }
    func act(_ action: Action) {
        let result = Reducer.reduce(phone, action)
        phone = result.state
        pages.observe(action, in: phone, at: now)
        if !phone.linkOpen { pages = RecentPages(); flight = nil }
        for effect in result.effects {
            if case .loadRecent(let id) = effect, phone.linkOpen { pages.request(id, in: phone, at: now) }
        }
    }
    // The fake Mac drops at most one read and answers the others after 100 ms.
    // The phone's own queue decides whether to read, wait, retry or ignore a stale page.
    func advance(_ ms: Int) {
        let until = now + .milliseconds(ms)
        while true {
            if let f = flight {
                if f.end > until { break }
                now = f.end
                flight = nil
                let actions = pages.receive([f.result], for: f.read, lastAt: f.lastAt, in: phone, at: now)
                for action in actions { act(action) }
            } else if let read = pages.next, read.deadline <= until {
                now = max(now, read.deadline)
                guard pages.begin(read, in: phone, at: now) else { continue }
                let id = read.id
                let lastAt = phone.book?.entry(id)?.last_at
                if fail {
                    note("drop \(id)")
                    fail = false
                    dropped = id
                    flight = (now, read, lastAt, .chat(.retryRecent(afterMs: ConversationReducer.firstRetryMs)))
                } else {
                    // One early look per turn before the list reports its end.
                    // The Mac may finish before that list update reaches the phone.
                    if phone.book?.entry(id)?.state == "working", let lastAt,
                       sampled.insert("\(id):\(lastAt)").inserted {
                        budget[id, default: 0] += 1
                    }
                    reads[id, default: 0] += 1
                    note("GET \(id)")
                    flight = (now + .milliseconds(100), read, lastAt, page(id))
                }
            } else {
                break
            }
        }
        now = until
    }

    func page(_ id: String) -> Action {
        let rows = mac[id]!
        return .chat(.recent(RecentChat(thread_id: id, messages: Array(rows.suffix(30)), more: rows.count > 30)))
    }

    func entry(_ id: String) -> Chat {
        let last = mac[id]!.last { $0.kind == "text" }!
        return Chat(
            id: id, title: id, company_id: "north", last_at: Self.at(last.cursor),
            state: id == teamJob ? jobState : (last.complete ? "new" : "working"), last_words: last.text)
    }
    func card(_ id: String, _ n: Int, _ kind: Int) -> StreamRow {
        var item = Self.row(id, n)
        if kind == 2 {
            item.kind = "question"
            item.text = "Which month?"
            item.question = QuestionCard(
                id: item.id, thread_id: id, text: item.text, options: [], multiple: false,
                free_answer: true, state: "open", revision: 1, delivered: true)
        } else {
            item.kind = "file"
            item.text = ""
            item.file = RichFile(id: item.id, name: kind == 0 ? "Report.pdf" : "Chart.png")
            item.file?.preview = kind == 1
        }
        return item
    }
    func compareOpen(_ stage: String) {
        guard liveIssue == nil, phone.linkOpen, let id = phone.chatID, let rows = mac[id] else { return }
        let done = rows.filter(\.complete)
        let active = rows.first { !$0.complete }
        let expected: ReplyActivity? = active.map { $0.text.isEmpty ? .thinking : .streaming(text: $0.text) }
        if phone.messages.map(\.id) != done.map(\.id) || phone.messages.map(\.text) != done.map(\.text) {
            liveIssue = "openRows"
        } else if phone.reply != expected {
            liveIssue = "openReply"
        }
        if liveIssue != nil {
            note(
                "visible at \(stage) in \(id): \(phone.messages.map(\.id)) \(String(describing: phone.reply)) wanted \(done.map(\.id)) \(String(describing: expected))"
            )
        }
    }
    func directory() { act(.chat(.changes(ChatFrame(chats: Self.ids.map(entry))))) }
    func message(_ row: StreamRow) {
        if let other = model.merge(row) { act(.chat(.activity(other))) }
        else { publish() }
    }

    func publish() {
        for action in LiveConnection.updates(model, told: &told) { act(.inThread(selected, action)) }
    }

    func hello() {
        let recentWanted = phone.needsRecent
        note("hello \(selected) recent=\(recentWanted)")
        model = ThreadModel(selectedThread: selected)
        told = [:]
        act(.connected(at: 1000))
        act(
            .chat(
                .snapshot(
                    ["chats"], ChatFrame(companies: phone.book?.companies, chats: Self.ids.map(entry)), selected, nil,
                    complete: mac[selected]!.allSatisfy(\.complete))))
        for row in mac[selected]! { model.merge(row) }
        publish()
        if recentWanted { for id in Self.ids where selected != id { act(page(id)) } }
    }
    func select(_ id: String, opening: Bool = false) {
        if phone.chatID == id { return }
        let before = selected
        budget[id, default: 0] += 1
        act(.chat(.open(id)))
        note("tap \(id)")
        if before != selected && !opening { hello() }
        if !opening { compareOpen("switch") }
    }
    func close() throws {
        note("close")
        act(.backgrounded(at: 1000))
        pages = RecentPages(); flight = nil
        phone = try AppState(restoring: phone.persisted)
    }
    func connect(_ tail: [StreamRow]) {
        let before = selected
        advance(700)
        if random.coin() { select(before == target ? other : target, opening: true) }
        advance(800)
        // A different selected thread starts its own stream. A resumed stream can replay a tail.
        if random.coin() || before != selected || model.selectedThread != selected
            || !LiveConnection.canResume(model, wantsRecent: phone.needsRecent)
        {
            hello()
        } else {
            note("tail \(selected)")
            act(.connected(at: 1000))
            tail.forEach(message)
            directory()
        }
        compareOpen("connected")
    }
    // A call awaiting a company has a question but no ledger chat. As on the
    // Mac, look up the exact value in the raw query without percent decoding.
    func answerHeldCalls() -> Bool {
        let ids = ["call:office", "call:warehouse"]
        var entries = Self.ids.map(entry)
        for (index, id) in ids.enumerated() {
            let question = card(id, 1, 2)
            mac[id] = [question]
            entries.append(Chat(id: id, title: id, last_at: Self.at(40 + index), state: "needs_you", questions: 1))
        }
        act(.chat(.changes(ChatFrame(chats: Array(entries.suffix(2))))))
        act(.macQuestionCapability(true))
        for id in seed.isMultiple(of: 2) ? ids : Array(ids.reversed()) {
            act(.chat(.open(id)))
            let raw = Delivery.eventsThread(selected).split(separator: "=", maxSplits: 1).last!
            guard let rows = mac[String(raw)], let q = rows.first?.question else { return false }
            act(.connected(at: 1000))
            act(.chat(.snapshot(["chats", "questions"], ChatFrame(chats: entries), selected, nil)))
            model = ThreadModel(selectedThread: selected)
            told = [:]
            rows.forEach(message)
            act(.answerQuestion(id: q.id, options: [], text: "April", revision: q.revision, clientID: id, at: 1001))
            guard phone.outbox.contains(where: { $0.questionID == q.id && $0.thread == id }) else { return false }
        }
        return true
    }

    // The job keeps the same badge across multiple answers. The phone loses
    // its connection in the middle and must already have the finished words.
    func longJob() throws -> Bool {
        select(target)
        advance(1_000)
        fail = false
        let id = other
        teamJob = id
        let before = reads[id, default: 0]
        func append(complete: Bool) {
            var row = Self.row(id, mac[id]!.count + 1)
            row.complete = complete
            mac[id]!.append(row)
            message(row)
            directory()
        }
        if seed.isMultiple(of: 32) { jobState = "needs_you" }
        append(complete: true)
        advance(5_000)
        let glance = try AppState(restoring: phone.persisted)
        guard reads[id] == before + 1,
              glance.book?.windows[id]?.messages.last?.text == mac[id]!.last?.text else { return false }
        jobState = jobState == "working" ? "needs_you" : "working"
        append(complete: true)
        advance(15_000)
        append(complete: false)
        for _ in 0..<20 {
            message(mac[id]!.last!)
            advance(2_000)
        }
        guard reads[id] == before + 1 else { return false }
        advance(500)
        let unfinished = mac[id]!.count - 1
        guard reads[id] == before + 2, phone.book?.loaded.contains(id) == false,
              phone.book?.windows[id]?.messages.map(\.id) == mac[id]!.dropLast().map(\.id) else { return false }
        mac[id]![unfinished].complete = true
        message(mac[id]![unfinished])
        advance(60_200)
        guard phone.book?.loaded.contains(id) == true else { return false }
        append(complete: true)
        advance(61_000)
        act(.connectionLost(at: 2))
        let saved = try AppState(restoring: phone.persisted)
        guard saved.book?.windows[id]?.messages.map(\.text) == mac[id]!.map(\.text),
              reads[id] == before + 4 else { return false }
        act(.connected(at: 3))
        append(complete: true)
        advance(500)
        guard reads[id] == before + 5 else { return false }
        append(complete: true)
        advance(500)
        teamJob = nil
        directory()
        advance(500)
        return reads[id] == before + 6 && phone.book?.windows[id]?.messages.last?.id == mac[id]!.last?.id
    }

    func run() throws -> [String] {
        select(target)
        act(.compose(text: "draft \(seed)"))
        act(.rememberReading(anchor))
        if random.coin() { select(other) }
        try close()
        let missed = (5...(5 + random.int(4))).map { Self.row(target, $0) }
        mac[target]! += missed
        budget[target, default: 0] += missed.count
        connect(missed)
        let share = seed % 4 == 0
        for round in 0..<(1 + random.int(3)) {
            advance(random.delay(600))
            let id = random.coin() ? target : other
            let mixed = (seed + round) % 4
            if mixed != 3 {
                var earlier = Self.row(id, mac[id]!.count + 1)
                earlier.text = "I’ll check the report."
                mac[id]!.append(earlier)
                message(earlier)
                compareOpen("earlier text")
            }
            let n = mac[id]!.count + 1
            var r = Self.row(id, n)
            r.complete = false; r.text = ""
            mac[id]!.append(r)
            note("start \(id) \(n)")
            message(r)
            directory()
            compareOpen("first words")
            let cards = mixed == 3 ? [] : [card(id, n + 1, mixed)]
            for item in cards {
                mac[id]!.append(item)
                message(item)
                compareOpen("card")
            }
            if round == 0 && share {
                act(.chat(.new(id: "local", company: nil)))
                act(.compose(text: "unassigned \(seed)"))
                act(.takeShare(AttachmentTests.intake(), at: 1000))
                note("share into new draft")
            }
            for i in 0..<(1 + random.int(4)) {
                let word = "word\(i) "
                r.text += word
                mac[id]![n - 1] = r
                let delta = StreamDelta(messageID: r.id, threadID: id, cursor: r.cursor, text: word)
                if let other = model.apply(delta) { act(.chat(.activity(other))) }
                else { publish() }
                compareOpen("delta")
                if random.coin() { select(random.coin() ? target : other) }
                advance(random.delay(500))
            }
            let route = random.int(5)
            if route == 0 {
                try close()
                connect([r] + cards)
                advance(random.delay(500))
            }
            if route == 1 { try close() }
            note("finish \(id) \(n) route=\(route)")
            r.complete = true
            mac[id]![n - 1] = r
            if route == 1 {
                connect([r] + cards)
            } else {
                if route != 2 || selected == id { message(r) }
                advance(random.delay(500))
                directory()
            }
            compareOpen("finished")
            budget[id, default: 0] += 1
        }
        advance(30_000)
        let saved = try AppState(restoring: phone.persisted)
        func window(_ id: String) -> ChatWindow? { id == saved.chatID ? saved.window : saved.book?.windows[id] }
        var issues = [String]()
        if let liveIssue { issues.append(liveIssue) }
        if !phone.linkOpen { issues.append("offline") }
        for id in Self.ids {
            let rows = window(id)?.messages ?? []
            if rows.map(\.id) != mac[id]!.map(\.id) || rows.map(\.text) != mac[id]!.map(\.text)
                || rows.map(\.richFile) != mac[id]!.map(\.file) || rows.map(\.question) != mac[id]!.map(\.question)
            {
                issues.append(id == dropped ? "rowsAfterDrop" : "rows")
                note("wrong \(id) got \(rows.map(\.text)) expected \(mac[id]!.map(\.text))")
            }
            if reads[id, default: 0] > budget[id, default: 0] {
                issues.append("reads"); note("over \(id): \(reads[id]!) > \(budget[id,default:0])")
            }
        }
        if window(target)?.anchor != anchor { issues.append("anchor") }
        if window(target)?.draft != "draft \(seed)" { issues.append("draft") }
        if share {
            if window("local")?.draft != "unassigned \(seed)" { issues.append("localDraft") }
            let shared = saved.outbox.filter { $0.clientID == "c1" || $0.clientID == "c2" }
            if shared.count != 2
                || shared.contains(where: { $0.localChat != "local" || $0.readyForThread || $0.thread != nil })
            {
                issues.append("share")
            }
        }
        if seed.isMultiple(of: 16), try !longJob() { issues.append("long job") }
        if seed % 32 < 2 && !answerHeldCalls() { issues.append("held calls") }
        return issues
    }
}

extension PhoneChatsTests {
    @Test func chatConvergenceWalks() throws {
        var s = try paired()
        s.mac?.threadID = "thr_a"
        s.book?.chats = ChatWalk.ids.map {
            Chat(id: $0, title: $0, company_id: "north", last_at: ChatWalk.at(4), state: "new", last_words: "m4")
        }
        s.book?.loaded = Set(ChatWalk.ids)
        for id in ChatWalk.ids {
            let rows = ChatWalk.base[id]!.map(\.message)
            if id == "thr_a" { s.messages = rows } else { s.book?.windows[id] = ChatWindow(messages: rows) }
        }
        for seed in 0..<3072 {
            let walk = ChatWalk(seed, s)
            let issues = try walk.run()
            if !issues.isEmpty {
                Issue.record("seed=\(seed) \(issues) \(walk.trace.joined(separator: " | "))")
                return
            }
        }
    }
}

extension PhoneChatsTests {
    // The stream stays on the original chat while New chat is only a local draft.
    @Test func newChatAndBackPagesThroughEveryLiveRow() throws {
        for seed in 0..<128 {
            var random = WalkRandom(seed)
            let end = seed < 3 ? [105, 100, 130][seed] : 100 + random.int(180)
            let latest = seed < 3 ? 140 : end + 1 + random.int(120)
            let pen = end + 1 + random.int(latest - end)
            let id = "thr_lease"
            var s = try paired()
            func act(_ a: Action) {
                let step = Reducer.reduce(s, a)
                #expect(!step.effects.contains(.connect), "seed \(seed)")
                s = step.state
            }
            let mac = (1...latest).map { ChatWalk.row(id, $0) }
            act(.chat(.openPage(RecentChat(thread_id: id, messages: Array(mac.prefix(end).suffix(100)), more: end > 100))))
            act(.chat(.open(id)))
            func live(_ rows: ArraySlice<StreamRow>) {
                let messages = rows.map {
                    var m = $0.message
                    m.cursor = 5000 + $0.cursor
                    m.isPage = false
                    return m
                }
                if !messages.isEmpty { act(.inThread(id, .messagesArrived(messages))) }
            }
            let split = seed < 3 ? latest : pen
            live(mac[end..<split])
            act(.chat(.new(id: "pen", company: "lumen")))
            let draft = random.coin()
            if draft { act(.compose(text: "Unsent")) }
            live(mac[split...])
            if random.coin() { act(.chat(.list)) }
            act(.chat(.open(id)))
            if draft { #expect(s.book?.windows["pen"]?.draft == "Unsent") }
            while !s.history.reachedBeginning {
                let before = try #require(s.messages.first?.pageCursor, "seed \(seed)")
                let page = mac.prefix(before - 1).suffix(50)
                act(.loadOlder)
                act(.olderLoaded(page.map(\.pageMessage), reachedBeginning: before <= 51))
                try #require(s.history.reachedBeginning || s.messages.first?.pageCursor != before)
            }
            #expect(s.messages.map(\.id) == mac.map(\.id), "seed \(seed)")
        }
    }
}
