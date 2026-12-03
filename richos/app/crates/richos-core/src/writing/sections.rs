//! When the speaker explicitly changes the last sentence, keep earlier
//! independent sentences only if each is already fluent or has a safe local edit.
use super::{local, plain, structure};

fn without_opening_filler(text: &str) -> Option<String> {
    let (word, rest) = text.split_once(", ")?;
    if !matches!(
        word.to_ascii_lowercase().as_str(),
        "um" | "uh" | "erm" | "umm"
    ) {
        return None;
    }
    let mut rest = rest.to_owned();
    rest.get_mut(..1)?.make_ascii_uppercase();
    Some(rest)
}

pub(super) fn edit(text: &str) -> Option<String> {
    if text.len() > 1800 || text.contains(['\n', '"', '`']) {
        return None;
    }
    let boundaries: Vec<_> = text
        .match_indices(". ")
        .filter_map(|(i, _)| {
            text[i + 2..]
                .starts_with(char::is_uppercase)
                .then_some(i + 2)
        })
        .collect();
    if boundaries.len() > 18 {
        return None;
    }
    let mut prefix = Vec::new();
    let mut start = 0;
    for end in boundaries {
        let sentence = text[start..end].trim_end();
        let spoken = without_opening_filler(sentence);
        let raw = spoken.as_deref().unwrap_or(sentence);
        let fluent = local::short_text(raw).or_else(|| plain::edit(raw))?;
        prefix.push(fluent);
        let remaining = &text[end..];
        if let Some(repair) = structure::edit(remaining) {
            prefix.push(repair);
            return Some(prefix.join(" "));
        }
        start = end;
    }
    None
}

#[cfg(test)]
mod tests {
    use super::*;
    #[test]
    #[cfg(target_os = "macos")]
    fn independently_checks_earlier_sentences_and_preserves_every_condition_in_the_repair() {
        assert_eq!(edit("We checked the first page. Um, the notes are in a separate paragraph. Book the visit for Monday. Sorry, I mean Wednesday, if both guests can come.").as_deref(),
            Some("We checked the first page. The notes are in a separate paragraph. Book the visit for Wednesday, if both guests can come."));
        assert!(edit("Replace the new paragraph with a single word. Book the visit for Monday. Sorry, I mean Wednesday.").is_none());
        assert!(
            edit("Use CaseTool tomorrow. Book the visit for Monday. Sorry, I mean Wednesday.")
                .is_none()
        );
    }
}
