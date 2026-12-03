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
        || !richos_core::writing::short_replacement(replacement.iter().map(|t| t.text))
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

/// A completed list draft may precede one more explicitly numbered item.
/// Ground the boundary in the last item and accept a single clean fragment.
fn next_list_item(
    partial: &str,
    revision: &str,
    original: &str,
    tail: &[Token<'_>],
) -> Option<String> {
    let mut lines = revision.lines().rev();
    let (number, last_item) = lines.next()?.split_once(". ")?;
    let number: usize = number.parse().ok()?;
    if !(1..=9).contains(&number) || !last_item.ends_with(char::is_alphanumeric) {
        return None;
    }
    for expected in (1..number).rev() {
        if !lines.next()?.starts_with(&format!("{expected}. ")) {
            return None;
        }
    }
    if !lines.next()?.trim_end().ends_with(':') {
        return None;
    }
    let source_end = clean_words(partial);
    let edited_end = clean_words(last_item);
    if source_end.len() < 3
        || edited_end.len() < 3
        || !source_end
            .iter()
            .rev()
            .zip(edited_end.iter().rev())
            .take(3)
            .all(|(a, b)| a.text.eq_ignore_ascii_case(b.text))
    {
        return None;
    }

    let lower = |t: &Token<'_>| t.text.to_ascii_lowercase();
    let mut rest = tail;
    if rest
        .first()
        .is_some_and(|t| matches!(t.text, "." | "," | ";"))
    {
        rest = &rest[1..];
    }
    if rest
        .first()
        .is_some_and(|t| t.text.eq_ignore_ascii_case("and"))
    {
        rest = &rest[1..];
    }
    let (marker, mut item) = rest.split_first()?;
    const CARDINAL: [&str; 10] = [
        "one", "two", "three", "four", "five", "six", "seven", "eight", "nine", "ten",
    ];
    const ORDINAL: [&str; 10] = [
        "first", "second", "third", "fourth", "fifth", "sixth", "seventh", "eighth", "ninth",
        "tenth",
    ];
    let punctuated = item
        .first()
        .is_some_and(|t| matches!(t.text, "." | "," | ":"));
    let next = number + 1;
    if marker.text.parse::<usize>().ok() != Some(next)
        && lower(marker) != ORDINAL[number]
        && !(punctuated && lower(marker) == CARDINAL[number])
    {
        return None;
    }
    if punctuated {
        item = &item[1..];
    } else if integer(marker.text)
        && !matches!(
            lower(item.first()?).as_str(),
            "how" | "what" | "when" | "where" | "which" | "who" | "why" | "whether"
        )
    {
        return None;
    }
    let mut fragment = Vec::new();
    for (i, t) in item.iter().enumerate() {
        if integer(t.text) {
            let after = &item[i + 1..];
            match after {
                [] => fragment.push(t.text),
                [end] if end.text == "." => fragment.push(t.text),
                _ => fragment.push(last_number_correction(after)?),
            }
            break;
        }
        if matches!(t.text, "." | "?" | "!") && i + 1 == item.len() {
            break;
        }
        if !t.text.bytes().all(|c| c.is_ascii_alphabetic())
            || [
                "sorry",
                "actually",
                "instead",
                "scratch",
                "mean",
                "um",
                "uh",
                "erm",
                "quote",
                "paragraph",
                "comma",
                "bullet",
                "number",
                "namely",
            ]
            .contains(&lower(t).as_str())
            || (i > 0 && t.text.starts_with(char::is_uppercase))
        {
            return None;
        }
        // All ordinary words must be separated by whitespace in the source.
        if i > 0
            && !original[item[i - 1].span.end..t.span.start]
                .chars()
                .all(char::is_whitespace)
        {
            return None;
        }
        fragment.push(t.text);
    }
    if !(2..=18).contains(&fragment.len())
        || fragment.windows(2).any(|w| w[0].eq_ignore_ascii_case(w[1]))
    {
        return None;
    }
    let mut fragment = fragment.join(" ");
    fragment.get_mut(..1)?.make_ascii_uppercase();
    Some(format!("{revision}\n{next}. {fragment}"))
}

/// A provider can finish while the speaker is halfway through an explicitly
/// numbered item. Rebuild that item from final speech using the same checks
/// as a newly added list item. All earlier rows and the partial row must agree.
fn finish_list_fragment(
    prefix: &[Token<'_>],
    full: &[Token<'_>],
    revision: &str,
    original: &str,
) -> Option<String> {
    let (earlier, row) = revision.rsplit_once('\n')?;
    let (_, fragment) = row.split_once(". ")?;
    if !(2..=18).contains(&fragment.split_whitespace().count())
        || !fragment.ends_with(char::is_alphabetic)
    {
        return None;
    }
    let first = prefix.len().saturating_sub(22);
    for i in first..prefix.len() {
        if !matches!(full[i].text, "." | "," | ";" | "and")
            && !integer(full[i].text)
            && ![
                "second", "third", "fourth", "fifth", "sixth", "seventh", "eighth", "ninth",
                "tenth", "two", "three", "four", "five", "six", "seven", "eight", "nine", "ten",
            ]
            .iter()
            .any(|marker| full[i].text.eq_ignore_ascii_case(marker))
        {
            continue;
        }
        let before = original[..full[i].span.start].trim_end();
        if let Some(finished) = next_list_item(before, earlier, original, &full[i..]) {
            if finished
                .strip_prefix(revision)
                .is_some_and(|extra| extra.starts_with(' '))
            {
                return Some(finished);
            }
        }
    }
    None
}

/// A draft may end in the middle of "no, make that ...". The earlier
/// revision must still end in the old number. Only a complete new value in
/// the final audio can replace it.
fn complete_pending_number(
    prefix: &[Token<'_>],
    full: &[Token<'_>],
    revision: &str,
) -> Option<String> {
    let i = prefix.iter().rposition(|word| integer(word.text))?;
    if i + 1 >= prefix.len()
        || !prefix[i + 1..]
            .iter()
            .any(|t| t.text.chars().all(char::is_alphabetic))
    {
        return None;
    }
    let corrected = last_number_correction(&full[i + 1..])?;
    let output = tokens(revision);
    let last = output.iter().rev().find(|word| word.text != ".")?;
    if last.text != prefix[i].text
        || !matches!(&revision[last.span.end..], "" | ".")
        || !revision[..last.span.start].ends_with(char::is_whitespace)
    {
        return None;
    }
    let mut result = revision.to_owned();
    result.replace_range(last.span.clone(), corrected);
    Some(result)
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
    if let [end] = tail {
        if matches!(end.text, "." | "?" | "!") && !partial.ends_with(['.', '?','!']) {
            let edited = revision.trim_end();
            if edited.contains('\n') || edited.ends_with(['?', '!']) || edited.ends_with('.') && end.text=="." {
                return Some(edited.into());
            }
            if edited.ends_with(char::is_alphanumeric) || edited.ends_with('.') {
                return Some(format!("{}{ending}",edited.trim_end_matches('.'),ending=end.text));
            }
        }
    }
    if let Some(text) = next_list_item(partial, revision, original, tail)
        .or_else(|| finish_list_fragment(&prefix, &full, revision, original))
        .or_else(|| complete_pending_number(&prefix, &full, revision))
    {
        return Some(text);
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
    fn finishes_only_a_grounded_partial_item_or_a_completed_spoken_number_change() {
        let prefix = "Items to check. One, visitor hours. Two, badges for the west entrance. And 3 how maintenance";
        let edited = "Items to check:\n1. Visitor hours\n2. Badges for the west entrance\n3. How maintenance";
        assert_eq!(complete(prefix, edited, &format!("{prefix} costs have changed since 2002. No, make that 2012.")).as_deref(),
            Some("Items to check:\n1. Visitor hours\n2. Badges for the west entrance\n3. How maintenance costs have changed since 2012"));
        assert!(complete(
            prefix,
            &edited.replace("How maintenance", "Why maintenance"),
            &format!("{prefix} costs have changed.")
        )
        .is_none());
        let draft = "The package should arrive on day 24. Sorry, I mean";
        assert_eq!(
            complete(
                draft,
                "The package should arrive on day 24.",
                &format!("{draft} 27.")
            )
            .as_deref(),
            Some("The package should arrive on day 27.")
        );
        assert!(complete(
            draft,
            "The package should arrive on day 24.",
            &format!("{draft} 27 or 28.")
        )
        .is_none());
    }

    #[test]
    fn extends_an_existing_numbered_list_only_with_the_explicit_next_fragment() {
        let raw = "Please check three things. One, size of the room, two, opening of the doors.";
        let edited = "Please check three things: \n1. Size of the room\n2. Opening of the doors";
        for (tail, expected) in [
            (
                " And 3 when service ends at 10. No, make that 11.",
                Some("3. When service ends at 11"),
            ),
            (
                " Third, access for returning visitors.",
                Some("3. Access for returning visitors"),
            ),
            (
                " and three, links with nearby stations.",
                Some("3. Links with nearby stations"),
            ),
            (" and five other venues.", None),
            (" and three more doors.", None),
            (" and 3 more doors.", None),
            (" and 3 signs unless, actually, remove that.", None),
            (" and 3 number 20 or 22.", None),
        ] {
            assert_eq!(
                complete(raw, edited, &format!("{raw}{tail}")),
                expected.map(|line| format!("{edited}\n{line}")),
                "{tail}"
            );
        }
    }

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
