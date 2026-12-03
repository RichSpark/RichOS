//! Spoken editing commands with an explicit target. Refuse ambiguous scope.
use super::umless;

fn key(word: &str) -> String {
    word.trim_matches(['.', ',', '?', '!', ':', ';'])
        .to_ascii_lowercase()
}

fn literal_or_complex(text: &str) -> bool {
    text.chars()
        .any(|c| !c.is_ascii_alphanumeric() && !" ,.!?'-".contains(c))
        || text.split_whitespace().any(|w| {
            matches!(
                key(w).as_str(),
                "quote"
                    | "unquote"
                    | "literal"
                    | "literally"
                    | "verbatim"
                    | "spelled"
                    | "backticks"
            )
        })
}

fn contains_cue(words: &[String], patterns: &[&[&str]]) -> Option<(usize, usize)> {
    let mut found = None;
    for i in 0..words.len() {
        for &p in patterns {
            if words
                .get(i..i + p.len())
                .is_some_and(|s| s.iter().map(String::as_str).eq(p.iter().copied()))
            {
                if found.is_some() {
                    return None;
                }
                found = Some((i, p.len()));
                break;
            }
        }
    }
    found
}

fn directives(words: &[String]) -> bool {
    words.iter().any(|w| {
        matches!(
            w.as_str(),
            "um" | "uh"
                | "erm"
                | "actually"
                | "scratch"
                | "sorry"
                | "instead"
                | "paragraph"
                | "bullet"
                | "numbered"
                | "comma"
                | "period"
                | "specifically"
                | "namely"
        )
    })
}

// The streaming recognizer can put a full stop at an acoustic-window edge
// and continue the same clause in lower case.
fn join_dependent_clauses(text: String) -> String {
    let mut words = Vec::<String>::new();
    for word in text.split_whitespace() {
        let next = word.trim_end_matches(['.', ',', '?', '!']);
        if matches!(
            next,
            "because"
                | "unless"
                | "if"
                | "when"
                | "until"
                | "provided"
                | "to"
                | "of"
                | "for"
                | "with"
                | "from"
                | "at"
                | "in"
                | "on"
                | "by"
                | "here"
                | "there"
        ) {
            if let Some(previous) = words
                .last_mut()
                .filter(|s| s.ends_with('.') && !s.ends_with(".."))
            {
                previous.pop();
            }
        }
        words.push(word.to_owned());
    }
    words.join(" ")
}

fn punctuate_request(text: String) -> String {
    let text = join_dependent_clauses(text);
    // A request can start with a location or a condition before its question.
    for (comma, _) in text.match_indices(", ") {
        let rest = &text[comma + 2..];
        if rest.split_whitespace().next().is_some_and(|w| {
            matches!(
                w.to_ascii_lowercase().as_str(),
                "can" | "could" | "will" | "would" | "may" | "should" | "do" | "does" | "did"
            )
        }) && !text[..comma].contains(['.', '?', '!'])
        {
            let marked = umless::mark_questions(rest);
            if marked != rest {
                return format!("{}{marked}", &text[..comma + 2]);
            }
        }
    }
    umless::mark_questions(&text)
}

/// Only splice a short replacement into the preceding phrase. A new
/// proposition may explain an earlier mistake several sentences back.
pub fn short_replacement<'a>(words: impl Iterator<Item = &'a str>) -> bool {
    let mut count = 0;
    for word in words {
        match key(word).as_str() {
            "if" | "unless" | "because" | "provided" | "when" => break,
            "is" | "are" | "was" | "were" | "am" | "has" | "have" | "had" | "will"
            | "would" | "should" | "meant" | "mistook" => return false,
            _ => count += 1,
        }
        if count > 6 {
            return false;
        }
    }
    count > 0
}

