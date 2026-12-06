//! A small formatter may change punctuation or conventional spelling only
//! when the finished audio independently supports every word it returns.
fn words(text: &str) -> Vec<&str> {
    text.split(|c: char| !c.is_alphanumeric() && c != '\'')
        .filter(|w| !w.is_empty())
        .collect()
}

fn hesitation(word: &str) -> bool {
    ["um", "uh", "erm", "umm", "uhh"]
        .iter()
        .any(|w| word.eq_ignore_ascii_case(w))
        && word.chars().any(char::is_lowercase)
}

fn spoken_value(word: &str) -> bool {
    word.as_bytes().first().is_some_and(u8::is_ascii_digit)
        || matches!(
            word,
            "zero" | "one" | "two" | "three" | "four" | "five" | "six" | "seven" | "eight"
                | "nine" | "ten" | "eleven" | "twelve" | "thirteen" | "fourteen" | "fifteen"
                | "sixteen" | "seventeen" | "eighteen" | "nineteen" | "twenty" | "thirty"
                | "forty" | "fifty" | "sixty" | "seventy" | "eighty" | "ninety" | "hundred"
                | "thousand" | "million" | "billion" | "dozen" | "half" | "quarter"
                | "first" | "second" | "third" | "fourth" | "fifth" | "sixth" | "seventh"
                | "eighth" | "ninth" | "tenth" | "monday" | "tuesday" | "wednesday"
                | "thursday" | "friday" | "saturday" | "sunday" | "noon" | "midnight"
        )
}

// A detached interruption can be a correction without an explicit phrase
// like "make that". Require preceding speech so an opening answer is intact.
fn interrupted_statement(lower: &str) -> bool {
    let mut preceding_speech = false;
    let mut preceding_value_or_choice = false;
    let mut previous = "";
    for clause in lower.split([',', '.', '?', '!', ';', '\n']) {
        let terms = words(clause);
        let Some(&first) = terms.first() else { continue };
        let next = terms.get(1).copied();
        if preceding_speech && matches!(
            (first, next),
            ("no" | "sorry" | "actually", None)
                | ("no", Some("wait" | "sorry" | "actually"))
                | ("wait", None)
                | ("actually" | "sorry", Some("no"))
                | ("make", Some("it" | "that"))
                | ("i", Some("mean"))
        ) {
            return true;
        }
        // Once a value or option has been offered, a later cue can revise it
        // even when the transcript has no pause or several intervening words.
        for word in terms {
            if preceding_value_or_choice
                && (matches!(word, "no" | "wait" | "actually" | "sorry")
                    || matches!((previous, word), ("make", "that" | "it") | ("i", "mean")))
            {
                return true;
            }
            preceding_value_or_choice |= spoken_value(word) || word == "or";
            previous = word;
        }
        preceding_speech |= !matches!(first, "no" | "yes" | "um" | "uh" | "erm")
            || next.is_some();
    }
    false
}

