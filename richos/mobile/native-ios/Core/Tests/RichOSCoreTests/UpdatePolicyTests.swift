import Foundation
import Testing
@testable import RichOSCore

/// The update policy's client rules and controller, ported from `richos/mobile/test/updates.test.js`
/// (the reference client, `richos/mobile/core/updates.js`), plus the native rule of the service README
/// ("Targets"): a policy for another app is refused.
@MainActor
@Suite struct UpdatePolicyTests {
    static let at: Int64 = UpdateRules.moment("2026-09-22T00:00:00Z")!
    static let client = UpdateClient(version: "1.0.0", build: "2", osVersion: "17.5.1", appId: "6818948353", storefront: "GBR")
    static let installed = "1.0.0+2"

    static func iso(_ ms: Int64) -> String {
        Date(timeIntervalSince1970: Double(ms) / 1000).formatted(Date.ISO8601FormatStyle(includingFractionalSeconds: true))
    }

    /// The test file's `policy()`: a banner for 1.1.0 (3), valid for an hour from `at`.
    static func policy(_ change: (inout [String: Any]) -> Void = { _ in }) -> Data {
        var p: [String: Any] = [
            "schema": 1, "revision": 1, "issuedAt": iso(at), "expiresAt": iso(at + 3_600_000), "severity": "banner",
            "title": "Update available", "message": "A new version is ready.", "allowDismiss": true, "remindAfterSeconds": 60,
            "latest": ["version": "1.1.0", "build": "3", "minimumOS": "16.7", "appId": "6818948353", "storefronts": ["GBR"], "verifiedAt": iso(at)],
            "target": "ios-native",
        ]
        change(&p)
        return try! JSONSerialization.data(withJSONObject: p)
    }

    static func decode(_ data: Data) throws -> UpdatePolicy {
        let p = try JSONDecoder().decode(UpdatePolicy.self, from: data)
        try UpdateRules.validate(p)
        return p
    }

    static func mode(_ data: Data, _ client: UpdateClient = client, now: Int64 = at, busy: Bool = false) throws -> UpdateDecision.Mode {
        try UpdateRules.evaluate(decode(data), client: client, now: now, busy: busy).mode
    }

    // MARK: rules

    @Test func numericVersionsOSFloorAndStorefrontGateEveryPromotion() throws {
        #expect(try UpdateRules.compare("1.10", "1.9") == 1)
        #expect(try UpdateRules.compare("1", "1.0") == 0)
        #expect(throws: UpdatePolicyError.self) { try UpdateRules.compare("v1", "2") }
        #expect(throws: UpdatePolicyError.self) { try UpdateRules.compare("1.2.3.4.5", "2") }
        #expect(try Self.mode(Self.policy()) == .banner)
        var c = Self.client
        c.appId = nil; #expect(try Self.mode(Self.policy(), c) == .none)
        c = Self.client; c.storefront = nil; #expect(try Self.mode(Self.policy(), c) == .none)
        c = Self.client; c.storefront = "USA"; #expect(try Self.mode(Self.policy(), c) == .none)
        c = Self.client; c.osVersion = "15.8"; #expect(try Self.mode(Self.policy(), c) == .none)
        c = Self.client; c.version = "1.1.0"; c.build = "3"; #expect(try Self.mode(Self.policy(), c) == .none)
    }

    /// Builds are numbered by the app's newest commit time (Release/build-number.sh): seconds since
    /// 2026-01-01, about 30 million in December 2026. Every installed build of an older commit, and
    /// every 1.0.0 (1) from before the scheme, is offered the newer release; the release itself is not.
    @Test func commitTimeBuildNumbersCompareAsNumbers() throws {
        let newer: (inout [String: Any]) -> Void = {
            $0["latest"] = ["version": "1.0.1", "build": "29923712", "minimumOS": "16.7", "appId": "6818948353",
                            "storefronts": ["GBR"], "verifiedAt": Self.iso(Self.at)]
        }
        var c = Self.client
        c.version = "1.0.0"; c.build = "1"; #expect(try Self.mode(Self.policy(newer), c) == .banner)
        c.version = "1.0.1"; c.build = "29900000"; #expect(try Self.mode(Self.policy(newer), c) == .banner)
        // Fewer digits but an older build: compared as numbers, never as text ("9..." sorts after "2...").
        c.build = "9999999"; #expect(try Self.mode(Self.policy(newer), c) == .banner)
        c.build = "29923712"; #expect(try Self.mode(Self.policy(newer), c) == .none)
        c.build = "29999999"; #expect(try Self.mode(Self.policy(newer), c) == .none)
    }

