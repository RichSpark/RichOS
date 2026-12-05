//! Local document revision links. Build from the same granted snapshot as the word index.
use crate::corpus::{Corpus, Documents};
use crate::rank::{Ranked, Why};
use crate::text::count_words;
use std::collections::{HashMap, HashSet};
use std::path::{Component, Path};

#[derive(Default)]
pub(crate) struct Revisions {
    successors: HashMap<usize, Vec<usize>>,
}

impl Revisions {
    pub(crate) fn build(corpus: &Corpus, stopped: &impl Fn() -> bool) -> Option<Self> {
        let mut revisions = Self::default();
        for (successor, doc) in corpus.docs.iter().enumerate() {
            if stopped() { return None; }
            // Revision notes normally declare what they replace in their opening paragraphs.
            // Keep this work bounded even for long conversation exports and source manuals.
            let mut end = doc.text.len().min(3_072);
            while !doc.text.is_char_boundary(end) { end -= 1; }
            let opening = &doc.text[..end];
            for paragraph in opening.split("\n\n") {
                if !revision_statement(paragraph) { continue; }
                let paths = paragraph.split(|c: char| c.is_whitespace() || matches!(c, '`' | '"' | '<' | '>'));
                for part in paths {
                    let Some(previous) = previous_document(corpus, &doc.rel_path, part) else { continue };
                    if previous != successor {
                        let next = revisions.successors.entry(previous).or_default();
                        if !next.contains(&successor) { next.push(successor); }
                    }
                }
            }
        }
        Some(revisions)
    }

    /// Find a successor only after normal ranking has found the topic. The result
    /// must be connected by current, authorized documents all the way from the match.
    pub(crate) fn promote(&self, rows: &mut Vec<Ranked>, docs: Documents<'_>, topic: &[String],
        allowed: impl Fn(usize) -> bool,
    ) -> Option<Vec<usize>> {
        const MAX_SEEDS: usize = 24;
        if self.successors.is_empty() { return None; }
        let mut seeds = Vec::new();
        for (index, row) in rows.iter().enumerate().filter(|(_, row)| self.successors.contains_key(&row.doc)) {
            let doc = &docs[row.doc];
            let coverage = topic.iter().filter(|word| {
                crate::text::has_word(&doc.folded_title, word) || crate::text::has_word(&doc.folded_text, word)
            }).count();
            let title = count_words(&doc.folded_title, topic);
            if coverage == topic.len() || (index < MAX_SEEDS && row.semantic_rank.is_some() && coverage >= 2 && coverage * 2 >= topic.len()) {
                seeds.push((std::cmp::Reverse(coverage), std::cmp::Reverse(title), index, row.doc));
            }
        }
        seeds.sort_unstable();
        for (_, _, _, seed) in seeds.into_iter().take(MAX_SEEDS) {
            if !allowed(seed) { continue; }
            let mut visited = HashSet::from([seed]);
            let mut path = vec![seed];
            let mut current = seed;
            for _ in 0..MAX_SEEDS {
                let next = self.successors.get(&current).into_iter().flatten().copied()
                    .filter(|&doc| !visited.contains(&doc))
                    .filter(|&doc| allowed(doc))
                    .max_by_key(|&doc| (docs[doc].modified_ms, std::cmp::Reverse(doc)));
                let Some(next) = next else { break };
                visited.insert(next);
                path.push(next);
                current = next;
            }
            if current == seed { continue; }
            let mut result = match rows.iter().position(|row| row.doc == current) {
                Some(position) => rows.remove(position),
                None => Ranked {
                    doc: current, why: Why::Revision, spans: 0, lexical_rank: None,
                    semantic_rank: None, fused: 0.0, semantic_passage: None,
                },
            };
            result.why = Why::Revision;
            rows.insert(0, result);
            return Some(path);
        }
        None
    }
}

fn revision_statement(paragraph: &str) -> bool {
    let folded = crate::text::fold(paragraph);
    ["copied forward", "supersedes", "updated version of", "revision of", "revised version of"]
        .iter().any(|phrase| folded.contains(phrase))
}

fn previous_document(corpus: &Corpus, current: &str, token: &str) -> Option<usize> {
    // Supports both a Markdown link and the relative paths authors put in backticks.
    let token = token.rsplit_once("](").map_or(token, |(_, target)| target);
    let token = token.trim_end_matches(['(', ')', '[', ']', ',', ':', ';', '.']).trim_start_matches(['(', '[']);
    if token.contains(['#', '\\', '%', '?']) { return None; }
    let path = Path::new(token);
    if !path.extension().and_then(|ext| ext.to_str()).is_some_and(|ext| {
        ext.eq_ignore_ascii_case("md") || ext.eq_ignore_ascii_case("markdown")
    }) { return None; }
    let parent = current.rsplit_once('/').map_or("", |(parent, _)| parent);
    let mut parts: Vec<_> = parent.split('/').filter(|part| !part.is_empty()).collect();
    let root_components = usize::from(!corpus.roots.is_empty());
    for part in path.components() {
        match part {
            Component::Normal(name) => parts.push(name.to_str()?),
            Component::CurDir => (),
            Component::ParentDir if parts.len() > root_components => { parts.pop(); }
            _ => return None,
        }
    }
    corpus.position(&parts.join("/"))
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::corpus::Document;
    use std::sync::Arc;

    #[test]
    fn predecessor_must_resolve_inside_the_same_root() {
        let docs = ["guide.md", "updates/latest.md"].into_iter().map(|path| {
            Arc::new(Document::from_text(path, String::new(), 0, 0, String::new()))
        }).collect();
        let corpus = Corpus { docs, ..Corpus::default() };
        let current = "updates/latest.md";
        for link in ["../guide.md", "[guide](../guide.md)."] {
            assert_eq!(previous_document(&corpus, current, link), corpus.position("guide.md"));
        }
        for link in ["../../guide.md", "/guide.md", "https://example.org/guide.md", "../guide.md#heading"] {
            assert_eq!(previous_document(&corpus, current, link), None);
        }
    }
}
