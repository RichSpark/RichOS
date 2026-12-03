//! Let already fluent everyday English keep its wording. An unfamiliar word,
//! named entity, numeric expression or possible editing cue needs the provider.
use super::umless;
use std::{collections::HashSet, fs, sync::OnceLock};

fn dictionary() -> Option<&'static HashSet<Box<str>>> {
    static WORDS: OnceLock<Option<HashSet<Box<str>>>> = OnceLock::new();
    WORDS
        .get_or_init(|| {
            let text = fs::read_to_string("/usr/share/dict/words").ok()?;
            Some(
                text.lines()
                    .filter(|word| word.bytes().all(|c| c.is_ascii_lowercase()))
                    .map(Box::from)
                    .collect(),
            )
        })
        .as_ref()
}

fn known(word: &str, entries: &HashSet<Box<str>>) -> bool {
    if umless::is_everyday_word(word) || entries.contains(word) {
        return true;
    }
    for suffix in ["s", "es", "ed", "ing", "ly"] {
        if let Some(stem) = word.strip_suffix(suffix).filter(|s| s.len() >= 3) {
            if entries.contains(stem)
                || matches!(suffix, "ed" | "ing") && entries.contains(format!("{stem}e").as_str())
            {
                return true;
            }
        }
    }
    word.strip_suffix("ies")
        .is_some_and(|s| entries.contains(format!("{s}y").as_str()))
}

fn weekday(w: &str) -> bool {
    matches!(
        w,
        "monday" | "tuesday" | "wednesday" | "thursday" | "friday" | "saturday" | "sunday"
    )
}

fn suspicious(word: &str) -> bool {
    matches!(
        word,
        "uh" | "um"
            | "erm"
            | "umm"
            | "uhh"
            | "hmm"
            | "ah"
            | "okay"
            | "ok"
            | "like"
            | "actually"
            | "sorry"
            | "rather"
            | "instead"
            | "scratch"
            | "wait"
            | "mean"
            | "meant"
            | "paragraph"
            | "newline"
            | "bullet"
            | "numbered"
            | "colon"
            | "semicolon"
            | "comma"
            | "period"
            | "dash"
            | "quote"
            | "unquote"
            | "literal"
            | "literally"
            | "spelled"
            | "capital"
            | "uppercase"
            | "lowercase"
            | "specifically"
            | "namely"
            | "correction"
            | "first"
            | "second"
            | "third"
            | "one"
            | "two"
            | "three"
            | "four"
            | "five"
            | "six"
            | "seven"
            | "eight"
            | "nine"
            | "ten"
    )
}

fn plain(
    raw: &str,
    is_known: impl Fn(&str) -> bool,
    is_name: impl Fn(&str) -> bool,
) -> Option<String> {
    let tokens: Vec<_> = raw.split_whitespace().collect();
    if !(4..=48).contains(&tokens.len()) || !raw.ends_with(['.', '?', '!']) {
        return None;
    }
    let mut result = Vec::<String>::with_capacity(tokens.len());
    let mut previous = String::new();
    let mut new_sentence = true;
    let mut subjects = HashSet::new();
    for (index, &token) in tokens.iter().enumerate() {
        let word = token.trim_end_matches(['.', ',', '?', '!']);
        let lower = word.to_ascii_lowercase();
        let ordinal_modifier = matches!(lower.as_str(), "first" | "second" | "third")
            && matches!(
                previous.as_str(),
                "the" | "a" | "my" | "our" | "their" | "your" | "its"
            )
            && !token.ends_with([',', '.', ':']);
        let paragraph_noun = lower == "paragraph"
            && matches!(
                previous.as_str(),
                "the" | "separate" | "first" | "second" | "third" | "same"
            );
        let object_follows = tokens.get(index + 1).is_some_and(|next| {
            [
                "the", "a", "an", "this", "that", "my", "our", "your", "their", "both",
            ]
            .iter()
            .any(|object| next.eq_ignore_ascii_case(object))
        });
        let transitive_like = lower == "like"
            && word == token
            && object_follows
            && matches!(previous.as_str(), "i" | "we" | "you" | "they");
        if previous == "you" && lower == "know" {
            let starts_clause =
                index == 1 || index >= 2 && tokens[index - 2].ends_with(['.', '?', '!']);
            if !starts_clause || !object_follows || word != token {
                return None;
            }
        }
        let confirmed_name = is_name(word);
        if word.is_empty()
            || !word.bytes().all(|c| c.is_ascii_alphabetic() || c == b'\'')
            || word.starts_with('\'')
            || word.ends_with('\'')
            || (!confirmed_name && word.chars().skip(1).any(char::is_uppercase))
            || (suspicious(&lower) && !ordinal_modifier && !paragraph_noun && !transitive_like)
            || (!confirmed_name && !is_known(&lower) && !weekday(&lower))
        {
            return None;
        }
        if !confirmed_name
            && !new_sentence
            && word.starts_with(char::is_uppercase)
            && word != "I"
            && !weekday(&lower)
        {
            return None;
        }
        if previous == lower
            && !(matches!(lower.as_str(), "very" | "really" | "extremely" | "so")
                && result.last()?.ends_with(','))
        {
            return None;
        }
        if new_sentence && !result.is_empty() && word.starts_with(char::is_lowercase) {
            // A plural following "both." or an ordinary word following "the."
            // completes an interrupted noun phrase rather than a new sentence.
            if matches!(previous.as_str(), "a" | "an" | "the")
                || previous == "both" && lower.ends_with('s')
            {
                let before = result.last_mut()?;
                if !before.ends_with('.') {
                    return None;
                }
                before.pop();
            } else {
                return None;
            }
        }
        if new_sentence {
            subjects.clear();
        }
        if matches!(lower.as_str(), "i" | "we" | "you" | "they" | "he" | "she")
            && !subjects.insert(lower.clone())
            && !matches!(
                previous.as_str(),
                "and"
                    | "or"
                    | "but"
                    | "if"
                    | "when"
                    | "because"
                    | "unless"
                    | "that"
                    | "whether"
                    | "while"
                    | "after"
                    | "before"
            )
        {
            return None;
        }
        result.push(token.to_owned());
        new_sentence = token.ends_with(['.', '?', '!']);
        previous = lower;
    }
    let lowered = raw.to_ascii_lowercase();
    if [
        "i don't know",
        "make that",
        "make it ",
        "new line",
        "no,",
        "no wait",
        "maybe not",
        "let me",
        "sort of",
        "kind of",
        "and add",
        "let's also",
        " how do you say ",
    ]
    .iter()
    .any(|cue| lowered.contains(cue))
    {
        return None;
    }
    let mut text = result.join(" ");
    text.get_mut(..1)?.make_ascii_uppercase();
    Some(umless::mark_questions(&text))
}