    @Test func invalidPoliciesAreRefused() {
        let bad: [(inout [String: Any]) -> Void] = [
            { $0["latest"] = NSNull() },
            { $0["features"] = [Any]() },
            { $0["features"] = ["voice": false] },
            { $0["minimum"] = ["version": "9", "build": "1"] },
            { $0["blockedBuilds"] = ["1.1.0+3"] },
            { $0["blockedBuilds"] = ["1.0.0"] },
            { $0["schema"] = 2 },
            { $0["revision"] = 0 },
            { $0["severity"] = "loud" },
            { $0["remindAfterSeconds"] = 30 },
            { $0["expiresAt"] = Self.iso(Self.at + 86_460_000) },  // a day and a minute
            { $0["title"] = String(repeating: "x", count: 101) },
        ]
        for change in bad {
            #expect(throws: (any Error).self) { try Self.decode(Self.policy(change)) }
        }
    }

    @Test func aPolicyForAnotherAppIsRefused() {
        for target: Any in ["android-native", "ios-preserved", NSNull()] {
            #expect(throws: UpdatePolicyError.self) { try Self.decode(Self.policy { $0["target"] = target }) }
        }
    }

    @Test func mandatoryUpdatesNeedAnAffectedBuildAndExpiryReleasesTheBlock() throws {
        let p = Self.policy { $0["severity"] = "blocking"; $0["minimum"] = ["version": "1.1.0", "build": "3"]; $0["features"] = ["text": false] }
        let decided = try UpdateRules.evaluate(Self.decode(p), client: Self.client, now: Self.at, busy: true)
        #expect(decided.blocked && decided.mode == .blocking && decided.notice?.prominence == .required)
        var usa = Self.client; usa.storefront = "USA"
        #expect(try UpdateRules.evaluate(Self.decode(p), client: usa, now: Self.at).blocked == false)
        let expired = try UpdateRules.evaluate(Self.decode(p), client: Self.client, now: Self.at + 3_600_001)
        #expect(!expired.blocked && expired.expired && expired.text)
        #expect(try Self.mode(Self.policy(), busy: true) == .none)
        #expect(try Self.mode(Self.policy { $0["severity"] = "blocking"; $0["blockedBuilds"] = [Self.installed] }) == .blocking)
        // A blocking policy that does not affect this build is a dialog.
        #expect(try Self.mode(Self.policy { $0["severity"] = "blocking" }) == .dialog)
    }

    @Test func theRecordingSwitchPausesVoiceWithoutANotice() throws {
        let d = try UpdateRules.evaluate(Self.decode(Self.policy { $0["severity"] = "none"; $0["features"] = ["recording": false] }),
                                         client: Self.client, now: Self.at)
        #expect(d.mode == .none && !d.recording && d.notice == nil)
    }

    @Test func theLivePolicyServedTodayIsAcceptedAndShowsNothing() throws {
        // `GET https://updates.richos.ceo/v1/policy/ios-native` on 2026-12-12 at 17:47Z.
        let live = #"{"schema":1,"revision":2,"issuedAt":"2026-12-12T17:35:24.237Z","expiresAt":"2026-12-13T16:35:24.237Z","severity":"none","title":"","message":"","allowDismiss":true,"remindAfterSeconds":60,"target":"ios-native"}"#
        let p = try Self.decode(Data(live.utf8))
        let now = UpdateRules.moment("2026-12-12T17:47:04Z")!
        let d = try UpdateRules.evaluate(p, client: Self.client, now: now)
        #expect(d.mode == .none && d.revision == 2 && !d.expired && d.recording)
    }

