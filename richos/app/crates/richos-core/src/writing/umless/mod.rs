//! Adapted from Umless at ea8b9e7e6c41939a34f5492a1ac96d819fd809a1.
//! Only the everyday-word classification, question punctuation and explicit
//! retraction rules are included. One let chain is expressed with Option::filter for Rust 2021. RichScribe chooses when to apply them.
//! RichScribe also rejects numeric retractions that would discard the object.

const FUNCTION_WORDS: &[&str] = &[
    "a", "an", "the", "and", "or", "but", "so", "to", "of", "in", "on", "at", "for", "with", "by",
    "from", "is", "are", "was", "were", "be", "it", "its", "this", "that", "we", "you", "i", "me",
    "my", "our", "your", "can", "could", "would", "will", "do", "does", "just", "also", "then",
    "there", "here", "as", "like", "okay", "yeah", "well", "please", "no", "not", "wait",
    "actually", "sorry", "mean", "rather", "instead", "make", "let", "lets", "s", "im", "dollars",
    "percent",
];

/// Whether a lower-case word is an everyday word, never a name ("the", "please", "okay").
pub(super) fn is_everyday_word(lower: &str) -> bool {
    FUNCTION_WORDS.contains(&lower) || COMMON_WORDS.contains(&lower)
}

/// Everyday words a speech model may capitalise that are never names.
const COMMON_WORDS: &[&str] = &[
    "i",
    "i'm",
    "i'll",
    "i've",
    "i'd",
    "ok",
    "okay",
    "yes",
    "yeah",
    "no",
    "not",
    "now",
    "then",
    "please",
    "thanks",
    "thank",
    "hey",
    "hi",
    "hello",
    "what",
    "how",
    "why",
    "when",
    "where",
    "who",
    "which",
    "should",
    "shall",
    "may",
    "might",
    "must",
    "let's",
    "let",
    "there",
    "here",
    "they",
    "he",
    "she",
    "his",
    "her",
    "their",
    "them",
    "us",
    "if",
    "as",
    "all",
    "some",
    "any",
    "every",
    "one",
    "first",
    "second",
    "third",
    "next",
    "last",
    "maybe",
    "well",
    "actually",
    "basically",
    "right",
    "sure",
    "great",
    "good",
    "also",
    "after",
    "before",
    "because",
];

/// Words that open a yes/no question when a pronoun or "there" follows ("can you", "is it").
const QUESTION_AUX: &[&str] = &[
    "can",
    "could",
    "would",
    "will",
    "should",
    "shall",
    "do",
    "does",
    "did",
    "is",
    "are",
    "was",
    "were",
    "have",
    "has",
    "may",
    "might",
    "am",
    "isn't",
    "aren't",
    "don't",
    "doesn't",
    "didn't",
    "can't",
    "won't",
    "wouldn't",
    "shouldn't",
    "couldn't",
];
const QUESTION_SUBJECTS: &[&str] = &[
    "i", "you", "we", "they", "he", "she", "it", "there", "this", "that", "these", "those",
    "anyone", "someone", "everyone",
];
const WH_WORDS: &[&str] = &[
    "what", "why", "how", "when", "where", "who", "which", "whose",
];

/// Whether a sentence reads as a direct question: "Can you check…", "What time is…".
/// "What we need is…" and "How it works:" open with a wh-word but are statements.
fn is_question(sentence: &str) -> bool {
    let words: Vec<String> = sentence
        .split_whitespace()
        .take(5)
        .map(|w| {
            w.trim_matches(|c: char| !c.is_alphanumeric() && c != '\'')
                .to_lowercase()
        })
        .collect();
    let Some(first) = words.first() else {
        return false;
    };
    if QUESTION_AUX.contains(&first.as_str()) {
        return words
            .get(1)
            .is_some_and(|w| QUESTION_SUBJECTS.contains(&w.as_str()));
    }
    if WH_WORDS.contains(&first.as_str()) {
        let next = words.get(1).map(String::as_str).unwrap_or("");
        let subject_first = QUESTION_SUBJECTS.contains(&next) && next != "there";
        return !subject_first
            && words[1..]
                .iter()
                .take(3)
                .any(|w| QUESTION_AUX.contains(&w.as_str()) || w.ends_with("'s"));
    }
    false
}

