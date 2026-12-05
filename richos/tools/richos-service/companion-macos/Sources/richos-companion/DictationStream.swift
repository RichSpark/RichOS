import AVFoundation
import CryptoKit
import FluidAudio
import Foundation
import RichOSCompanionCore

private let dictationModel = AsrModelVersion.ultra

private let dictationRevision = "95eaa59a39d4394f047a4dc5cce480388a60d1b6"

private func dictationModelDirectory() -> URL {
    ModelRegistry.revisionOverrides = ["FluidInference/parakeet-ultra-coreml": dictationRevision]
    return FileManager.default.homeDirectoryForCurrentUser
        .appendingPathComponent(".config/richos/models/parakeet")
        .appendingPathComponent(dictationRevision)
        .appendingPathComponent(AsrModels.defaultCacheDirectory(for: dictationModel).lastPathComponent)
}

// The SDK's vocabulary fallback uses its default revision. Install the
// vocabulary from the same immutable revision as the acoustic weights.
private func prepareDictationVocabulary(in directory: URL) async throws {
    let name = "parakeet_vocab.json"
    let file = directory.appendingPathComponent(name)
    let expected = "7ec60e05f1b24480736ec0eed40900f4626bce1fa9a60fd700ec7e2a59198735"
    func verified(_ bytes: Data) -> Bool {
        SHA256.hash(data: bytes).map { String(format: "%02x", $0) }.joined() == expected
    }
    if let data = try? Data(contentsOf: file), verified(data) { return }
    let url = try ModelRegistry.resolveModel("FluidInference/parakeet-ultra-coreml", name, revision: dictationRevision)
    let (data, response) = try await URLSession.shared.data(from: url)
    guard (response as? HTTPURLResponse)?.statusCode == 200, verified(data) else {
        throw CocoaError(.fileReadCorruptFile)
    }
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    try data.write(to: file, options: .atomic)
}

func prepareDictationModels() async throws {
    if ProcessInfo.processInfo.environment["RICHOS_DICTATION_PARAKEET_DIR"] != nil { return }
    let directory = dictationModelDirectory()
    try await prepareDictationVocabulary(in: directory)
    if !AsrModels.modelsExist(at: directory, version: dictationModel) {
        _ = try await AsrModels.download(to: directory, version: dictationModel)
    }
}

private func loadDictationModels() async throws -> AsrModels {
    if let path = ProcessInfo.processInfo.environment["RICHOS_DICTATION_PARAKEET_DIR"] {
        return try AsrModels.loadLocal(from: URL(fileURLWithPath: path), version: dictationModel)
    } else {
        let directory = dictationModelDirectory()
        guard AsrModels.modelsExist(at: directory, version: dictationModel) else {
            throw CocoaError(.fileNoSuchFile)
        }
        return try await AsrModels.load(from: directory, version: dictationModel)
    }
}

// Framed mode keeps the weights resident. A zero sample count closes one
// utterance. All other commands continue to use one raw stream through EOF.
private func readExactly(_ count: Int, from input: FileHandle) throws -> Data? {
    var data = Data()
    while data.count < count {
        guard let part = try input.read(upToCount: count - data.count), !part.isEmpty else {
            if data.isEmpty { return nil }
            throw CocoaError(.fileReadCorruptFile)
        }
        data.append(part)
    }
    return data
}

private func sendPacket(_ value: [String: Any]) throws {
    var line = try JSONSerialization.data(withJSONObject: value)
    line.append(10)
    try FileHandle.standardOutput.write(contentsOf: line)
}

func transcribeDictationStream(updates: Bool, standby: Bool, sessions: Bool) async throws {
    if standby || sessions { try await prepareDictationModels() }
    let models = try await loadDictationModels()
    let whole = AsrManager(config: ASRConfig(tdtConfig: TdtConfig(blankId: models.version.blankId),
        encoderHiddenSize: models.version.encoderHiddenSize))
    try await whole.loadModels(models)
    var first = true
    repeat {
        let open = try await transcribeSession(models: models, whole: whole, updates: updates,
            sessions: sessions, announce: first && (standby || sessions))
        first = false
        if !open { return }
    } while sessions
}

private func transcribeSession(models: AsrModels, whole: AsrManager, updates: Bool, sessions: Bool, announce: Bool) async throws -> Bool {
    let manager = SlidingWindowAsrManager(config: SlidingWindowAsrConfig(
        chunkSeconds: 2, hypothesisChunkSeconds: 1, leftContextSeconds: 2,
        rightContextSeconds: 1, minContextForConfirmation: 6))
    try await manager.loadModels(models)
    try await manager.startStreaming()
    if announce { try sendPacket(sessions ? ["ready": true] : ["cached": true]) }
    guard let format = AVAudioFormat(standardFormatWithSampleRate: 16000, channels: 1)
        else { throw CocoaError(.coderInvalidValue) }
    let input = FileHandle.standardInput
    var received = 0
    var pending = Data()
    // One uninterrupted pass on short speech resolves artificial word or
    // sentence breaks introduced by overlapping live windows.
    let maxWholeSamples = 24 * 16_000
    var completeAudio: [Float] = []
    var nextUpdate = 0
    var lastDraft = ""
    while true {
        let bytes: Data
        if sessions {
            guard let header = try readExactly(4, from: input) else { return false }
            let count = header.withUnsafeBytes { Int(UInt32(littleEndian: $0.loadUnaligned(as: UInt32.self))) }
            if count == 0 { break }
            guard count <= 16_384, let frame = try readExactly(count * 4, from: input) else {
                throw CocoaError(.fileReadCorruptFile)
            }
            bytes = frame
        } else {
            guard let frame = try input.read(upToCount: 12800), !frame.isEmpty else { break }
            bytes = frame
        }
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
        if received <= maxWholeSamples {
            completeAudio.append(contentsOf: UnsafeBufferPointer(start: channel, count: count))
        } else if !completeAudio.isEmpty {
            completeAudio.removeAll(keepingCapacity: false)
        }
        await manager.streamAudio(buffer)
        if updates && received >= nextUpdate {
            nextUpdate = received + 3200
            let confirmed = await manager.confirmedTranscript
            let live = await manager.volatileTranscript
            let draft = [confirmed, live].filter { !$0.isEmpty }.joined(separator: " ")
            if !draft.isEmpty && draft != lastDraft && draft.utf8.count <= 48_000 {
                lastDraft = draft
                try sendPacket(["text": draft, "partial_samples": received])
            }
        }
    }
    guard pending.isEmpty else { throw CocoaError(.fileReadCorruptFile) }
    let liveText = try await manager.finish()
    var text = liveText
    var wholeUtterance = false
    if completeAudio.count >= 3 * 16_000 {
        var state = TdtDecoderState.make(decoderLayers: await whole.decoderLayerCount)
        if let final = try? await whole.transcribe(completeAudio, decoderState: &state),
           final.confidence >= 0.75, !final.text.isEmpty,
           final.text.split(whereSeparator: \.isWhitespace).count * 4 >= liveText.split(whereSeparator: \.isWhitespace).count * 3 {
            let timings = buildWordTimings(from: final.tokenTimings ?? []).map { (word: $0.word, start: $0.startTime) }
            text = DictationPunctuation.refine(final.text, timings: timings, audio: completeAudio)
            wholeUtterance = true
        }
    }
    try sendPacket(["samples": received, "text": text, "whole_utterance": wholeUtterance])
    return true
}