    // MARK: controller

    final class Disk: @unchecked Sendable {
        var data: Data?
        var fetched: [Result<Data, any Error>] = []
        var fetches = 0
        var now: Int64 = UpdatePolicyTests.at
    }

    func controller(_ disk: Disk, authority: String = UpdateRules.policyURL.absoluteString) async -> (UpdatePolicyController, () -> [UpdateNotice?]) {
        let ports = UpdatePolicyController.Ports(
            fetch: { disk.fetches += 1; return try (disk.fetched.isEmpty ? .failure(UpdatePolicyError("offline")) : disk.fetched.removeFirst()).get() },
            load: { disk.data },
            save: { disk.data = $0 },
            now: { disk.now },
            sleep: { _ in try await Task.sleep(nanoseconds: 3_600_000_000_000) },
            authority: authority)
        let c = UpdatePolicyController(ports: ports, client: Self.client)
        var seen: [UpdateNotice?] = []
        c.onChange = { notice, _, _ in seen.append(notice) }
        await c.restore()
        return (c, { seen })
    }

    /// The service renews a notice every hour as a new revision carrying `notice`, the publication it
    /// continues: "Later" holds across that renewal and a new publication (no `notice`) brings it back.
    @Test func laterSurvivesARenewalAndANewNoticeResetsIt() async throws {
        let disk = Disk()
        let (c, _) = await controller(disk)
        disk.fetched = [.success(Self.policy { $0["revision"] = 4 })]
        c.start(); await c.refresh()
        #expect(c.decision.mode == .banner)
        c.dismiss()
        #expect(c.decision.mode == .none)
        disk.fetched = [.success(Self.policy { $0["revision"] = 5; $0["notice"] = 4 })]
        await c.refresh(signal: true)
        #expect(c.policy?.revision == 5, "the renewal is taken as the newer revision")
        #expect(c.decision.mode == .none, "Later came back at the hourly renewal")
        disk.fetched = [.success(Self.policy { $0["revision"] = 6 })]
        await c.refresh(signal: true)
        #expect(c.decision.mode == .banner, "a new notice stayed dismissed by Later on the old one")
        c.stop()
    }

    @Test func keepsThePolicyAcrossAnOutageAndARelaunchHandlesDismissalAndRefusesRollback() async throws {
        let disk = Disk()
        var (c, seen) = await controller(disk)
        disk.fetched = [.success(Self.policy())]
        c.start(); await c.refresh()
        #expect(c.decision.mode == .banner)
        #expect(seen().last??.prominence == .banner)
        c.dismiss()
        #expect(c.decision.mode == .none)
        #expect(seen().last! == nil)
        disk.now += 61_000
        #expect(c.decision.mode == .banner)
        disk.fetched = [.success(Self.policy { $0["revision"] = 2; $0["severity"] = "blocking"; $0["blockedBuilds"] = [Self.installed] })]
        await c.refresh(signal: true)
        #expect(c.decision.blocked)
        await c.refresh()  // offline
        #expect(c.decision.blocked && c.lastCheckFailed)
        c.stop()
        (c, seen) = await controller(disk)
        #expect(c.decision.blocked)
        #expect(seen().last??.prominence == .required, "an offline launch still shows the required update")
        #expect(try c.accept(Self.policy()) == false, "an older revision never replaces a newer one")
        #expect(try c.accept(Self.policy { $0["revision"] = 2 }) == false, "an equal revision is ignored")
        disk.now += 3_600_001
        #expect(c.decision.blocked == false, "an expired policy releases the block")
    }

    @Test func aPolicyOutsideItsValidityPeriodIsRefused() async {
        let disk = Disk()
        let (c, _) = await controller(disk)
        disk.now = Self.at - 300_001
        #expect(throws: UpdatePolicyError.self) { try c.accept(Self.policy()) }
        disk.now = Self.at + 3_600_000
        #expect(throws: UpdatePolicyError.self) { try c.accept(Self.policy()) }
        #expect(disk.data == nil)
    }

