//! A small formatter may change punctuation or conventional spelling only
//! when the finished audio independently supports every word it returns.
fn words(text: &str) -> Vec<&str> {
    text.split(|c: char| !c.is_alphanumeric() && c != '\'')
        .filter(|w| !w.is_empty())
        .collect()
}

pub fn eligible(raw: &str) -> bool {
    if raw.len() > 600
        || raw.bytes().any(|b| b.is_ascii_digit())
        || raw.contains('-')
        || !raw
            .chars()
            .all(|c| c.is_ascii_alphanumeric() || " ,.!?'\n-".contains(c))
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
    let literal = ["the phrase ", "the word ", "the words ", "the term "]
        .iter()
        .any(|prefix| {
            ["new paragraph", "new line"]
                .iter()
                .any(|cue| lower.contains(&format!("{prefix}{cue}")))
        });
    let ambiguous = [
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
        "verbatim",
        "uh",
        "um",
        "erm",
        "uhh",
        "umm",
    ];
    if words
        .iter()
        .any(|w| ambiguous.iter().any(|cue| w.eq_ignore_ascii_case(cue)))
    {
        return false;
    }
    if [
        "i mean",
        "no wait",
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
            .all(|c| c.is_ascii_alphanumeric() || " ,.!?'\n-\"".contains(c))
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
    let source = words(raw);
    let output = words(proposal);
    let mut i = 0;
    for item in output {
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
    if i != source.len() || raw.matches('?').count() > proposal.matches('?').count() {
        return None;
    }
    Some(proposal.trim().to_owned())
}

#[cfg(test)]
mod tests {
    use super::*;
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
