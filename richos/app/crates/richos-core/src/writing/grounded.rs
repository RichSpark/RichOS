//! Formatting supported by both the spoken words and the edited passage.
use crate::spoken::levenshtein;

struct Word<'a> {
    key: String,
    start: usize,
    end: usize,
    surface: &'a str,
}

// The verb takes two words. The colloquial noun, a title, an identifier
// and an explicit spelling request can legitimately use the single word.
pub(super) fn phrase_spacing(original: &str, mut text: String) -> String {
    if !(text.contains("nevermind") || text.contains("Nevermind"))
        || !original.to_ascii_lowercase().contains("nevermind")
        || original.to_ascii_lowercase().contains("one word")
        || [original, &text]
            .iter()
            .any(|s| s.contains(['`', '"', '“', '”', '/', '@', '_']))
        || words(original).iter().any(|w| {
            matches!(
                w.key.as_str(),
                "spell"
                    | "spelling"
                    | "spelled"
                    | "literal"
                    | "verbatim"
                    | "quote"
                    | "filename"
                    | "album"
                    | "title"
                    | "username"
                    | "hashtag"
                    | "identifier"
            )
        })
    {
        return text;
    }
    let tokens = words(&text);
    let mut spaces = Vec::new();
    for (i, word) in tokens.iter().enumerate() {
        if !matches!(word.surface, "nevermind" | "Nevermind") {
            continue;
        }
        let before = &text[..word.start];
        let after = &text[word.end..];
        if before.ends_with(|c: char| !c.is_whitespace())
            || after.starts_with(|c: char| !c.is_whitespace() && !".,!?;:".contains(c))
        {
            continue;
        }
        let previous = i.checked_sub(1).map(|j| tokens[j].key.as_str());
        let next = tokens.get(i + 1).map(|w| w.key.as_str());
        let phrase = word.surface == "nevermind"
            && matches!(previous, Some("phrase" | "expression" | "idiom"));
        let imperative = (before.is_empty()
            || before.trim_end().ends_with(['.', '!', '?'])
            || matches!(previous, Some("please" | "oh")))
            && (matches!(
                next,
                Some("about" | "what" | "that" | "the" | "how" | "why" | "it")
            ) || after.trim().chars().all(|c| ".!?".contains(c)));
        if phrase || imperative {
            spaces.push(word.start + "never".len());
        }
    }
    for at in spaces.into_iter().rev() {
        text.insert(at, ' ');
    }
    text
}

#[test]
fn verb_spacing_respects_nouns_titles_literals_and_identifiers() {
    for (raw, expected) in [
        (
            "Explain the phrase nevermind.",
            "Explain the phrase never mind.",
        ),
        (
            "Nevermind about the tickets.",
            "Never mind about the tickets.",
        ),
        ("Oh, nevermind.", "Oh, never mind."),
        ("Pay that no nevermind.", "Pay that no nevermind."),
        ("Play the album Nevermind.", "Play the album Nevermind."),
        ("Type nevermind as one word.", "Type nevermind as one word."),
        ("The phrase `nevermind`.", "The phrase `nevermind`."),
        ("Open nevermind.txt.", "Open nevermind.txt."),
    ] {
        let result = super::format_automatic(raw, raw.into());
        assert_eq!(result, expected);
        assert_eq!(super::format_automatic(raw, result), expected);
    }
}

fn words(text: &str) -> Vec<Word<'_>> {
    let mut offset = 0;
    text.split_whitespace()
        .filter_map(|chunk| {
            let start = offset + text[offset..].find(chunk)?;
            offset = start + chunk.len();
            let spelling =
                chunk.trim_matches(|c: char| !c.is_alphanumeric() && c != '-' && c != '\'');
            if spelling.is_empty() {
                return None;
            }
            let start = start + chunk.find(spelling)?;
            Some(Word {
                key: spelling.to_lowercase(),
                start,
                end: start + spelling.len(),
                surface: spelling,
            })
        })
        .collect()
}

