//! Carry an edited prefix across a changed streaming endpoint. The shared words
//! must locate exactly one boundary and the remaining speech must stand as written.
use richos_core::writing;

#[derive(Clone, Copy)]
struct Word<'a> {
    text: &'a str,
    end: usize,
}

fn words(text: &str) -> Vec<Word<'_>> {
    let mut end = 0;
    let mut word = None;
    let mut out = Vec::new();
    for (offset, c) in text.char_indices() {
        if c.is_alphanumeric() || c == '\'' {
            word.get_or_insert(offset);
            end = offset + c.len_utf8();
        } else if let Some(start) = word.take() {
            out.push(Word {
                text: &text[start..end],
                end,
            });
        }
    }
    if let Some(start) = word {
        out.push(Word {
            text: &text[start..end],
            end,
        });
    }
    out
}

fn matches_anchor(candidate: &[Word<'_>], anchor: &[Word<'_>]) -> bool {
    candidate
        .iter()
        .zip(anchor)
        .all(|(a, b)| a.text.eq_ignore_ascii_case(b.text))
}

// A streaming chunk can begin with punctuation belonging to the last word
// of the preceding chunk. Keep the mark itself and all numeric separators.
fn attach_marks(text: &str) -> std::borrow::Cow<'_, str> {
    if ![" ,", " .", " ?", " !"].iter().any(|mark| text.contains(mark)) {
        return text.into();
    }
    let mut joined = String::with_capacity(text.len());
    for token in text.split_whitespace() {
        let attached = matches!(token, "," | "." | "?" | "!") && joined.ends_with(char::is_alphabetic);
        if !joined.is_empty() && !attached {
            joined.push(' ');
        }
        joined.push_str(token);
    }
    joined.into()
}

/// Ignore only punctuation attached to the end of ordinary words. Preserve
/// numbers, addresses, spellings, quotation and literal code exactly.
pub(super) fn same_speech(left: &str, right: &str) -> bool {
    if left == right {
        return true;
    }
    if [left, right]
        .iter()
        .any(|s| s.contains(['\n', '`', '"', '/', '@', '_', '\\']))
    {
        return false;
    }
    fn surface(word: &str) -> &str {
        let stripped = word.trim_end_matches(['.', ',', ':', ';', '?', '!']);
        if stripped.ends_with(char::is_alphabetic) {
            stripped
        } else {
            word
        }
    }
    let left = attach_marks(left);
    let right = attach_marks(right);
    let mut before = left.split_whitespace();
    let mut after = right.split_whitespace().peekable();
    loop {
        let (a, b) = match (before.next(), after.next()) {
            (Some(a), Some(b)) => (a, b),
            (None, None) => return true,
            _ => return false,
        };
        if a == b {
            continue;
        }
        let core = surface(a);
        if core != surface(b) {
            return false;
        }
        let x = &a[core.len()..];
        let y = &b[core.len()..];
        if let Some(next) = after.peek() {
            if !next.starts_with(char::is_lowercase) {
                return false;
            }
            let streaming_stop = [x, y].iter().any(|p| matches!(*p, "." | "?" | "!"));
            let coordinated = [x, y].iter().all(|p| matches!(*p, "," | ""))
                && matches!(*next, "and" | "or" | "but");
            if !streaming_stop && !coordinated {
                return false;
            }
        } else if !x.is_empty() && !y.is_empty() && x != y {
            return false;
        }
    }
}

