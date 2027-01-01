import Foundation
import Testing
@testable import RichOSCore
import RichOSFixtures

struct PhoneChatsTests {
    typealias Object = [String: Any]
    let vectors = try! Corpus.load("chats-and-jobs")

    @Test func noDestinationKeepsWords() throws {
        var state = try Fixture.named("conv-empty").state
        state.mac?.threadID = nil
        state.draft = "Private"
        let sent = Reducer.reduce(state, .sendDraft(clientID: "local", at: 1))
        #expect(sent.state.outbox.isEmpty)
        #expect(sent.state.draft == "Private")
        #expect(!sent.effects.contains(.deliver(clientID: "local")))
    }

    @Test func sharedHelloAndJobAreRetained() throws {
        var hello = vectors["hello"] as! Object
        hello["capabilities"] = ["chats", "jobs"]
        let jobs = vectors["job"] as! Object
        for sequence in try Corpus.cases(jobs, "sequences") {
            for step in try Corpus.cases(sequence, "steps") {
                hello["job"] = (step["mac_outcome"] as! Object)["job"]
                let value = try JSONDecoder().decode(StreamHello.self, from: JSONSerialization.data(withJSONObject: hello))
                #expect(value.companies?.map(\.id) == ["north", "lumen", "den"])
                #expect(value.chats?.sorted(by: Chat.precedes).first?.id == "thr_lease")
                let job = try #require(value.job)
                let expected = hello["job"] as! Object
                #expect(job.id == expected["id"] as? String)
                #expect(job.state == expected["state"] as? String)
                #expect(job.okay?.id == (expected["okay"] as? Object)?["id"] as? String)
                #expect(job.answered?.answer == (expected["answered"] as? Object)?["answer"] as? String)
            }
        }
    }
}

extension PhoneChatsTests {
    private func historyPage(_ range: ClosedRange<Int>) -> RecentChat {
        let rows = range.map {
            StreamRow(id: "m\($0)", threadID: "thr_lease", cursor: $0, role: "rich", text: "m\($0)", complete: true)
        }
        return RecentChat(thread_id: "thr_lease", messages: rows, more: range.lowerBound > 1)
    }

    @Test func aSavedLivePrefixNeverSuppliesHistoryPositions() throws {
        var state = try paired()
        state.messages = historyPage(16...115).messages.map {
            var live = $0
            live.cursor += 5000
            return live.message
        }
        state.draft = "Unsent"
        let anchor = ReadingAnchor(messageID: "m60", offset: 9)
        state = Reducer.reduce(state, .rememberReading(anchor)).state
        let page = historyPage(18...117)
        state = Reducer.reduce(state, .chat(.openPage(page))).state
        #expect(state.messages.map(\.id) == page.messages.map(\.id))
        #expect(state.messages.first?.pageCursor == 18)
        #expect(state.readingAnchor == anchor)
        state = Reducer.reduce(state, .olderLoaded(historyPage(1...17).messages.map(\.pageMessage), reachedBeginning: true)).state
        #expect(state.messages.map(\.id) == historyPage(1...117).messages.map(\.id))
        #expect(state.draft == "Unsent" && state.history.reachedBeginning)
    }

    @Test func switchingBackToLiveRowsCannotPageBeforeHello() throws {
        var state = try paired()
        state.messages = historyPage(1...150).messages.map(\.pageMessage)
        let tail = historyPage(151...260).messages.map {
            var live = $0
            live.cursor += 5000
            return live.message
        }
        state = Reducer.reduce(state, .messagesArrived(tail)).state
        #expect(state.messages.count == 260)
        state = Reducer.reduce(state, .chat(.open("thr_catalog"))).state
        state = Reducer.reduce(state, .chat(.open("thr_lease"))).state
        #expect(state.messages.first?.cursor == 5231)
        #expect(state.messages.first?.pageCursor == nil)
        state = Reducer.reduce(state, .chat(.openPage(historyPage(161...260)))).state
        #expect(state.messages.first?.pageCursor == 161)
        #expect(state.messages.map(\.id) == historyPage(161...260).messages.map(\.id))
    }

    @Test func overlappingPagesKeepAReaderAndAGapSeeksTheirPlace() throws {
        for upgrade in [false, true] {
            var s = try paired()
            let first = historyPage(1...100)
            s.messages = first.messages.map { upgrade ? $0.message : $0.pageMessage }
            let place = ReadingAnchor(messageID: "m35", offset: -4)
            s = Reducer.reduce(s, .rememberReading(place)).state
            s = Reducer.reduce(s, .chat(.openPage(historyPage(51...150)))).state
            #expect(s.readingAnchor == place && s.messages.first?.pageCursor == 1)
            #expect(s.messages.count == 150 && s.history.reachedBeginning)
            let gap = Reducer.reduce(s, .chat(.openPage(historyPage(181...280))))
            #expect(gap.state.messages.map(\.id) == historyPage(181...280).messages.map(\.id))
            #expect(gap.state.readingAnchor == place && gap.state.history.loadingOlder)
            #expect(gap.effects.contains(.loadOlder(before: "m181")))
            let older = Reducer.reduce(gap.state, .olderLoaded(historyPage(131...180).messages.map(\.pageMessage), reachedBeginning: false))
            #expect(older.effects.contains(.loadOlder(before: "m131")))
            let interrupted = Reducer.reduce(older.state, .olderLoaded([], reachedBeginning: false))
            #expect(!interrupted.state.history.loadingOlder)
            #expect(interrupted.state.readingAnchor == place)
        }
    }
}

extension PhoneChatsTests {
    @Test func anUpdateProvesOldPositionsBeforeKeepingASavedReadingPlace() async throws {
        for reading in [nil, 150, 330] as [Int?] {
            var s = try paired()
            s.messages = historyPage(1...300).messages.map(\.message)
            if reading == 330 {
                s.messages += historyPage(301...450).messages.map {
                    var live = $0
                    live.cursor += 5000
                    return live.message
                }
            }
            if let reading {
                s = Reducer.reduce(s, .rememberReading(.init(messageID: "m\(reading)", offset: 7))).state
            }
            let disk = MemoryStorage()
            try await EffectRunner(storage: disk).run([.persist], state: s)
            let saved = try await EffectRunner(storage: disk).load()
            let old = try #require(saved)
            #expect(old.messages.first?.isPage == nil)
            let range = reading == 330 ? 351...450 : 201...300
            let opened = Reducer.reduce(old, .chat(.openPage(historyPage(range))))
            if reading == 330 {
                #expect(opened.state.messages.first?.pageCursor == 351)
                #expect(opened.effects.contains(.loadOlder(before: "m351")))
                let recovered = Reducer.reduce(opened.state, .olderLoaded(historyPage(301...350).messages.map(\.pageMessage), reachedBeginning: false))
                #expect(recovered.state.readingAnchor == s.readingAnchor)
                #expect(recovered.state.messages.map(\.id) == historyPage(301...450).messages.map(\.id))
                #expect(!recovered.state.history.loadingOlder)
            } else {
                #expect(opened.state.messages.first?.pageCursor == (reading == nil ? 201 : 130))
                #expect(opened.state.readingAnchor == s.readingAnchor)
                #expect(!opened.state.history.loadingOlder)
            }
        }
    }
}

extension PhoneChatsTests {
    func decode<T: Decodable>(_ raw: Any) throws -> T {
        try JSONDecoder().decode(T.self, from: JSONSerialization.data(withJSONObject: raw))
    }

    func paired() throws -> AppState {
        var s = try Fixture.named("conv-empty").state
        s.mac?.threadID = "thr_lease"
        return Reducer.reduce(s, .chat(.snapshot(["chats", "jobs", "file-previews"],
            try decode(vectors["hello"]!), "thr_lease", nil))).state
    }