/// A fluent-looking sentence can still contain instructions or an accidental
/// repeat. A word-preserving edit cannot decide what the speaker meant here.
pub fn needs_full_edit(raw: &str) -> bool {
    let lower = raw.to_ascii_lowercase();
    // Send explicit spoken corrections to the editor regardless of which
    // value, choice or span of speech the speaker intends to replace.
    if super::umless::contains_retraction(&lower)
        || interrupted_statement(&lower)
    {
        return true;
    }
    // These ordinary opening clauses have no earlier instruction to revise.
    // Keep checking every subsequent cue, including repeats of the same words.
    let opening: Vec<_> = lower.split_whitespace().take(6)
        .map(|w| w.trim_end_matches(['.', '?', '!'])).collect();
    let ordinary = match opening.as_slice() {
        ["i", "meant", "to", _, ..] => Some(1),
        ["can" | "could" | "would", "you", "switch", "it", "off" | "on", ..] => Some(3),
        ["please", "ignore" | "disregard", "that", "email" | "message" | "warning" | "notification", ..] => Some(2),
        ["we" | "you" | "they" | "i", "should" | "could" | "can", "change", "it", "before" | "after" | "when", _, ..] => Some(3),
        _ => None,
    };
    let mut position = 0;
    let mut previous_sentence = "";
    let mut previous_word = "";
    for sentence in lower
        .split(['.', '?', '!', '\n'])
        .map(str::trim)
        .filter(|s| !s.is_empty())
    {
        if sentence == previous_sentence && sentence.split_whitespace().nth(2).is_some() {
            return true;
        }
        previous_sentence = sentence;
        // A spoken domain follows "at" in the same phrase. The two words
        // occurring in unrelated sentences are ordinary prose.
        let mut at = None;
        for (index, word) in words(sentence).into_iter().enumerate() {
            let ordinary_opening = ordinary == Some(position);
            position += 1;
            match (previous_word, word) {
                // A later instruction can revise an earlier sentence even if
                // both read fluently. Let the editor see the entire draft.
                ("change" | "switch", "that" | "it" | "this")
                | ("forget" | "disregard" | "strike" | "ignore", "that")
                | ("i", "meant") if !ordinary_opening => return true,
                ("never", "mind")
                | (_, "nevermind" | "correction") => return true,
                (_, "indent" | "outdent" | "underscore" | "capitalize" | "capitalise")
                | ("all", "caps" | "capitals")
                | ("snake" | "camel" | "pascal" | "kebab" | "title" | "upper" | "lower", "case")
                | (_, "snakecase" | "camelcase" | "pascalcase" | "kebabcase") => return true,
                (_, "at") => at = Some(index),
                (_, "dot") if at.is_some_and(|start| (2..=6).contains(&(index - start))) => {
                    return true
                }
                _ => {}
            }
            previous_word = word;
        }
    }
    false
}

// Word matching alone cannot distinguish "re-sign" from "re sign", or
// "$4.50" from "4, 50". Preserve whole tokens including their internal
// punctuation, currency, case and adjacent signs.
fn protected_tokens(text: &str) -> impl Iterator<Item = &str> {
    text.split_whitespace()
        .filter(|word| {
            word.contains(['-', ':', '$', '%']) || word.bytes().any(|b| b.is_ascii_digit())
        })
        .map(|word| word.strip_suffix([',', '.', '?', '!']).unwrap_or(word))
}

// An ordinary-sounding alternative beside a technical name can be another
// name. Ask the stronger editor instead of certifying unchanged spelling.
pub fn competing_names(text: &str) -> bool {
    words(text).windows(3).any(|w| {
        let technical = |word: &str| word.chars().skip(1).any(char::is_uppercase);
        w[1].eq_ignore_ascii_case("or") && technical(w[0]) != technical(w[2])
    })
}

