// guest-input.swift NAME UID: a sound input that appears in the GUEST and goes when this program is told to stop.
//
// A public aggregate device called NAME over the installed device UID, standing in for a microphone
// plugged in while an app is running (silent-input-walk.py). It exists until SIGTERM or SIGINT.
// Never run on a person's own Mac: every app there would list it.
import CoreAudio
import Foundation

let arguments = CommandLine.arguments
guard arguments.count == 3 else {
    FileHandle.standardError.write(Data("usage: guest-input NAME UID\n".utf8))
    exit(2)
}
var device = AudioObjectID(kAudioObjectUnknown)
let description: [String: Any] = [
    kAudioAggregateDeviceNameKey: arguments[1],
    kAudioAggregateDeviceUIDKey: "guest-input-" + arguments[1],
    kAudioAggregateDeviceSubDeviceListKey: [[kAudioSubDeviceUIDKey: arguments[2]]],
]
let status = AudioHardwareCreateAggregateDevice(description as CFDictionary, &device)
guard status == noErr else {
    FileHandle.standardError.write(Data("not created (OSStatus \(status))\n".utf8))
    exit(1)
}
print("\(arguments[1]) is connected")
var sources: [DispatchSourceSignal] = []
for number in [SIGTERM, SIGINT] {
    signal(number, SIG_IGN)
    let source = DispatchSource.makeSignalSource(signal: number, queue: .main)
    source.setEventHandler {
        AudioHardwareDestroyAggregateDevice(device)
        exit(0)
    }
    source.resume()
    sources.append(source)
}
dispatchMain()