    @Test func directoryFramesAndRecent() throws {
        for example in try Corpus.cases(vectors["chats_frame"] as! Object, "cases") {
            let before: ChatFrame = try decode(example["before"]!)
            let after: ChatFrame = try decode(example["after"]!)
            var book = ChatBook()
            book.apply(before)
            if let raw = (example["mac_outcome"] as! Object)["frame"] as? Object {
                let change: ChatFrame = try decode(raw)
                book.apply(change)
                book.apply(change)
            }
            #expect(book.companies == after.companies)
            #expect(book.chats.sorted { $0.id < $1.id } == after.chats.sorted { $0.id < $1.id })
        }
        let frame = (vectors["recent"] as! Object)["frame"] as! Object
        let recent: RecentChat = try decode(frame["data"]!)
        var s = try paired()
        #expect(s.book?.showingList == true)
        s = Reducer.reduce(s, .chat(.recent(recent))).state
        s = Reducer.reduce(s, .chat(.open("thr_lease"))).state
        s.draft = "Lease"
        s = Reducer.reduce(s, .rememberReading(.init(messageID: "row", offset: 44))).state
        s = Reducer.reduce(s, .chat(.open(recent.thread_id))).state
        #expect(s.messages.first?.id == recent.messages.first?.id)
        #expect(s.draft.isEmpty)
        s.draft = "Catalog"
        s = try AppState(restoring: s.persisted)
        s = Reducer.reduce(s, .chat(.open("thr_lease"))).state
        #expect(s.draft == "Lease")
        #expect(s.readingAnchor?.offset == 44)
        #expect(s.messages.isEmpty)
        s = Reducer.reduce(s, .chat(.open(recent.thread_id))).state
        #expect(s.draft == "Catalog")
    }

    @Test func queuedCompanyAndFollowers() throws {
        var s = try paired()
        func act(_ a: Action) { s = Reducer.reduce(s, a).state }
        act(.networkChanged(online: false, at: 1))
        act(.chat(.new(id: "first", company: nil)))
        act(.compose(text: "Draft the lease reply"))
        act(.sendDraft(clientID: "wrong", at: 1))
        #expect(s.companyRequired && s.outbox.isEmpty)
        act(.chat(.choose("lumen")))
        let requests = try Corpus.cases(vectors["new_chat"] as! Object, "requests")
        let bytes = Corpus.body(requests[0]["request"] as! Object)!
        let request = try JSONSerialization.jsonObject(with: bytes) as! Object
        let client = request["client_id"] as! String
        act(.sendDraft(clientID: client, at: 1798557120000))
        let first = try #require(s.outbox.first)
        let sent = try JSONSerialization.jsonObject(with: Data(first.body!.utf8)) as! NSDictionary
        #expect(sent == request as NSDictionary)
        act(.chat(.choose("den")))
        act(.compose(text: "Stop"))
        act(.sendDraft(clientID: "next", at: 4))
        #expect(s.outbox.last?.readyForThread == false)
        act(.chat(.open("thr_catalog")))
        s = try AppState(restoring: s.persisted)
        act(.connected(at: 5))
        #expect(s.outbox.first?.body == first.body)
        act(.chat(.created(client: client, thread: "thr_new1", hash: nil, at: 6)))
        #expect(s.mac?.threadID == "thr_catalog")
        #expect(s.outbox.count == 1)
        #expect(s.outbox.first?.body == ConversationReducer.textBody(clientID: "next", threadID: "thr_new1", text: "Stop", sentAt: 4))
        act(.deliveryAccepted(clientID: "next", at: 7))
        act(.chat(.open("thr_new1")))
        #expect(s.messages.map(\.text) == ["Draft the lease reply", "Stop"])
        #expect(s.messages.allSatisfy { $0.delivery == nil })
        #expect(TickSchedule.nextTick(s) == nil)
    }

    @Test func jobPressesMatchRequests() throws {
        let sequences = try Corpus.cases(vectors["job"] as! Object, "sequences")
        let steps = try Corpus.cases(sequences[0], "steps")
        let okay = vectors["okay"] as! Object
        for test in try Corpus.cases(okay, "requests") {
            let bytes = Corpus.body(test["request"] as! Object)!
            let sent = try JSONSerialization.jsonObject(with: bytes) as! Object
            let card = sent["okay_id"] as! String
            let job: MacJob = try steps.map { try decode(($0["mac_outcome"] as! Object)["job"]!) as MacJob }.first { $0.okay?.id == card }!
            var s = try paired()
            let press = Action.chat(.okay(id: card, answer: sent["answer"] as! String, length: sent["length"] as? Int,
                                         unit: sent["unit"] as? String, client: sent["client_id"] as! String, at: 1))
            s = Reducer.reduce(s, .chat(.job(job))).state
            #expect(Reducer.reduce(s, press).state.outbox.isEmpty)
            s = Reducer.reduce(s, .chat(.open(job.thread_id))).state
            s = Reducer.reduce(s, press).state
            let body = try #require(s.outbox.first?.body)
            #expect(try JSONSerialization.jsonObject(with: Data(body.utf8)) as! NSDictionary == sent as NSDictionary)
            #expect(Reducer.reduce(s, press).state.outbox.count == 1)
            if job.okay?.kind == "first" {
                for example in try Corpus.cases(okay, "field_cases") {
                    let fields = example["fields"] as! Object
                    let match = job.okay?.choices.first { $0.id == fields["answer"] as? String }
                    let accepts = match?.accepts(length: fields["length"] as? Int, unit: fields["unit"] as? String) ?? (fields["answer"] as? String == "yes")
                    #expect(accepts == (example["mac_outcome"] as! Object)["accepted"] as? Bool)
                }
            }
        }
        var s = try paired()
        let job: MacJob = try decode((steps[3]["mac_outcome"] as! Object)["job"]!)
        s = Reducer.reduce(s, .chat(.open(job.thread_id))).state
        s = Reducer.reduce(s, .chat(.job(job))).state
        s.draft = "Words"
        s = Reducer.reduce(s, .sendDraft(clientID: "words", at: 1)).state
        let stop = Corpus.body((vectors["stop"] as! Object)["request"] as! Object)!
        let fields = try JSONSerialization.jsonObject(with: stop) as! Object
        let client = fields["client_id"] as! String
        s = Reducer.reduce(s, .chat(.stop(job: job.id, client: client, at: 2))).state
        #expect(try JSONSerialization.jsonObject(with: Data(s.outbox[0].body!.utf8)) as! NSDictionary == fields as NSDictionary)
        #expect(s.book?.stopping == job.id)
        s = Reducer.reduce(s, .chat(.receipt(client: client, result: JobReceipt(status: 200, stopped: false), at: 3))).state
        #expect(s.book?.stopping == job.id)
        var next = job
        next.id = "later"
        s = Reducer.reduce(s, .chat(.job(next))).state
        #expect(s.book?.stopping == nil)
        #expect(Reducer.reduce(s, .chat(.stop(job: job.id, client: "stale", at: 4))).state.outbox == s.outbox)
    }
}

extension PhoneChatsTests {
    @Test func failedStartClearsThePermissionAndTheJobLine() throws {
        let waiting = try Fixture.named("chats-job").state
        let card = try #require(waiting.currentJob?.okay)
        let frame: JobFrame = try decode(["thread_id": "lease", "job": NSNull()])
        let cleared = Reducer.reduce(waiting, .chat(.job(frame.job))).state
        #expect(cleared.currentJob == nil)
        #expect(cleared.book?.stopping == nil)
        let late = Action.chat(.okay(id: card.id, answer: "once", length: nil, unit: nil, client: "tap", at: 1))
        #expect(Reducer.reduce(cleared, late).state.outbox.isEmpty)
    }

    @Test func lateFramesAndApprovalBelongToTheVisibleChat() throws {
        var state = try Fixture.named("chats-job").state
        let card = try #require(state.currentJob?.okay)
        let previous = state.messages
        state = Reducer.reduce(state, .chat(.open("insurer"))).state
        let visible = state.messages
        state = Reducer.reduce(state, .inThread("lease", .messagesArrived(previous))).state
        #expect(state.messages == visible)
        #expect(state.currentJob == nil)
        let action = Action.chat(.okay(id: card.id, answer: "once", length: nil, unit: nil, client: "tap", at: 1))
        #expect(Reducer.reduce(state, action).state.outbox.isEmpty)
        state = Reducer.reduce(state, .chat(.open("lease"))).state
        var next = try #require(state.currentJob)
        next.okay?.id = "updated"
        state = Reducer.reduce(state, .chat(.job(next))).state
        #expect(Reducer.reduce(state, action).state.outbox.isEmpty)
    }

    @Test func picturesSurviveOfflineLaunchAndLegacyMacHasNoNewChat() async throws {
        var state = try Fixture.named("chats-picture").state
        #expect(state.requestedPreviews.contains("warehouse"))
        let bytes = Data([7, 8, 9])
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let runner = EffectRunner(storage: FileStorage(directory: directory))
        try await runner.run([.persist], state: state)
        let got = Reducer.reduce(state, .chat(.preview(id: "warehouse", thread: "lease", data: bytes)))
        #expect(got.effects.contains(.persist))
        try await runner.run(got.effects, state: got.state)
        state = try #require(await runner.load())
        #expect(state.previews["warehouse"] == bytes)
        let threads: ChatFrame = try decode(["chats": [["id": "lease", "title": "Lease"]]])
        state = Reducer.reduce(state, .chat(.snapshot(["text"], threads, "lease", nil))).state
        #expect(state.currentChat?.companyName == "No company")
        #expect(state.book?.canCreate == false)
        #expect(Reducer.reduce(state, .chat(.new(id: "ignored", company: nil))).state.chatID == "lease")
    }