    @Test func aChangedAuthorityCannotKeepItsOldBlock() async throws {
        let disk = Disk()
        let (first, _) = await controller(disk, authority: "https://old.example/v1/policy")
        try first.accept(Self.policy { $0["severity"] = "blocking"; $0["blockedBuilds"] = [Self.installed] })
        #expect(first.decision.blocked)
        let (changed, _) = await controller(disk, authority: "https://new.example/v1/policy")
        #expect(!changed.decision.blocked && changed.policy == nil)
    }

    @Test func aDialogThePolicyDoesNotLetGoStaysUp() async throws {
        let disk = Disk()
        let (c, seen) = await controller(disk)
        try c.accept(Self.policy { $0["severity"] = "dialog"; $0["allowDismiss"] = false })
        #expect(seen().count == 1 && seen().last??.prominence == .dialog)
        // "Later" takes it down in the core; the policy does not allow it, so it goes straight back,
        // in the same turn, before anything is drawn (review finding 5).
        var display = AppState()
        display = Reducer.reduce(display, .updatePolicy(seen().last!, voicePaused: false)).state
        c.onChange = { notice, voice, text in display = Reducer.reduce(display, .updatePolicy(notice, voicePaused: voice, textPaused: text)).state }
        display = Reducer.reduce(display, .dismissUpdate).state
        c.dismiss()
        #expect(c.dismissal == nil)
        #expect(display.update?.prominence == .dialog)
    }

    // MARK: review rv-20261212T184542Z-c4e2aecc-c226

    static func paired() -> AppState {
        var s = AppState()
        s.pairing = .paired
        s.mac = MacLink(origin: "https://example.test", route: .tailnet, threadID: "lease")
        s.consentGiven = true
        s.linkOpen = true
        s.microphone = .granted
        return s
    }

    static let required = UpdateNotice(prominence: .required, version: "1.1.0", message: "A new version is ready.")

    @Test func aRequiredUpdateMidRecordingStopsTheRecordingAndKeepsIt() {
        var s = Reducer.reduce(Self.paired(), .voiceStartLocked(id: "voice", width: 320, at: Self.at)).state
        #expect(s.voice != nil)
        let next = Reducer.reduce(s, .updatePolicy(Self.required, voicePaused: false))
        s = next.state
        #expect(s.screen == .updateRequired)
        #expect(s.voice == nil, "the recording does not run on under the takeover")
        #expect(s.keptRecordings.map(\.id) == ["voice"], "what was recorded is kept, never lost or sent")
        #expect(next.effects.contains(.stopRecording(id: "voice", keep: true)))
    }

    @Test func textSwitchedOffKeepsTheDraftAndSendsNothing() {
        var s = Reducer.reduce(Self.paired(), .compose(text: "A draft")).state
        s = Reducer.reduce(s, .updatePolicy(nil, voicePaused: false, textPaused: true)).state
        let sent = Reducer.reduce(s, .sendDraft(clientID: "text", at: Self.at))
        #expect(!sent.effects.contains(.deliver(clientID: "text")))
        #expect(sent.state.draft == "A draft" && sent.state.outbox.isEmpty)
        #expect(sent.state.toast == .sendingPaused, "Send says why it kept the draft")
    }

    // MARK: review rv-20261212T194650Z-361fa572-0c5b

    @Test func textSwitchedOffLeavesTypingAndRecordingAlone() {
        var s = Reducer.reduce(Self.paired(), .voiceStartLocked(id: "voice", width: 320, at: Self.at)).state
        s = Reducer.reduce(s, .updatePolicy(nil, voicePaused: false, textPaused: true)).state
        #expect(s.voice != nil && s.keptRecordings.isEmpty, "a text pause does not stop a recording")
        #expect(s.voiceAvailability == .available)
        s = Reducer.reduce(s, .compose(text: "Still typing")).state
        #expect(s.draft == "Still typing")
    }

