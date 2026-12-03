//! Keep spoken list introductions when the editor corrected a nearby name.
use crate::spoken::levenshtein;

struct Word<'a> {
    key: String,
    start: usize,
    end: usize,
    surface: &'a str,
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

// A short, connected introduction to a numbered list can finish the opening
// paragraph. Preserve existing layout and explicit spoken breaks.
fn keep_list_lead_attached(original: &str, mut proposed: String) -> String {
    let Some((before, _)) = proposed.split_once("\n1. ") else {
        return proposed;
    };
    let Some((opening, lead)) = before.trim_end().split_once("\n\n") else {
        return proposed;
    };
    if original.contains(['\r', '\n'])
        || opening.contains(['\r', '\n'])
        || !opening.ends_with(['.', '!', '?'])
        || !lead.ends_with(':')
        || lead.contains(['\r', '\n', '.', '!', '?'])
    {
        return proposed;
    }
    let cue = words(lead);
    if !(3..=12).contains(&cue.len()) || !matches!(cue[0].key.as_str(), "and" | "then" | "also") {
        return proposed;
    }
    let input = words(original);
    if input.iter().any(|w| {
        matches!(
            w.key.as_str(),
            "paragraph" | "line" | "newline" | "break" | "section"
        )
    }) {
        return proposed;
    }
    let matches = input
        .windows(cue.len())
        .filter(|span| span.iter().zip(&cue).all(|(a, b)| a.key == b.key))
        .take(2)
        .count();
    if matches == 1 {
        let start = opening.len();
        proposed.replace_range(start..start + 2, " ");
    }
    proposed
}

pub(super) fn keep_introductions(original: &str, proposed: String) -> String {
    let proposed = keep_list_lead_attached(original, keep_direct_requests(original, proposed));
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
    fn a_connected_list_lead_stays_in_its_paragraph_unless_the_speaker_requests_layout() {
        let edited = "Check the site.\n\nThen review these items:\n1. Links\n2. Images";
        let spoken = "Check the site and then review these items. One links, two images.";
        assert_eq!(
            keep_introductions(spoken, edited.into()),
            edited.replace("\n\n", " ")
        );
        for raw in [
            "Check the site. New paragraph. Then review these items. One links, two images.",
            "Check the site.\n\nThen review these items. One links, two images.",
            "Check the site. The following is a new topic. One links, two images.",
        ] {
            assert_eq!(keep_introductions(raw, edited.into()), edited);
        }
        let prose = "Check the site.\n\nThen review these items tomorrow.";
        assert_eq!(keep_introductions(spoken, prose.into()), prose);
    }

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
