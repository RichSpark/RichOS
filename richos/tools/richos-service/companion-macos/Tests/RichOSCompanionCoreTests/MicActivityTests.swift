import XCTest
@testable import RichOSCompanionCore

/// `richos-companion watch`: which other processes use the microphone (Granola PRD V4).
final class MicActivityTests: XCTestCase {

    private func p(_ pid: Int32, _ id: String?, input: Bool, output: Bool? = nil) -> AudioProcess {
        AudioProcess(pid: pid, bundleId: id, runningInput: input, runningOutput: output ?? input)
    }

    func testWebKitNamesItsOwnHostInsteadOfAnotherAppsMediaProcess() {
        func name(_ bundle: String, owner: Int32?) -> String? {
            let process = AudioProcess(pid: 15, bundleId: bundle, runningInput: true, runningOutput: false, responsiblePid: owner)
            return process.appName(familyName: { $0 == "com.google.Chrome" ? "Google Chrome" : "Other App Graphics and Media" },
                                   processName: { [12: "Safari", 15: "Graphics and Media"][$0] })
        }
        XCTAssertEqual(name("com.apple.WebKit.GPU", owner: 12), "Safari")
        XCTAssertEqual(name("com.apple.WebKit.GPU", owner: nil), "Graphics and Media")
        XCTAssertEqual(name("com.apple.WebKit.GPU", owner: 99), "Graphics and Media")
        XCTAssertEqual(name("com.google.Chrome.helper", owner: 12), "Google Chrome")
    }

    func testFamilyStripsHelperSuffixes() {
        XCTAssertEqual(AudioProcess.family(of: "com.google.Chrome.helper"), "com.google.Chrome")
        XCTAssertEqual(AudioProcess.family(of: "com.google.Chrome.helper.renderer"), "com.google.Chrome")
        XCTAssertEqual(AudioProcess.family(of: "com.microsoft.edgemac.helper"), "com.microsoft.edgemac")
        XCTAssertEqual(AudioProcess.family(of: "us.zoom.xos"), "us.zoom.xos")
        XCTAssertNil(AudioProcess.family(of: nil))
        XCTAssertNil(AudioProcess.family(of: ""))
    }

    func testFirstReadingReportsWhatIsAlreadyRunningInput() {
        var t = MicActivityTracker(filter: MicActivityFilter())
        let changes = t.update([p(10, "us.zoom.xos", input: true), p(11, "com.apple.Music", input: false, output: true)], at: 0)
        XCTAssertEqual(changes, [.started(p(10, "us.zoom.xos", input: true))])
    }

    func testScreenRecordingMicrophonesDoNotMaskACall() {
        var tracker = MicActivityTracker(filter: MicActivityFilter())
        let recording = p(11, "com.apple.screencapture", input: true)
        let recordingUI = p(12, "com.apple.screencaptureui", input: true)
        let zoom = p(13, "us.zoom.xos", input: true)
        XCTAssertEqual(tracker.update([recording, recordingUI], at: 0), [])
        XCTAssertEqual(tracker.update([recording, recordingUI, zoom], at: 2_000), [.started(zoom)])
        XCTAssertEqual(tracker.update([recording], at: 4_000), [.stopped(zoom, exited: true)])
    }

    func testOnlyAssociatedPlaybackQualifiesAnInputProcess() {
        var tracker = MicActivityTracker(filter: MicActivityFilter())
        let dictation = p(11, nil, input: true, output: false)
        let otherOutput = p(12, "com.example.music", input: false, output: true)
        let call = p(13, "com.example.call.helper", input: true, output: false)
        let callOutput = p(14, "com.example.call", input: false, output: true)
        XCTAssertEqual(tracker.update([dictation, otherOutput, call], at: 0), [])
        XCTAssertEqual(tracker.update([dictation, call, callOutput], at: 1_000), [.started(call)])
        XCTAssertEqual(tracker.update([dictation, call], at: 2_000), [])
        XCTAssertEqual(tracker.update([dictation], at: 3_000), [.stopped(call, exited: true)])
    }

