//! Use only close spelling matches from the current company's local context.
use crate::{
    dictation::{store, vocabulary},
    doc_search, AppState,
};
use richos_core::{entity::EntityId, read_view::SpineView, spoken::levenshtein};
use std::{
    cmp::Reverse,
    time::{Duration, Instant},
};

const LOOKUP_BUDGET: Duration = Duration::from_millis(35);
const MAX_HINTS: usize = 8;

pub fn spellings(
    state: &AppState,
    dictation: &str,
    richos_target: bool,
    selected: Option<&str>,
) -> Vec<String> {
    let begun = Instant::now();
    let view = state.reader.snapshot();
    let bound = richos_target
        .then(|| view.active_binding())
        .flatten()
        .filter(|binding| view.ledger().verify_binding(binding).is_ok());
    let explicit = selected.and_then(|id| {
        let settings = store::read(&state.data_dir).ok()?;
        let saved = vocabulary::Saved::read(&settings.vocabulary).ok()?;
        (saved.selected_company.as_deref() == Some(id))
            .then(|| EntityId::parse(id).ok())
            .flatten()
    });
    let Some(id) = bound
        .map(|binding| binding.entity_id())
        .or(explicit.as_ref())
    else {
        return Vec::new();
    };
    let registry = view.entity_registry();
    let Some(company) = registry
        .get(id)
        .filter(|entity| entity.status == richos_core::entity::EntityStatus::Active)
    else {
        return Vec::new();
    };

    let spoken = spans(dictation);
    let mut sources = vec![company.display_name.clone()];
    sources.extend(doc_search::dictation_names(
        &state.search,
        registry,
        company,
        begun + LOOKUP_BUDGET,
        |title| candidates(title, &spoken).next().is_some(),
    ));
    let mut hints = Vec::new();
    for name in &sources {
        for (score, term) in candidates(name, &spoken) {
            if !hints.iter().any(|(_, saved)| saved == &term) {
                hints.push((score, term));
            }
        }
    }
    let current = state.reader.snapshot();
    let company_current = current.entity_registry().get(id) == Some(company);
    let selection_current = match bound {
        Some(binding) => {
            current.active_binding() == Some(binding)
                && current.ledger().verify_binding(binding).is_ok()
        }
        None => store::read(&state.data_dir)
            .ok()
            .and_then(|settings| vocabulary::Saved::read(&settings.vocabulary).ok())
            .is_some_and(|saved| saved.selected_company.as_deref() == Some(id.as_str())),
    };
    if !company_current || !selection_current {
        return Vec::new();
    }
    hints.sort_unstable();
    hints
        .into_iter()
        .take(MAX_HINTS)
        .map(|(_, word)| word)
        .collect()
}

type Score = (usize, Reverse<usize>);

fn words(value: &str) -> impl Iterator<Item = &str> {
    value
        .split(|ch: char| !ch.is_alphanumeric() && ch != '-' && ch != '\'')
        .map(|word| word.trim_matches(['-', '\'']))
        .filter(|word| !word.is_empty())
}

fn spans(value: &str) -> Vec<(String, String)> {
    let words: Vec<_> = words(value).take(160).collect();
    words
        .iter()
        .enumerate()
        .flat_map(|(index, word)| {
            [
                (word.len() <= 48).then(|| (*word).to_owned()),
                words
                    .get(index + 1)
                    .filter(|next| word.len() + next.len() <= 47)
                    .map(|next| format!("{word} {next}")),
            ]
            .into_iter()
            .flatten()
        })
        .map(|term| (normalized(&term), term))
        .collect()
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
            let best = spoken
                .iter()
                .filter(|(sound, typed)| {
                    typed != word
                        && sound.starts_with(key.chars().next().unwrap_or_default())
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