// A bare replacement count edits a single quantity in place. Keep the
// entire object, including units and destinations. Defer compound values,
// competing quantities and changes that may need singular agreement.
fn replace_count(before: &[&str], replacement: &str) -> Option<String> {
    let value = replacement.trim_end_matches(['.', '!', '?']);
    if value.parse::<u64>().ok()? <= 1 {
        return None;
    }
    let mut words = before.to_vec();
    let last = words.last_mut()?;
    *last = last.trim_end_matches(['.', ',']);
    let mut index = None;
    for (i, word) in words.iter().enumerate() {
        if let Ok(count) = word.parse::<u64>() {
            if count <= 1 || index.is_some() {
                return None;
            }
            index = Some(i);
        } else if !word.bytes().all(|c| c.is_ascii_alphabetic())
            || matches!(
                key(word).as_str(),
                "and" | "or" | "not" | "hundred" | "thousand" | "million"
            )
        {
            return None;
        }
    }
    let index = index?;
    if words.len() - index > 6 {
        return None;
    }
    words[index] = value;
    Some(format!(
        "{}{}",
        words.join(" "),
        &replacement[value.len()..]
    ))
}

fn explicit_repair(raw: &[&str], keys: &[String]) -> Option<String> {
    let (cue, len) = contains_cue(
        keys,
        &[
            &["sorry", "i", "mean"],
            &["no", "i", "mean"],
            &["no", "wait"],
            &["wait", "no"],
            &["or", "rather"],
            &["scratch", "that"],
            &["no", "make", "that"],
            &["no", "make", "it"],
            &["actually", "make", "that"],
            &["actually", "make", "it"],
        ],
    )?;
    if cue < 2
        || cue + len >= raw.len()
        || directives(&keys[..cue])
        || directives(&keys[cue + len..])
        || !short_replacement(raw[cue + len..].iter().copied())
    {
        return None;
    }
    // A standalone "Scratch that." starts a new instruction. Only the
    // explicit whole-sentence restart may decide how much to remove.
    if keys[cue] == "scratch" && raw[cue + len - 1].ends_with(['.', '!', '?']) {
        return None;
    }
    if keys[cue + 1] == "make"
        && cue + len + 1 == raw.len()
        && keys[cue + len].bytes().all(|c| c.is_ascii_digit())
    {
        return replace_count(&raw[..cue], raw[cue + len]);
    }
    let mut source = raw.to_vec();
    source[cue - 1] = source[cue - 1].trim_end_matches(['.', ',']);
    let source = source.join(" ");
    let repaired = umless::retract(&source);
    let actual: Vec<_> = repaired.split_whitespace().map(key).collect();
    let after = &keys[cue + len..];
    let keep = actual.len().checked_sub(after.len())?;
    if keep >= cue || cue - keep > 6 || actual[..keep] != keys[..keep] || actual[keep..] != *after {
        return None;
    }
    if keys[keep..cue].iter().any(|k| {
        matches!(
            k.as_str(),
            "not" | "no" | "never" | "only" | "unless" | "without" | "or" | "and" | "because"
        )
    }) {
        return None;
    }
    Some(join_dependent_clauses(repaired))
}

fn paragraphs(raw: &[&str], keys: &[String]) -> Option<String> {
    let mut result = String::new();
    let mut offset = 0;
    let mut seen = false;
    for i in 1..keys.len().saturating_sub(2) {
        if keys[i] != "new" || !matches!(keys[i + 1].as_str(), "paragraph" | "line") {
            continue;
        }
        let left = raw.get(offset..i)?;
        if left.is_empty()
            || !left.last()?.ends_with(['.', ',', '?', '!'])
            || !raw[i + 1].ends_with(['.', ',', '!', '?'])
            || !raw[i + 2].starts_with(char::is_uppercase)
            || directives(&keys[offset..i])
        {
            return None;
        }
        // "Say. New paragraph. Again." can be reporting words.
        if left.iter().any(|word| {
            matches!(
                key(word).as_str(),
                "say" | "command" | "words" | "phrase" | "called" | "means"
            )
        }) {
            return None;
        }
        let before = left.join(" ");
        let salutation = offset == 0
            && (2..=4).contains(&left.len())
            && matches!(keys[0].as_str(), "hi" | "hello" | "dear")
            && left[1..]
                .iter()
                .all(|word| word.starts_with(char::is_uppercase));
        if salutation {
            result.push_str(before.trim_end_matches(['.', ',']));
            result.push(',');
        } else if let Some(sentence) = before.strip_suffix(',') {
            result.push_str(sentence);
            result.push('.');
        } else {
            result.push_str(&before);
        }
        result.push_str(if keys[i + 1] == "paragraph" {
            "\n\n"
        } else {
            "\n"
        });
        offset = i + 2;
        seen = true;
    }
    if !seen || directives(&keys[offset..]) {
        return None;
    }
    result.push_str(&raw[offset..].join(" "));
    Some(result)
}