    @Test func aMacWithoutVoiceStaysSoWhenARecordingPauseLifts() {
        var s = Self.paired()
        s = Reducer.reduce(s, .macCapabilities(text: true, voice: false)).state
        #expect(s.voiceAvailability == .unsupportedByMac)
        s = Reducer.reduce(s, .updatePolicy(nil, voicePaused: true)).state
        s = Reducer.reduce(s, .updatePolicy(nil, voicePaused: false)).state
        #expect(s.voiceAvailability == .unsupportedByMac)
    }

    @Test func aResetCoreIsToldThePolicyAgain() async throws {
        let disk = Disk()
        let (c, seen) = await controller(disk)
        try c.accept(Self.policy())
        #expect(seen().count == 1)
        c.reevaluate()
        #expect(seen().count == 1, "unchanged, nothing is repeated")
        c.resync()  // Forget reset the core's state, notice included
        #expect(seen().count == 2 && seen().last??.prominence == .banner)
    }

    @Test func leavingTheScreenCancelsTheRequestInFlight() async throws {
        let disk = Disk()
        let served = Self.policy()
        let ports = UpdatePolicyController.Ports(
            fetch: { try await Task.sleep(nanoseconds: 100_000_000); return served },
            load: { nil }, save: { disk.data = $0 }, now: { disk.now },
            sleep: { _ in try await Task.sleep(nanoseconds: 3_600_000_000_000) })
        let c = UpdatePolicyController(ports: ports, client: Self.client)
        c.start()
        try await Task.sleep(nanoseconds: 20_000_000)
        c.stop()
        try await Task.sleep(nanoseconds: 400_000_000)
        #expect(c.policy == nil && disk.data == nil, "nothing answered after the app left the screen")
    }

    @Test func theQueueWaitsUnderAPolicyAndMovesWhenItLifts() {
        var s = Self.paired()
        s.linkOpen = false
        s = Reducer.reduce(s, .compose(text: "Queued")).state
        s = Reducer.reduce(s, .sendDraft(clientID: "text", at: Self.at)).state
        #expect(s.outbox.first?.state == .waiting)
        for (notice, text) in [(Self.required, false), (nil, true)] as [(UpdateNotice?, Bool)] {
            var held = Reducer.reduce(s, .updatePolicy(notice, voicePaused: false, textPaused: text)).state
            let reconnect = Reducer.reduce(held, .connected(at: Self.at + 1))
            #expect(!reconnect.effects.contains(.deliver(clientID: "text")), "nothing is delivered while the policy holds it")
            held = reconnect.state
            #expect(TickSchedule.nextTick(held) == nil, "and no tick is owed for it")
            let lifted = Reducer.reduce(held, .updatePolicy(nil, voicePaused: false)).state
            let due = TickSchedule.nextTick(lifted)
            #expect(due != nil, "once lifted, the tick that moves it is owed")
            #expect(Reducer.reduce(lifted, .tick(at: max(due ?? 0, Self.at + 2))).effects.contains(.deliver(clientID: "text")))
        }
    }

    @Test func aBlockThatExpiredWhileAwayLiftsAtOnceOnReturn() async throws {
        let disk = Disk()
        let (c, seen) = await controller(disk)
        try c.accept(Self.policy { $0["severity"] = "blocking"; $0["blockedBuilds"] = [Self.installed] })
        #expect(seen().last??.prominence == .required)
        c.stop()
        disk.now = Self.at + 3_600_001
        c.start()  // the request it starts has not answered yet
        #expect(seen().last! == nil, "the takeover lifts before any request answers")
        c.stop()
    }

    @Test func aNewNoticeWaitsForASendToFinishAndOneAlreadyUpStays() async throws {
        var sending = Self.paired()
        sending = Reducer.reduce(sending, .compose(text: "Going")).state
        sending = Reducer.reduce(sending, .sendDraft(clientID: "text", at: Self.at)).state
        #expect(UpdatePolicyController.isBusy(sending))
        #expect(!UpdatePolicyController.isBusy(Self.paired()))
        let disk = Disk()
        let (c, seen) = await controller(disk)
        var busy = true
        c.busy = { busy }
        try c.accept(Self.policy { $0["severity"] = "dialog" })
        #expect(seen().isEmpty, "no dialog takes over while a message is sending")
        busy = false; c.reevaluate()
        #expect(seen().last??.prominence == .dialog)
        busy = true; c.reevaluate()
        #expect(seen().count == 1, "a notice already up does not blink off for a send")
    }

