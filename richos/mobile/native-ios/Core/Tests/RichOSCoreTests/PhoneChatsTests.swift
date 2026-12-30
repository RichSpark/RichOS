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
