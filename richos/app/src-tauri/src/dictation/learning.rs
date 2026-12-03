//! Optional personal spelling memory. Only a small, repeated name change in
//! an otherwise identical insertion qualifies. Never store the surrounding draft.
use super::store::Settings;
use serde::{Deserialize, Serialize};

const MAX_PAIRS: usize = 64;

#[derive(Clone, Debug, PartialEq, Eq, Serialize, Deserialize)]
pub struct Memory {
    pub generation: String,
    pairs: Vec<Pair>,
}

#[derive(Clone, Debug, PartialEq, Eq, Serialize, Deserialize)]
struct Pair {
    from: String,
    to: String,
    confirmed: bool,
    #[serde(default)]
    signature: bool,
    #[serde(default)]
    heard: Option<String>,
    #[serde(default)]
    variants: Vec<String>,
}

impl Pair {
    fn valid(&self) -> bool {
        if !self.signature {
            return self.heard.is_none()
                && self.variants.is_empty()
                && plausible(&self.from, &self.to);
        }
        let close = |s: &str| {
            (2..=36).contains(&s.chars().count())
                && s.chars().all(char::is_alphabetic)
                && s.to_lowercase().chars().next() == self.to.to_lowercase().chars().next()
                && richos_core::spoken::levenshtein(&s.to_lowercase(), &self.to.to_lowercase()) <= 2
        };
        self.to.starts_with(char::is_uppercase)
            && close(&self.to)
            && self.variants.len() <= 3
            && self.heard.as_deref().is_some_and(close)
            && std::iter::once(&self.from)
                .chain(&self.variants)
                .all(|s| s != &self.to && close(s))
    }

    // The same spoken ending can be formatted differently on successive
    // attempts. Accept an observed spelling or a partial correction along
    // the shortest edit from that exact spoken token to the confirmed name.
    // A different nearby name is not evidence.
    fn matches_signature(&self, name: &str) -> bool {
        use richos_core::spoken::levenshtein;
        let Some(heard) = &self.heard else {
            return false;
        };
        if name == self.to || !name.chars().all(char::is_alphabetic) || name.len() > 144 {
            return false;
        }
        let candidate = name.to_lowercase();
        let target = self.to.to_lowercase();
        std::iter::once(&self.from)
            .chain(&self.variants)
            .any(|s| s.to_lowercase() == candidate)
            || levenshtein(heard, &candidate) + levenshtein(&candidate, &target)
                == levenshtein(heard, &target)
    }

    fn same_source(&self, other: &Self) -> bool {
        if self.signature && other.signature {
            self.heard == other.heard
        } else {
            self.from.eq_ignore_ascii_case(&other.from)
        }
    }
}

pub fn last_name_token(raw: &str) -> Option<String> {
    let word = raw
        .trim_end_matches(|c: char| c.is_whitespace() || ".,!?".contains(c))
        .split_whitespace()
        .next_back()?;
    ((2..=36).contains(&word.chars().count()) && word.chars().all(char::is_alphabetic))
        .then(|| word.to_lowercase())
}

// A short name at the end of a signed message can also be an ordinary word.
// Require a separate closing line and never transfer that edit into the body.
// "Thanks, Pat" and similar closings can address the recipient directly.
fn signature(text: &str) -> Option<(&str, &str, &str)> {
    let end = text.trim_end().trim_end_matches('.');
    let name = end.split_whitespace().next_back()?;
    let head = &end[..end.len() - name.len()];
    let (body, closing) = head
        .trim_end()
        .trim_end_matches(',')
        .trim_end()
        .rsplit_once('\n')?;
    if body.trim().is_empty() {
        return None;
    }
    let closing = closing.trim();
    if !matches!(
        closing.to_ascii_lowercase().as_str(),
        "best"
            | "all the best"
            | "best wishes"
            | "regards"
            | "kind regards"
            | "best regards"
            | "warm regards"
            | "sincerely"
            | "yours sincerely"
            | "yours truly"
    ) {
        return None;
    }
    Some((head, name, &text[end.len()..]))
}

fn signature_change(before: &str, after: &str) -> Option<(String, String)> {
    if !prose(before) || !prose(after) {
        return None;
    }
    let (head, from, _) = signature(before)?;
    let (prefix, to, _) = signature(after)?;
    (head.trim_end().trim_end_matches(',') == prefix.trim_end().trim_end_matches(','))
        .then(|| (from.to_owned(), to.to_owned()))
}