    // MARK: review rv-20261212T204724Z-a298598f-6004

    @Test func aKeptRequiredUpdateHoldsTheOutboxFromTheFirstMomentOfALaunch() async throws {
        let disk = Disk()
        let (first, _) = await controller(disk)
        try first.accept(Self.policy { $0["severity"] = "blocking"; $0["blockedBuilds"] = [Self.installed] })
        #expect(first.decision.blocked)

        // The next launch: StoreKit has not answered yet (no storefront), the Mac is about to connect.
        var launching = Self.client
        launching.storefront = nil
        let next = UpdatePolicyController(ports: UpdatePolicyController.Ports(
            fetch: { throw UpdatePolicyError("offline") }, load: { nil }, save: { disk.data = $0 }, now: { disk.now }),
            client: launching)
        var s = Self.paired()
        s.linkOpen = false
        s = Reducer.reduce(s, .compose(text: "Queued")).state
        s = Reducer.reduce(s, .sendDraft(clientID: "text", at: Self.at)).state
        next.onChange = { notice, voice, text in s = Reducer.reduce(s, .updatePolicy(notice, voicePaused: voice, textPaused: text)).state }
        next.restore(from: disk.data)  // synchronous: before the store is handed to anything
        #expect(next.decision.blocked, "the storefront kept with the policy applies it before StoreKit answers")
        #expect(s.screen == .updateRequired)
        #expect(!Reducer.reduce(s, .connected(at: Self.at + 1)).effects.contains(.deliver(clientID: "text")),
                "a reconnect delivers nothing ahead of the kept block")
    }

    // MARK: review rv-20261212T214742Z-29fafafa-b2cd

    @Test func checkAgainAsksThePolicyInPlaceAndNeverLeavesTheApp() async throws {
        let fx = Reducer.reduce(Self.paired(), .recheckUpdate).effects.filter { $0 != .persist }
        #expect(!fx.contains(.openAppStore), "the dialog's other button already opens the App Store")
        #expect(try CoreJSON.decode(Action.self, from: Data(#"{"type":"update-recheck"}"#.utf8)) == .recheckUpdate)
        // What the app does with it: one more request, now.
        let disk = Disk()
        let (c, _) = await controller(disk)
        disk.fetched = [.success(Self.policy { $0["severity"] = "dialog" })]
        c.start(); await c.refresh()
        let before = disk.fetches
        disk.fetched = [.success(Self.policy { $0["revision"] = 2; $0["severity"] = "none" })]
        await c.refresh(signal: true)
        #expect(disk.fetches == before + 1)
        #expect(c.decision.mode == .none, "a newer answer takes the dialog down")
        c.stop()
    }

    @Test func nothingIsAskedOffScreenAndOnlyChangesAreReported() async throws {
        let disk = Disk()
        let (c, seen) = await controller(disk)
        await c.refresh()
        #expect(disk.fetches == 0, "nothing is asked before start or after stop")
        disk.fetched = [.success(Self.policy { $0["severity"] = "none" }), .success(Self.policy { $0["severity"] = "none" })]
        c.start(); await c.refresh()
        #expect(disk.fetches >= 1)
        #expect(seen().isEmpty, "no notice and voice not paused: nothing to tell the core")
        c.stop()
        let before = disk.fetches
        await c.refresh()
        #expect(disk.fetches == before)
    }

    @Test func theNoticeReachesTheCore() throws {
        var s = AppState()
        let d = try UpdateRules.evaluate(Self.decode(Self.policy { $0["severity"] = "dialog" }), client: Self.client, now: Self.at)
        s = Reducer.reduce(s, .updatePolicy(d.notice, voicePaused: !d.recording)).state
        #expect(s.update == UpdateNotice(prominence: .dialog, version: "1.1.0", message: "A new version is ready."))
    }
}