/// Delete an abandoned option and its aside only if both the rejected object
/// and the governing action are repeated. A genuine choice has no rejection.
fn backtrack(raw: &[&str], keys: &[String]) -> Option<String> {
    let (cue, n) = contains_cue(keys, &[&["or", "maybe", "not"], &["or", "perhaps", "not"]])?;
    let rest = &keys[cue + n..];
    let pivot = rest
        .iter()
        .position(|w| matches!(w.as_str(), "but" | "instead"))?;
    let reason = rest[..pivot]
        .iter()
        .position(|w| matches!(w.as_str(), "because" | "since"))
        .unwrap_or(pivot);
    if !(1..=5).contains(&reason)
        || reason > cue
        || keys[cue - reason..cue] != rest[..reason]
        || rest[..pivot]
            .iter()
            .any(|w| matches!(w.as_str(), "unless" | "except" | "only"))
    {
        return None;
    }
    let object_start = cue - reason;
    let resume = cue + n + pivot + 1;
    let action = (1..=4).rev().find(|&n| {
        object_start >= n
            && keys.get(resume..resume + n) == Some(&keys[object_start - n..object_start])
    })?;
    let mut retained = resume + action;
    // "I don't know, like X" after a repeated action is a hesitation. Keep
    // "something like X" and ordinary uses of "like" in the accepted option.
    for phrase in [
        &["i", "don't", "know", "like"][..],
        &["i", "do", "not", "know", "like"],
        &["um"],
        &["uh"],
    ] {
        if keys
            .get(retained..retained + phrase.len())
            .is_some_and(|s| s.iter().map(String::as_str).eq(phrase.iter().copied()))
        {
            retained += phrase.len();
            break;
        }
    }
    if retained >= keys.len() || directives(&keys[..object_start]) || directives(&keys[retained..])
    {
        return None;
    }
    let mut result = raw[..object_start].join(" ");
    result.push(' ');
    result.push_str(&raw[retained..].join(" "));
    Some(punctuate_request(result))
}

// Replace an entire abandoned instruction only when the speaker explicitly
// retracts it and repeats its governing verb in a new sentence.
fn restarted_action(raw: &[&str], keys: &[String]) -> Option<String> {
    let (cue, _) = contains_cue(keys, &[&["scratch", "that"]])?;
    let mut start = cue;
    if start > 0 && matches!(keys[start - 1].as_str(), "actually" | "sorry" | "no") {
        start -= 1;
    }
    if start == 0
        || !raw[start - 1].ends_with(['.', '!'])
        || !raw[cue + 1].ends_with(['.', '!'])
        || cue + 3 >= raw.len()
    {
        return None;
    }
    let sentence = raw[..start - 1]
        .iter()
        .rposition(|w| w.ends_with(['.', '?', '!']))
        .map_or(0, |i| i + 1);
    let old = sentence + usize::from(keys[sentence] == "please");
    let new = cue + 2 + usize::from(keys[cue + 2] == "please");
    if old >= start
        || keys[old] != keys[new]
        || !raw[cue + 2].starts_with(char::is_uppercase)
        || directives(&keys[..sentence])
        || directives(&keys[cue + 2..])
    {
        return None;
    }
    Some(
        raw[..sentence]
            .iter()
            .chain(&raw[cue + 2..])
            .copied()
            .collect::<Vec<_>>()
            .join(" "),
    )
}