pub fn optional<'de, D: serde::Deserializer<'de>>(input: D) -> Result<Option<Memory>, D::Error> {
    let value = serde_json::Value::deserialize(input)?;
    Ok(serde_json::from_value::<Memory>(value).ok().filter(|m| {
        !m.generation.is_empty() && m.pairs.len() <= MAX_PAIRS && m.pairs.iter().all(Pair::valid)
    }))
}

impl Default for Memory {
    fn default() -> Self {
        Self {
            generation: richos_core::cleaner::capture_id(),
            pairs: Vec::new(),
        }
    }
}

impl Memory {
    pub fn view(&self) -> serde_json::Value {
        serde_json::json!({"generation":self.generation,"pairs":self.pairs})
    }

    pub fn forget(&mut self, generation: &str, index: usize) -> bool {
        if generation != self.generation || index >= self.pairs.len() {
            return false;
        }
        self.pairs.remove(index);
        self.generation = richos_core::cleaner::capture_id();
        true
    }

    #[cfg(test)]
    fn observe(&mut self, before: &str, after: &str) -> &'static str {
        self.observe_with_source(before, after, last_name_token(before))
    }

    fn observe_with_source(
        &mut self,
        before: &str,
        after: &str,
        heard: Option<String>,
    ) -> &'static str {
        if before == after {
            return "unchanged";
        }
        // A person who changes a learned spelling back should never have to
        // fight it again or accidentally teach the inverse replacement.
        if self
            .pairs
            .iter()
            .any(|p| p.confirmed && reversed(before, after, p))
        {
            self.pairs.retain(|p| !reversed(before, after, p));
            self.generation = richos_core::cleaner::capture_id();
            return "undone_spelling";
        }
        let (from, to, signature) = if let Some((from, to)) = signature_change(before, after) {
            (from, to, true)
        } else if let Some((from, to)) = change(before, after) {
            (from, to, false)
        } else {
            return "other_edit";
        };
        let candidate = Pair {
            from,
            to,
            signature,
            heard: if signature { heard } else { None },
            variants: Vec::new(),
            confirmed: false,
        };
        if !candidate.valid() {
            return "other_edit";
        }
        if let Some(pair) = self.pairs.iter_mut().find(|p| {
            p.signature == signature
                && (if signature {
                    p.same_source(&candidate)
                } else {
                    p.from == candidate.from
                })
                && p.to == candidate.to
        }) {
            if pair.signature
                && pair.from != candidate.from
                && !pair.variants.contains(&candidate.from)
            {
                if pair.variants.len() >= 3 {
                    return "other_edit";
                }
                pair.variants.push(candidate.from);
            }
            pair.confirmed = true;
            return "repeated_spelling";
        }
        if self.pairs.len() >= MAX_PAIRS {
            return "memory_full";
        }
        self.pairs.push(candidate);
        "possible_spelling"
    }

    pub fn respecting_vocabulary(
        &self,
        original: &str,
        edited: &str,
        raw: &serde_json::Value,
    ) -> Option<String> {
        let saved = super::vocabulary::Saved::read(raw).ok()?;
        let rules = saved
            .personal
            .iter()
            .chain(saved.by_company.values().flatten());
        let lower = original.to_lowercase();
        for rule in rules {
            if [&rule.spelling, &rule.heard_as]
                .iter()
                .any(|s| !s.trim().is_empty() && lower.contains(&s.to_lowercase()))
            {
                return None;
            }
        }
        self.apply(original, edited)
    }

    fn apply(&self, original: &str, edited: &str) -> Option<String> {
        if !prose(original) || !prose(edited) {
            return None;
        }
        let mut changes = Vec::new();
        for pair in &self.pairs {
            if !pair.confirmed
                || !pair.valid()
                || self
                    .pairs
                    .iter()
                    .any(|p| p.same_source(pair) && p.to != pair.to)
            {
                continue;
            }
            if pair.signature {
                let Some((head, name, _)) = signature(edited) else {
                    continue;
                };
                if last_name_token(original) == pair.heard && pair.matches_signature(name) {
                    let closing = head.trim_end();
                    if !closing.ends_with(',') && !head[closing.len()..].contains('\n') {
                        changes.push((closing.len(), closing.len(), ","));
                    }
                    changes.push((head.len(), head.len() + name.len(), pair.to.as_str()));
                }
                continue;
            }
            let heard: Vec<_> = matches_for(original, &pair.from).collect();
            let written: Vec<_> = matches_for(edited, &pair.from).collect();
            // A provider can drop or move a repeated word. Never use the
            // evidence for one occurrence to rewrite another one.
            if heard.len() != written.len() {
                continue;
            }
            for (source, at) in heard.into_iter().zip(written) {
                if pair.from.contains(' ')
                    || (person_reference(original, source, pair.from.len())
                        && person_reference(edited, at, pair.from.len()))
                {
                    changes.push((at, at + pair.from.len(), pair.to.as_str()));
                }
            }
        }
        changes.sort_unstable();
        changes.dedup();
        if changes.is_empty() || changes.windows(2).any(|w| w[0].1 > w[1].0) {
            return None;
        }
        let mut result = edited.to_owned();
        for (i, j, name) in changes.into_iter().rev() {
            result.replace_range(i..j, name);
        }
        (result.chars().count() <= richos_core::writing::MAX_CHARACTERS).then_some(result)
    }
}