fn connector(words: &[Word<'_>]) -> Option<usize> {
    [
        &["specifically"][..],
        &["namely"],
        &["especially"],
        &["particularly"],
        &["including"],
        &["such", "as"],
        &["in", "particular"],
        &["focusing", "on"],
        &["looking", "at"],
        &["with", "a", "focus", "on"],
        &["with", "particular", "attention", "to"],
    ]
    .iter()
    .find_map(|phrase| {
        words
            .get(..phrase.len())?
            .iter()
            .map(|w| w.key.as_str())
            .eq(phrase.iter().copied())
            .then_some(phrase.len())
    })
}

// An editor can carry "let's" from one request into the next, turning
// a direct instruction into an offer. Require a unique three-word match
// immediately after the same connective in the original speech.
fn keep_direct_requests(original: &str, mut proposed: String) -> String {
    if !proposed.contains("let's") && !proposed.contains("let’s") {
        return proposed;
    }
    let input = words(original);
    let output = words(&proposed);
    let mut removals = Vec::new();
    for clause in output.windows(5) {
        if !matches!(clause[0].key.as_str(), "and" | "then" | "but")
            || !matches!(clause[1].key.as_str(), "let's" | "let’s")
            || !proposed[clause[0].end..clause[1].start]
                .chars()
                .all(char::is_whitespace)
            || !proposed[clause[1].end..clause[2].start]
                .chars()
                .all(char::is_whitespace)
        {
            continue;
        }
        let mut matches = input
            .windows(3)
            .enumerate()
            .filter(|(_, phrase)| phrase.iter().zip(&clause[2..]).all(|(a, b)| a.key == b.key));
        let Some((i, _)) = matches.next() else {
            continue;
        };
        if i > 0 && input[i - 1].key == clause[0].key && matches.next().is_none() {
            removals.push(clause[1].start..clause[2].start);
        }
    }
    for range in removals.into_iter().rev() {
        proposed.replace_range(range, "");
    }
    proposed
}

pub(super) fn keep_introductions(original: &str, proposed: String) -> String {
    let proposed = keep_direct_requests(original, proposed);
    if !original.contains(',') || !proposed.contains(',') {
        return proposed;
    }
    let input = words(original);
    let output = words(&proposed);
    let mut edits = Vec::new();
    for i in 2..input.len() {
        let Some(n) = connector(&input[i..]) else {
            continue;
        };
        let Some(first) = input.get(i + n) else {
            continue;
        };
        if original[input[i - 1].end..input[i].start].trim() != "," || first.key.len() < 3 {
            continue;
        }
        let mut matches = (2..output.len()).filter(|&j| {
            input[i - 2].key == output[j - 2].key
                && input[i - 1].key == output[j - 1].key
                && proposed[output[j - 1].end..output[j].start].trim() == ","
        });
        let Some(j) = matches.next() else {
            continue;
        };
        if matches.next().is_some() {
            continue;
        }
        let Some(m) = connector(&output[j..]) else {
            continue;
        };
        let Some(entity) = output.get(j + m) else {
            continue;
        };
        if !entity.surface.starts_with(char::is_uppercase)
            || (first.key != entity.key
                && (first.key.len() < 4 || levenshtein(&first.key, &entity.key) > 1))
        {
            continue;
        }
        let heard = &original[input[i].start..input[i + n - 1].end];
        if heard.eq_ignore_ascii_case(&proposed[output[j].start..output[j + m - 1].end]) {
            continue;
        }
        if heard.bytes().all(|c| c.is_ascii_alphabetic() || c == b' ') {
            edits.push((output[j].start..output[j + m - 1].end, heard));
        }
    }
    if edits.is_empty() {
        return proposed;
    }
    edits.sort_by_key(|(range, _)| range.start);
    edits.dedup_by_key(|(range, _)| range.start);
    let mut result = proposed;
    for (range, heard) in edits.into_iter().rev() {
        result.replace_range(range, heard);
    }
    result
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn preserves_direct_requests_only_when_the_same_words_identify_one_instruction() {
        let edited = "Let's check the logs. Then let's send the final report.";
        assert_eq!(
            keep_introductions(
                "Let's check the logs and then send the final report.",
                edited.into()
            ),
            "Let's check the logs. Then send the final report."
        );
        for original in [
            edited,
            "Then send the final report. Actually, then let's send the final report.",
            "Then request the final report.",
            "We can send the final report.",
        ] {
            assert_eq!(keep_introductions(original, edited.into()), edited);
        }
        assert_eq!(
            keep_introductions(
                "Take notes and list the main risks.",
                "Take notes. And let’s list the main risks.".into()
            ),
            "Take notes. And list the main risks."
        );
    }

    #[test]
    fn keeps_the_actual_spoken_connector_next_to_a_named_example() {
        assert_eq!(
            keep_introductions(
                "Use native libraries, namely Sequelite and DuckDB.",
                "Use native libraries, focusing on Sequelite and DuckDB.".into()
            ),
            "Use native libraries, namely Sequelite and DuckDB."
        );
        assert_eq!(
            keep_introductions(
                "Visit the gardens, especially Kew and Wisley.",
                "Visit the gardens, in particular Kew and Wisley.".into()
            ),
            "Visit the gardens, especially Kew and Wisley."
        );
        for (raw, edited) in [
            (
                "Read their paper, especially the abstract.",
                "Read their paper, focusing on Example Two.",
            ),
            (
                "Visit the gardens, especially Kew. Actually, use Wisley instead.",
                "Visit the gardens, focusing on Wisley.",
            ),
            (
                "Consider the paint, namely blue.",
                "Consider the paint, especially blue.",
            ),
        ] {
            assert_eq!(keep_introductions(raw, edited.to_owned()), edited);
        }
    }
}