pub fn eligible(raw: &str) -> bool {
    if raw.len() > 600
        || needs_full_edit(raw)
        || competing_names(raw)
        || raw.split_whitespace().any(|w| w.starts_with('-') || w.ends_with('-'))
        // A prose colon may introduce a heading or a list that needs layout.
        || raw.match_indices(':').any(|(i, _)| {
            !raw[..i].ends_with(|c: char| c.is_ascii_digit())
                || !raw[i + 1..].starts_with(|c: char| c.is_ascii_digit())
        })
        || !raw
            .chars()
            .all(|c| c.is_ascii_alphanumeric() || " ,.!?'\n-:$%".contains(c))
    {
        return false;
    }
    let words = words(raw);
    if !(3..=52).contains(&words.len()) {
        return false;
    }
    // Keep literal mention of a formatting command as speech. Other commands,
    // retractions, selection syntax and fillers need a separately grounded edit.
    let lower = raw.to_ascii_lowercase();
    // A second value after "no" may supersede the first.
    if words.iter().any(|w| w.eq_ignore_ascii_case("no")) && protected_tokens(raw).nth(1).is_some() {
        return false;
    }
    let literal = ["the phrase ", "the word ", "the words ", "the term "]
        .iter()
        .any(|prefix| {
            ["new paragraph", "new line"]
                .iter()
                .any(|cue| lower.contains(&format!("{prefix}{cue}")))
        });
    let ambiguous = [
        "wait",
        "actually",
        "sorry",
        "scratch",
        "instead",
        "specifically",
        "namely",
        "bullet",
        "colon",
        "quote",
        "unquote",
        "spelled",
        "uppercase",
        "lowercase",
        "hyphen",
        "dash",
        "correction",
        "verbatim",
    ];
    if words.iter().any(|w| hesitation(w))
        && (literal
            || words.iter().any(|w| {
                [
                    "word", "words", "term", "letter", "say", "says", "said", "called", "means",
                    "write", "typed", "verbatim",
                ]
                .iter()
                .any(|term| w.eq_ignore_ascii_case(term))
            }))
    {
        return false;
    }
    if words
        .iter()
        .any(|w| ambiguous.iter().any(|cue| w.eq_ignore_ascii_case(cue)))
    {
        return false;
    }
    if [
        "i mean",
        "no wait",
        "i meant",
        "make that",
        "make it ",
        "let me start",
        "or rather",
        "maybe not",
        "perhaps not",
        "never mind",
        "start again",
        "numbered list",
        "bullet point",
        "let's also",
        "and add",
    ]
    .iter()
    .any(|cue| lower.contains(cue))
    {
        return false;
    }
    if !literal && (lower.contains("new paragraph") || lower.contains("new line")) {
        return false;
    }
    if words.windows(2).any(|w| {
        ["first", "second", "third"].contains(&w[0].to_ascii_lowercase().as_str())
            && raw.contains(&format!("{},", w[0]))
    }) {
        return false;
    }
    // Limit the English-only local editor to English prose.
    words
        .iter()
        .filter(|w| {
            [
                "the", "a", "an", "to", "is", "it", "we", "i", "you", "this", "that", "do", "of",
                "my", "for", "in", "on", "are", "your", "and", "please",
            ]
            .iter()
            .any(|e| w.eq_ignore_ascii_case(e))
        })
        .take(2)
        .count()
        == 2
}