pub fn active(s: &Settings) -> Option<&Memory> {
    (s.on && s.automatic_cleanup_consent.is_some())
        .then_some(s.spelling_memory.as_ref())
        .flatten()
}

// Hold the store lock only for the local update. A concurrent forget, account
// change or revocation invalidates both the sample and any pending update.
pub fn observe(
    dir: &std::path::Path,
    generation: &str,
    anchor: &super::insert::Anchor,
    count: isize,
    heard: Option<String>,
) -> Option<&'static str> {
    let allowed = |s: &Settings| active(s).is_some_and(|m| m.generation == generation);
    if !allowed(&super::store::read(dir).ok()?) {
        return None;
    }
    let (_, edited) = anchor.spelling_sample(Some(count))?;
    let _lock = super::store::lock(dir).ok()?;
    let mut settings = super::store::read(dir).ok()?;
    if !allowed(&settings) {
        return None;
    }
    let result =
        settings
            .spelling_memory
            .as_mut()?
            .observe_with_source(&anchor.original, &edited, heard);
    if matches!(
        result,
        "possible_spelling" | "repeated_spelling" | "undone_spelling"
    ) {
        super::store::write(dir, &settings).ok()?;
    }
    Some(result)
}

// Capitalization and edit distance alone cannot distinguish a person
// from a month, a verb or a modal. Require a positive grammatical cue for
// a single-word name. Ambiguous positions keep the original spelling.
fn person_reference(text: &str, at: usize, len: usize) -> bool {
    let left = &text[..at];
    if left.trim_end_matches([' ', '\t']).ends_with(['\n', '\r']) {
        return false;
    }
    let mut words = left.split_whitespace().rev();
    let Some(previous) = words.next() else {
        return false;
    };
    let previous = previous.to_ascii_lowercase();
    let before = words.next().unwrap_or_default().to_ascii_lowercase();
    let next = text[at + len..].trim_start_matches([',', ' ']);
    if next.starts_with(|c: char| c.is_ascii_digit()) {
        return false;
    }
    match previous.as_str() {
        "ask" | "asked" | "asking" | "tell" | "told" | "telling" | "email" | "emailed"
        | "emailing" | "call" | "called" | "calling" | "contact" | "contacted" | "contacting"
        | "invite" | "invited" | "inviting" | "notify" | "notified" | "ping" | "pinged"
        | "message" | "messaged" | "text" | "texted" | "remind" | "reminded" | "cc" | "bcc"
        | "dear" | "hi" | "hi," | "hello" | "hello," | "hey" | "hey," | "mr" | "mr." | "mrs"
        | "mrs." | "ms" | "ms." | "dr" | "dr." => true,
        "with" => matches!(
            before.as_str(),
            "meet"
                | "meeting"
                | "met"
                | "spoke"
                | "speak"
                | "talk"
                | "talked"
                | "chat"
                | "chatted"
                | "check"
                | "checked"
        ),
        "to" => matches!(
            before.as_str(),
            "speak"
                | "spoke"
                | "talk"
                | "talked"
                | "reply"
                | "replied"
                | "write"
                | "wrote"
                | "listen"
                | "listened"
        ),
        _ => false,
    }
}

fn reversed(before: &str, after: &str, pair: &Pair) -> bool {
    if pair.signature {
        return signature_change(before, after)
            .is_some_and(|(a, b)| a == pair.to && pair.matches_signature(&b));
    }
    matches_for(before, &pair.to).any(|i| {
        if !pair.from.contains(' ') && !person_reference(before, i, pair.to.len()) {
            return false;
        }
        after
            .strip_prefix(&before[..i])
            .and_then(|s| s.strip_prefix(&pair.from))
            == Some(&before[i + pair.to.len()..])
    })
}

