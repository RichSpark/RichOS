//! Ground a phonetic spelling in the terms immediately on both sides of it.
//! Only the matched phrase can change. Conflicting local usages veto the edit.
use richos_core::spoken::{levenshtein, phonetic_key};
use richos_voice::dictation_vocabulary::Rule;
use std::collections::{BTreeMap, BTreeSet};

type Key = (String, String, String);

#[derive(Default)]
pub struct Phrases(BTreeMap<Key, Option<String>>);

fn connector(word: &str) -> bool {
    matches!(
        word.to_ascii_lowercase().as_str(),
        "a" | "an" | "the" | "to" | "of" | "in" | "on" | "for" | "with" | "at" | "about" | "during"
    )
}

fn anchor(word: &str) -> bool {
    (4..=48).contains(&word.len())
        && !matches!(
            word.to_ascii_lowercase().as_str(),
            "about"
                | "after"
                | "before"
                | "with"
                | "that"
                | "this"
                | "them"
                | "they"
                | "have"
                | "been"
                | "were"
                | "what"
                | "when"
                | "which"
                | "then"
                | "some"
                | "would"
                | "will"
                | "there"
                | "could"
                | "should"
                | "just"
                | "please"
                | "like"
                | "from"
                | "also"
                | "your"
        )
}

struct Phrase<'a> {
    words: &'a [&'a str],
    name: usize,
}

impl Phrase<'_> {
    fn key(&self) -> Key {
        (
            self.words[..self.name].join(" ").to_ascii_lowercase(),
            phonetic_key(self.words[self.name]),
            self.words[self.name + 1..].join(" ").to_ascii_lowercase(),
        )
    }
    fn spelling(&self) -> &str {
        self.words[self.name]
    }
}

