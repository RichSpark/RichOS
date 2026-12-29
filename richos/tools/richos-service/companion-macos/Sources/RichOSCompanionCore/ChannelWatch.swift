import Foundation

/// One side of the recording stopped or came back, said ONCE per change (not once a second).
///
/// The health tick has always written a red row when a side is starved (`MixDecision`
/// silence-fills it and the recording keeps growing), but nothing told the app: the byte-growth
/// watchdog stays quiet because the live side keeps the WAV growing. Found by the second review of
/// 2230466eb (rv-20261013T090233Z-2230466e-9d08): microphone callbacks stopped after five seconds
/// while system audio continued gave 21 red health rows and zero JSON alarms, then a normal
/// `closed`. The app needs the change to say "Only part of this meeting was recorded" instead of
/// presenting a confident complete summary (Granola PRD V4).
public enum CaptureChannel: String, Equatable {
    case microphone
    case systemAudio = "system-audio"
}

public struct ChannelChange: Equatable {
    public let channel: CaptureChannel
    /// true: the side stopped delivering audio (silence-filled from here); false: it resumed.
    public let stalled: Bool

    public init(channel: CaptureChannel, stalled: Bool) {
        self.channel = channel
        self.stalled = stalled
    }

    /// For a side that is back: the sentence that was true until now. The brief keeps it, because
    /// that part of the call is missing; whatever shows the call live takes it down.
    public var ended: String? { stalled ? nil : ChannelChange(channel: channel, stalled: true).message }

    /// The sentence the app shows and the brief carries.
    public var message: String {
        switch (channel, stalled) {
        case (.microphone, true): return "The microphone stopped sending audio; your side is silent from here."
        case (.microphone, false): return "The microphone is sending audio again."
        case (.systemAudio, true): return "System audio stopped arriving; the other side is silent from here (the permission may have been turned off)."
        case (.systemAudio, false): return "System audio is arriving again."
        }
    }
}

/// The microphone running but delivering exact digital silence: what macOS gives a process whose
/// microphone access is off. A real microphone is never exactly zero for seconds on end (its own
/// noise floor), so `seconds` of peak == 0 is said once, and said again only after sound has
/// returned. Measured 2026-10-13 (end-detection run 2): the capture's microphone side was exactly
/// zero for all 195 s while a known track played into it, and every health row said green.
///
/// ONLY A MICROPHONE THAT HAS NEVER GIVEN SOUND. Access that is off gives zeros from the first
/// sample; a microphone that has been heard and then goes digitally silent is a device gating
/// itself (the installed-app walk's virtual microphone between phrases, run 8, 2026-10-13, which
/// put a false "may be turned off" line at the top of the brief), not a missing grant.
public struct MicSilence {
    private let seconds: Int
    private var input: String?
    private var said = false
    private var warning: String?
    private var zeroTicks = 0
    private var heard = false

    public init(seconds: Int = 10) { self.seconds = seconds }

    /// One health tick's microphone peak, from the input named `input`. Returns the change to say,
    /// if any: whether it is about silence, and the earlier warning it takes back.
    public mutating func update(micPeak: Double, micRunning: Bool, input: String? = nil)
        -> (said: String, silent: Bool, cleared: String?)? {
        // Another input is judged on its own sound. This tick can still hold the former one's.
        if input != self.input {
            self.input = input
            zeroTicks = 0; heard = false; said = false
            return nil
        }
        guard micRunning else { zeroTicks = 0; return nil }
        if micPeak == 0 && heard { return nil }
        if micPeak == 0 {
            zeroTicks += 1
            if zeroTicks == seconds && !said {
                said = true
                let cleared = warning
                let silent = MicSilence.silent(input)
                warning = silent
                return (silent, true, cleared)
            }
            return nil
        }
        zeroTicks = 0
        heard = true
        if let cleared = warning {
            warning = nil
            said = false
            return (MicSilence.back, false, cleared)
        }
        return nil
    }

    /// The input is named, because a Mac can be set to one that has no sound (a video capture
    /// device) while a microphone is connected beside it.
    public static func silent(_ input: String?) -> String {
        "The microphone\(input.map { " (\($0))" } ?? "") is giving RichOS only silence; microphone access may be turned off for RichOS in System Settings."
    }
    public static let back = "The microphone is sending audio again."
}

/// Fed every health tick; returns only the changes.
public struct ChannelWatch {
    private var micDown = false
    private var systemDown = false

    public init() {}

    /// - micDown: the microphone side is starved (`MixDecision.micStarved`) or its input is not running.
    /// - systemDown: the system side is starved or the tap's IO is not running.
    public mutating func update(micDown mic: Bool, systemDown sys: Bool) -> [ChannelChange] {
        var out: [ChannelChange] = []
        if mic != micDown { out.append(ChannelChange(channel: .microphone, stalled: mic)); micDown = mic }
        if sys != systemDown { out.append(ChannelChange(channel: .systemAudio, stalled: sys)); systemDown = sys }
        return out
    }
}