/// Ends direct questions with "?" where the speech model or a small LLM wrote "." or nothing.
/// Line by line, so lists and paragraphs keep their shape.
pub(super) fn mark_questions(text: &str) -> String {
    text.lines()
        .map(|line| {
            let mut out = String::with_capacity(line.len());
            let mut start = 0;
            let chars: Vec<(usize, char)> = line.char_indices().collect();
            for (i, &(at, c)) in chars.iter().enumerate() {
                let ends = matches!(c, '.' | '!' | '?')
                    && chars.get(i + 1).is_none_or(|&(_, n)| n.is_whitespace());
                let last = i + 1 == chars.len();
                if !ends && !last {
                    continue;
                }
                let end = at + c.len_utf8();
                let sentence = &line[start..end];
                if c == '.' && is_question(sentence) {
                    out.push_str(&sentence[..sentence.len() - 1]);
                    out.push('?');
                } else if !ends && c.is_alphanumeric() && is_question(sentence) {
                    // Small models often drop the final punctuation altogether.
                    out.push_str(sentence);
                    out.push('?');
                } else {
                    out.push_str(sentence);
                }
                start = end;
            }
            out.push_str(&line[start..]);
            out
        })
        .collect::<Vec<_>>()
        .join("\n")
}

/// Phrases that take back what came just before them. Kept to ones that are hard to mean
/// any other way: a bare "no" or "actually" is left to the LLM.
const RETRACT_CUES: &[&[&str]] = &[
    &["no", "wait"],
    &["wait", "no"],
    &["no", "sorry"],
    &["sorry", "no"],
    &["sorry", "i", "mean"],
    &["no", "i", "mean"],
    &["or", "rather"],
    &["scratch", "that"],
    &["no", "actually"],
    &["actually", "no"],
    // "at ten. Actually, make it eleven": only ever replaces a word of the same kind.
    &["actually", "make", "it"],
    &["actually", "make", "that"],
    &["no", "make", "it"],
    &["no", "make", "that"],
    &["make", "that"],
];
/// How far back the replaced phrase may start.
const RETRACT_REACH: usize = 6;

/// A joined draft can still contain a spoken correction across the join.
/// Reuse the same cue vocabulary as the full retraction rule.
pub fn contains_retraction(text: &str) -> bool {
    let lower = text.to_ascii_lowercase();
    let words: Vec<_> = lower
        .split(|c: char| !c.is_alphanumeric() && c != '\'')
        .filter(|word| !word.is_empty())
        .collect();
    RETRACT_CUES
        .iter()
        .any(|cue| words.windows(cue.len()).any(|part| part == *cue))
}

const DETERMINERS: &[&str] = &[
    "the", "my", "a", "an", "your", "our", "his", "her", "their", "this", "that", "these", "those",
];
const PREPOSITIONS: &[&str] = &[
    "to", "at", "on", "in", "by", "for", "from", "with", "before", "after", "until", "into",
];
const WEEKDAYS: &[&str] = &[
    "monday",
    "tuesday",
    "wednesday",
    "thursday",
    "friday",
    "saturday",
    "sunday",
    "today",
    "tomorrow",
    "tonight",
];

/// Words that can stand in for each other in a correction: a phrase starting with "the"
/// replaces one starting with "my", "on Friday" replaces "to Thursday".
fn same_slot(a: &str, b: &str) -> bool {
    a == b
        || [DETERMINERS, PREPOSITIONS, WEEKDAYS]
            .iter()
            .any(|set| set.contains(&a) && set.contains(&b))
        || (number(a) && number(b))
}

fn number(word: &str) -> bool {
    !word.is_empty() && (word.bytes().all(|c| c.is_ascii_digit()) || numbers_word(word))
}