fn visit(text: &str, mut see: impl FnMut(Phrase<'_>)) {
    for clause in text.split(|c: char| !(c.is_ascii_alphabetic() || c == ' ')) {
        let words: Vec<_> = clause.split_ascii_whitespace().collect();
        for i in 1..words.len().saturating_sub(1) {
            if !(4..=40).contains(&words[i].len()) {
                continue;
            }
            let Some(left) = (i - 1).checked_sub(usize::from(connector(words[i - 1]))) else {
                continue;
            };
            let right = i + 1 + usize::from(connector(words[i + 1]));
            if right >= words.len() || !anchor(words[left]) || !anchor(words[right]) {
                continue;
            }
            see(Phrase {
                words: &words[left..=right],
                name: i - left,
            });
        }
    }
}

pub struct Heard {
    keys: BTreeSet<Key>,
    left: BTreeSet<String>,
    right: BTreeSet<String>,
}
impl Heard {
    pub fn new(text: &str) -> Self {
        let mut keys = BTreeSet::new();
        let mut left = BTreeSet::new();
        let mut right = BTreeSet::new();
        visit(text, |p| {
            left.insert(p.words[0].to_ascii_lowercase());
            right.insert(p.words.last().unwrap().to_ascii_lowercase());
            keys.insert(p.key());
        });
        Self { keys, left, right }
    }
    pub fn matching(&self, text: &str) -> Vec<String> {
        let mut evidence = Vec::new();
        if !self.keys.is_empty() {
            visit(text, |p| {
                if evidence.len() < 24
                    && self.left.contains(&p.words[0].to_ascii_lowercase())
                    && self
                        .right
                        .contains(&p.words.last().unwrap().to_ascii_lowercase())
                    && self.keys.contains(&p.key())
                {
                    evidence.push(p.words.join(" "));
                }
            });
        }
        evidence
    }
}

impl Phrases {
    pub fn observe(&mut self, text: &str, check_conflicts: bool) {
        visit(text, |p| {
            let spelling = p.spelling();
            let candidate = spelling.starts_with(char::is_uppercase)
                && spelling.chars().any(char::is_lowercase);
            if !check_conflicts && !candidate {
                return;
            }
            let key = p.key();
            if key.1.len() < 2 {
                return;
            }
            if let Some(entry) = self.0.get_mut(&key) {
                if entry.as_ref().is_some_and(|known| {
                    known != spelling
                        && (!known.eq_ignore_ascii_case(spelling)
                            || spelling.chars().any(char::is_uppercase))
                }) {
                    *entry = None;
                }
            } else if self.0.len() < 4096 {
                // Names get the first pass. Spare entries retain common-word
                // counterexamples for matches from another permitted source.
                self.0.insert(key, Some(spelling.to_owned()));
            }
        });
    }

    pub fn rules(&self, text: &str, memory: Option<&Self>, protected: &[Rule]) -> Vec<Rule> {
        let mut rules = Vec::new();
        visit(text, |p| {
            let key = p.key();
            let mut known: Option<&str> = None;
            for found in [self.0.get(&key), memory.and_then(|m| m.0.get(&key))]
                .into_iter()
                .flatten()
            {
                let Some(name) = found.as_deref() else { return };
                if let Some(previous) = known {
                    if !name.eq_ignore_ascii_case(previous)
                        || (name != previous
                            && name.chars().any(char::is_uppercase)
                            && previous.chars().any(char::is_uppercase))
                    {
                        return;
                    }
                }
                if known.is_none() || name.chars().any(char::is_uppercase) {
                    known = Some(name);
                }
            }
            let Some(name) = known.filter(|n| n.starts_with(char::is_uppercase)) else {
                return;
            };
            let original = p.spelling();
            if name == original
                || !name[..1].eq_ignore_ascii_case(&original[..1])
                || levenshtein(&name.to_ascii_lowercase(), &original.to_ascii_lowercase()) > 2
            {
                return;
            }
            let phrase = p.words.join(" ");
            let lower = phrase.to_lowercase();
            if protected.iter().any(|r| {
                lower.contains(&r.trigger().to_lowercase())
                    || name.eq_ignore_ascii_case(&r.spelling)
            }) {
                return;
            }
            let mut corrected = p.words.to_vec();
            corrected[p.name] = name;
            rules.push(Rule {
                heard_as: phrase,
                spelling: corrected.join(" "),
            });
        });
        rules
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use richos_voice::dictation_vocabulary::Rules;
    #[test]
    fn requires_two_matching_anchors_and_preserves_other_uses_of_the_same_sound() {
        let mut p = Phrases::default();
        p.observe("Please contact Myles about shipping.", false);
        let heard = "Please contact miles about shipping. The vans drove for miles.";
        let rules = Rules::checked(&p.rules(heard, None, &[]), |_| None).unwrap();
        assert_eq!(
            rules.apply(heard),
            "Please contact Myles about shipping. The vans drove for miles."
        );
        assert!(
            p.rules("Please contact miles about insurance.", None, &[])
                .is_empty()
        );
        p.observe("Please contact Miles about shipping.", true);
        assert!(p.rules(heard, None, &[]).is_empty());
    }
    #[test]
    fn honors_explicit_preferences_and_conflicts_between_folders_and_memory() {
        let mut local = Phrases::default();
        local.observe("They often mention Greer during planning.", false);
        let speech = "They often mention grier during planning.";
        let mut memory = Phrases::default();
        memory.observe("They often mention Grier during planning.", false);
        assert!(local.rules(speech, Some(&memory), &[]).is_empty());
        let mut ordinary = Phrases::default();
        ordinary.observe("They often mention grier during planning.", true);
        assert!(local.rules(speech, Some(&ordinary), &[]).is_empty());
        let mut same = Phrases::default();
        same.observe("They often mention greer during planning.", true);
        assert_eq!(local.rules(speech, Some(&same), &[]).len(), 1);
        assert!(ordinary.rules(speech, None, &[]).is_empty());
        let saved = Rule {
            heard_as: "grier".into(),
            spelling: "Grier".into(),
        };
        assert!(local.rules(speech, None, &[saved]).is_empty());
        assert!(
            Heard::new(speech)
                .matching("They often mention Greer during planning.")
                .contains(&"mention Greer during planning".to_owned())
        );
    }
}