    func testUnrelatedAudioProcessesCanShareAResponsibleLauncher() {
        var tracker = MicActivityTracker(filter: MicActivityFilter())
        let dictation = AudioProcess(pid: 11, bundleId: nil, runningInput: true,
                                     runningOutput: false, responsiblePid: 100)
        let call = AudioProcess(pid: 12, bundleId: nil, runningInput: true,
                                 runningOutput: true, responsiblePid: 100)
        XCTAssertEqual(tracker.update([dictation, call], at: 0), [.started(call)])
    }

    func testWebKitPlaybackOnlyQualifiesInputForTheSameOwner() {
        var tracker = MicActivityTracker(filter: MicActivityFilter())
        let capture = AudioProcess(pid: 11, bundleId: "com.apple.WebKit.GPU", runningInput: true,
                                   runningOutput: false, responsiblePid: 100)
        let otherPlayback = AudioProcess(pid: 12, bundleId: "com.apple.WebKit.GPU", runningInput: false,
                                         runningOutput: true, responsiblePid: 200)
        let playback = AudioProcess(pid: 13, bundleId: "com.apple.WebKit.GPU", runningInput: false,
                                    runningOutput: true, responsiblePid: 100)
        XCTAssertEqual(tracker.update([capture, otherPlayback], at: 0), [])
        XCTAssertEqual(tracker.update([capture, otherPlayback, playback], at: 1_000), [.started(capture)])
    }

    func testStopIsReportedWhenInputCloses() {
        var t = MicActivityTracker(filter: MicActivityFilter())
        _ = t.update([p(10, "us.zoom.xos", input: true)], at: 0)
        let changes = t.update([p(10, "us.zoom.xos", input: false, output: true)], at: 0)
        XCTAssertEqual(changes, [.stopped(p(10, "us.zoom.xos", input: true), exited: false)])
    }

    func testChromePlaybackBridgesOnlyTheJoinReset() {
        var tracker = MicActivityTracker(filter: MicActivityFilter())
        let playback = p(10, "com.google.Chrome.helper", input: false, output: true)
        let joined = p(10, "com.google.Chrome.helper", input: true, output: true)
        XCTAssertEqual(tracker.update([playback], at: 0), [], "output alone does not prompt")
        XCTAssertEqual(tracker.update([joined], at: 2_000), [.started(joined)])
        XCTAssertEqual(tracker.update([playback], at: 4_000), [], "input reset during join")
        XCTAssertEqual(tracker.update([joined], at: 8_000), [], "Chrome finished joining")
        XCTAssertEqual(tracker.update([playback], at: 9_000), [.stopped(joined, exited: false)])
    }

    func testChromeHangUpAndNextCallWithPlaybackStillRunning() {
        var tracker = MicActivityTracker(filter: MicActivityFilter())
        let playback = p(10, "com.google.Chrome.helper", input: false, output: true)
        let joined = p(10, "com.google.Chrome.helper", input: true, output: true)
        XCTAssertEqual(tracker.update([playback], at: 0), [])
        XCTAssertEqual(tracker.update([joined], at: 2_000), [.started(joined)])
        XCTAssertEqual(tracker.update([joined], at: 599_000), [])
        XCTAssertEqual(tracker.update([playback], at: 600_000), [.stopped(joined, exited: false)])
        XCTAssertEqual(tracker.update([playback], at: 1_800_000), [])
        XCTAssertEqual(tracker.update([joined], at: 1_810_000), [.started(joined)])
    }

    func testChromeJoinBridgeExpiresWithoutInputReturning() {
        var tracker = MicActivityTracker(filter: MicActivityFilter())
        let playback = p(10, "com.google.Chrome.helper", input: false, output: true)
        let joined = p(10, "com.google.Chrome.helper", input: true, output: true)
        XCTAssertEqual(tracker.update([playback], at: 0), [])
        XCTAssertEqual(tracker.update([joined], at: 60_000), [.started(joined)])
        XCTAssertEqual(tracker.update([playback], at: 62_000), [], "playback may predate the join")
        XCTAssertEqual(tracker.update([playback], at: 68_000), [.stopped(playback, exited: false)])
    }

