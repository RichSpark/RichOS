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

fn plain(raw: &str, is_known: impl Fn(&str) -> bool) -> Option<String> {
    let tokens: Vec<_> = raw.split_whitespace().collect();
    if !(4..=48).contains(&tokens.len()) || !raw.ends_with(['.', '?', '!']) {
        return None;
    }
    let mut result = Vec::<String>::with_capacity(tokens.len());
    let mut previous = String::new();
    let mut new_sentence = true;
    let mut subjects = HashSet::new();
    for token in tokens {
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
        if word.is_empty()
            || !word.bytes().all(|c| c.is_ascii_alphabetic() || c == b'\'')
            || word.starts_with('\'')
            || word.ends_with('\'')
            || word.chars().skip(1).any(char::is_uppercase)
            || (suspicious(&lower) && !ordinal_modifier && !paragraph_noun)
            || (!is_known(&lower) && !weekday(&lower))
        {
            return None;
        }
        if !new_sentence && word.starts_with(char::is_uppercase) && word != "I" && !weekday(&lower)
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
        "you know",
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

pub(super) fn edit(raw: &str) -> Option<String> {
    let entries = dictionary()?;
    plain(raw, |w| known(w, entries))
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
                "Can we take the other route.",
                "Can we take the other route?",
            ),
        ] {
            assert_eq!(plain(s, |_| true).as_deref(), Some(e));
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
            "Please use the new line after this one.",
        ] {
            assert!(plain(s, |w| w != "kubelet").is_none(), "{s}");
        }
    }
}
