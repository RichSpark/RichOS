//! Resolve spoken spellings from the active company and locally permitted sources.
pub(crate) mod phrases;

use crate::{
    dictation::{store, vocabulary},
    doc_search, AppState,
};
use richos_core::{entity::{Entity, EntityId, EntityRegistry, EntityStatus, ThreadBinding}, read_view::SpineView, spoken::levenshtein};
use richos_voice::dictation_vocabulary::{Rule, Rules};
use std::{
    cmp::Reverse,
    collections::{BTreeMap, BTreeSet},
    path::{Path, PathBuf},
    sync::Arc,
    time::{Duration, Instant},
};

const LOOKUP_BUDGET: Duration = Duration::from_millis(35);
const MAX_HINTS: usize = 8;

pub struct Context {
    pub hints: Vec<String>,
    rules: Rules,
    memory_rules: Option<(Arc<doc_search::DictationMemory>, Rules)>,
    scope: Scope,
    folder_revision: Option<u64>,
}

#[derive(PartialEq, Eq)]
pub struct Scope {
    company: Option<Entity>,
    personal_companies: Option<Vec<Entity>>,
    binding: Option<ThreadBinding>,
    document: Option<PathBuf>,
    vocabulary: vocabulary::Saved,
}

impl Context {
    pub fn current(&self, state: &AppState) -> bool {
        self.scope.current(state) && doc_search::dictation_folder_revision(&state.search) == self.folder_revision
            && self.memory_rules.as_ref().is_none_or(|(memory, _)| memory.current(&state.loro_install))
    }

    pub fn document_context(&self) -> bool {
        self.scope.document.is_some()
    }

    pub fn memory_ready(&self) -> bool {
        self.memory_rules.is_some()
    }

    /// A company hint needs the external editor only when the local rules
    /// cannot settle its spelling. Check the candidate again after formatting.
    pub fn resolves_hints(&self, state: &AppState, original: &str, candidate: &str) -> bool {
        self.hints.is_empty() || covers_new_spellings(original, &self.correct(state, candidate), &self.hints)
    }

    fn current_rules(&self, state: &AppState) -> Option<&Rules> {
        if !self.scope.current(state) || doc_search::dictation_folder_revision(&state.search) != self.folder_revision {
            return None;
        }
        Some(self.memory_rules.as_ref().filter(|(memory, _)| memory.current(&state.loro_install))
            .map_or(&self.rules, |(_, rules)| rules))
    }

    pub fn correct(&self, state: &AppState, text: &str) -> String {
        self.current_rules(state).map_or_else(|| text.to_owned(), |rules| rules.apply(text))
    }

    pub fn spelling_finishes_sentence(&self, state: &AppState, original: &str) -> bool {
        if richos_core::writing::model_proposal::needs_full_edit(original) {
            return false;
        }
        let Some(rules) = self.current_rules(state) else { return false };
        let corrected = rules.apply(original);
        words(&corrected).any(|word| rules.has_spelling(word))
            && richos_core::writing::fluent_with_names(&corrected, |word| rules.has_spelling(word))
    }
}

impl Scope {
    fn current(&self, state: &AppState) -> bool {
        let view = state.reader.snapshot();
        let registry = view.entity_registry();
        self.binding.as_ref().is_none_or(|binding| {
            view.active_binding() == Some(binding) && view.ledger().verify_binding(binding).is_ok()
        }) && self.company.as_ref().is_none_or(|c| registry.get(&c.id) == Some(c))
            && self.document.as_ref().is_none_or(|path| registry.resolve_root(path).ok() == self.company.as_ref())
            && self.personal_companies.as_ref().is_none_or(|companies| active_companies(registry).eq(companies.iter()))
            && store::read(&state.data_dir).is_ok_and(|settings|
                settings.personal_spelling_context == self.personal_companies.is_some()
                && vocabulary::Saved::read(&settings.vocabulary).is_ok_and(|v| v == self.vocabulary))
    }
}

