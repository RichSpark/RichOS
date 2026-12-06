//! A finished sentence can be reused when final recognition still contains the
//! entire source prefix. Clean the remaining independent sentence on its own.
fn content(text: &str) -> impl Iterator<Item = String> + '_ {
    text.split(|c: char| !c.is_alphanumeric() && c != '\'')
        .filter(|w| {
            !w.is_empty()
                && !["um", "uh", "erm"]
                    .iter()
                    .any(|cue| w.eq_ignore_ascii_case(cue))
        })
        .map(str::to_lowercase)
}

pub(super) fn complete(draft: &str, revision: &str, original: &str) -> Option<String> {
    if original.len() > 18000 || draft.len() > 16000 || revision.contains('\n') {
        return None;
    }
    // A streaming chunk can add a spurious stop in an earlier sentence.
    // Require the same complete spoken prefix through a real sentence boundary.
    // Limit the number of comparisons even on very long dictations.
    for (end, _) in original.rmatch_indices(". ").take(8) {
        let prefix = &original[..=end];
        if !draft.starts_with(prefix) && !draft.rmatch_indices(". ").take(8)
            .any(|(i, _)| super::aligned_tail::same_speech(&draft[..=i], prefix))
            && !(draft.ends_with('.') && super::aligned_tail::same_speech(draft, prefix)) {
            continue;
        }
        let tail = &original[end + 2..];
        let first = tail.split_whitespace().next()?.trim_end_matches([',', '.']);
        if !first.starts_with(char::is_uppercase)
            || !first.chars().all(char::is_alphabetic)
            || [
                "no",
                "sorry",
                "actually",
                "wait",
                "scratch",
                "instead",
                "rather",
                "except",
                "however",
                "unless",
                "make",
                "correction",
                "or",
                "but",
                "and",
                "also",
                "second",
                "third",
                "next",
                "new",
                "then",
                "only",
            ]
            .iter()
            .any(|cue| first.eq_ignore_ascii_case(cue))
            || tail.contains('\n')
        {
            continue;
        }
        let prefix_words: Vec<_> = prefix.split_whitespace().collect();
        if prefix_words.len() < 8 {
            continue;
        }
        let last = prefix_words[prefix_words.len() - 6..].join(" ");
        if last[..last.len() - 1].contains(['.', '?', '!', ':', ';'])
            || !last
                .chars()
                .all(|c| c.is_alphabetic() || " .,'".contains(c))
        {
            continue;
        }
        let mut hits = revision.match_indices(&last);
        let Some((hit, _)) = hits.next() else {
            continue;
        };
        if hits.next().is_some()
            || (hit > 0 && !revision[..hit].ends_with(char::is_whitespace))
            || prefix.matches(&last).count() != 1
        {
            continue;
        }
        let cut = hit + last.len();
        if !revision[cut..].is_empty() && !revision[cut..].starts_with(char::is_whitespace) {
            continue;
        }
        if !content(prefix).eq(content(&revision[..cut])) {
            continue;
        }
        // If a later correction removed the anchored sentence, the tail cannot
        // independently prove how to edit the part already prepared.
        let Some(ending) = richos_core::writing::local_automatic(tail) else {
            continue;
        };
        return Some(format!("{} {ending}", &revision[..cut]));
    }
    None
}

#[cfg(test)]
mod tests {
    use super::*;
    #[test]
    fn an_earlier_stream_stop_can_settle_before_a_short_final_sentence() {
        let draft = "We left. the spare keys on the table beside the door. Bring two";
        let edit = "We left the spare keys on the table beside the door. Bring two.";
        let final_text = "We left the spare keys on the table beside the door. Bring the bags.";
        assert_eq!(complete(draft,edit,final_text).as_deref(), Some(final_text));
        assert!(complete(&draft.replace("keys","cards"),edit,final_text).is_none());
        assert!(complete(draft,edit,&final_text.replace("Bring the bags.","Actually, forget that.")).is_none());
    }

    #[test]
    fn independently_rechecks_everything_after_the_last_grounded_sentence() {
        let previous = "We reviewed the work first. Um, the remaining boxes are in the room beside the stairs.";
        let edited =
            "We reviewed the work first. The remaining boxes are in the room beside the stairs.";
        let draft = format!("{previous} Bring two");
        let result = format!("{previous} Bring the bags.");
        assert_eq!(
            complete(&draft, edited, &result).as_deref(),
            Some(format!("{edited} Bring the bags.").as_str())
        );
        let correction = format!(
            "{previous} Move the delivery to Saturday morning. Sorry, I mean Sunday morning, if that works."
        );
        assert!(complete(&draft, edited, &correction).is_none());
        assert!(
            complete(
                &draft,
                edited,
                &result.replace("remaining boxes", "remaining keys")
            )
            .is_none()
        );
        assert!(
            complete(
                &draft,
                edited,
                &format!("{previous} Actually, scratch that.")
            )
            .is_none()
        );
        assert!(
            complete(
                &draft,
                &edited.replace("beside the stairs", "on the landing"),
                &result
            )
            .is_none()
        );
    }
}