    func testStopIsReportedAsExitWhenTheProcessLeavesTheList() {
        var t = MicActivityTracker(filter: MicActivityFilter())
        _ = t.update([p(10, "us.zoom.xos", input: true)], at: 0)
        XCTAssertEqual(t.update([], at: 0), [.stopped(p(10, "us.zoom.xos", input: true), exited: true)])
    }

    func testUnchangedReadingReportsNothing() {
        var t = MicActivityTracker(filter: MicActivityFilter())
        _ = t.update([p(10, "us.zoom.xos", input: true)], at: 0)
        XCTAssertEqual(t.update([p(10, "us.zoom.xos", input: true)], at: 0), [])
    }

    func testOwnProcessesAreExcludedByPidBundleAndFamily() {
        let f = MicActivityFilter(pids: [42], bundleIds: ["com.richos.app"])
        var t = MicActivityTracker(filter: f)
        let changes = t.update([
            p(42, "com.example.anything", input: true),       // the companion, by pid
            p(43, "com.richos.app", input: true),             // voice/dictation, by bundle
            p(44, "com.richos.app.helper", input: true),      // by family
            p(45, "com.google.Chrome.helper", input: true),   // a browser call: reported
        ], at: 0)
        XCTAssertEqual(changes, [.started(p(45, "com.google.Chrome.helper", input: true))])
    }

    /// Issue #19: "Make a video" turns the microphone on in RichOS's webview, and WebKit records it
    /// in its media process, whose pid and bundle id are not the app's. macOS holds RichOS
    /// responsible for it, so it is RichOS's own microphone use, never a call. Safari's media
    /// process (same bundle id, Safari responsible) on a call still is one.
    func testTheAppsOwnWebviewMicrophoneIsNotACall() {
        let app: Int32 = 500, safari: Int32 = 600
        var t = MicActivityTracker(filter: MicActivityFilter(pids: [app], bundleIds: ["com.richos.app"]))
        let richosVideo = AudioProcess(pid: 701, bundleId: "com.apple.WebKit.GPU", runningInput: true, runningOutput: false, responsiblePid: app)
        let safariCall = AudioProcess(pid: 702, bundleId: "com.apple.WebKit.GPU", runningInput: true, runningOutput: true, responsiblePid: safari)
        let zoom = AudioProcess(pid: 703, bundleId: "us.zoom.xos", runningInput: true, runningOutput: true, responsiblePid: 703)
        XCTAssertEqual(t.update([richosVideo], at: 0), [], "the video's microphone prompts nothing")
        XCTAssertEqual(t.update([richosVideo, safariCall, zoom], at: 1_000), [.started(safariCall), .started(zoom)])
    }

    func testChangesAreOrderedStoppedThenStartedByPid() {
        var t = MicActivityTracker(filter: MicActivityFilter())
        _ = t.update([p(5, "a", input: true), p(3, "b", input: true)], at: 0)
        let changes = t.update([p(9, "c", input: true), p(7, "d", input: true)], at: 0)
        XCTAssertEqual(changes, [
            .stopped(p(3, "b", input: true), exited: true),
            .stopped(p(5, "a", input: true), exited: true),
            .started(p(7, "d", input: true)),
            .started(p(9, "c", input: true)),
        ])
    }

    func testLineShape() {
        let started = MicActivityTracker.line(.started(p(45, "com.google.Chrome.helper", input: true)), at: 1000, app: "Google Chrome")
        XCTAssertEqual(started.compact(),
            #"{"type":"input","state":"started","at":1000,"pid":45,"bundleId":"com.google.Chrome.helper","family":"com.google.Chrome","app":"Google Chrome"}"#)
        let stopped = MicActivityTracker.line(.stopped(p(10, nil, input: true), exited: true), at: 2000, app: nil)
        XCTAssertEqual(stopped.compact(),
            #"{"type":"input","state":"stopped","exited":true,"at":2000,"pid":10,"bundleId":null,"family":null,"app":null}"#)
    }
}