fn prose(s: &str) -> bool {
    !s.contains(['@', '/', '\\', '`', '_', '"', '“', '”', '#', '='])
        && !s.split_whitespace().any(|w| {
            matches!(
                w.trim_matches(|c: char| !c.is_alphabetic())
                    .to_ascii_lowercase()
                    .as_str(),
                "password"
                    | "passphrase"
                    | "secret"
                    | "token"
                    | "literal"
                    | "verbatim"
                    | "quote"
                    | "spelled"
                    | "spell"
            )
        })
}

fn matches_for<'a>(text: &'a str, source: &'a str) -> impl Iterator<Item = usize> + 'a {
    text.match_indices(source).filter_map(move |(i, _)| {
        let left = text[..i].chars().next_back();
        let right = &text[i + source.len()..];
        let boundary = right.is_empty()
            || right.starts_with(char::is_whitespace)
            || right.chars().next().is_some_and(|c| {
                ".,!?;:".contains(c)
                    && (right.len() == 1 || right[1..].starts_with(char::is_whitespace))
            });
        (left.is_none_or(char::is_whitespace) && boundary).then_some(i)
    })
}

fn plausible(from: &str, to: &str) -> bool {
    if from == to
        || ![from, to].iter().all(|s| {
            (3..=48).contains(&s.len())
                && s.split(' ').count() <= 2
                && s.split(' ')
                    .all(|w| w.chars().count() >= 2 && w.chars().all(char::is_alphabetic))
        })
        || !to.starts_with(char::is_uppercase)
    {
        return false;
    }
    let compact = |s: &str| s.to_lowercase().replace(' ', "");
    let a = compact(from);
    let b = compact(to);
    // Avoid learning a change of intent, a sentence-initial capital or a
    // generic one-word substitution like cloud -> Claude in unrelated prose.
    if a == b {
        return from.contains(' ') || to.chars().skip(1).any(char::is_uppercase);
    }
    if !from.contains(' ') && !from.starts_with(char::is_uppercase) {
        return false;
    }
    a.chars().next() == b.chars().next() && richos_core::spoken::levenshtein(&a, &b) <= 2
}

// Require matching words on both sides. This rejects typing beyond the end,
// replacing the field and compound edits. Preserve punctuation exactly.
fn change(before: &str, after: &str) -> Option<(String, String)> {
    if !prose(before) || !prose(after) {
        return None;
    }
    let mut start = 0;
    for ((i, a), b) in before.char_indices().zip(after.chars()) {
        if a != b {
            break;
        }
        if a.is_whitespace() {
            start = i + a.len_utf8();
        }
    }
    if start == 0 {
        return None;
    }
    let mut suffix = 0;
    for ((i, a), b) in before[start..]
        .char_indices()
        .rev()
        .zip(after[start..].chars().rev())
    {
        if a != b {
            break;
        }
        if a.is_whitespace() || ".,!?;:".contains(a) {
            suffix = before.len() - start - i;
        }
    }
    if suffix == 0 || !before[before.len() - suffix..].contains(char::is_alphabetic) {
        return None;
    }
    let mut end = before.len() - suffix;
    let mut other = after.len() - suffix;
    // A shared second name can disambiguate a common first word.
    if !before[start..end].contains(' ') && before[end..].starts_with(' ') {
        let next = before[end + 1..]
            .split(|c: char| !c.is_alphabetic())
            .next()?;
        if next.starts_with(char::is_uppercase) && !after[start..other].contains(' ') {
            end += 1 + next.len();
            other += 1 + next.len();
        }
    }
    let a = &before[start..end];
    let b = &after[start..other];
    plausible(a, b).then(|| (a.to_owned(), b.to_owned()))
}