fn active_companies(registry: &EntityRegistry) -> impl Iterator<Item = &Entity> {
    registry.entities().iter().filter(|company| company.status == EntityStatus::Active)
}

pub fn scope(state: &AppState, richos_target: bool, selected: Option<&str>, document: Option<&Path>) -> Option<Scope> {
    let view = state.reader.snapshot();
    let bound = richos_target
        .then(|| view.active_binding())
        .flatten()
        .filter(|binding| view.ledger().verify_binding(binding).is_ok());
    let settings = store::read(&state.data_dir).ok()?;
    let saved = vocabulary::Saved::read(&settings.vocabulary).ok()?;
    let registry = view.entity_registry();
    let personal_companies = settings.personal_spelling_context.then(|| active_companies(registry).cloned().collect());
    let explicit = match selected {
        Some(id) if saved.selected_company.as_deref() == Some(id) => Some(EntityId::parse(id).ok()?),
        Some(_) => return None,
        None => None,
    };
    let (company, document) = if let Some(id) = bound.map(|b| b.entity_id()).or(explicit.as_ref()) {
        (Some(registry.get(id)?.clone()), None)
    } else if let Some((company, path)) = document.filter(|_| !richos_target).and_then(|p| document_company(registry, p)) {
        (Some(company.clone()), Some(path))
    } else if personal_companies.is_some() {
        (None, None)
    } else { return None; };
    if company.as_ref().is_some_and(|c| c.status != EntityStatus::Active) { return None; }
    Some(Scope { company, personal_companies, binding: bound.cloned(), document, vocabulary: saved })
}

fn document_company<'a>(registry: &'a EntityRegistry, document: &Path) -> Option<(&'a Entity, PathBuf)> {
    if !document.is_absolute() { return None; }
    let canonical = document.canonicalize().ok()?;
    let company = registry.resolve_root(&canonical).ok()?;
    (company.status == EntityStatus::Active).then_some((company, canonical))
}

pub fn prepare(state: &AppState, scope: &Scope, obsolete: &dyn Fn() -> bool) -> Option<doc_search::DictationMemory> {
    let memory = doc_search::prepare_dictation_memory(&state.reader, &state.loro_install,
        scope.company.as_ref().filter(|_| scope.personal_companies.is_none()).map(|c| &c.id),
        scope.binding.is_some() || scope.personal_companies.is_some(), obsolete)?;
    scope.current(state).then_some(memory)
}

