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

fn clean_words(text: &str) -> Vec<Token<'_>> {
    tokens(text)
        .into_iter()
        .filter(|t| t.text.chars().all(char::is_alphabetic))
        .collect()
}

fn phrase_change(partial: &str, revision: &str, added: &str) -> Option<String> {
    let old: Vec<_> = partial.split_whitespace().rev().take(8).collect();
    let left = old.into_iter().rev().collect::<Vec<_>>().join(" ");
    // A recognizer often inserts a period immediately before "no wait".
    // Only the final sentence is eligible for replacement.
    let left = left.trim_end_matches(['.', ',']).rsplit('.').next()?.trim();
    let joined = format!("{left} {added}");
    if !joined
        .chars()
        .all(|c| c.is_ascii_alphabetic() || " ,.".contains(c))
    {
        return None;
    }
    let corrected = richos_core::writing::retract_ending(&joined);
    if corrected == joined {
        return None;
    }
    let old = clean_words(left);
    let new = clean_words(&corrected);
    let added_words = clean_words(added);
    let same = old
        .iter()
        .zip(&new)
        .take_while(|(a, b)| a.text.eq_ignore_ascii_case(b.text))
        .count();
    let removed = &old[same..];
    let replacement = &new[same..];
    if removed.is_empty()
        || removed.len() > 5
        || replacement.is_empty()
        || replacement.len() > 6
        || removed.iter().chain(replacement).any(|t| {
            matches!(
                t.text.to_ascii_lowercase().as_str(),
                "no" | "not" | "unless" | "if" | "never" | "instead" | "or" | "sorry" | "actually"
            )
        })
        || !replacement
            .iter()
            .rev()
            .zip(added_words.iter().rev())
            .all(|(a, b)| a.text.eq_ignore_ascii_case(b.text))
        || replacement.len() > added_words.len()
    {
        return None;
    }
    let line = revision.lines().last()?;
    let rendered = clean_words(line);
    let dest = rendered.get(rendered.len().checked_sub(removed.len())?..)?;
    if !dest
        .iter()
        .zip(removed)
        .all(|(a, b)| a.text.eq_ignore_ascii_case(b.text))
    {
        return None;
    }
    let cut = &line[dest.first()?.span.start..dest.last()?.span.end];
    if !cut.chars().all(|c| c.is_alphabetic() || c == ' ') {
        return None;
    }
    let ending = &line[dest.last()?.span.end..];
    if !matches!(ending, "" | "." | "?") {
        return None;
    }
    let last_line_offset = revision.len() - line.len();
    let replacement = &corrected[replacement.first()?.span.start..replacement.last()?.span.end];
    Some(format!(
        "{}{replacement}{ending}",
        &revision[..last_line_offset + dest.first()?.span.start]
    ))
}

fn unchanged_phrase(partial: &str, revision: &str, added: &str) -> Option<String> {
    // The editor must have retained the words leading into this phrase. Preserve
    // an existing question mark or list fragment when extending its last line.
    let last_line = revision.lines().last()?;
    let raw_end = clean_words(partial);
    let edited_end = clean_words(last_line);
    if raw_end.len() < 3
        || edited_end.len() < 3
        || !partial.ends_with(char::is_alphabetic)
        || !raw_end
            .iter()
            .rev()
            .zip(edited_end.iter().rev())
            .take(3)
            .all(|(a, b)| a.text.eq_ignore_ascii_case(b.text))
    {
        return None;
    }
    let added = added.trim();
    let plain = added.trim_end_matches(['.', '?', '!']);
    let words: Vec<_> = plain.split_whitespace().collect();
    if !(2..=12).contains(&words.len())
        || !matches!(
            words[0],
            "for"
                | "to"
                | "by"
                | "with"
                | "without"
                | "from"
                | "at"
                | "in"
                | "on"
                | "of"
                | "if"
                | "unless"
                | "before"
                | "after"
                | "when"
                | "because"
        )
    {
        return None;
    }
    if words.iter().any(|w| {
        !w.bytes().all(|b| b.is_ascii_lowercase())
            || matches!(
                *w,
                "um" | "uh"
                    | "erm"
                    | "actually"
                    | "sorry"
                    | "instead"
                    | "mean"
                    | "scratch"
                    | "quote"
                    | "paragraph"
                    | "period"
                    | "comma"
                    | "spelled"
                    | "bullet"
                    | "numbered"
            )
    }) || words.windows(2).any(|w| w[0] == w[1])
    {
        return None;
    }
    let end = edited_end.last()?.span.end;
    let old_ending = &last_line[end..];
    if !matches!(old_ending, "" | "." | "?" | "!") {
        return None;
    }
    let terminal = if matches!(old_ending, "?" | "!")
        || last_line.split_once(". ").is_some_and(|(n, _)| integer(n))
    {
        old_ending
    } else {
        &added[plain.len()..]
    };
    Some(format!(
        "{} {plain}{terminal}",
        &revision[..revision.len() - old_ending.len()]
    ))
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

    let added = &original[tail.first()?.span.start..];
    if let Some(text) = phrase_change(partial, revision, added)
        .or_else(|| unchanged_phrase(partial, revision, added))
    {
        return Some(text);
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
    fn follows_an_explicit_day_or_object_correction() {
        assert_eq!(
            complete(
                "Book it on Friday.",
                "Book it on Friday.",
                "Book it on Friday. Actually, make it Monday."
            )
            .as_deref(),
            Some("Book it on Monday.")
        );
        assert_eq!(
            complete(
                "Please bring the orange crate.",
                "Bring the orange crate.",
                "Please bring the orange crate. No wait, the blue crate."
            )
            .as_deref(),
            Some("Bring the blue crate.")
        );
        assert_eq!(
            complete(
                "Please bring the orange crate.",
                "Bring the box.",
                "Please bring the orange crate. No wait, the blue crate."
            ),
            None
        );
    }

    #[test]
    fn adds_an_unchanged_clause_in_the_existing_question_or_list() {
        assert_eq!(
            complete(
                "Can you check the invoice",
                "Can you check the invoice?",
                "Can you check the invoice before the meeting."
            )
            .as_deref(),
            Some("Can you check the invoice before the meeting?")
        );
        assert_eq!(
            complete(
                "two share the report",
                "2. Share the report",
                "two share the report with the review board."
            )
            .as_deref(),
            Some("2. Share the report with the review board")
        );
        assert_eq!(
            complete(
                "Can you check the invoice",
                "Can you check the invoice?",
                "Can you check the invoice before Friday, actually after Friday."
            ),
            None
        );
        assert_eq!(
            complete(
                "Please check the total",
                "Please review the amount.",
                "Please check the total before the meeting."
            ),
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