    @Test func emptyUnsentChatIsNotAConversationOnTheMac() throws {
        var state = try paired()
        state = Reducer.reduce(state, .chat(.new(id: "draft", company: nil))).state
        state = Reducer.reduce(state, .chat(.list)).state
        #expect(state.book?.list().contains { $0.id == "draft" } == false)
        #expect(state.outbox.isEmpty)
    }
}

extension PhoneChatsTests {
    @Test func firstVoiceAndFileUseTheCompanyInTheSharedExamples() throws {
        let cases = try Corpus.cases(vectors["new_chat"] as! Object, "requests")
        let target = (cases[3]["request"] as! Object)["target"] as! String
        let files = try JSONSerialization.jsonObject(with: Corpus.body(cases[4]["request"] as! Object)!) as! Object
        var initial = try paired()
        initial = Reducer.reduce(initial, .chat(.new(id: "pending", company: "lumen"))).state
        let note = "01JCHATS0000000000000000N4"
        var voice = initial
        voice.keptRecordings = [KeptRecording(id: note, durationMs: 2000, levels: [], reason: .interrupted, recordedAt: 1)]
        voice = Reducer.reduce(voice, .sendKept(id: note, at: 1798557120000)).state
        #expect(voice.outbox.first?.target == target)

        var file = initial
        file.pendingAttachments = [OutboxFile(id: "f1", name: "Lease.pdf", mediaType: "application/pdf",
                                              byteCount: 187, sha256: String(repeating: "ab", count: 32), path: "f1")]
        file.draft = "The signed lease"
        file = Reducer.reduce(file, .sendDraft(clientID: files["client_id"] as! String, at: 1798557120000)).state
        let body = try #require(file.outbox.first?.body)
        #expect(try JSONSerialization.jsonObject(with: Data(body.utf8)) as! NSDictionary == files as NSDictionary)
    }
}

extension PhoneChatsTests {
    @Test func interruptedSendInAnotherChatWaitsOnLaunch() throws {
        var s = try paired()
        s = Reducer.reduce(s, .chat(.open("thr_lease"))).state
        s = Reducer.reduce(s, .connected(at: 1)).state
        s = Reducer.reduce(s, .compose(text: "The rent")).state
        s = Reducer.reduce(s, .sendDraft(clientID: "rent", at: 2)).state
        try #require(s.messages.last?.delivery == .sending)
        s = Reducer.reduce(s, .chat(.open("thr_catalog"))).state
        s = try AppState(restoring: s.persisted)
        #expect(s.outbox.first?.state == .waiting)
        #expect(s.waitingChatIDs == ["thr_lease"])
        s = Reducer.reduce(s, .chat(.open("thr_lease"))).state
        #expect(s.messages.last?.delivery == .waiting)
    }
}

extension PhoneChatsTests {
    @Test func companyMatchesOnceAndChatSearchIncludesTheArchive() throws {
        let s = try Fixture.named("chats-list").state
        let book = try #require(s.book)
        #expect(book.list(search: "de").map(\.id) == ["delivery"])
        #expect(book.list(search: "lease").map(\.id) == ["lease", "archive"])
        #expect(book.list().allSatisfy { $0.id != "archive" })
    }
}

extension PhoneChatsTests {
    @Test func newDraftDoesNotLoseThePreviousChatsReplyOrDuplicateItsEcho() throws {
        var s = try paired()
        func act(_ a: Action) { s = Reducer.reduce(s, a).state }
        act(.chat(.open("thr_lease")))
        act(.compose(text: "Hello"))
        act(.sendDraft(clientID: "q1", at: 10))
        act(.inThread("thr_lease", .replyDelta(text: "The rent is")))
        act(.chat(.new(id: "local", company: "north")))
        act(.compose(text: "Keep this draft"))
        act(.deliveryAccepted(clientID: "q1", at: 11))
        let echo = Message(id: "turn:user", author: .me, text: "Hello", sentAt: 11, cursor: 5)
        let reply = Message(id: "turn:rich", author: .rich, text: "The rent is $4,200.", sentAt: 12, cursor: 6)
        act(.inThread("thr_lease", .messagesArrived([echo])))
        act(.inThread("thr_lease", .replyFinished(reply)))
        #expect(s.messages.isEmpty && s.reply == nil)
        #expect(s.draft == "Keep this draft")
        act(.chat(.list))
        act(.chat(.open("thr_lease")))
        #expect(s.messages.map(\.id) == [echo.id, reply.id])
        #expect(s.messages.first?.clientID == "q1")
    }
}

extension PhoneChatsTests {
    @Test func shareStartsTheOpenChatAndWaitsForItsCompany() throws {
        for company in ["north", nil] {
            var s = try paired()
            func act(_ a: Action) { s = Reducer.reduce(s, a).state }
            act(.chat(.new(id: "local", company: company)))
            act(.takeShare(AttachmentTests.intake(), at: 2_000))
            #expect(s.outbox.map(\.localChat) == ["local", "local"])
            #expect(s.outbox.allSatisfy { $0.thread == nil })
            if company == nil {
                #expect(s.needsCompany)
                #expect(s.outbox.allSatisfy { !$0.readyForThread })
                #expect(s.outbox.allSatisfy { $0.state == .waiting })
                s = try AppState(restoring: s.persisted)
                act(.connected(at: 2_001))
                act(.chat(.choose("north")))
            }
            let first = try #require(s.outbox.first)
            #expect(first.creatingCompany == "north")
            #expect(first.state == .sending)
            #expect(first.body?.contains("\"company_id\":\"north\"") == true)
            #expect(s.outbox.last?.readyForThread == false)
            act(.chat(.created(client: "c1", thread: "new", hash: nil, at: 3_000)))
            #expect(s.outbox.last?.thread == "new")
            act(.chat(.open("thr_lease")))
            #expect(s.messages.isEmpty)
        }
    }

    @Test func shareFollowsTheFirstMessageInANewChat() throws {
        var s = try paired()
        func act(_ a: Action) { s = Reducer.reduce(s, a).state }
        act(.chat(.new(id: "local", company: "north")))
        act(.compose(text: "Read this"))
        act(.sendDraft(clientID: "first", at: 1))
        act(.takeShare(AttachmentTests.intake(), at: 2_000))
        #expect(s.outbox.dropFirst().allSatisfy { !$0.readyForThread && $0.thread == nil })
        act(.chat(.created(client: "first", thread: "new", hash: nil, at: 3_000)))
        #expect(s.outbox.map(\.thread) == ["new", "new"])
    }
}

extension PhoneChatsTests {
    @Test func shareSavedBeforeTheMacNamedTheChatFollowsItsRealID() throws {
        var s = try paired()
        func act(_ a: Action) { s = Reducer.reduce(s, a).state }
        act(.chat(.new(id: "local", company: "north")))
        act(.compose(text: "Read this"))
        act(.sendDraft(clientID: "first", at: 1))
        var waiting = AttachmentTests.intake()
        waiting.chatID = "local"
        act(.chat(.created(client: "first", thread: "new", hash: nil, at: 3_000)))
        act(.chat(.open("thr_lease")))
        s = try AppState(restoring: s.persisted)
        act(.takeShare(waiting, at: 3_001))
        #expect(s.messages.isEmpty)
        #expect(s.outbox.map(\.thread) == ["new", "new"])
        #expect(s.shareIDs(in: "local").isSuperset(of: ["c1", "c2"]))
    }

    @Test func previouslyAddressedShareIsShownOnlyInItsDestination() throws {
        var s = try paired()
        s = Reducer.reduce(s, .chat(.new(id: "local", company: "north"))).state
        var share = AttachmentTests.intake(accepted: true)
        share.chatID = "thr_lease"
        s = Reducer.reduce(s, .takeShare(share, at: 2_000)).state
        #expect(s.messages.isEmpty && s.outbox.isEmpty)
        #expect(s.shareIDs(in: "thr_lease") == ["c1", "c2"])
    }
}