pub fn resolve(
    state: &AppState,
    dictation: &str,
    richos_target: bool,
    selected: Option<&str>,
    document: Option<&Path>,
    captured: Option<(&Scope, Option<Arc<doc_search::DictationMemory>>)>,
) -> Option<Context> {
    let begun = Instant::now();
    let scope = scope(state, richos_target, selected, document)?;
    let memory = match captured {
        Some((expected, memory)) if expected == &scope => memory,
        Some(_) => return None,
        None => None,
    };
    let view = state.reader.snapshot();
    let mut spoken = spans(dictation);
    spoken.dedup();
    let deadline = begun + LOOKUP_BUDGET;
    let keys: BTreeSet<_> = spoken.iter().map(|(key, _)| key.as_str()).collect();
    let anchors: Vec<_> = spoken.iter().map(|(key, _)| key)
        .filter(|key| key.len() >= 4).cloned().collect();
    let heard_phrases = phrases::Heard::new(dictation);
    let thread_names = scope.binding.as_ref().map(|binding| active_thread_names(view.ledger(), binding, &keys, &heard_phrases, deadline));
    let mut sources: Vec<String> = scope.company.iter().map(|c| c.display_name.clone()).collect();
    let folder_revision = doc_search::dictation_folder_revision(&state.search);
    let indexed = |company| doc_search::dictation_names(&state.search, view.entity_registry(), company,
        deadline, &anchors, |title| candidates(title, &spoken).next().is_some(),
        |body| matching_names(body, &keys).chain(heard_phrases.matching(body)).collect());
    let (titles, from_documents) = scope.company.as_ref().map_or_else(Default::default, |c| indexed(Some(c)));
    sources.extend(titles);
    let mut hints = Vec::new();
    // Document-inferred evidence is applied locally. An editor's reported
    // document is never a grant to send additional terms to the provider.
    if scope.document.is_none() {
        for name in &sources {
            for (score, term) in candidates(name, &spoken) {
                if !hints.iter().any(|(_, saved)| saved == &term) {
                    hints.push((score, term));
                }
            }
        }
    }
    if !scope.current(state) || doc_search::dictation_folder_revision(&state.search) != folder_revision {
        return None;
    }
    hints.sort_unstable();
    let hints = hints
        .into_iter()
        .take(MAX_HINTS)
        .map(|(_, word)| word)
        .collect();
    sources.extend(from_documents);
    sources.extend(thread_names.into_iter().flatten());
    let explicit: Vec<_> = scope.vocabulary.personal.iter().chain(
        selected.and_then(|id| scope.vocabulary.by_company.get(id)).into_iter().flatten()).cloned().collect();
    // Information outside the current company's grant can only influence
    // the pasted spelling. Provider hints have already been finalized.
    let mut personal_rules = Vec::new();
    if let Some(companies) = &scope.personal_companies {
        sources.extend(companies.iter().map(|c| c.display_name.clone()));
        let (titles, words) = indexed(None);
        sources.extend(titles);
        sources.extend(words);
        let heard = dictation.to_lowercase();
        for company in companies {
            if let Some(rules) = scope.vocabulary.by_company.get(company.id.as_str()) {
                personal_rules.extend(rules.iter().filter(|r| heard.contains(&r.trigger().to_lowercase())).cloned());
            }
        }
    }
    let mut document_phrases = phrases::Phrases::default();
    for pass in [false, true] {
        for source in &sources { document_phrases.observe(source, pass); }
    }
    let mut protected = explicit.clone();
    protected.extend(personal_rules.iter().cloned());
    let mut from_files = personal_rules.clone();
    from_files.extend(document_phrases.rules(dictation, None, &protected));
    let rules = canonical_rules(&sources, &spoken, &explicit, &from_files);
    let memory_rules = memory.filter(|memory| memory.current(&state.loro_install))
        .map(|memory| {
            sources.extend(memory.names.iter().filter(|name| {
                let key = normalized(name);
                keys.contains(key.as_str())
            }).cloned());
            let heard = dictation.to_lowercase();
            let mut corrections = personal_rules;
            corrections.extend(memory.corrections.iter().filter(|rule| heard.contains(&rule.trigger().to_lowercase())).cloned());
            protected.extend(corrections.iter().cloned());
            corrections.extend(document_phrases.rules(dictation, Some(&memory.phrases), &protected));
            let rules = canonical_rules(&sources, &spoken, &explicit, &corrections);
            (memory, rules)
        });
    Some(Context { hints, rules, memory_rules, scope, folder_revision })
}

fn matching_names<'a>(text: &'a str, keys: &'a BTreeSet<&str>) -> impl Iterator<Item = String> + 'a {
    words(text).filter(|word| distinctive(word) && keys.contains(normalized(word).as_str())).map(str::to_owned)
}

fn covers_new_spellings(original: &str, corrected: &str, hints: &[String]) -> bool {
    let heard = spans(original);
    hints.iter().all(|hint| {
        let key = normalized(hint);
        let count = heard.iter().filter(|(sound, _)| *sound == key).count();
        let exact = |text: &str| words(text).filter(|word| *word == hint).count();
        count > exact(original) && exact(corrected) == count
    })
}