// Require an announced count, ordered markers and a nonempty spoken item
// after each. Dates, ordinal adjectives and conversational choices stay prose.
fn announced_list(raw: &[&str], keys: &[String]) -> Option<String> {
    let ordinal = [
        "first", "second", "third", "fourth", "fifth", "sixth", "seventh", "eighth", "ninth",
        "tenth",
    ];
    let numbers = [
        "one", "two", "three", "four", "five", "six", "seven", "eight", "nine", "ten",
    ];
    let mut markers = Vec::new();
    for (index, word) in keys.iter().enumerate() {
        if let Some(value) = ordinal.iter().position(|k| k == word) {
            if value != markers.len() || !raw[index].ends_with([',', ':']) {
                return None;
            }
            markers.push(index);
        }
    }
    if markers.len() < 2 {
        return None;
    }
    let first = markers[0];
    if first == 0 || !raw[first - 1].ends_with(['.', ':']) || directives(&keys[..first]) {
        return None;
    }
    let count = markers.len();
    if !keys[..first].windows(2).any(|p| {
        (p[0] == numbers[count - 1] || p[0].parse::<usize>() == Ok(count))
            && matches!(
                p[1].as_str(),
                "items"
                    | "steps"
                    | "tasks"
                    | "things"
                    | "points"
                    | "reasons"
                    | "questions"
                    | "goals"
                    | "changes"
                    | "options"
                    | "requirements"
            )
    }) {
        return None;
    }
    let mut output = raw[..first]
        .join(" ")
        .trim_end_matches(['.', ':'])
        .to_owned();
    output.push(':');
    markers.push(raw.len());
    for (i, bounds) in markers.windows(2).enumerate() {
        let start = bounds[0] + 1;
        let end = bounds[1];
        if start >= end
            || directives(&keys[start..end])
            || !raw[end - 1].ends_with(['.', '?', '!'])
            || raw[start..end - 1]
                .iter()
                .any(|w| w.ends_with(['.', '?', '!']))
        {
            return None;
        }
        let mut item = raw[start..end].join(" ").trim_end_matches('.').to_owned();
        item.get_mut(..1)?.make_ascii_uppercase();
        output.push_str(&format!("\n{}. {item}", i + 1));
    }
    Some(output)
}

