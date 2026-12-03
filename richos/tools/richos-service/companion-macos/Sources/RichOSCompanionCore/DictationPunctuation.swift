import Foundation
import NaturalLanguage

/// The speech model sometimes puts a comma between two independent sentences.
/// A pause alone is ambiguous. Require both audible separation and two clauses.
public enum DictationPunctuation {
    public static func refine(_ text: String, timings: [(word: String, start: Double)], audio: [Float]) -> String {
        guard text.contains(", "), !text.contains(where: { "\"“”‘’:\n".contains($0) }) else { return text }
        var tokens = text.split(separator: " ").map(String.init)
        guard tokens == timings.map(\.word), tokens.count >= 5,
              !tokens.contains(where: { $0.hasPrefix("'") || $0.hasSuffix("'") }),
              NLLanguageRecognizer.dominantLanguage(for: text) == .english else { return text }
        let tagger = NLTagger(tagSchemes: [.lexicalClass])
        var beginning = 0
        var changed = false
        for i in 0..<(tokens.count - 1) {
            if tokens[i].last.map({ ".!?".contains($0) }) == true {
                beginning = i + 1
                continue
            }
            guard tokens[i].hasSuffix(","), i - beginning >= 2,
                  tokens[i + 1].first?.isLowercase == true,
                  pause(near: timings[i + 1].start, audio: audio) else { continue }
            let end = tokens[(i + 1)...].firstIndex { token in
                token.last.map { ",.!?".contains($0) } ?? false
            } ?? tokens.index(before: tokens.endIndex)
            let left = tokens[beginning...i].joined(separator: " ")
            let right = tokens[(i + 1)...end].joined(separator: " ")
            guard clause(left, tagger: tagger, right: false), clause(right, tagger: tagger, right: true)
                else { continue }
            tokens[i].removeLast()
            tokens[i].append(".")
            tokens[i + 1] = tokens[i + 1].prefix(1).uppercased() + tokens[i + 1].dropFirst()
            beginning = i + 1
            changed = true
        }
        return changed ? tokens.joined(separator: " ") : text
    }

    private static func clause(_ source: String, tagger: NLTagger, right: Bool) -> Bool {
        tagger.string = source
        let span = source.startIndex..<source.endIndex
        tagger.setLanguage(.english, range: span)
        let tags = tagger.tags(in: span, unit: .word, scheme: .lexicalClass, options: [.omitPunctuation, .omitWhitespace])
        guard tags.count >= 3, let first = tags.first,
              !source.hasSuffix("?"), !source.contains(where: { "\"`".contains($0) }) else { return false }
        let words = tags.map { source[$0.1].lowercased() }
        // A reporting verb can introduce quoted speech. Relative clauses, tag
        // questions and vocatives also retain the punctuation the speaker gave.
        if !right && words.contains(where: { ["say", "says", "said", "asked", "ask", "told", "replied", "wrote"].contains($0) }) {
            return false
        }
        if ["who", "whose", "which", "what", "whenever", "where", "whether", "that", "whatever"].contains(words[0]) { return false }
        if right && ((words[0] == "do" && words[1] == "not" && tags[2].0 == .verb)
            || (words[0] == "please" && tags[1].0 == .verb)) { return true }
        guard [.pronoun, .determiner, .noun].contains(first.0),
              let verb = tags.prefix(7).firstIndex(where: { $0.0 == .verb }), verb > 0,
              first.0 == .pronoun || tags[..<verb].contains(where: { $0.0 == .noun }),
              !words[verb].hasSuffix("ing") else { return false }
        return true
    }

    private static func pause(near seconds: Double, audio: [Float]) -> Bool {
        // Timings are quantized to 80 ms. Look for at least 150 ms of low
        // energy that overlaps the boundary within one quantization step.
        let frame = 160  // 10 ms at the companion's fixed 16 kHz
        guard seconds.isFinite, seconds >= 0, seconds <= Double(audio.count) / 16000 else { return false }
        let center = Int((seconds * 100).rounded())
        let start = max(0, center - 45), end = min(audio.count / frame, center + 45)
        guard end - start >= 30 else { return false }
        let energies: [Float] = (start..<end).map { index in
            let offset = index * frame
            return audio[offset..<(offset + frame)].reduce(0) { $0 + $1 * $1 } / Float(frame)
        }
        // Compare power with the local voiced level and cap the absolute
        // threshold so a loud background cannot count as a silence.
        let voiced = energies.sorted()[energies.count * 85 / 100]
        guard voiced > 0 else { return false }
        let threshold = min(0.012 * 0.012, voiced * 0.0064)
        var quiet = 0
        for (i, energy) in energies.enumerated() {
            quiet = energy < threshold ? quiet + 1 : 0
            let current = start + i
            if quiet >= 15 && current >= center - 6 && current - quiet + 1 <= center + 6 { return true }
        }
        return false
    }
}