fn active_thread_names(ledger: &richos_core::ledger::Ledger, binding: &ThreadBinding, keys: &BTreeSet<&str>, phrases: &phrases::Heard, deadline: Instant) -> Vec<String> {
    use richos_core::ledger::Source;
    if Instant::now() >= deadline { return Vec::new(); }
    let Ok(turns) = ledger.thread_turns_scoped(binding) else { return Vec::new(); };
    turns.into_iter().rev()
        .take_while(|_| Instant::now() < deadline)
        .filter(|turn| matches!(turn.source, Source::Text | Source::Jam) && !turn.pressed && turn.superseded_by.is_none())
        .take(6)
        .flat_map(|turn| {
            let text = &turn.user_text;
            let excerpt = &text[..text.floor_char_boundary(text.len().min(2_048))];
            matching_names(excerpt, keys).chain(phrases.matching(excerpt))
        }).collect()
}

/// Apply identical-letter canonicalizations or a known Loro mishearing.
/// If the sources disagree over a spelling, keep the wording as heard.
fn canonical_rules(sources: &[String], spoken: &[(String, String)], explicit: &[Rule], memory: &[Rule]) -> Rules {
    let mut names: BTreeMap<String, Option<&str>> = BTreeMap::new();
    for name in sources.iter().flat_map(|source| words(source)).filter(|word| distinctive(word)) {
        let key = normalized(name);
        names.entry(key).and_modify(|known| {
            if *known != Some(name) { *known = None; }
        }).or_insert(Some(name));
    }
    let protected: BTreeSet<_> = explicit.iter().flat_map(|rule| [normalized(rule.trigger()), normalized(&rule.spelling)]).collect();
    let mut proposed: BTreeMap<String, Option<Rule>> = BTreeMap::new();
    let mut confirmed = Vec::new();
    for (key, heard) in spoken {
        let Some(Some(name)) = names.get(key) else { continue };
        if !heard.chars().all(|ch| ch.is_alphanumeric() || matches!(ch, '-' | ' '))
            || protected.contains(key)
        {
            continue;
        }
        let rule = Rule { spelling: (*name).to_owned(), heard_as: heard.clone() };
        if *name == heard {
            confirmed.push(rule);
        } else {
            insert_rule(&mut proposed, rule);
        }
    }
    for rule in memory.iter().filter(|rule| {
        let key = normalized(rule.trigger());
        !protected.contains(&key) && !protected.contains(&normalized(&rule.spelling))
    }) {
        insert_rule(&mut proposed, rule.clone());
    }
    // A name already spelled correctly also settles the dictionary check,
    // but must never override a correction or a disagreement between sources.
    for rule in confirmed {
        proposed.entry(rule.trigger().to_lowercase()).or_insert(Some(rule));
    }
    let rules: Vec<_> = proposed.into_values().flatten()
        .filter(|rule| Rules::checked(std::slice::from_ref(rule), |_| Some(false)).is_ok())
        .collect();
    Rules::checked(&rules, |_| Some(false)).unwrap_or_default()
}

fn insert_rule(rules: &mut BTreeMap<String, Option<Rule>>, rule: Rule) {
    match rules.entry(rule.trigger().to_lowercase()) {
        std::collections::btree_map::Entry::Occupied(mut entry) => {
            if entry.get().as_ref().is_some_and(|known| known.spelling != rule.spelling) { entry.insert(None); }
        }
        std::collections::btree_map::Entry::Vacant(entry) => { entry.insert(Some(rule)); }
    }
}

pub fn extend_names(names: &mut BTreeSet<String>, source: &str) {
    for word in words(source).filter(|word| distinctive(word)) {
        if names.len() >= 4_096 { return; }
        names.insert(word.to_owned());
    }
}

fn distinctive(word: &str) -> bool {
    (5..=48).contains(&word.len()) && word.chars().any(char::is_lowercase)
        && word.chars().skip(1).any(char::is_uppercase)
        && word.chars().all(|ch| ch.is_alphabetic() || ch == '-')
}

