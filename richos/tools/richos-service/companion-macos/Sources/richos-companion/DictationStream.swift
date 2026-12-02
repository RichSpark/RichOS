import AVFoundation
import FluidAudio
import Foundation

private let dictationModel = AsrModelVersion.ultra

func prepareDictationModels() async throws {
    if ProcessInfo.processInfo.environment["RICHOS_DICTATION_PARAKEET_DIR"] != nil { return }
    let directory = AsrModels.defaultCacheDirectory(for: dictationModel)
    if !AsrModels.modelsExist(at: directory, version: dictationModel) {
        _ = try await AsrModels.download(version: dictationModel)
    }
}

/// Read 16 kHz mono Float32 PCM. Only a successful finish emits text. The
/// caller checks the consumed sample count against the recording before use.
func transcribeDictationStream(updates: Bool) async throws {
    let models: AsrModels
    if let path = ProcessInfo.processInfo.environment["RICHOS_DICTATION_PARAKEET_DIR"] {
        models = try AsrModels.loadLocal(from: URL(fileURLWithPath: path), version: dictationModel)
    } else {
        let directory = AsrModels.defaultCacheDirectory(for: dictationModel)
        guard AsrModels.modelsExist(at: directory, version: dictationModel) else {
            throw CocoaError(.fileNoSuchFile)
        }
        models = try await AsrModels.loadFromCache(version: dictationModel)
    }
    let manager = SlidingWindowAsrManager(config: SlidingWindowAsrConfig(
        chunkSeconds: 2, hypothesisChunkSeconds: 1, leftContextSeconds: 2,
        rightContextSeconds: 1, minContextForConfirmation: 6))
    try await manager.loadModels(models)
    try await manager.startStreaming()
    guard let format = AVAudioFormat(standardFormatWithSampleRate: 16000, channels: 1)
        else { throw CocoaError(.coderInvalidValue) }
    let input = FileHandle.standardInput
    var received = 0
    var pending = Data()
    var nextUpdate = 0
    var lastDraft = ""
    while let bytes = try input.read(upToCount: 12800), !bytes.isEmpty {
        pending.append(bytes)
        let count = pending.count / MemoryLayout<Float>.size
        if count == 0 { continue }
        guard let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(count)),
              let channel = buffer.floatChannelData?[0] else { throw CocoaError(.coderInvalidValue) }
        let size = count * MemoryLayout<Float>.size
        pending.prefix(size).withUnsafeBytes { data in
            _ = memcpy(channel, data.baseAddress!, size)
        }
        pending.removeFirst(size)
        buffer.frameLength = AVAudioFrameCount(count)
        received += count
        await manager.streamAudio(buffer)
        if updates && received >= nextUpdate {
            nextUpdate = received + 3200
            let confirmed = await manager.confirmedTranscript
            let live = await manager.volatileTranscript
            let draft = [confirmed, live].filter { !$0.isEmpty }.joined(separator: " ")
            if !draft.isEmpty && draft != lastDraft && draft.utf8.count <= 48_000 {
                lastDraft = draft
                var line = try JSONSerialization.data(withJSONObject: ["text": draft])
                line.append(10)
                try FileHandle.standardOutput.write(contentsOf: line)
            }
        }
    }
    guard pending.isEmpty else { throw CocoaError(.fileReadCorruptFile) }
    let text = try await manager.finish()
    let response = try JSONSerialization.data(withJSONObject: ["samples": received, "text": text])
    try FileHandle.standardOutput.write(contentsOf: response)
}
