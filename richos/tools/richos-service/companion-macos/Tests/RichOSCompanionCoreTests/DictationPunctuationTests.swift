import XCTest
@testable import RichOSCompanionCore

final class DictationPunctuationTests: XCTestCase {
    // The boundary lies in the pause. Offset the labels by a model frame.
    private func transcribe(_ text: String, quiet: Bool) -> String {
        let tokens = text.split(separator: " ").map(String.init)
        var pcm = [Float](repeating: 0.12, count: tokens.count * 4000)
        let times = tokens.enumerated().map { (word: $0.element, start: Double($0.offset) * 0.25) }
        if quiet, let comma = tokens.firstIndex(where: { $0.hasSuffix(",") }) {
            let center = (comma + 1) * 4000
            pcm.replaceSubrange((center - 1800)..<(center + 1400), with: repeatElement(0, count: 3200))
        }
        return DictationPunctuation.refine(text, timings: times, audio: pcm)
    }

    func testSplitRequiresTwoIndependentClausesAndAPause() {
        let original = "We have the keys, please lock the door."
        XCTAssertEqual(transcribe(original, quiet: true), "We have the keys. Please lock the door.")
        XCTAssertEqual(transcribe(original, quiet: false), original)
        let second = "The package was delivered, both drivers are available."
        XCTAssertEqual(transcribe(second, quiet: true), "The package was delivered. Both drivers are available.")
    }

    func testKeepsSubordinateClausesDependentPhrasesAndReportedSpeech() {
        for line in [
            "Unless we have the keys, please leave the door open.",
            "We took the pass, depending on the weather.",
            "The driver arrived early, but we were ready.",
            "The driver said, please lock the door.",
            "I found a key, which opens this cabinet.",
            "Thank you very much, my good friend.",
            "Our guide was ready, you know, when we arrived."
        ] {
            XCTAssertEqual(transcribe(line, quiet: true), line)
        }
        XCTAssertEqual(DictationPunctuation.refine("The room is full, please wait outside.",
                                                  timings: [], audio: []), "The room is full, please wait outside.")
    }
}