type Score = (usize, Reverse<usize>);

fn words(value: &str) -> impl Iterator<Item = &str> {
    value
        .split(|ch: char| !ch.is_alphanumeric() && !matches!(ch, '-' | '\'' | '’'))
        .map(|word| word.trim_matches(['-', '\'', '’']))
        // The vocabulary matcher preserves the original possessive when replacing the name.
        .map(|word| word.strip_suffix("'s").or_else(|| word.strip_suffix("’s")).unwrap_or(word))
        .filter(|word| !word.is_empty())
}

// Keep occurrence counts for the final spelling check. Sort once so each
// indexed title can look up only the relevant initials, even in long recordings.
fn spans(value: &str) -> Vec<(String, String)> {
    let words: Vec<_> = words(value).collect();
    let mut terms = Vec::new();
    for size in 1..=3 {
        for group in words.windows(size) {
            if group.iter().map(|w| w.len()).sum::<usize>() + size - 1 <= 48 {
                let term = group.join(" ");
                terms.push((normalized(&term), term));
            }
        }
    }
    terms.sort_unstable();
    terms
}

fn normalized(term: &str) -> String {
    term.chars()
        .filter(|ch| ch.is_alphanumeric())
        .flat_map(char::to_lowercase)
        .collect()
}

fn short_acronym(word: &str) -> bool {
    word.len() == 3 && word.bytes().all(|byte| byte.is_ascii_uppercase())
}

