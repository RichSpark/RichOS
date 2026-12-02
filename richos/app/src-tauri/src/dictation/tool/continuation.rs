//! Reuse an edit started during speech only when the final recognition still
//! contains its complete input and the remaining edit has a single reading.
use std::ops::Range;

struct Token<'a> {
    text: &'a str,
    span: Range<usize>,
}

fn tokens(text: &str) -> Vec<Token<'_>> {
    let mut result = Vec::new();
    let mut chars = text.char_indices().peekable();
    while let Some((start, ch)) = chars.next() {
        if ch.is_whitespace() {
            continue;
        }
        if ch.is_alphanumeric() {
            while chars.peek().is_some_and(|(_, next)| next.is_alphanumeric()) {
                chars.next();
            }
        }
        let end = chars.peek().map_or(text.len(), |(i, _)| *i);
        result.push(Token {
            text: &text[start..end],
            span: start..end,
        });
    }
    result
}

fn integer(word: &str) -> bool {
    !word.is_empty() && word.len() <= 12 && word.bytes().all(|b| b.is_ascii_digit())
}

fn last_number_correction<'a>(tail: &'a [Token<'_>]) -> Option<&'a str> {
    let mut tail = tail;
    if tail.first().is_some_and(|t| matches!(t.text, "." | ",")) {
        tail = &tail[1..];
    }
    if tail.last().is_some_and(|t| t.text == ".") {
        tail = &tail[..tail.len() - 1];
    }
    let (value, cue) = tail.split_last()?;
    if !integer(value.text) {
        return None;
    }
    // Permit a pause after an initial interjection, never inside a number.
    let cue: Vec<_> = cue
        .iter()
        .enumerate()
        .filter(|(i, t)| *i != 1 || t.text != ",")
        .map(|(_, t)| t.text)
        .collect();
    if [
        ["make", "that"].as_slice(),
        &["now", "make", "that"],
        &["no", "make", "that"],
        &["sorry", "make", "that"],
        &["sorry", "i", "mean"],
        &["i", "mean"],
    ]
    .iter()
    .any(|pattern| {
        cue.len() == pattern.len()
            && cue
                .iter()
                .zip(*pattern)
                .all(|(a, b)| a.eq_ignore_ascii_case(b))
    }) {
        Some(value.text)
    } else {
        None
    }
}

pub(super) fn complete(partial: &str, revision: &str, original: &str) -> Option<String> {
    let prefix = tokens(partial);
    let full = tokens(original);
    if prefix.is_empty()
        || prefix.len() > full.len()
        || !prefix.iter().zip(&full).all(|(a, b)| a.text == b.text)
    {
        return None;
    }
    let tail = &full[prefix.len()..];
    if tail.is_empty() {
        return Some(revision.into());
    }
    let word = |t: &&Token<'_>| !matches!(t.text, "." | "," | "!" | "?");
    let last = prefix.iter().rfind(word)?;
    let edited = tokens(revision);
    let end = edited.iter().rfind(word)?;
    if integer(last.text) && end.text == last.text {
        let standalone = |source: &str, token: &Token<'_>| {
            source[..token.span.start]
                .chars()
                .next_back()
                .is_none_or(char::is_whitespace)
                && matches!(&source[token.span.end..], "" | ".")
        };
        if !standalone(partial, last) || !standalone(revision, end) {
            return None;
        }
        let final_number = last_number_correction(tail)?;
        let mut output = revision.to_owned();
        output.replace_range(end.span.clone(), final_number);
        return Some(output);
    }

    // A prefix can end immediately before a number, e.g. "the count was".
    // Require three unchanged trailing words in both drafts. Abbreviations,
    // question marks, units and other new content go through full cleanup.
    let (number, rest) = tail.split_first()?;
    if !integer(number.text) || !last.text.chars().all(char::is_alphabetic) {
        return None;
    }
    let anchor: Vec<_> = prefix.iter().rev().take(3).map(|t| t.text).collect();
    if anchor.len() != 3 || !anchor.iter().all(|s| s.chars().all(char::is_alphabetic)) {
        return None;
    }
    let before_end = &revision[..end.span.end];
    let edited_anchor = tokens(before_end);
    if !edited_anchor
        .iter()
        .rev()
        .take(3)
        .map(|t| t.text)
        .eq(anchor.iter().copied())
    {
        return None;
    }
    let value = match rest {
        [] => number.text,
        [t] if t.text == "." => number.text,
        _ => last_number_correction(rest)?,
    };
    let is_list_item = before_end
        .lines()
        .last()?
        .split_once(". ")
        .is_some_and(|(n, _)| integer(n));
    let closing = match &revision[end.span.end..] {
        "" | "." => {
            if is_list_item {
                ""
            } else {
                "."
            }
        }
        _ => return None,
    };
    Some(format!("{before_end} {value}{closing}"))
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn accepts_a_revision_of_the_same_words_with_different_token_spacing() {
        assert_eq!(
            complete("Please , um, go.", "Please go.", "Please, um, go.").as_deref(),
            Some("Please go.")
        );
    }

    #[test]
    fn applies_only_an_unambiguous_final_number_correction() {
        assert_eq!(
            complete("Send 42.", "Send 42.", "Send 42. No, make that 17.").as_deref(),
            Some("Send 17.")
        );
        for tail in [
            "Send 42. No, make that 17 percent.",
            "Send 42. Do not make that 17.",
            "Send 42. Make that 17.2.",
            "Send 42. Make that -17.",
            "Send 42. Make that .17.",
            "Send 43. Make that 17.",
        ] {
            assert_eq!(complete("Send 42.", "Send 42.", tail), None);
        }
        assert_eq!(
            complete("Send 4.2.", "Send 4.2.", "Send 4.2. Make that 17."),
            None
        );
        assert_eq!(
            complete("Send 42.", "Send forty two.", "Send 42. Make that 17."),
            None
        );
    }

    #[test]
    fn finishes_a_supported_number_in_its_existing_layout() {
        assert_eq!(
            complete(
                "Three. Report the units sold",
                "3. Report the units sold",
                "Three. Report the units sold 60. Sorry, I mean 70."
            )
            .as_deref(),
            Some("3. Report the units sold 70")
        );
        assert_eq!(
            complete(
                "The unit count was",
                "The unit count was.",
                "The unit count was 20."
            )
            .as_deref(),
            Some("The unit count was 20.")
        );
        assert_eq!(
            complete(
                "The unit count was",
                "The unit count fell.",
                "The unit count was 20."
            ),
            None
        );
    }
}