extension PhoneChatsTests {
    private func cached() throws -> AppState {
        var s = try paired()
        let frame = (vectors["recent"] as! Object)["frame"] as! Object
        let page: RecentChat = try decode(frame["data"]!)
        s.book?.chats.removeAll { $0.id != page.thread_id && $0.id != "thr_lease" }
        return Reducer.reduce(s, .chat(.recent(page))).state
    }

    private func changed(_ s: AppState, minute: Int) throws -> ChatFrame {
        var entry = try #require(s.book?.entry("thr_catalog"))
        entry.last_at = "2026-12-31T12:\(minute):00.000Z"
        return ChatFrame(chats: [entry])
    }

    @Test func newerDirectoryInvalidatesPageOnDeltaAndHelloWithoutLosingTheOldWords() throws {
        let cached = try cached()
        #expect(!cached.needsRecent)
        let frame = try changed(cached, minute: 10)
        for update in [ChatAction.changes(frame), .snapshot(["chats"], frame, "thr_lease", nil)] {
            var s = Reducer.reduce(cached, .chat(update)).state
            #expect(s.needsRecent)
            s = try AppState(restoring: s.persisted)
            #expect(s.needsRecent)
            s = Reducer.reduce(s, .chat(.open("thr_catalog"))).state
            #expect(s.messages.last?.text == "I sent the order to Dana Whitlock.")
        }
    }
}

extension PhoneChatsTests {
    private actor PageMac: HTTPTransport {
        private(set) var requests = [String]()
        func send(_ request: HTTPRequest, origin: String) async throws -> HTTPResponse {
            if request.target != "/api/challenge" { requests.append(request.method + " " + request.target) }
            let page = #"{"messages":[{"id":"latest","cursor":17,"role":"rich","text":"Latest","thread_id":"thr_catalog","complete":true}],"more":false}"#
            return HTTPResponse(status: 200, headers: ["X-RichOS-Challenge": "Xqra0YQOgVJ9WLmQy9eYs1LSoxDt1Ggv"],
                                body: Data(page.utf8))
        }
    }

    @Test @MainActor func pageBurstRefreshesOnceAndOnlyInForeground() async throws {
        let s = try cached()
        let mac = PageMac()
        let identities = MemoryIdentityStore()
        _ = await identities.signer(for: try #require(s.mac?.origin))
        let network = NetworkEffects(transport: mac, stream: ScriptedStream([]), identities: identities)
        let runner = EffectRunner(storage: MemoryStorage(), handler: network)
        let store = AppStore(state: s, runner: runner)
        for minute in 10...12 { await store.apply(.chat(.changes(try changed(s, minute: minute)))).value }
        for _ in 0..<100 where store.state.needsRecent { try await Task.sleep(for: .milliseconds(15)) }
        await store.settle()
        let requests = await mac.requests
        #expect(requests.count == 1)
        #expect(requests.first?.hasPrefix("GET /api/events?thread_id=thr_catalog&before=9223372036854775807&limit=30&auth=") == true)
        let restored = try #require(try await runner.load())
        let offline = Reducer.reduce(restored, .chat(.open("thr_catalog"))).state
        #expect(offline.messages.last?.text == "Latest")

        await store.apply(.chat(.changes(try changed(s, minute: 13)))).value
        await store.apply(.backgrounded(at: 14)).value
        try await Task.sleep(for: .milliseconds(350))
        #expect(await mac.requests.count == 1)
        #expect(store.state.needsRecent)
    }

    @Test func anIncompletePageDoesNotReplaceTheLastGoodOne() throws {
        var s = try cached()
        s = Reducer.reduce(s, .chat(.changes(try changed(s, minute: 11)))).state
        let row = StreamRow(id: "unfinished", threadID: "thr_catalog", cursor: 14, role: "rich", text: "New", complete: false)
        s = Reducer.reduce(s, .chat(.recent(RecentChat(thread_id: "thr_catalog", messages: [row], more: false)))).state
        #expect(s.needsRecent)
        #expect(s.book?.windows["thr_catalog"]?.messages.last?.id == "t9:text:0")
    }
}

extension PhoneChatsTests {
    @Test @MainActor func failedPageStaysDueUntilHelloAndOnlyNewestTwentyAreFetched() async throws {
        let s = try cached()
        let frame = try changed(s, minute: 22)
        let runner = EffectRunner(storage: MemoryStorage())
        let store = AppStore(state: s, runner: runner)
        await store.apply(.chat(.changes(frame))).value
        try await Task.sleep(for: .milliseconds(850))
        #expect(store.state.needsRecent)
        #expect(await runner.skipped.filter { $0 == .loadRecent("thr_catalog") }.count == 1)
        let hello = Reducer.reduce(store.state, .chat(.snapshot(["chats"], frame, "thr_lease", nil)))
        #expect(hello.effects.contains(.loadRecent("thr_catalog")))
        let same = Reducer.reduce(store.state, .chat(.changes(frame)))
        #expect(!same.effects.contains(.loadRecent("thr_catalog")))

        var earlier = s
        for i in 1...20 {
            earlier.book?.chats.append(Chat(id: "id-\(i)", title: "Chat", last_at: "2027-01-01T00:00:00.000Z"))
        }
        let older = Reducer.reduce(earlier, .chat(.changes(frame)))
        #expect(!older.effects.contains(.loadRecent("thr_catalog")))
        #expect(older.state.book?.loaded.contains("thr_catalog") == false)
    }
}

extension PhoneChatsTests {
    @Test func discardRefusedFirstRestoresCompanyChoiceAndLetsTheNextMessageStart() throws {
        for queued in [false, true] {
            var s = try paired()
            func act(_ action: Action) { s = Reducer.reduce(s, action).state }
            act(.chat(.new(id: "local", company: "north")))
            act(.compose(text: "One"))
            act(.sendDraft(clientID: "first", at: 1))
            if queued {
                act(.compose(text: "Two"))
                act(.sendDraft(clientID: "second", at: 2))
            }
            act(.deliveryFailed(clientID: "first", failure: .refused(reason: "Refused"), at: 3))
            act(.discardMessage(id: "first"))
            if !queued {
                #expect(s.creating)
                let other = try #require(s.book?.companies.first { $0.id != "north" })
                act(.chat(.choose(other.id)))
                #expect(s.currentChat?.company_id == other.id)
                act(.compose(text: "Two"))
                act(.sendDraft(clientID: "second", at: 4))
            }
            let next = try #require(s.outbox.first)
            #expect(next.clientID == "second" && next.state == .sending)
            #expect(next.creatingCompany == s.currentChat?.company_id)
        }
    }
}

extension PhoneChatsTests {
    @Test func removedCompanyLeavesTheFollowingMessageWaitingForAChoice() throws {
        var s = try paired()
        func act(_ action: Action) { s = Reducer.reduce(s, action).state }
        act(.chat(.new(id: "local", company: "north")))
        for word in ["One", "Two"] {
            act(.compose(text: word))
            act(.sendDraft(clientID: word, at: 1))
        }
        s.book?.companies.removeAll { $0.id == "north" }
        act(.deliveryFailed(clientID: "One", failure: .refused(reason: "This company is not on your Mac."), at: 2))
        act(.discardMessage(id: "One"))
        #expect(s.needsCompany)
        #expect(s.outbox.first?.readyForThread == false)
        let chosen = try #require(s.book?.companies.first)
        act(.chat(.choose(chosen.id)))
        #expect(s.outbox.first?.creatingCompany == chosen.id)
        #expect(s.outbox.first?.state == .sending)
    }
}

extension PhoneChatsTests {
    private func page(_ id: String, through end: Int) -> RecentChat {
        let rows = (max(1, end - 29)...end).map { n in
            StreamRow(id: "\(id)-\(n)", threadID: id, cursor: n, role: "rich", text: "m\(n)", complete: true)
        }
        return RecentChat(thread_id: id, messages: rows, more: end > 30)
    }