fn numbers_word(w: &str) -> bool {
    matches!(
        w,
        "one"
            | "two"
            | "three"
            | "four"
            | "five"
            | "six"
            | "seven"
            | "eight"
            | "nine"
            | "ten"
            | "eleven"
            | "twelve"
            | "noon"
            | "midnight"
    )
}

/// Applies explicit self-corrections: "look at my auth middleware, no wait, the session
/// handler" → "look at the session handler". The correction replaces the phrase before the
/// cue that starts the same way (a determiner for a determiner, a weekday for a weekday,
/// the same word); with no such phrase nearby the text is left for the LLM.
pub(super) fn retract(raw: &str) -> String {
    let mut toks: Vec<String> = raw.split_whitespace().map(String::from).collect();
    let core = |t: &str| {
        t.trim_matches(|c: char| !c.is_alphanumeric())
            .to_lowercase()
    };
    let mut i = 0;
    while i < toks.len() {
        let words: Vec<String> = toks.iter().map(|t| core(t)).collect();
        let Some(cue) = RETRACT_CUES.iter().find(|cue| {
            i + cue.len() <= words.len() && cue.iter().zip(&words[i..]).all(|(c, w)| c == w)
        }) else {
            i += 1;
            continue;
        };
        let fix = i + cue.len();
        let Some(first) = words.get(fix).filter(|w| !w.is_empty()) else {
            i += 1;
            continue;
        };
        // Look back for where the replaced phrase starts, without crossing a sentence.
        let mut anchor = None;
        for k in (i.saturating_sub(RETRACT_REACH)..i).rev() {
            // The word right before the cue may end a sentence ("at ten. Actually, make it
            // eleven"); nothing further back may.
            if same_slot(&words[k], first) {
                anchor = Some(k);
                break;
            }
            if toks[k].ends_with(['.', '?', '!']) {
                break;
            }
        }
        let Some(a) = anchor else {
            i += 1;
            continue;
        };
        // Both final cleanup and prepared speech use this rule. A numeric
        // anchor alone cannot authorize dropping its unit, object or qualifier.
        let suffix = &words[a + 1..i];
        if words[a..i].iter().any(|word| number(word))
            && (!number(&words[a]) || !words[fix + 1..].starts_with(suffix))
        {
            return raw.to_owned();
        }
        // Keep what the dropped phrase's first word was carrying in front ("(my" → "(").
        let lead: String = toks[a]
            .chars()
            .take_while(|c| !c.is_alphanumeric())
            .collect();
        // "We ship Friday, scratch that, next…" keeps the capital the dropped word had.
        let capital = toks[a]
            .chars()
            .find(|c| c.is_alphanumeric())
            .is_some_and(char::is_uppercase);
        let mut fixed = if capital {
            capitalize_first(&toks[fix])
        } else {
            toks[fix].clone()
        };
        // "at ten. Actually, make it eleven I have…" → "at eleven. I have…"
        if let Some(end) = toks[a]
            .chars()
            .last()
            .filter(|c| matches!(c, '.' | '?' | '!'))
            .filter(|_| fixed.ends_with(char::is_alphanumeric) && fix + 1 < toks.len())
        {
            fixed.push(end);
        }
        toks.splice(a..=fix, [format!("{lead}{fixed}")]);
        i = a + 1;
    }
    toks.join(" ")
}

fn capitalize_first(s: &str) -> String {
    let mut c = s.chars();
    match c.next() {
        Some(f) => f.to_uppercase().chain(c).collect(),
        None => String::new(),
    }
}

// RichScribe integration checks for the imported rules.
#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn distinguishes_common_words_and_direct_questions() {
        assert!(is_everyday_word("thanks"));
        assert!(!is_everyday_word("singapore"));
        assert_eq!(mark_questions("Could you check."), "Could you check?");
        assert_eq!(mark_questions("How it works."), "How it works.");
    }

    #[test]
    fn retracts_a_weekday_but_preserves_an_alternative() {
        assert_eq!(retract("Book Friday, no wait, Monday."), "Book Monday.");
        assert_eq!(retract("Book Friday or Monday."), "Book Friday or Monday.");
    }
}