fn candidates<'a>(
    source: &'a str,
    spoken: &'a [(String, String)],
) -> impl Iterator<Item = (Score, String)> + 'a {
    let title: Vec<_> = words(source).take(16).collect();
    let title_acronyms: Vec<_> = title.iter().copied().filter(|word| short_acronym(word)).collect();
    let has_name_anchor = !title_acronyms.is_empty()
        && title.iter().any(|word| {
            word.chars().count() >= 5
                && word.chars().any(char::is_uppercase)
                && spoken.iter().any(|(_, typed)| typed.as_str() == *word)
        });
    title
        .into_iter()
        .filter(|word| word.chars().any(char::is_uppercase))
        .filter(|word| word.len() <= 48)
        .filter_map(move |word| {
            let key = normalized(word);
            let len = key.chars().count();
            let corroborated_acronym = has_name_anchor && short_acronym(word);
            let allowance = if len >= 8 {
                2
            } else {
                usize::from(len >= 4 || corroborated_acronym)
            };
            let initial = key.chars().next()?;
            let start = spoken.partition_point(|(sound, _)| sound.chars().next() < Some(initial));
            let best = spoken[start..]
                .iter()
                .take_while(|(sound, _)| sound.starts_with(initial))
                .filter(|(sound, typed)| {
                    typed != word
                        && (sound == &key || typed.matches(' ').count() < 2)
                        && sound.chars().count().abs_diff(len) <= allowance
                        // Keep a short acronym already present in this title. Only offer
                        // a fuzzy spelling for another acronym in a corroborated title.
                        && (!corroborated_acronym
                            || sound == &key
                            || (short_acronym(typed) && !title_acronyms.contains(&typed.as_str())))
                })
                .map(|(sound, _)| levenshtein(&key, sound))
                .min()?;
            (len >= 3 && best <= allowance).then(|| ((best, Reverse(len)), word.to_owned()))
        })
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn local_spelling_must_resolve_every_hint_in_the_actual_candidate() {
        let original = "Ask Cedar Ops whether CedarOps should contact Mira.";
        let hints = vec!["CedarOps".to_owned()];
        let corrected = "Ask CedarOps whether CedarOps should contact Mira.";
        assert!(covers_new_spellings(original, corrected, &hints));
        assert!(!covers_new_spellings(original, original, &hints));
        assert!(!covers_new_spellings(original, "Ask CedarOpsLab whether CedarOps should contact Mira.", &hints));
        assert!(!covers_new_spellings(original, "Ask Cedarops whether CedarOps should contact Mira.", &hints));
        assert!(!covers_new_spellings(original, corrected, &["CedarOps".into(), "Myra".into()]));
        assert!(!covers_new_spellings("Please contact Mira.", "Please contact Myra.", &["Myra".into()]));
    }

    #[test]
    fn document_scope_uses_registered_canonical_roots() {
        let directory = std::env::temp_dir().join(richos_core::util::new_id("dictation-document"));
        std::fs::create_dir_all(directory.join("northwind")).unwrap();
        let root = directory.canonicalize().unwrap();
        let owned = root.join("northwind/status.txt");
        let outside = root.join("outside.txt");
        for file in [&owned, &outside] { std::fs::write(file, "").unwrap(); }
        let alias = root.join("northwind/alias.txt");
        std::os::unix::fs::symlink(&outside, &alias).unwrap();
        let company = Entity::try_new("northwind", "Northwind", vec![root.join("northwind")]).unwrap();
        let registry = EntityRegistry::new(vec![company.clone()]).unwrap();
        assert_eq!(document_company(&registry, &owned), Some((&company, owned.clone())));
        for file in [&outside, &alias, &root.join("northwind/missing.txt")] {
            assert!(document_company(&registry, file).is_none());
        }
        std::fs::remove_dir_all(root).unwrap();
    }

    #[test]
    fn long_recordings_keep_compound_names_and_possessives_through_the_last_word() {
        let lead = "We discussed the new plan. ".repeat(40);
        let original = format!("{lead}Ask North Star Labs's team about north star labs’s schedule.");
        let sources = ["NorthStarLabs’s status".to_owned()];
        let spoken = spans(&original);
        let rules = canonical_rules(&sources, &spoken, &[], &[]);
        let corrected = rules.apply(&original);
        assert_eq!(corrected, format!("{lead}Ask NorthStarLabs's team about NorthStarLabs’s schedule."));
        let hints = ["NorthStarLabs".to_owned()];
        assert!(covers_new_spellings(&original, &corrected, &hints));
        assert!(!covers_new_spellings(&original, &original.replacen("North Star Labs", "NorthStarLabs", 1), &hints));
        assert_eq!(candidates(&sources[0], &spoken).next().unwrap().1, "NorthStarLabs");
        assert_eq!(rules.apply("Keep `North Star Labs`."), "Keep `North Star Labs`.");
    }

    #[test]
    fn an_already_correct_name_is_known_but_a_conflict_or_common_word_is_not() {
        let spoken = spans("Send LinEar and KestrelOps to the team.");
        let sources = ["LinEar KestrelOps".to_owned(), "KestrelOPS".to_owned()];
        let rules = canonical_rules(&sources[..1], &spoken, &[], &[]);
        assert!(rules.has_spelling("KestrelOps"));
        assert!(!rules.has_spelling("LinEar"));
        assert!(!canonical_rules(&sources, &spoken, &[], &[]).has_spelling("KestrelOps"));
    }

    #[test]
    fn canonical_spelling_keeps_words_and_protected_spans() {
        let input = "Ask Kestrelops about North Wind and KestralOps. Keep `Kestrelops` and kestrelops.example.";
        let sources = ["KestrelOps and North-Wind".to_owned()];
        let rules = canonical_rules(&sources, &spans(input), &[], &[]);
        assert_eq!(rules.apply(input), "Ask KestrelOps about North-Wind and KestralOps. Keep `Kestrelops` and kestrelops.example.");
        assert_eq!(rules.apply("Move North Wind to June."), "Move North-Wind to June.");
        assert_eq!(rules.apply("Move North to June."), "Move North to June.");
    }

    #[test]
    fn canonical_spelling_yields_to_conflicting_and_explicit_spellings() {
        let text = "Ask Kestrelops and mind the art.";
        let spoken = spans(text);
        let sources = ["KestrelOps ART".to_owned(), "KestRelops".to_owned()];
        assert_eq!(canonical_rules(&sources, &spoken, &[], &[]).apply(text), text);
        let explicit = [Rule { spelling: "Kestrelops".into(), heard_as: "".into() }];
        assert_eq!(canonical_rules(&sources[..1], &spoken, &explicit, &[]).apply(text), text);
    }

    #[test]
    fn known_loro_mishearing_preserves_other_words_and_yields_to_conflicts() {
        let text = "Please ask Co Bolt Harbor. Keep `Co Bolt Harbor` in the code.";
        let spoken = spans(text);
        let learned = Rule { spelling: "Cobalt Harbor".into(), heard_as: "co bolt harbor".into() };
        let conflict = Rule { spelling: "Colt Harbor".into(), heard_as: "Co Bolt Harbor".into() };
        assert_eq!(canonical_rules(&[], &spoken, &[], std::slice::from_ref(&learned)).apply(text),
            "Please ask Cobalt Harbor. Keep `Co Bolt Harbor` in the code.");
        assert_eq!(canonical_rules(&[], &spoken, &[], &[learned, conflict]).apply(text), text);
    }

    #[test]
    fn current_thread_names_come_from_user_turns_in_the_verified_thread() {
        use richos_core::ledger::{Ledger, Source};
        let directory = std::env::temp_dir().join(richos_core::util::new_id("dictation-thread-names"));
        std::fs::create_dir(&directory).unwrap();
        let mut ledger = Ledger::open(directory.join("ledger.jsonl")).unwrap();
        let company = EntityId::parse("northwind").unwrap();
        let thread = ledger.create_thread("Agenda", &company).unwrap();
        let binding = ledger.thread_binding(&thread).unwrap();
        ledger.record_prompt_received(&binding, "Ask CedarOps", Source::Text).unwrap();
        ledger.record_prompt_received(&binding, "InventedOps", Source::Internal).unwrap();
        let other = ledger.create_thread("Elsewhere", &company).unwrap();
        let other = ledger.thread_binding(&other).unwrap();
        ledger.record_prompt_received(&other, "Ask OtherOps", Source::Text).unwrap();
        let keys = BTreeSet::from(["cedarops", "inventedops", "otherops"]);
        assert_eq!(active_thread_names(&ledger, &binding, &keys, &phrases::Heard::new(""), Instant::now() + LOOKUP_BUDGET), ["CedarOps"]);
        drop(ledger);
        std::fs::remove_dir_all(directory).unwrap();
    }

    #[test]
    fn context_offers_only_close_spellings_from_a_relevant_title() {
        let spoken = spans("Please ask KestralOps about rich scribe. Keep the budget.");
        let hints: Vec<_> = candidates(
            "KestrelOps and RichScribe, Harborside Confidential",
            &spoken,
        )
        .map(|(_, hint)| hint)
        .collect();
        assert_eq!(hints, ["KestrelOps", "RichScribe"]);
        assert!(candidates("KestralOps", &spoken).next().is_none());
    }

    #[test]
    fn ambiguous_short_acronyms_need_a_corroborating_name() {
        let spoken = spans("Ask KestrelOps about AVR.");
        let hints: Vec<_> = candidates("KestrelOps AVT rollout", &spoken)
            .map(|(_, hint)| hint)
            .collect();
        assert_eq!(hints, ["AVT"]);
        assert!(candidates("Harborside AVT rollout", &spoken).next().is_none());
        assert!(candidates("KestrelOps AVR and AVT", &spoken).next().is_none());
        let ordinary_word = spans("Ask KestrelOps about art.");
        assert!(candidates("KestrelOps AVT rollout", &ordinary_word).next().is_none());
        assert_eq!(
            candidates("AVT rollout", &spans("Ask about avt.")).next().unwrap().1,
            "AVT"
        );
    }
}
