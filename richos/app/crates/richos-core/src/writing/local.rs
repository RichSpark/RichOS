//! Low-risk English edits that can finish locally. Other text follows the
//! normal writing provider path with its full spelling and document context.
use super::umless;

fn core(word: &str) -> &str {
    word.trim_matches(|c: char| !c.is_alphanumeric() && c != '\'')
}

pub(super) fn short_text(raw: &str) -> Option<String> {
    let raw = raw.trim();
    if raw.is_empty()
        || !raw
            .chars()
            .all(|c| c.is_ascii_alphabetic() || " ',.?!".contains(c))
    {
        return None;
    }
    let mut words = raw.split_whitespace().peekable();
    while words
        .peek()
        .is_some_and(|w| matches!(core(w).to_ascii_lowercase().as_str(), "uh" | "um" | "erm"))
    {
        words.next();
    }
    let words: Vec<_> = words.collect();
    if words.is_empty() || words.len() > 6 {
        return None;
    }
    let mut previous = String::new();
    for (i, word) in words.iter().enumerate() {
        let content = core(word);
        let key = content.to_ascii_lowercase();
        if !umless::is_everyday_word(&key)
            || previous == key
            || matches!(
                key.as_str(),
                "actually"
                    | "sorry"
                    | "rather"
                    | "instead"
                    | "mean"
                    | "scratch"
                    | "new"
                    | "first"
                    | "second"
                    | "third"
            )
            || content.chars().skip(1).any(char::is_uppercase)
            || (i > 0 && content.starts_with(char::is_uppercase) && content != "I")
            || (i + 1 < words.len() && word.ends_with(['.', '?', '!']))
        {
            return None;
        }
        previous = key;
    }
    let mut sentence = words.join(" ");
    if !sentence.is_char_boundary(1) {
        return None;
    }
    sentence[..1].make_ascii_uppercase();
    if !sentence.ends_with(['.', '?', '!']) {
        sentence.push('.');
    }
    // "Do it" is an imperative. The upstream auxiliary test also accepts
    // "it" as a subject, which has a different meaning here.
    let imperative = sentence.to_ascii_lowercase();
    if ["do it", "do this", "do that"].iter().any(|phrase| {
        imperative
            .strip_prefix(phrase)
            .is_some_and(|tail| !tail.starts_with(char::is_alphabetic))
    }) {
        Some(sentence)
    } else {
        Some(umless::mark_questions(&sentence))
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn handles_short_replies_and_questions_locally() {
        for (raw, want) in [
            ("Um, thank you.", "Thank you."),
            ("Can you do that.", "Can you do that?"),
            ("Do it.", "Do it."),
            ("yes", "Yes."),
            ("I do not.", "I do not."),
        ] {
            assert_eq!(short_text(raw).as_deref(), Some(want));
        }
    }

    #[test]
    fn leaves_names_literals_emphasis_and_ambiguous_edits_for_full_cleanup() {
        for raw in [
            "Send it to Josef.",
            "Say 'um'.",
            "No, no.",
            "Hi, Will.",
            "I mean the other one.",
            "Meet at ten.",
            "Set x = null.",
            "Thank you. Can we go?",
            "New paragraph.",
        ] {
            assert!(short_text(raw).is_none(), "{raw}");
        }
    }
}
