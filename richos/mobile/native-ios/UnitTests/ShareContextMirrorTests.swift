// Typing, a streamed reply or the recording clock must not trigger disk writes.
// Mirror only the address list, pairing, ability to send, limits and appearance.
import Foundation
import Testing
import RichOSCore
import RichOSFixtures
@testable import RichOSNative

@Suite struct ShareContextMirrorTests {
    func context(_ s: AppState) -> ShareContext {
        SharePlatform.context(for: s, macAcceptsAttachments: s.attachmentLimits != nil, limits: s.attachmentLimits)
    }

    @Test func aConversationsTrafficLeavesTheShareContextAlone() throws {
        var s = try Fixture.named("conv-empty").state
        s.microphone = .granted
        let before = context(s)
        for action: Action in [
            .compose(text: "B"), .compose(text: "Bo"), .compose(text: "Book the 7:10"),
            .replyStarted, .replyDelta(text: "Thursday "), .replyDelta(text: "Thursday is clear."),
            .voicePress(id: "v1", width: 386, at: 1_000), .tick(at: 1_100), .tick(at: 1_200), .tick(at: 1_300),
            .connectionLost(at: 2_000), .tick(at: 5_000), .connected(at: 6_000),
        ] {
            s = Reducer.reduce(s, action).state
            #expect(context(s) == before, "\(action) changed what the Share extension is told")
        }
    }

    @Test func directSendNeedsTheVerifiedPairAndNoPendingDeliveries() throws {
        var state = try Fixture.named("chats-list").state
        state.mac?.deviceID = "paired"
        let pair = try #require(SharePairing(state))
        func mirror() -> ShareContext {
            SharePlatform.context(for: state, macAcceptsAttachments: true, verified: pair)
        }
        #expect(context(state).canSign != true)
        #expect(mirror().canSign == true)
        #expect(mirror().directory == state.shareDirectory)
        state = Reducer.reduce(state, .chat(.new(id: "draft", company: "north"))).state
        state.draft = "First"
        state = Reducer.reduce(state, .sendDraft(clientID: "first", at: 10)).state
        #expect(mirror().canSign != true)
        state = Reducer.reduce(state, .deliveryFailed(clientID: "first", failure: .refused(reason: "Company removed"), at: 12)).state
        #expect(mirror().canSign == true)
        state.mac?.deviceID = "different"
        state.outbox = []
        #expect(mirror().canSign != true)
    }

    @Test func whatTheExtensionNeedsStillReachesIt() throws {
        let paired = try Fixture.named("conv-empty").state
        var light = paired
        light.appearance = paired.appearance == .dark ? .light : .dark
        #expect(context(light) != context(paired), "the appearance")
        #expect(context(Reducer.reduce(paired, .pairingRevoked).state) != context(paired), "the pairing")
        var limited = paired
        limited.attachmentLimits = .macDefault
        #expect(context(limited) != context(paired), "the Mac's attachments")
    }
}