#[cfg(test)]
mod tests {
    use super::*;
    #[test]
    fn repeated_name_changes_transfer_without_learning_the_sentence() {
        let mut m = Memory::default();
        let raw = "Please open cloud code today.";
        let fixed = "Please open Claude Code today.";
        assert_eq!(m.observe(raw, fixed), "possible_spelling");
        assert_eq!(m.apply(raw, raw), None);
        assert_eq!(
            m.observe("Use cloud code again.", "Use Claude Code again."),
            "repeated_spelling"
        );
        assert_eq!(m.apply(raw, raw).as_deref(), Some(fixed));
        assert_eq!(m.apply(raw, "Please check the cloud today."), None);
        assert_eq!(m.apply(raw, "Please open cloud code.txt today."), None);
        assert!(!m.view().to_string().contains("today"));
        let id = m.generation.clone();
        assert!(m.forget(&id, 0));
        assert!(!m.forget(&id, 0));
        assert_eq!(m.apply(raw, raw), None);
    }
    #[test]
    fn explicit_vocabulary_and_revocation_take_priority() {
        let mut m = Memory::default();
        let raw = "Ask Karen tomorrow.";
        for _ in 0..2 {
            m.observe(raw, "Ask Karin tomorrow.");
        }
        let rules = serde_json::json!({"selectedCompany":null,"byCompany":{},"personal":[{"spelling":"Karen","heardAs":""}]});
        assert_eq!(m.respecting_vocabulary(raw, raw, &rules), None);
        let mut settings = Settings {
            on: true,
            spelling_memory: Some(m),
            ..Settings::default()
        };
        assert!(active(&settings).is_none());
        settings.automatic_cleanup_consent = Some(super::super::store::WritingConsent {
            account: "a".into(),
            destination: "b".into(),
        });
        assert!(active(&settings).is_some());
        settings.on = false;
        assert!(active(&settings).is_none());
        let mut value = serde_json::to_value(&settings).unwrap();
        value["spellingMemory"] = serde_json::json!({"generation":"","pairs":[]});
        assert!(serde_json::from_value::<Settings>(value)
            .unwrap()
            .spelling_memory
            .is_none());
    }

    #[test]
    fn reversing_a_learned_edit_removes_it_without_teaching_the_inverse() {
        let mut m = Memory::default();
        let raw = "Open cloud code today.";
        let edited = "Open Claude Code today.";
        for _ in 0..2 {
            m.observe(raw, edited);
        }
        assert_eq!(m.observe(edited, raw), "undone_spelling");
        assert!(m.pairs.is_empty());
    }

    #[test]
    fn sign_off_learning_survives_lowercase_and_layout_changes() {
        let raw = "Good work. Best rose.";
        for second in ["Rose", "Roe"] {
            let mut m = Memory::default();
            for before in [
                "Good work.\nBest rose.".to_string(),
                format!("Good work.\nBest, {second}"),
            ] {
                m.observe_with_source(&before, "Good work.\nBest,\nRo", last_name_token(raw));
            }
            for (shown, expected) in [
                ("Best rose.", "Best, Ro."),
                ("Best, Rose", "Best, Ro"),
                ("Best,\nRoe", "Best,\nRo"),
            ] {
                assert_eq!(
                    m.apply(raw, &format!("Good work.\n{shown}")),
                    Some(format!("Good work.\n{expected}"))
                );
            }
            assert_eq!(m.apply(raw, "Best rose."), None);
            assert_eq!(m.apply(raw, "Good work.\nBest, Ron"), None);
        }
        assert!(signature_change("One message.\nBest rose.", "Other message.\nBest, Ro").is_none());
    }

    #[test]
    fn two_visible_variants_of_one_spoken_signature_count_together() {
        let mut m = Memory::default();
        let raw = "Good work. Best rose.";
        for variant in ["Rose", "Roze"] {
            m.observe_with_source(
                &format!("Good work.\nBest, {variant}"),
                "Good work.\nBest, Ro",
                last_name_token(raw),
            );
        }
        assert_eq!(m.pairs.len(), 1);
        assert_eq!(
            m.apply(raw, "Good work.\nBest, Rose").as_deref(),
            Some("Good work.\nBest, Ro")
        );
        assert_eq!(
            m.apply(raw, "Good work.\nBest, Roze").as_deref(),
            Some("Good work.\nBest, Ro")
        );
        assert_eq!(m.apply(raw, "Good work.\nBest, Ron"), None);
        assert_eq!(
            m.apply("Good work. Best Ron.", "Good work.\nBest, Rose"),
            None
        );
        m.observe_with_source(
            "Good work.\nBest, Rose",
            "Good work.\nBest, Rosa",
            last_name_token(raw),
        );
        assert_eq!(m.apply(raw, "Good work.\nBest, Rose"), None);
    }

