import XCTest
@testable import RichOSCompanionCore

/// A side of the recording that stalls is said to the app once, and once when it comes back
/// (second review rv-20261013T090233Z-2230466e-9d08, finding 1).
final class ChannelWatchTests: XCTestCase {

    func testHealthyTicksSayNothing() {
        var w = ChannelWatch()
        for _ in 0..<30 { XCTAssertEqual(w.update(micDown: false, systemDown: false), []) }
    }

    /// The review's fixture: the microphone stops after five ticks while system audio continues.
    /// Before this, 21 red ticks produced zero alarms; now the first one produces exactly one.
    func testAMicrophoneThatStopsIsSaidOnceNotEverySecond() {
        var w = ChannelWatch()
        var changes: [ChannelChange] = []
        for tick in 0..<26 { changes += w.update(micDown: tick >= 5, systemDown: false) }
        XCTAssertEqual(changes, [ChannelChange(channel: .microphone, stalled: true)])
        XCTAssertTrue(changes[0].message.contains("microphone stopped"))
        XCTAssertNil(changes[0].ended)
        XCTAssertEqual(w.update(micDown: false, systemDown: false).first?.ended, changes[0].message)
    }

    func testAResumedSideIsSaidAndBothSidesAreIndependent() {
        var w = ChannelWatch()
        XCTAssertEqual(w.update(micDown: false, systemDown: true), [ChannelChange(channel: .systemAudio, stalled: true)])
        XCTAssertEqual(w.update(micDown: true, systemDown: true), [ChannelChange(channel: .microphone, stalled: true)])
        XCTAssertEqual(w.update(micDown: true, systemDown: false), [ChannelChange(channel: .systemAudio, stalled: false)])
        XCTAssertEqual(CaptureChannel.systemAudio.rawValue, "system-audio")
    }

    // End-detection run 2 (2026-10-13): the microphone side was exactly zero for all 195 s, every
    // health row green, and nothing said it.
    func testAMicrophoneGivingExactSilenceIsSaidOnceAfterTenSecondsAndItsReturnOnce() {
        var s = MicSilence()
        var said: [String] = []
        for _ in 0..<30 { if let x = s.update(micPeak: 0, micRunning: true, input: "Capture card") { said.append(x.said) } }
        XCTAssertEqual(said.count, 1)
        // The input is named: a Mac can be set to one without sound beside a connected microphone.
        XCTAssertTrue(said[0].hasPrefix("The microphone (Capture card) is giving RichOS only silence"))
        XCTAssertTrue(said[0].contains("microphone access may be turned off"))
        // Its return takes back that very sentence.
        let back = s.update(micPeak: 0.002, micRunning: true, input: "Capture card")
        XCTAssertEqual(back?.said, MicSilence.back)
        XCTAssertEqual(back?.cleared, said[0])
        XCTAssertNil(s.update(micPeak: 0.003, micRunning: true))
    }

    /// The input changes in the middle of a call: the new one is judged and named on its own.
    func testAnotherInputIsNamedInTurnAndSoundOnItTakesTheWarningBack() {
        var s = MicSilence()
        func ticks(_ n: Int, _ peak: Double, _ input: String) -> [(said: String, silent: Bool, cleared: String?)] {
            (0..<n).compactMap { _ in s.update(micPeak: peak, micRunning: true, input: input) }
        }
        XCTAssertTrue(ticks(5, 0.2, "Desk microphone").isEmpty)
        // A silent headset after a working microphone. Its first tick can hold the microphone's sound.
        XCTAssertNil(s.update(micPeak: 0.2, micRunning: true, input: "Headset"))
        let headset = ticks(30, 0, "Headset")
        XCTAssertEqual(headset.map(\.said), [MicSilence.silent("Headset")])
        XCTAssertNil(headset.first?.cleared)
        // Then a silent capture card: the warning names that one and takes the headset's back.
        let card = ticks(30, 0, "Capture card")
        XCTAssertEqual(card.map(\.said), [MicSilence.silent("Capture card")])
        XCTAssertEqual(card.first?.cleared, MicSilence.silent("Headset"))
        // Back to the microphone: sound, so no warning stands.
        let back = ticks(5, 0.2, "Desk microphone")
        XCTAssertEqual(back.map(\.silent), [false])
        XCTAssertEqual(back.first?.cleared, MicSilence.silent("Capture card"))
    }

    func testAQuietRoomOrAStoppedMicrophoneIsNotSilenceToSay() {
        var s = MicSilence()
        // A real microphone's noise floor is never exactly zero.
        for _ in 0..<30 { XCTAssertNil(s.update(micPeak: 0.0001, micRunning: true)) }
        // Nine zero seconds, then sound: nothing said.
        for _ in 0..<9 { XCTAssertNil(s.update(micPeak: 0, micRunning: true)) }
        XCTAssertNil(s.update(micPeak: 0.01, micRunning: true))
        // A microphone that is not running is ChannelWatch's to say, not this.
        for _ in 0..<30 { XCTAssertNil(s.update(micPeak: 0, micRunning: false)) }
    }

    // The installed-app walk, run 8 (2026-10-13): the microphone gave the speech, then exact
    // zeros between phrases (a device gating itself), and the brief opened with a false "may be
    // turned off". Access that is off gives zeros from the first sample; a heard microphone is
    // never called silent.
    func testAMicrophoneThatHasGivenSoundIsNeverCalledSilent() {
        var s = MicSilence()
        XCTAssertNil(s.update(micPeak: 0.2, micRunning: true))
        for _ in 0..<60 { XCTAssertNil(s.update(micPeak: 0, micRunning: true)) }
        XCTAssertNil(s.update(micPeak: 0.1, micRunning: true))
    }
}
