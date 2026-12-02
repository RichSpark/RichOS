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

pub(super) fn keep_introductions(original: &str, proposed: String) -> String {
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