    @Test @MainActor func helloAfterRelaunchUpdatesOnlyTheChatThatChangedWhileAway() async throws {
        var s = try cached()
        for n in 1...18 {
            let id = "other-\(n)"
            s.book?.chats.append(Chat(id: id, title: "Chat", last_at: "2026-12-20T10:00:00.000Z"))
            s = Reducer.reduce(s, .chat(.recent(page(id, through: 2)))).state
        }
        #expect(s.book?.loaded.count == 20)
        let storage = MemoryStorage()
        try await EffectRunner(storage: storage).run([.persist], state: s)
        let mac = PageMac()
        let identities = MemoryIdentityStore()
        _ = await identities.signer(for: try #require(s.mac?.origin))
        let network = NetworkEffects(transport: mac, stream: ScriptedStream([]), identities: identities)
        let runner = EffectRunner(storage: storage, handler: network)
        let restored = try #require(try await runner.load())
        let store = AppStore(state: restored, runner: runner)
        #expect(!restored.needsRecent)
        await store.apply(.connected(at: 1)).value
        var frame = ChatFrame(chats: try #require(s.book?.chats))
        let noChange = ChatAction.snapshot(["chats"], frame, "thr_lease", nil)
        #expect(!Reducer.reduce(store.state, .chat(noChange)).effects.contains(.loadRecent("thr_catalog")))
        let index = try #require(frame.chats.firstIndex { $0.id == "thr_catalog" })
        frame.chats[index].last_at = "2026-12-31T12:20:00.000Z"
        await store.apply(.chat(.snapshot(["chats"], frame, "thr_lease", nil))).value
        for _ in 0..<100 where store.state.needsRecent { try await Task.sleep(for: .milliseconds(15)) }
        let opened = Reducer.reduce(store.state, .chat(.open("thr_catalog"))).state
        #expect(opened.messages.last?.text == "Latest")
        #expect(await mac.requests.count == 1)
    }

    @Test func thirtyRecentRowsAfterFiftyNewOnesLeaveNoSilentGap() throws {
        for scrolled in [false, true] {
            var s = try paired()
            let id = "thr_catalog"
            func act(_ a: Action) { s = Reducer.reduce(s, a).state }
            act(.chat(.recent(page(id, through: 30))))
            act(.chat(.open(id)))
            act(.compose(text: "Still writing"))
            if scrolled { act(.rememberReading(.init(messageID: "thr_catalog-4", offset: 9))) }
            act(.chat(.open("thr_lease")))
            act(.chat(.recent(page(id, through: 80))))
            act(.chat(.open(id)))
            #expect(s.messages.compactMap(\.cursor) == Array(51...80))
            #expect(!s.history.reachedBeginning)
            #expect(s.readingAnchor == nil)
            #expect(s.draft == "Still writing")
        }
    }

    @Test func oneLiveRowCannotMakeAnUncachedChatCountAsLoaded() throws {
        var s = try paired()
        let id = "thr_catalog"
        let row = try #require(page(id, through: 40).messages.last)
        var model = ThreadModel(selectedThread: "thr_lease")
        model.merge(row)
        #expect(model.view.isEmpty)
        s = Reducer.reduce(s, .inThread(id, .messagesArrived([row.message]))).state
        #expect(s.book?.loaded.contains(id) == false)
        s = Reducer.reduce(s, .chat(.open(id))).state
        #expect(s.missingChat && s.messages.isEmpty)
    }
}

extension PhoneChatsTests {
    @Test func anOverlappingPageKeepsTheReadingPositionAndAWaitingMessage() throws {
        var s = try paired()
        let id = "thr_catalog"
        func act(_ a: Action) { s = Reducer.reduce(s, a).state }
        act(.chat(.recent(page(id, through: 30))))
        act(.chat(.open(id)))
        act(.networkChanged(online: false, at: 1))
        act(.compose(text: "Waiting"))
        act(.sendDraft(clientID: "local-message", at: 2))
        act(.rememberReading(.init(messageID: "thr_catalog-4", offset: 9)))
        act(.chat(.open("thr_lease")))
        act(.chat(.recent(page(id, through: 35))))
        act(.chat(.open(id)))
        #expect(s.readingAnchor?.messageID == "thr_catalog-4")
        #expect(s.messages.compactMap(\.cursor) == Array(1...35))
        act(.chat(.open("thr_lease")))
        act(.chat(.recent(page(id, through: 80))))
        act(.chat(.open(id)))
        #expect(s.messages.compactMap(\.cursor) == Array(51...80))
        #expect(s.messages.last?.id == "local-message" && s.outbox.last?.clientID == "local-message")
    }
}

extension PhoneChatsTests {
    @Test func unfinishedReplyWithUnchangedStartTimeStaysDueUntilComplete() throws {
        var s = try cached()
        let id = "thr_catalog"
        var frame = try changed(s, minute: 33)
        frame.chats[0].state = "working"
        let started = Reducer.reduce(s, .chat(.changes(frame)))
        #expect(started.effects.contains(.loadRecent(id)))
        var reply = StreamRow(id: "final", threadID: id, cursor: 13, role: "rich", text: "The own",
                              createdAt: frame.chats[0].last_at, complete: false)
        func page() -> Action { .chat(.recent(RecentChat(thread_id: id, messages: [reply], more: true))) }
        // A recent page can also arrive directly from hello for an already cached chat.
        #expect(Reducer.reduce(s, page()).state.needsRecent)
        s = Reducer.reduce(started.state, page()).state
        #expect(s.needsRecent)
        #expect(s.book?.windows[id]?.messages.last?.text != "The own")
        frame.chats[0].state = "new"
        let finished = Reducer.reduce(s, .chat(.changes(frame)))
        #expect(finished.effects.contains(.loadRecent(id)), "completion must refresh B before opening it")
        let opened = Reducer.reduce(s, .chat(.open(id)))
        #expect(opened.effects.contains(.connect))
        let restored = try AppState(restoring: s.persisted)
        #expect(restored.needsRecent)
        let online = Reducer.reduce(restored, .connected(at: 1)).state
        let hello = Reducer.reduce(online, .chat(.snapshot(["chats"], frame, "thr_lease", nil)))
        #expect(hello.effects.contains(.loadRecent(id)))
        reply.complete = true
        reply.text = "The owner signed today and the keys are ready"
        for before in [finished.state, hello.state] {
            let after = Reducer.reduce(before, page()).state
            let read = Reducer.reduce(after, .chat(.open(id))).state
            #expect(read.messages.last?.text == reply.text)
            #expect(after.book?.loaded.contains(id) == true)
            frame.chats[0].state = nil
            #expect(!Reducer.reduce(after, .chat(.changes(frame))).effects.contains(.loadRecent(id)))
        }
    }
}

extension PhoneChatsTests {
    @Test func leavingAnOpenChatDuringItsReplyKeepsTheSavedPageDue() throws {
        var s = try cached()
        let id = "thr_catalog"
        var frame = try changed(s, minute: 34)
        frame.chats[0].state = "working"
        frame.chats.append(try #require(s.book?.entry("thr_lease")))
        func act(_ action: Action) { s = Reducer.reduce(s, action).state }
        act(.chat(.open(id)))
        act(.connected(at: 1))
        act(.chat(.snapshot(["chats"], frame, id, nil)))
        act(.inThread(id, .replyDelta(text: "The own")))
        act(.chat(.open("thr_lease")))
        #expect(s.needsRecent)
        frame.chats[0].state = "new"
        act(.connected(at: 2))
        let hello = Reducer.reduce(s, .chat(.snapshot(["chats"], frame, "thr_lease", nil)))
        #expect(hello.effects.contains(.loadRecent(id)))
    }
}

extension PhoneChatsTests {
    @Test func reopeningAnotherChatDuringAReplyKeepsTheAnswerDue() throws {
        let id = "thr_catalog"
        var s = try cached()
        var frame = try changed(s, minute: 36)
        frame.chats[0].state = "working"
        frame.chats.append(try #require(s.book?.entry("thr_lease")))
        func act(_ action: Action) { s = Reducer.reduce(s, action).state }
        act(.chat(.open(id)))
        act(.connected(at: 1))
        act(.chat(.snapshot(["chats"], frame, id, nil, complete: false)))
        #expect(s.book?.loaded.contains(id) == false)
        act(.inThread(id, .replyDelta(text: "The own")))
        act(.backgrounded(at: 2))
        s = try AppState(restoring: s.persisted)
        act(.foregrounded(at: 3))
        act(.chat(.open("thr_lease")))
        act(.connected(at: 4))
        let hello = Reducer.reduce(s, .chat(.snapshot(["chats"], frame, "thr_lease", nil)))
        #expect(hello.effects.contains(.loadRecent(id)))
        s = hello.state
        var partial = page(id, through: 6)
        partial.messages[4].complete = false
        act(.chat(.recent(partial)))
        #expect(s.book?.windows[id]?.messages.map(\.text) == ["m1", "m2", "m3", "m4", "m6"])
        #expect(s.book?.loaded.contains(id) == false)
        frame.chats[0].state = "new"
        let finished = Reducer.reduce(s, .chat(.changes(frame)))
        #expect(finished.effects.contains(.loadRecent(id)))
    }

    @Test func aPartialReplyMakesAHeldPageDueEvenWhenAQuestionHidesWorking() throws {
        var s = try cached()
        let id = "thr_lease"
        #expect(s.book?.loaded.contains(id) == true)
        s = Reducer.reduce(s, .inThread(id, .replyDelta(text: "The own"))).state
        s = Reducer.reduce(s, .backgrounded(at: 1)).state
        #expect(s.book?.loaded.contains(id) == false)
    }
}

extension PhoneChatsTests {
    private actor DroppingMac: HTTPTransport {
        private(set) var reads: [ContinuousClock.Instant] = []
        let failures: Int

        init(failures: Int) { self.failures = failures }

        func send(_ request: HTTPRequest, origin: String) async throws -> HTTPResponse {
            let headers = ["X-RichOS-Challenge": "Xqra0YQOgVJ9WLmQy9eYs1LSoxDt1Ggv"]
            if request.target == "/api/challenge" { return HTTPResponse(status: 200, headers: headers) }
            reads.append(.now)
            if reads.count <= failures { throw URLError(.timedOut) }
            let page = #"{"messages":[{"id":"latest","cursor":17,"role":"rich","text":"Latest","thread_id":"thr_catalog","complete":true}],"more":false}"#
            return HTTPResponse(status: 200, headers: headers, body: Data(page.utf8))
        }
    }

    @Test @MainActor func aDroppedPageGetsOnlyOneDelayedRetryWhileConnected() async throws {
        let s = try cached()
        let frame = try changed(s, minute: 39)
        var stores: [(DroppingMac, AppStore)] = []
        for failures in [1, 2, 3, 4] {
            let mac = DroppingMac(failures: failures)
            let identities = MemoryIdentityStore()
            _ = await identities.signer(for: try #require(s.mac?.origin))
            let network = NetworkEffects(transport: mac, stream: ScriptedStream([]), identities: identities)
            let store = AppStore(state: s, runner: EffectRunner(storage: MemoryStorage(), handler: network))
            stores.append((mac, store))
            await store.apply(.chat(.changes(frame))).value
        }
        for (mac, _) in stores {
            for _ in 0..<100 where await mac.reads.isEmpty { try await Task.sleep(for: .milliseconds(10)) }
        }
        await stores[2].1.apply(.backgrounded(at: 1)).value
        await stores[3].1.apply(.connectionLost(at: 1)).value
        try await Task.sleep(for: .milliseconds(2400))
        for (index, pair) in stores.enumerated() {
            let reads = await pair.0.reads
            #expect(reads.count == (index < 2 ? 2 : 1))
            if reads.count == 2 {
                #expect(reads[0].duration(to: reads[1]) >= .milliseconds(ConversationReducer.firstRetryMs))
            }
            #expect(pair.1.state.needsRecent == (index != 0))
        }
        #expect(stores[0].1.state.book?.windows["thr_catalog"]?.messages.last?.text == "Latest")
    }
}

extension PhoneChatsTests {
    @Test func returningFromALocalDraftShowsTheSameLiveReply() throws {
        var s = try paired()
        func act(_ action: Action) { s = Reducer.reduce(s, action).state }
        act(.chat(.open("thr_lease")))
        act(.inThread("thr_lease", .replyDelta(text: "The rent")))
        act(.chat(.new(id: "local", company: nil)))
        act(.compose(text: "Still writing"))
        act(.inThread("thr_lease", .replyDelta(text: "The rent is")))
        #expect(s.reply == nil)
        act(.chat(.open("thr_lease")))
        #expect(s.reply == .streaming(text: "The rent is"))
        act(.chat(.open("thr_catalog")))
        #expect(s.reply == nil)
    }
}

extension PhoneChatsTests {
    @Test func finishedPagesStayAvailableWhileAJobIsRunning() throws {
        var s = try cached()
        let id = "thr_catalog"
        var frame = try changed(s, minute: 40)
        frame.chats[0].state = "working"
        frame.chats.append(try #require(s.book?.entry("thr_lease")))
        s = Reducer.reduce(s, .chat(.changes(frame))).state
        s = Reducer.reduce(s, .chat(.recent(page(id, through: 5)))).state
        #expect(!s.needsRecent)
        let hello = Reducer.reduce(s, .chat(.snapshot(["chats"], frame, "thr_lease", nil)))
        #expect(!hello.state.needsRecent)
        #expect(!hello.effects.contains(.loadRecent(id)))
        s = try AppState(restoring: hello.state.persisted)
        s = Reducer.reduce(s, .chat(.open(id))).state
        #expect(s.messages.map(\.text) == ["m1", "m2", "m3", "m4", "m5"])
    }
}

extension PhoneChatsTests {
    @Test func aResumedStreamRecoversADuePageWithoutAnotherDirectoryChange() throws {
        let s = try cached()
        let changed = Reducer.reduce(s, .chat(.changes(try changed(s, minute: 42))))
        let lost = Reducer.reduce(changed.state, .connectionLost(at: 2))
        let resumed = Reducer.reduce(lost.state, .connected(at: 3))
        #expect(resumed.effects.contains(.loadRecent("thr_catalog")))
        #expect(!resumed.effects.contains(.loadRecent("thr_lease")))
        let current = Reducer.reduce(s, .connected(at: 3))
        #expect(!current.effects.contains(.loadRecent("thr_catalog")))
    }
}

extension PhoneChatsTests {
    @Test @MainActor func jobEndingWakesTheWaitingPageReader() async throws {
        let s = try cached()
        let mac = PageMac()
        let identities = MemoryIdentityStore()
        _ = await identities.signer(for: try #require(s.mac?.origin))
        let network = NetworkEffects(transport: mac, stream: ScriptedStream([]), identities: identities)
        let store = AppStore(state: s, runner: EffectRunner(storage: MemoryStorage(), handler: network))
        var frame = try changed(s, minute: 43)
        frame.chats[0].state = "working"
        await store.apply(.chat(.changes(frame))).value
        for _ in 0..<100 where store.state.needsRecent { try await Task.sleep(for: .milliseconds(15)) }
        #expect(await mac.requests.count == 1)
        frame.chats[0].last_at = "2026-12-31T12:44:00.000Z"
        frame.chats[0].state = "needs_you"
        await store.apply(.chat(.changes(frame))).value
        try await Task.sleep(for: .milliseconds(350))
        #expect(await mac.requests.count == 1)
        frame.chats[0].state = "new"
        await store.apply(.chat(.changes(frame))).value
        for _ in 0..<100 where store.state.needsRecent { try await Task.sleep(for: .milliseconds(15)) }
        #expect(await mac.requests.count == 2)
        #expect(!store.state.needsRecent)
    }
}

extension PhoneChatsTests {
    @Test func liveWordsAndRowsForAnotherChatInvalidateOnlyItsPage() async throws {
        let id = "thr_catalog"
        let s = try cached()
        for (event, data) in [
            ("message", #"{"thread_id":"thr_catalog","id":"m","cursor":33,"role":"rich","text":"Finished","complete":true}"#),
            ("delta", #"{"thread_id":"thr_catalog","message_id":"m","cursor":33,"text":"Writing"}"#)
        ] {
            let frame = "event: \(event)\ndata: \(data)\n\n"
            let stop = "event: hello\ndata: {\"protocol_version\":2,\"messages\":[]}\n\n"
            let stream = ScriptedStream([.init(response: HTTPResponse(status: 200), chunks: [Data((frame + stop).utf8)])])
            let api = APIClient(origin: "https://mac.example", deviceID: "device", challenge: "c",
                                signer: SoftwareSigner(key: Corpus.testKey), transport: ScriptedMac([]))
            let seen = Collected()
            let connection = LiveConnection(api: api, stream: stream, threadID: s.mac?.threadID,
                                            sink: { await seen.add($0) })
            await connection.start()
            await connection.finished()
            var after = s
            var reads = [Effect]()
            for action in await seen.actions {
                let step = Reducer.reduce(after, action)
                after = step.state
                reads += step.effects.filter { if case .loadRecent = $0 { return true }; return false }
            }
            #expect(reads == [.loadRecent(id)])
            #expect(after.needsRecent)
            #expect(after.messages == s.messages && after.reply == s.reply)
        }
    }
}

extension PhoneChatsTests {
    @Test func aCardArrivingDuringAReadKeepsThatChatDueAtTheSameTimestamp() throws {
        let id = "thr_catalog"
        var now = ContinuousClock.now
        var pages = RecentPages()
        var s = try cached()
        func activity() {
            s = Reducer.reduce(s, .chat(.activity(id))).state
            pages.request(id, in: s, at: now)
        }
        activity()
        let read = try #require(pages.next)
        now = read.deadline
        let started = pages.begin(read, in: s)
        #expect(started)
        let last = s.book?.entry(id)?.last_at
        let reply = Action.chat(.recent(page(id, through: 8)))
        // A new picture can arrive after the Mac assembled the text page.
        activity()
        for action in pages.receive([reply], for: read, lastAt: last, in: s, at: now) {
            s = Reducer.reduce(s, action).state
        }
        let next = try #require(pages.next)
        let restarted = pages.begin(next, in: s)
        #expect(restarted)
    }
}

extension PhoneChatsTests {
    @Test func sheetDestinationIsNeverAnotherCompanyOrAnArbitraryChat() throws {
        var s = try paired()
        let i = try #require(s.book?.chats.firstIndex { $0.id == "thr_lease" })
        s.book?.chats[i].company_id = nil
        s.book?.chats[i].company = nil
        let existing = try #require(s.shareDirectory)
        #expect(existing.destination.id == "thr_lease")
        #expect(existing.destination.companyName == "No company")
        #expect(existing.destination.canSend)
        s.book?.chats[i].archived = true
        let gone = try #require(s.shareDirectory)
        #expect(gone.destination.id == nil && !gone.destination.canSend)
        #expect(gone.companies.map(\.id) == ["north", "lumen", "den"])
        #expect(gone.newChat(in: "lumen").companyName == gone.companies[1].name)
        #expect(!gone.newChat(in: "absent").canSend)
        s.book?.chats.remove(at: i)
        s.book?.companies = [gone.companies[1]]
        #expect(s.shareDirectory?.destination.companyID == "lumen")
    }

    @Test func sheetCreatesItsOwnChatWithoutOpeningItAndKeepsTheSameBytes() throws {
        var s = try paired()
        s.draft = "Leave this here"
        var share = AttachmentTests.intake()
        share.chatID = "sheet"
        share.newCompanyID = "lumen"
        let first = share.messages[0]
        let expected = PairingWire.attachmentCommitBody(clientID: first.clientID, threadID: nil, text: first.text,
            files: first.files.map { ($0.id, $0.sha256) }, sentAtISO: ConversationReducer.isoMillis(share.createdAt), companyID: "lumen")
        share.messages[0].commitBody = String(decoding: expected, as: UTF8.self)
        s = Reducer.reduce(s, .takeShare(share, at: 2_000)).state
        #expect(s.chatID == "thr_lease" && s.draft == "Leave this here" && s.messages.isEmpty)
        #expect(s.outbox.first?.body == share.messages[0].commitBody)
        #expect(s.outbox.first?.creatingCompany == "lumen")
        #expect(s.outbox.last?.readyForThread == false)
        #expect(s.waitingChatIDs.contains("sheet"))
        s = try AppState(restoring: s.persisted)
        s = Reducer.reduce(s, .chat(.created(client: "c1", thread: "real", hash: nil, at: 3_000))).state
        #expect(s.outbox.map(\.thread) == ["real"])
        #expect(s.chatID == "thr_lease" && s.draft == "Leave this here")
    }

    @Test func sheetNamesTheDraftAndAttachesItsReceiptWithoutLosingUnsentWords() throws {
        for accepted in [false, true] {
            var s = try paired()
            s = Reducer.reduce(s, .chat(.new(id: "draft", company: nil))).state
            s.draft = "Keep writing"
            let destination = try #require(s.shareDirectory?.destination)
            #expect(destination.id == "draft" && !destination.canSend)
            var share = AttachmentTests.intake(accepted: accepted)
            share.chatID = "draft"
            share.newCompanyID = "lumen"
            if accepted { share.createdThreadID = "made" }
            s = Reducer.reduce(s, .takeShare(share, at: 2_000)).state
            #expect(s.draft == "Keep writing")
            #expect(s.chatID == (accepted ? "made" : "draft"))
            #expect(s.currentChat?.company_id == "lumen")
            #expect(s.outbox.count == (accepted ? 0 : 2))
            #expect(s.messages.map(\.id) == ["c1", "c2"])
        }
    }

    @Test func sheetPartialReceiptQueuesOnlyTheRemainingFile() throws {
        var s = try paired()
        var share = AttachmentTests.intake()
        share.chatID = "sheet"
        share.newCompanyID = "lumen"
        share.createdThreadID = "made"
        share.messages[0].accepted = true
        s = Reducer.reduce(s, .takeShare(share, at: 2_000)).state
        s = Reducer.reduce(s, .takeShare(share, at: 2_001)).state
        #expect(s.chatID == "thr_lease")
        #expect(s.outbox.map(\.clientID) == ["c2"])
        #expect(s.outbox.first?.thread == "made")
        #expect(s.book?.windows["made"]?.messages.map(\.id) == ["c1", "c2"])
    }
}

extension PhoneChatsTests {
    @Test func sheetUsesTheFirstSharesAddressBeforeTheAppOpens() throws {
        var s = try paired()
        s = Reducer.reduce(s, .chat(.new(id: "draft", company: nil))).state
        s.draft = "Keep writing"
        var saved = try #require(s.shareDirectory)
        saved.includeShare(id: "draft", company: "lumen", created: nil, waiting: true, at: 1_000)
        #expect(saved.destination.companyID == "lumen")
        #expect(!saved.destination.startsChat)
        #expect(saved.waiting.contains("draft"))
        var sent = try #require(s.shareDirectory)
        sent.includeShare(id: "draft", company: "lumen", created: "mac", waiting: false, at: 1_000)
        #expect(sent.destination.id == "mac" && !sent.destination.local)
        #expect(sent.waiting.isEmpty)
        sent.includeShare(id: "other", company: "north", created: nil, waiting: true, at: 2_000)
        #expect(sent.destination.id == "mac")
        #expect(sent.list(company: "north", search: nil).contains { $0.id == "other" })
        #expect(s.shareDirectory?.destination.companyID == nil)
    }
}

extension PhoneChatsTests {
    @Test func sheetCheckIgnoresUnrelatedChangesAndRejectsAnAddressThatMoved() throws {
        var s = try paired()
        let named = try #require(s.shareDirectory?.destination)
        s.book?.chats[0].state = "working"
        #expect(s.shareDirectory?.stillAddresses(named) == true)
        s.book?.chats.removeAll { $0.id == named.id }
        #expect(s.shareDirectory?.stillAddresses(named) == false)
        s = Reducer.reduce(s, .chat(.new(id: "draft", company: nil))).state
        s.draft = "Keep writing"
        let chosen = try #require(s.shareDirectory?.newChat(in: "lumen", draft: "draft"))
        #expect(s.shareDirectory?.stillAddresses(chosen) == true)
        s = Reducer.reduce(s, .chat(.choose("north"))).state
        #expect(s.shareDirectory?.stillAddresses(chosen) == false)
    }

    @Test func sheetCompanyChoiceUnblocksAnEarlierShareWaitingInThisDraft() throws {
        var s = try paired()
        s = Reducer.reduce(s, .chat(.new(id: "draft", company: nil))).state
        var first = AttachmentTests.intake()
        first.chatID = "draft"
        s = Reducer.reduce(s, .takeShare(first, at: 2_000)).state
        #expect(s.outbox.first?.readyForThread == false)
        var next = first
        next.newCompanyID = "lumen"
        next.messages = [SharedIntake.Item(clientID: "another", commitBody: "{}", text: nil, files: first.messages[0].files)]
        s = Reducer.reduce(s, .takeShare(next, at: 3_000)).state
        #expect(s.outbox.map(\.clientID) == ["c1", "c2", "another"])
        #expect(s.outbox.map(\.creatingCompany) == ["lumen", nil, nil])
        #expect(s.outbox.first?.body?.contains("lumen") == true)
        #expect(s.currentChat?.company_id == "lumen")
    }
}

extension PhoneChatsTests {
    @Test func sheetSkipsAnEmptyNewChatButKeepsWorkAndNeverGuessesAnotherChat() throws {
        var s = try paired()
        s = Reducer.reduce(s, .chat(.new(id: "empty", company: "lumen"))).state
        #expect(s.shareDirectory?.destination.id == "thr_lease")
        #expect(s.shareDirectory?.list(company: nil, search: nil).contains { $0.id == "empty" } == false)
        var again = Reducer.reduce(s, .chat(.list)).state
        again = Reducer.reduce(again, .chat(.new(id: "again", company: nil))).state
        #expect(again.shareDirectory?.destination.id == "thr_lease")
        s.draft = "Keep writing"
        #expect(s.shareDirectory?.destination.id == "empty")
        s = Reducer.reduce(s, .sendDraft(clientID: "first", at: 1000)).state
        #expect(s.shareDirectory?.destination.id == "empty")
        s = Reducer.reduce(s, .chat(.new(id: "next", company: nil))).state
        #expect(s.shareDirectory?.destination.id == "empty")
        s = try paired()
        s = Reducer.reduce(s, .chat(.new(id: "empty", company: nil))).state
        s.book?.chats.removeAll { $0.id == "thr_lease" }
        let fallback = try #require(s.shareDirectory?.destination)
        #expect(fallback.id == nil && fallback.title == "New chat")
        #expect(fallback.companyName == "Choose a company")
    }
}

extension PhoneChatsTests {
    @Test func savedShareKeepsTheRemovedCompanyAndShowsTheRefusal() throws {
        var s = try paired()
        s.book?.companies.removeAll { $0.id == "lumen" }
        var share = AttachmentTests.intake()
        share.messages.removeLast()
        share.chatID = "sheet"
        share.newCompanyID = "lumen"
        s = Reducer.reduce(s, .takeShare(share, at: 2_000)).state
        #expect(s.chatID == "thr_lease" && s.messages.isEmpty)
        #expect(s.shareIDs(in: "sheet").contains("c1"))
        #expect(s.outbox.first?.creatingCompany == "lumen")
        #expect(s.outbox.first?.localChat == "sheet")
        let reason = "This company is not on your Mac."
        s = Reducer.reduce(s, .deliveryFailed(clientID: "c1", failure: .refused(reason: reason), at: 3_000)).state
        s = try AppState(restoring: s.persisted)
        s = Reducer.reduce(s, .chat(.open("sheet"))).state
        #expect(s.chatID == "sheet" && s.currentChat?.company_id == "lumen")
        #expect(s.messages.first?.delivery == .needsAttention)
        #expect(s.messages.first?.attachments?.count == 1)
        #expect(s.outbox.first?.lastReason == reason)
    }
}

extension PhoneChatsTests {
    @Test func refreshOverLiveRowsKeepsTheReader() throws {
        for count in [40, 10] {
            var s = try paired()
            s = Reducer.reduce(s, .chat(.openPage(historyPage(1...100)))).state
            let live = historyPage(101...(100 + count)).messages.map {
                var m = $0.message
                m.cursor = 5000 + $0.cursor
                m.isPage = false
                return m
            }
            s = Reducer.reduce(s, .messagesArrived(live)).state
            let place = ReadingAnchor(messageID: "m35", offset: 4)
            s = Reducer.reduce(s, .rememberReading(place)).state
            s = Reducer.reduce(s, .chat(.open("thr_catalog"))).state
            let end = 102 + count
            let refresh = Action.chat(.recent(historyPage((end - 29)...end)))
            if count == 40 {
                var missing = s
                missing.book?.windows["thr_lease"]?.messages.removeAll { $0.id == "m103" }
                let page = Reducer.reduce(missing, refresh).state.book?.windows["thr_lease"]
                #expect(page?.messages.first?.pageCursor == 113 && page?.beginning == false)
            }
            s = Reducer.reduce(s, refresh).state
            let held = try #require(s.book?.windows["thr_lease"])
            #expect(held.anchor == place && !held.following && held.beginning)
            #expect(held.messages.compactMap(\.pageCursor) == Array(1...end))
            #expect(held.messages.map(\.id) == historyPage(1...end).messages.map(\.id))
        }
    }
}

extension PhoneChatsTests {
    @Test func macStandInRetiresAcrossReplayAndRestore() async throws {
        let id = "thr_lease"
        func row(_ key: String, _ cursor: Int) -> Message {
            var message = StreamRow(id: key, threadID: id, cursor: cursor, role: "ceo",
                                    text: "Call the landlord", complete: true).message
            message.isPage = false
            return message
        }
        let previous = row("t8:user", 1), pending = row("intake_7", 2), final = row("t9:user", 3)
        for held in [false, true] {
            var s = try paired()
            s = Reducer.reduce(s, .inThread(id, .messagesArrived([previous, pending]))).state
            if held { s = Reducer.reduce(s, .chat(.new(id: "pen", company: "lumen"))).state }
            func rows(_ state: AppState) -> [Message] {
                held ? state.book?.windows[id]?.messages ?? [] : Transcript.visible(state)
            }
            func saved(_ state: AppState) async throws -> AppState {
                let disk = MemoryStorage()
                try await EffectRunner(storage: disk).run([.persist], state: state)
                let restored = try await EffectRunner(storage: disk).load()
                return try #require(restored)
            }
            s = try await saved(s)
            #expect(rows(s) == [previous, pending])
            let resumed = Reducer.reduce(s, .inThread(id, .messagesArrived([pending, final]))).state
            #expect(rows(resumed) == [previous, final])
            // A previous version could already have saved both rows.
            if held { s.book?.windows[id]?.messages.append(final) } else { s.messages.append(final) }
            let upgraded = try await saved(s)
            #expect(rows(upgraded) == [previous, final])
        }
    }
}

extension PhoneChatsTests {
    @Test func offlineChatSwitchCanPageAfterATailOnlyReconnect() throws {
        var s = try paired()
        s = Reducer.reduce(s, .chat(.openPage(historyPage(1...100)))).state
        let live = historyPage(101...140).messages.map {
            var m = $0.message
            m.cursor = 5000 + $0.cursor
            m.isPage = false
            return m
        }
        s = Reducer.reduce(s, .messagesArrived(live)).state
        s = Reducer.reduce(s, .networkChanged(online: false, at: 1)).state
        s = Reducer.reduce(s, .chat(.open("thr_catalog"))).state
        s = Reducer.reduce(s, .chat(.open("thr_lease"))).state
        s = Reducer.reduce(s, .networkChanged(online: true, at: 2)).state
        s = Reducer.reduce(s, .connected(at: 3)).state
        for _ in 0..<3 where !s.history.reachedBeginning {
            let before = try #require(s.messages.first?.pageCursor)
            s = Reducer.reduce(s, .loadOlder).state
            let page = historyPage(max(1, before - 50)...(before - 1))
            s = Reducer.reduce(s, .olderLoaded(page.messages.map(\.pageMessage), reachedBeginning: !page.more)).state
        }
        #expect(s.history.reachedBeginning)
        #expect(s.messages.map(\.id) == historyPage(1...140).messages.map(\.id))
    }
}

extension PhoneChatsTests {
    @Test func liveFileBeforeItsReplyCannotProveThePageOrder() throws {
        var s = try paired()
        s = Reducer.reduce(s, .chat(.openPage(historyPage(1...100)))).state
        var mac = historyPage(101...145).messages
        var file = try CoreJSON.decode(StreamRow.self, from: Data(RichFileTests.fileRow.utf8))
        file.threadID = "thr_lease"
        file.cursor = 107
        mac[6] = file
        var live = mac
        live.swapAt(5, 6)
        s = Reducer.reduce(s, .messagesArrived(live.enumerated().map { i, row in
            var m = row.message
            m.cursor = 5000 + i
            m.isPage = false
            return m
        })).state
        let anchor = ReadingAnchor(messageID: "m35", offset: 4)
        s = Reducer.reduce(s, .rememberReading(anchor)).state
        s = Reducer.reduce(s, .chat(.open("thr_catalog"))).state
        let page = RecentChat(thread_id: "thr_lease", messages: Array(mac.suffix(30)), more: true)
        s = Reducer.reduce(s, .chat(.recent(page))).state
        let held = try #require(s.book?.windows["thr_lease"])
        #expect(held.messages.map(\.id) == page.messages.map(\.id))
        #expect(!held.beginning && held.anchor == anchor)
        s = Reducer.reduce(s, .chat(.open("thr_lease"))).state
        let all = historyPage(1...100).messages + mac
        let hello = RecentChat(thread_id: "thr_lease", messages: Array(all.suffix(100)), more: true)
        let opened = Reducer.reduce(s, .chat(.openPage(hello)))
        #expect(opened.effects.contains(.loadOlder(before: "m46")))
        s = Reducer.reduce(opened.state, .olderLoaded(all.prefix(45).map(\.pageMessage), reachedBeginning: true)).state
        #expect(s.messages.map(\.id) == all.map(\.id))
        #expect(s.readingAnchor == anchor)
    }
}