pub fn verified(raw: &str, proposal: &str) -> Option<String> {
    if !eligible(raw)
        || proposal.len() > raw.len() * 2
        || proposal.trim().is_empty()
        || !proposal
            .chars()
            .all(|c| c.is_ascii_alphanumeric() || " ,.!?'\n-\":$%".contains(c))
    {
        return None;
    }
    if proposal.contains('"')
        && !["the word ", "the words ", "the term ", "the phrase "]
            .iter()
            .any(|cue| raw.to_ascii_lowercase().contains(cue))
    {
        return None;
    }
    // Preserve a deliberate repeated answer when the formatter swallows it.
    // The rest of the proposed output still has to align word for word.
    let preserved;
    let proposal = if let Some((answer, rest)) = raw.split_once(", ") {
        let valid = matches!(answer.to_ascii_lowercase().as_str(), "no" | "yes")
            && rest
                .get(..answer.len() + 1)
                .is_some_and(|again| again.eq_ignore_ascii_case(&format!("{answer},")))
            && words(raw).len() == words(proposal).len() + 1;
        if valid
            && proposal
                .get(..answer.len())
                .is_some_and(|first| first.eq_ignore_ascii_case(answer))
        {
            preserved = format!(
                "{answer}, {}{}",
                answer.to_ascii_lowercase(),
                &proposal[answer.len()..]
            );
            &preserved
        } else {
            proposal
        }
    } else {
        proposal
    };
    if !protected_tokens(raw).eq(protected_tokens(proposal)) {
        return None;
    }
    let source = words(raw);
    let output = words(proposal);
    if output.iter().any(|w| hesitation(w)) {
        return None;
    }
    let mut i = 0;
    for item in output {
        while source
            .get(i)
            .is_some_and(|w| hesitation(w) && !w.eq_ignore_ascii_case(item))
        {
            i += 1;
        }
        let word = source.get(i)?;
        if word.eq_ignore_ascii_case(item) {
            // Keep capitals carrying a technical spelling or an acronym.
            if word.chars().skip(1).any(char::is_uppercase) && word != &item {
                return None;
            }
            i += 1;
        } else {
            let next = source.get(i + 1)?;
            if !item.chars().skip(1).any(char::is_uppercase)
                || !format!("{word}{next}").eq_ignore_ascii_case(item)
            {
                return None;
            }
            i += 2;
        }
    }
    while source.get(i).is_some_and(|w| hesitation(w)) {
        i += 1;
    }
    if i != source.len() || raw.matches('?').count() > proposal.matches('?').count() {
        return None;
    }
    Some(proposal.trim().to_owned())
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn ordinary_opening_clauses_do_not_hide_later_retractions() {
        for raw in ["I meant to tell you earlier.", "Can you switch it off?", "Please ignore that email from yesterday.", "We should change it before lunch."] {
            assert!(!needs_full_edit(raw), "{raw}");
            assert!(needs_full_edit(&format!("{raw} Change that to Friday.")));
        }
        for raw in ["Meet Thursday. I meant Friday.", "Please ignore that.", "Send it. Please ignore that email.", "Can you switch it to Friday?"] {
            assert!(needs_full_edit(raw), "{raw}");
        }
    }

    #[test]
    fn a_dot_in_a_separate_sentence_does_not_form_a_spoken_address() {
        assert!(!needs_full_edit("Meet at the gate. Look for the red dot on the map."));
        assert!(needs_full_edit("Mail Jo at north bank dot org today."));
    }

    #[test]
    fn spoken_corrections_require_the_complete_editor() {
        for raw in [
            "We expect anywhere from twenty to about 25 guests. No, make that 30.",
            "Order between 20 and 25. No, wait, 30.",
            "Order between twenty and twenty-five boxes. Make it thirty.",
            "We should order anywhere from 20 to about 25 for the meeting. Ah, no, make that 30.",
            "Set it from 10 through 20. Sorry, change the upper limit to 30.",
            "Book for 20 guests to about 25 guests. No, make that 30.",
            "Set aside either 20 or 25. Actually, make that 30.",
            "Book it for Monday or Tuesday, no wait, Wednesday.",
            "Order 20–25 boxes. Wait, no, 30.",
            "Order 20 - 25 boxes. I mean 30.",
            "Order 20 boxes. No, make it 30 to 35.",
            "Order 5 boxes, no, make that 6.",
            "Order twenty-five boxes. No, make that 30.",
            "Transfer 200 to savings. No, 300.",
            "Please bring 20 bags to room four. No, make that 25.",
            "We expect anywhere from twenty to about 25 guests. Uh, no, make that 30.",
            "We expect anywhere from twenty to just a little over 25 guests. No, make that 30.",
            "We can have 20 or maybe a little over 25. No, wait, 30.",
            "Book it for the fifth or maybe the sixth. No, wait, the seventh.",
            "We need the packages by Thursday for the meeting, actually, Friday.",
            "Please hold the smaller room for the group, sorry, the larger room.",
            "We need twenty to thirty chairs. No forty.",
            "We need twenty to thirty chairs no forty.",
            "We need twenty to thirty chairs. No around forty.",
            "We need twenty to thirty chairs. No at least forty.",
            "We need twenty to thirty chairs no at least forty.",
            "I could bring the gray or black case no probably the green case.",
            "Please reserve twenty chairs wait 40.",
            "Please reserve twenty chairs actually forty.",
            "Please reserve twenty chairs make that forty.",
            "Book for Thursday actually Friday.",
        ] {
            assert!(needs_full_edit(raw), "{raw}");
            assert!(super::super::local_automatic(raw).is_none(), "{raw}");
            assert!(!eligible(raw), "{raw}");
        }
        for raw in [
            "Order between 20 and 25, depending on availability.",
            "Can we book it for Monday or Tuesday?",
            "No. No. The case is still open.",
            "No, I want the other one.",
            "Please wait for the rest of the group.",
            "Please wait five minutes.",
            "We can wait ten minutes.",
            "Make it blue.",
            "Please make it blue.",
        ] {
            assert!(!needs_full_edit(raw), "{raw}");
        }
    }
    #[test]
    fn structured_values_can_finish_locally_only_when_preserved() {
        let raw = "We paid, um, $14.50 for the add-on to AB-704 at 9:15.";
        let clean = "We paid $14.50 for the add-on to AB-704 at 9:15.";
        assert_eq!(verified(raw, clean).as_deref(), Some(clean));
        for (from, to) in [
            ("$14.50", "$14, 50"),
            ("$14.50", "14.50"),
            ("add-on", "add on"),
            ("AB-704", "AB 704"),
            ("9:15", "9.15"),
        ] {
            assert!(verified(raw, &clean.replace(from, to)).is_none());
        }
        assert!(verified("We saw a 4% rise.", "We saw a 4 rise.").is_none());
        assert!(!eligible("Set the price to $45, no, $35."));
        assert!(verified("Set the value to -4.", "Set the value to 4.").is_none());
        assert!(!eligible(
            "Change the order to AB-704. Actually, make that AB-740."
        ));
        assert!(!eligible(
            "Here is the agenda: review costs, set a date, invite the team."
        ));
    }

    #[test]
    fn verifies_ordinary_counts_and_spontaneous_hesitations() {
        let raw = "We sent, um, 78 invitations on Friday.";
        assert_eq!(
            verified(raw, "We sent 78 invitations on Friday.").unwrap(),
            "We sent 78 invitations on Friday."
        );
        assert!(verified(raw, "We sent 87 invitations on Friday.").is_none());
        assert!(verified(raw, raw).is_none());
        assert!(verified("The price is 7.8 today.", "The price is 78 today.").is_none());
        assert!(verified("Give them 7 8 separately.", "Give them 7.8 separately.").is_none());
        assert!(verified("She said the word um again.", "She said the word again.").is_none());
        assert!(
            verified(
                "We referred to UM in the minutes.",
                "We referred to in the minutes."
            )
            .is_none()
        );
        assert!(verified("We use KVM or zen for this.", "We use KVM or zen for this.").is_none());
        assert!(
            verified(
                "We should, uh, leave only if the door opens.",
                "We should leave if the door opens."
            )
            .is_none()
        );
    }

    #[test]
    fn formatting_preserves_the_substance_and_technical_spellings() {
        assert!(verified("We use OpenBSD today.", "We use Openbsd today.").is_none());
        assert!(
            verified(
                "Do not leave unless the manager approves.",
                "Do not leave if the manager approves."
            )
            .is_none()
        );
        assert_eq!(
            verified(
                "No, no, I really want to do that.",
                "No, I really want to do that."
            )
            .as_deref(),
            Some("No, no, I really want to do that.")
        );
        assert!(
            verified(
                "We use Py Torch in the project.",
                "We use PyTorch in the project."
            )
            .is_some()
        );
        assert!(
            verified(
                "We have time, you may continue.",
                "We have time. You may continue."
            )
            .is_some()
        );
        assert!(verified("Take an apple. Sorry, I mean a pear.", "Take a pear.").is_none());
        assert!(
            verified(
                "The words new line appear in the letter.",
                "The words appear in the letter."
            )
            .is_none()
        );
    }
}
