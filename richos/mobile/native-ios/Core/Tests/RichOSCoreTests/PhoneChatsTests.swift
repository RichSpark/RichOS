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