pub(super) fn complete(draft: &str, revision: &str, original: &str) -> Option<String> {
    if draft.len() > 16000
        || original.len() > 18000
        || revision.len() > 18000
        || [draft, revision, original]
            .iter()
            .any(|s| s.contains(['\n', '`', '"', '/', '@', '_']))
    {
        return None;
    }
    let previous = words(draft);
    let final_words = words(original);
    let edited = words(revision);
    let common = previous
        .iter()
        .zip(&final_words)
        .take_while(|(a, b)| a.text == b.text)
        .count();
    if common < 7 || previous.len() - common > 2 {
        return None;
    }
    for count in (7..=common).rev().take(3) {
        let original_end = final_words[count - 1].end;
        // Revisions in the spoken prefix invalidate the edit, even for punctuation
        // inside a number. Only spacing from the streaming packet may differ.
        if !same_speech(&draft[..previous[count - 1].end], &original[..original_end]) {
            continue;
        }
        let tail = &original[original_end..];
        if !writing::fluent_tail(tail) {
            continue;
        }
        let anchor = &previous[count - 3..count];
        if !anchor
            .iter()
            .all(|w| w.text.chars().all(char::is_alphabetic))
            || previous
                .windows(3)
                .filter(|s| matches_anchor(s, anchor))
                .count()
                != 1
            || final_words
                .windows(3)
                .filter(|s| matches_anchor(s, anchor))
                .count()
                != 1
        {
            continue;
        }
        let mut matches = edited
            .windows(3)
            .enumerate()
            .filter(|(_, s)| matches_anchor(s, anchor));
        let Some((at, _)) = matches.next() else {
            continue;
        };
        if matches.next().is_some() || previous.len() - count > 3 || edited.len() - at - 3 > 3 {
            continue;
        }
        // Material discarded past the alignment must be the same trailing words
        // on both sides. Do not move an edit that refers backwards across the cut.
        let old_tail = &previous[count..];
        let edit_tail = &edited[at + 3..];
        if old_tail.len() != edit_tail.len()
            || !matches_anchor(old_tail, edit_tail)
            || old_tail.iter().any(|w| writing::editing_cue(w.text))
        {
            continue;
        }
        let cut = edited[at + 2].end;
        let out = format!("{}{tail}", &revision[..cut]);
        return Some(out);
    }
    None
}

#[cfg(test)]
mod tests {
    use super::*;
    #[test]
    fn detached_stream_punctuation_can_reuse_the_whole_edit() {
        assert!(same_speech("Thanks , Sam . Are you coming ?", "Thanks, Sam. Are you coming?"));
        assert!(!same_speech("No , more work.", "No more work."));
        assert!(!same_speech("We need 12 . 50 today.", "We need 12. 50 today."));
        assert!(!same_speech("Keep `word , value` here.", "Keep `word, value` here."));
    }

    #[test]
    fn punctuation_between_words_can_settle_while_decimals_and_identifiers_stay_exact() {
        assert!(same_speech(
            "The trial ended. yesterday at noon",
            "The trial ended yesterday at noon."
        ));
        assert!(!same_speech("Stop, George.", "Stop George."));
        assert!(!same_speech("No, more work.", "No more work."));
        assert!(!same_speech("Ready? Send it.", "Ready. Send it."));
        for (a, b) in [
            ("Pay 2.53 today.", "Pay 253 today."),
            ("Use a.b now.", "Use ab now."),
            ("I said X17.", "I said X17"),
            ("The file is `foo.`", "The file is `foo`"),
            ("Send it to j@p.net.", "Send it to j@p.net"),
        ] {
            assert!(!same_speech(a, b));
        }
        assert!(!same_speech(
            "Send the draft today.",
            "Send the draft tomorrow."
        ));
    }
    #[test]
    fn retains_an_edited_name_across_a_changed_unfinished_word() {
        let partial = "Please discuss the plan with grier at the weekly spring";
        let revision = "Please discuss the plan with Greer at the weekly spring.";
        let final_words = "Please discuss the plan with grier at the weekly meeting on Friday.";
        assert_eq!(
            complete(partial, revision, final_words).as_deref(),
            Some("Please discuss the plan with Greer at the weekly meeting on Friday.")
        );
        for suffix in [
            "meeting. No, make that next month.",
            "meeting for v3_37.",
            "meeting about KestrelOps.",
            "meeting twice. Scratch that.",
        ] {
            assert!(
                complete(
                    partial,
                    revision,
                    &format!("Please discuss the plan with grier at the weekly {suffix}")
                )
                .is_none()
            );
        }
        assert!(
            complete(
                partial,
                revision,
                "Please discuss a different plan with grier at the weekly meeting on Friday."
            )
            .is_none()
        );
        assert!(
            complete(
                partial,
                "Please send Greer the plan.",
                "Please discuss the plan with grier at the weekly meeting on Friday."
            )
            .is_none()
        );
    }
    #[test]
    fn preserves_a_completed_retraction_and_refuses_nonunique_alignment() {
        let raw = "Let us book red, no wait, blue for the first meeting and";
        let edit = "Let us book blue for the first meeting and";
        assert_eq!(
            complete(
                raw,
                edit,
                "Let us book red, no wait, blue for the first meeting and bring the reports."
            )
            .as_deref(),
            Some("Let us book blue for the first meeting and bring the reports.")
        );
        let repeated = "Call them at the front desk by the entrance and meet at the front desk by the entrance";
        assert!(complete(repeated, repeated, &format!("{repeated} before lunch.")).is_none());
    }
}