    #[test]
    fn a_learned_name_needs_a_person_reference_in_both_versions() {
        for (heard, chosen, ordinary) in [
            ("May", "Mae", "Let's meet in May to review the budget."),
            (
                "Mark",
                "Marc",
                "Mark the invoice as paid. Then email the client.",
            ),
            ("Will", "Wil", "Will you send the report today?"),
            (
                "Will",
                "Wil",
                "Please review it. Will you send it tomorrow?",
            ),
            ("April", "Avril", "Move the meeting from March to April."),
            ("Bill", "Bil", "Bill the customer today."),
        ] {
            let mut m = Memory::default();
            let raw = format!("Please ask {heard} about the meeting.");
            let fixed = format!("Please ask {chosen} about the meeting.");
            for _ in 0..2 {
                m.observe(&raw, &fixed);
            }
            assert_eq!(m.apply(ordinary, ordinary), None, "{ordinary}");
            assert_eq!(m.apply(ordinary, &raw), None);
            assert_eq!(m.apply(&raw, ordinary), None);
            assert_eq!(m.apply(&raw, &raw), Some(fixed));
            let contact = format!("Email {heard} tomorrow.");
            assert_eq!(
                m.apply(&contact, &contact),
                Some(format!("Email {chosen} tomorrow."))
            );
        }
    }

    #[test]
    fn a_mixed_sentence_only_changes_the_person_and_an_unrelated_edit_cannot_erase_it() {
        let mut m = Memory::default();
        for _ in 0..2 {
            m.observe("Ask Will tomorrow.", "Ask Wil tomorrow.");
        }
        let mixed = "Will you ask Will to join us?";
        assert_eq!(
            m.apply(mixed, mixed).as_deref(),
            Some("Will you ask Wil to join us?")
        );
        assert_eq!(m.apply(mixed, "Will you ask him to join us?"), None);
        m.observe("Wil you check this?", "Will you check this?");
        assert_eq!(
            m.apply(mixed, mixed).as_deref(),
            Some("Will you ask Wil to join us?")
        );
    }

    #[test]
    fn a_sender_correction_must_not_rename_the_person_being_thanked() {
        let mut m = Memory::default();
        for _ in 0..2 {
            m.observe("Here it is.\nBest, Rose", "Here it is.\nBest, Ro");
        }
        for closing in [
            "Thanks, Rose.",
            "Thank you, Rose.",
            "Many thanks, Rose.",
            "Cheers, Rose.",
        ] {
            assert_eq!(
                m.apply(
                    "Could you send the deck? Thanks rose.",
                    &format!("Could you send the deck?\n{closing}")
                ),
                None
            );
        }
        let signed = "Here it is.\nBest, Rose";
        assert_eq!(
            m.apply(signed, signed).as_deref(),
            Some("Here it is.\nBest, Ro")
        );
    }

    #[test]
    fn short_signatures_stay_in_the_closing_line() {
        let mut m = Memory::default();
        let body = "Thanks for sending the notes.";
        let before = format!("{body}\n\nBest,\nRose");
        let after = format!("{body}\n\nBest,\nRo");
        assert_eq!(m.observe(&before, &after), "possible_spelling");
        assert_eq!(
            m.observe("Other text.\nRegards, Rose.", "Other text.\nRegards, Ro."),
            "repeated_spelling"
        );
        assert_eq!(
            m.apply("Other text. Best rose.", &before),
            Some(after.clone())
        );
        assert_eq!(
            m.apply("Please ask Rose tomorrow.", "Please ask Rose tomorrow."),
            None
        );
        assert_eq!(m.apply("Other text. Best Sam.", &before), None);
        assert_eq!(m.observe(&after, &before), "undone_spelling");
        assert!(m.pairs.is_empty());
    }

    #[test]
    fn shared_second_name_limits_the_match() {
        assert_eq!(
            change("Open Cloud Code today.", "Open Claude Code today."),
            Some(("Cloud Code".into(), "Claude Code".into()))
        );
    }
    #[test]
    fn ambiguity_and_unrelated_edits_do_not_teach_replacements() {
        let mut m = Memory::default();
        for name in ["Karin", "Karin", "Keren"] {
            m.observe("Ask Karen tomorrow.", &format!("Ask {name} tomorrow."));
        }
        assert_eq!(m.apply("Ask Karen tomorrow.", "Ask Karen tomorrow."), None);
        for (a, b) in [
            ("Ask me tomorrow.", "Ask me next week."),
            ("Send 30 today.", "Send 40 today."),
            ("Ask Karen tomorrow.", "Ask Karin tomorrow please."),
            ("My password is Karen today.", "My password is Karin today."),
            ("Use the cloud today.", "Use the Claude today."),
            ("Call Kate now.", "Call Late now."),
            ("Ask Karen today.", "Ask Karen tomorrow."),
        ] {
            assert!(change(a, b).is_none(), "{a}");
        }
    }
}