pub(super) fn edit(text: &str) -> Option<String> {
    if literal_or_complex(text) {
        return None;
    }
    let raw: Vec<_> = text.split_whitespace().collect();
    if !(4..=100).contains(&raw.len()) {
        return None;
    }
    let keys: Vec<_> = raw.iter().map(|w| key(w)).collect();
    let result = paragraphs(&raw, &keys)
        .or_else(|| announced_list(&raw, &keys))
        .or_else(|| restarted_action(&raw, &keys))
        .or_else(|| explicit_repair(&raw, &keys))
        .or_else(|| backtrack(&raw, &keys))?;
    (result != text).then_some(result)
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn a_new_count_preserves_the_object_unit_and_recipient() {
        for (spoken, expected) in [
            (
                "We need 3 laptops for the new hires, actually make that 4.",
                "We need 4 laptops for the new hires.",
            ),
            (
                "Transfer 200 dollars to savings, no make that 300.",
                "Transfer 300 dollars to savings.",
            ),
            ("Order 5 boxes, no make that 6.", "Order 6 boxes."),
            (
                "Set the timer for 20 minutes. Actually, make it 25.",
                "Set the timer for 25 minutes.",
            ),
            ("Invite 30 guests, no make it 40.", "Invite 40 guests."),
            (
                "Book the room for 10 people, actually make it 12.",
                "Book the room for 12 people.",
            ),
        ] {
            assert_eq!(
                crate::writing::local_automatic(spoken).as_deref(),
                Some(expected),
                "{spoken}"
            );
        }
    }

    #[test]
    fn uncertain_quantity_scope_requires_the_editor() {
        for spoken in [
            "Send 30 tickets to the office, no make that 40 tickets.",
            "Order 3 boxes for 8 guests, actually make it 5.",
            "Set the timer for 20 minutes, actually make it 1.",
            "Order three boxes, no make that four.",
        ] {
            assert!(
                crate::writing::local_automatic(spoken).is_none(),
                "{spoken}"
            );
            assert_eq!(crate::writing::retract_ending(spoken), spoken);
        }
    }

    #[test]
    fn keeps_the_entire_replacement_and_its_condition() {
        assert_eq!(
            edit("Send 35 forms. No, make that 15 forms if the office approves.").as_deref(),
            Some("Send 15 forms if the office approves.")
        );
        assert_eq!(edit("Keep the receipt. Please book a desk. Actually, scratch that. Book a room with two chairs.").as_deref(),
            Some("Keep the receipt. Book a room with two chairs."));
        assert!(edit("Describe the command scratch that and book a room.").is_none());
        assert!(edit("Book the hotel. Scratch that. The ferry may be canceled.").is_none());
    }

    #[test]
    fn formats_announced_ordinals_and_greetings() {
        assert_eq!(
            edit("Two questions for today. First, where is it? Second, is the gate open?")
                .as_deref(),
            Some("Two questions for today:\n1. Where is it?\n2. Is the gate open?")
        );
        assert_eq!(
            edit("Dear Robin. New paragraph. Thank you.").as_deref(),
            Some("Dear Robin,\n\nThank you.")
        );
        for text in [
            "There are two things. First responders arrived. Second, we left.",
            "Two questions. First, where is it? Third, when is it?",
            "Two goals. First, keep the report. Second, no, actually, send it.",
        ] {
            assert!(edit(text).is_none(), "{text}");
        }
    }
    #[test]
    fn copies_the_entire_repaired_instruction_and_its_qualifiers() {
        for (raw, want) in [
            (
                "Arrange the visit for Wednesday morning. Sorry, I mean Thursday evening. unless the permit expires.",
                "Arrange the visit for Thursday evening unless the permit expires.",
            ),
            (
                "They should test the green board, no wait, the purple board, if the driver arrives.",
                "They should test the purple board, if the driver arrives.",
            ),
            (
                "Please review Tuesday, or rather Wednesday because the site is closed.",
                "Please review Wednesday because the site is closed.",
            ),
        ] {
            assert_eq!(edit(raw).as_deref(), Some(want), "{raw}");
        }
        assert!(edit("Do not use Friday or Saturday unless, sorry, I mean Thursday.").is_none());
    }

    #[test]
    fn converts_standalone_layout_commands_without_rewriting_text() {
        assert_eq!(
            edit("The gate is open, new paragraph. Please come inside. New line. Bring a coat.")
                .as_deref(),
            Some("The gate is open.\n\nPlease come inside.\nBring a coat.")
        );
        for raw in [
            "Please start a new paragraph here.",
            "The phrase new line sounds strange.",
            "Say. New paragraph. Again.",
        ] {
            assert!(edit(raw).is_none(), "{raw}");
        }
    }

    #[test]
    fn removes_only_the_retracted_branch_of_a_repeated_action() {
        for (raw, want) in [
            (
                "Can you bring the blue folder, or maybe not the blue folder because it is wet, but bring the red one.",
                "Can you bring the red one?",
            ),
            (
                "Please walk to the lake. Or perhaps not the lake since it may flood, but walk to, I don't know, like the museum and wait outside.",
                "Please walk to the museum and wait outside.",
            ),
            (
                "Let's visit the park, or maybe not the park, but visit something like a garden.",
                "Let's visit something like a garden.",
            ),
        ] {
            assert_eq!(edit(raw).as_deref(), Some(want), "{raw}");
        }
        assert_eq!(edit("Before lunch, can you walk to the port or maybe not the port because it is shut, but walk to the park and wait. for me. here.").as_deref(),
            Some("Before lunch, can you walk to the park and wait for me here?"));
        for raw in [
            "We could bring the blue folder or the red folder.",
            "Bring one folder. Or maybe not both, but bring a case.",
            "Bring it, or maybe not it unless they call, but bring that.",
        ] {
            assert!(edit(raw).is_none(), "{raw}");
        }
    }
}