/// A final phrase can keep its exact spelling after a provider has finished
/// the beginning. Reject identifiers, editing instructions and uncertain names.
pub fn fluent_tail(tail: &str) -> bool {
    let Some(entries) = dictionary() else {
        return false;
    };
    if !tail.starts_with(char::is_whitespace) && !tail.starts_with(", ") {
        return false;
    }
    let Some(body) = tail
        .trim_start_matches([',', ' '])
        .strip_suffix(['.', '?', '!'])
    else {
        return false;
    };
    let words: Vec<_> = body.split_whitespace().collect();
    if words.is_empty() || words.len() > 24 {
        return false;
    }
    let mut preceding = String::new();
    for word in words {
        let word = word.trim_end_matches(',');
        let lower = word.to_ascii_lowercase();
        if word.is_empty() || editing_cue(word) || lower == preceding {
            return false;
        }
        if !word.bytes().all(|b| b.is_ascii_digit()) {
            if !word.bytes().all(|b| b.is_ascii_alphabetic() || b == b'\'')
                || (!known(&lower, entries) && !weekday(&lower))
                || word.chars().any(char::is_uppercase) && word != "I" && !weekday(&lower)
            {
                return false;
            }
        } else if word.len() > 6
            || preceding.bytes().all(|b| b.is_ascii_digit()) && !preceding.is_empty()
        {
            return false;
        }
        preceding = lower;
    }
    true
}

pub fn editing_cue(word: &str) -> bool {
    let lower = word.to_ascii_lowercase();
    suspicious(&lower)
        || matches!(
            lower.as_str(),
            "no" | "not"
                | "never"
                | "except"
                | "replace"
                | "remove"
                | "forget"
                | "delete"
                | "cancel"
                | "only"
                | "new"
                | "point"
                | "slashed"
                | "hyphen"
                | "underscore"
        )
}

pub(super) fn edit(raw: &str) -> Option<String> {
    let entries = dictionary()?;
    plain(raw, |w| known(w, entries), |_| false)
}

/// Only skip the editor when applying the verified local spelling would
/// leave a finished sentence, including its final punctuation.
pub fn fluent_with_names(text: &str, is_name: impl Fn(&str) -> bool) -> bool {
    if super::model_proposal::needs_full_edit(text) {
        return false;
    }
    dictionary()
        .is_some_and(|entries| plain(text, |w| known(w, entries), is_name).as_deref() == Some(text))
}

#[cfg(test)]
mod tests {
    use super::*;
    #[test]
    fn preserves_clear_speech_emphasis_negation_and_choices() {
        for (s, e) in [
            (
                "That was really, really useful. Keep the receipt.",
                "That was really, really useful. Keep the receipt.",
            ),
            (
                "We can leave on Monday or on Thursday. Ask both. visitors for feedback.",
                "We can leave on Monday or on Thursday. Ask both visitors for feedback.",
            ),
            (
                "We like the quiet room. You know the layout better than we do.",
                "We like the quiet room. You know the layout better than we do.",
            ),
            (
                "Can we take the other route.",
                "Can we take the other route?",
            ),
        ] {
            assert_eq!(plain(s, |_| true, |_| false).as_deref(), Some(e));
        }
    }
    #[test]
    fn uncertain_spellings_and_ambiguous_grammar_go_to_the_editor() {
        for s in [
            "Please call Acme tomorrow.",
            "Please update the kubelet.",
            "Send the the latest plan.",
            "The word 'um' is ambiguous.",
            "Please book two adjacent seats.",
            "There is silence. everything is fine.",
            "I was, actually, quite sure.",
            "We should, you know, try again.",
            "I was like, the room is huge.",
            "Please use the new line after this one.",
        ] {
            assert!(plain(s, |w| w != "kubelet", |_| false).is_none(), "{s}");
        }
    }

    #[test]
    fn only_confirmed_names_bypass_the_dictionary_and_casing_checks() {
        let edit = |s: &str| plain(s, |_| true, |word| word == "HarborWorks");
        assert_eq!(
            edit("Send the file to HarborWorks.").as_deref(),
            Some("Send the file to HarborWorks.")
        );
        assert!(edit("Send the file to HarborWorks or MapleWorks.").is_none());
        assert!(edit("Send the file to HarborWorks. Actually, wait.").is_none());
    }
}
