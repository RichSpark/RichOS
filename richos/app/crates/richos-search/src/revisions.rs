//! Current versions of a topic, using explicit local links and numbered document series.
use crate::corpus::{Corpus, Document, Documents};
use crate::rank::{Ranked, Why};
use crate::text::{fold, has_word};
use std::collections::{HashMap, HashSet, VecDeque};
use std::path::{Component, Path};

const MAX_WALK: usize = 48;
const OPENING_BYTES: usize = 3_072;

#[derive(Default)]
pub(crate) struct Revisions {
    successors: HashMap<usize, Vec<usize>>,
    editions: HashMap<usize, Edition>,
}

struct Edition {
    kind: &'static str,
    number: Vec<u32>,
    directory: String,
    folder_edition: bool,
}

#[derive(Clone, Copy, PartialEq, Eq, PartialOrd, Ord, Hash)]
struct SeriesKey<'a> {
    directory: &'a str,
    kind: &'a str,
    folder_edition: bool,
}

impl Edition {
    fn series(&self) -> SeriesKey<'_> {
        SeriesKey { directory: &self.directory, kind: self.kind, folder_edition: self.folder_edition }
    }
}

struct Candidate<'a> {
    title_matches: usize,
    rank: usize,
    series: Option<SeriesKey<'a>>,
    path: Vec<usize>,
}

impl Candidate<'_> {
    fn relevance(&self) -> (usize, std::cmp::Reverse<usize>) {
        (self.title_matches, std::cmp::Reverse(self.rank))
    }
}

impl Revisions {
    pub(crate) fn build(corpus: &Corpus, stopped: &impl Fn() -> bool) -> Option<Self> {
        let mut revisions = Self::default();
        for (successor, doc) in corpus.docs.iter().enumerate() {
            if stopped() { return None; }
            if let Some(edition) = edition(doc) {
                revisions.editions.insert(successor, edition);
            }
            for paragraph in prefix(&doc.text, OPENING_BYTES).split("\n\n") {
                for target in revision_targets(paragraph) {
                    let Some(previous) = previous_document(corpus, &doc.rel_path, target) else { continue };
                    if previous != successor {
                        let next = revisions.successors.entry(previous).or_default();
                        if !next.contains(&successor) { next.push(successor); }
                    }
                }
            }
        }
        Some(revisions)
    }

    /// Link evidence inherits the topic of its predecessor. Inferred editions
    /// must each identify the topic themselves and belong to the same series.
    pub(crate) fn promote(&self, rows: &mut Vec<Ranked>, docs: Documents<'_>, topic: &[String],
        allowed: impl Fn(usize) -> bool,
    ) -> Option<Vec<usize>> {
        let requested_kind = topic.iter().find_map(|word| series_kind(word));
        let subject: Vec<_> = topic.iter().filter(|word| series_kind(word).is_none()).map(String::as_str).collect();
        if subject.is_empty() { return None; }
        let mut links = Vec::new();
        let mut series: HashMap<SeriesKey<'_>, Vec<_>> = HashMap::new();
        for (index, row) in rows.iter().enumerate() {
            let numbered = self.editions.get(&row.doc).filter(|edition| requested_kind.is_none_or(|kind| kind == edition.kind));
            let linked = self.successors.contains_key(&row.doc);
            if !linked && numbered.is_none() { continue; }
            let doc = &docs[row.doc];
            let titled = subject.iter().filter(|word| has_word(&doc.folded_title, word)).count();
            let lead = prefix(&doc.folded_text, 220);
            // An incidental body mention cannot seed a revision walk. A lead
            // can corroborate a multiword topic even if the heading is short.
            let subject_in_lead = subject.len() > 1 && subject.iter().any(|word| has_word(lead, word));
            let full = subject.iter().all(|word| has_word(&doc.folded_title, word) || has_word(&doc.folded_text, word));
            if !full || (titled == 0 && !subject_in_lead) { continue; }
            if linked && (requested_kind.is_none() || numbered.is_some()) {
                links.push((titled, index, row.doc));
            }
            if let Some(edition) = numbered.filter(|_| titled > 0 && (titled == subject.len() || subject_in_lead)) {
                series.entry(edition.series()).or_default().push((titled, index, row.doc));
            }
        }

        let best_series = series.into_iter().filter_map(|(key, members)| {
            let mut current = members.into_iter().filter(|&(_, _, doc)| allowed(doc));
            let (mut quality, mut order, first) = current.next()?;
            let mut newest = first;
            let mut newest_index = order;
            let mut distinct = false;
            for (title, index, doc) in current {
                let number = &self.editions[&doc].number;
                distinct |= number != &self.editions[&first].number;
                if (title, std::cmp::Reverse(index)) > (quality, std::cmp::Reverse(order)) {
                    (quality, order) = (title, index);
                }
                if (number, std::cmp::Reverse(index)) > (&self.editions[&newest].number, std::cmp::Reverse(newest_index)) {
                    newest = doc;
                    newest_index = index;
                }
            }
            distinct.then_some(Candidate { title_matches: quality, rank: order, series: Some(key), path: vec![first, newest] })
        }).max_by_key(|candidate| (candidate.relevance(), candidate.series));

        links.sort_unstable_by_key(|&(title, index, _)| (std::cmp::Reverse(title), index));
        let mut best = best_series;
        for (title_matches, rank, seed) in links.into_iter().take(MAX_WALK) {
            let series = self.editions.get(&seed).map(Edition::series);
            let mut candidate = Candidate { title_matches, rank, series, path: Vec::new() };
            let related = best.as_ref().filter(|best| series.is_some() && series == best.series);
            if related.is_none() && best.as_ref().is_some_and(|best| candidate.relevance() <= best.relevance()) {
                continue;
            }
            let Some(path) = self.latest_branch(seed, docs, &allowed) else { continue };
            if let Some(related) = related {
                let next = self.editions.get(path.last().unwrap());
                let previous = self.editions.get(related.path.last().unwrap());
                if next.zip(previous).is_some_and(|(next, previous)| next.number < previous.number) {
                    continue;
                }
                candidate.title_matches = related.title_matches;
                candidate.rank = related.rank;
            }
            candidate.path = path;
            best = Some(candidate);
        }
        let path = best?.path;
        let current = *path.last()?;
        let mut result = match rows.iter().position(|row| row.doc == current) {
            Some(position) => rows.remove(position),
            None => Ranked {
                doc: current, why: Why::Revision, spans: 0, lexical_rank: None,
                semantic_rank: None, fused: 0.0, semantic_passage: None,
            },
        };
        result.why = Why::Revision;
        rows.insert(0, result);
        Some(path)
    }

    fn latest_branch(&self, seed: usize, docs: Documents<'_>, allowed: &impl Fn(usize) -> bool) -> Option<Vec<usize>> {
        if !allowed(seed) { return None; }
        let mut queue = VecDeque::from([vec![seed]]);
        let mut visited = HashSet::from([seed]);
        let mut best: Option<Vec<usize>> = None;
        for _ in 0..MAX_WALK {
            let Some(path) = queue.pop_front() else { break };
            let current = *path.last()?;
            let mut terminal = true;
            for &next in self.successors.get(&current).into_iter().flatten() {
                if visited.contains(&next) || allowed(next) {
                    terminal = false;
                    if visited.insert(next) {
                        let mut branch = path.clone();
                        branch.push(next);
                        queue.push_back(branch);
                    }
                }
            }
            let date = |doc: usize| (docs[doc].modified_ms, std::cmp::Reverse(doc));
            if terminal && current != seed && best.as_ref().is_none_or(|prior| date(current) > date(*prior.last().unwrap())) {
                best = Some(path);
            }
        }
        best
    }
}

fn prefix(text: &str, bytes: usize) -> &str {
    let mut end = text.len().min(bytes);
    while !text.is_char_boundary(end) { end -= 1; }
    &text[..end]
}

fn series_kind(word: &str) -> Option<&'static str> {
    Some(match word {
        "round" | "rounds" => "round",
        "version" | "versions" | "revision" | "revisions" | "v" => "version",
        "edition" | "editions" => "edition",
        "part" | "parts" => "part",
        "episode" | "episodes" => "episode",
        "release" | "releases" => "release",
        "issue" | "issues" => "issue",
        _ => return None,
    })
}

fn edition(doc: &Document) -> Option<Edition> {
    let (directory, file) = doc.rel_path.rsplit_once('/').unwrap_or(("", &doc.rel_path));
    let stem = Path::new(file).file_stem()?.to_str()?;
    let enclosing = directory.rsplit_once('/').or_else(|| (!directory.is_empty()).then_some(("", directory)));
    if stem.eq_ignore_ascii_case("readme") || stem.eq_ignore_ascii_case("index") {
        if let Some((parent, (kind, number))) = enclosing.and_then(|(parent, name)| edition_number(name).map(|ordinal| (parent, ordinal))) {
            return Some(Edition { kind, number, directory: parent.into(), folder_edition: true });
        }
    }
    let (kind, number) = edition_number(stem).or_else(|| edition_number(&doc.folded_title))?;
    Some(Edition { kind, number, directory: directory.into(), folder_edition: false })
}

fn edition_number(text: &str) -> Option<(&'static str, Vec<u32>)> {
    let text = fold(text);
    let mut tokens = text.split(|c: char| !c.is_alphanumeric() && c != '.').filter(|token| !token.is_empty());
    while let Some(token) = tokens.next() {
        let (kind, version) = if let Some(kind) = series_kind(token) {
            (kind, tokens.next().unwrap_or_default())
        } else if let Some(version) = token.strip_prefix('v').filter(|rest| rest.starts_with(|c: char| c.is_ascii_digit())) {
            ("version", version)
        } else { continue };
        let version = version.trim_end_matches('.');
        if let Ok(mut number) = version.split('.').map(str::parse::<u32>).collect::<Result<Vec<_>, _>>() {
            while number.len() > 1 && number.last() == Some(&0) { number.pop(); }
            return Some((kind, number));
        }
    }
    None
}

fn revision_targets(paragraph: &str) -> Vec<&str> {
    // ASCII-only folding preserves offsets into UTF-8 source text.
    let lower = paragraph.to_ascii_lowercase();
    let mut targets = Vec::new();
    for cue in ["copied forward", "supersedes", "updated version of", "revision of", "revised version of", "replaces"] {
        for (at, _) in lower.match_indices(cue) {
            if lower[..at].chars().next_back().is_some_and(char::is_alphanumeric) { continue; }
            let mut tail = paragraph[at + cue.len()..].trim_start();
            if cue == "copied forward" {
                let Some(at) = tail.find(['[', '`', '<']) else { continue };
                let lead = &tail[..at];
                if lead.contains(['.', ';', '!', '?']) || lead.split_whitespace().count() > 8 { continue; }
                tail = &tail[at..];
            }
            while let Some((target, after)) = direct_target(tail) {
                targets.push(target);
                let rest = after.trim_start().trim_start_matches(',').trim_start();
                tail = rest.strip_prefix("and ").or_else(|| rest.strip_prefix("or ")).unwrap_or(rest);
                if tail == after.trim_start() { break; }
            }
        }
    }
    targets
}

fn direct_target(text: &str) -> Option<(&str, &str)> {
    if let Some(link) = text.strip_prefix('[') {
        let (_, rest) = link.split_once("](")?;
        let (target, after) = rest.split_once(')')?;
        return Some((target.trim(), after));
    }
    if let Some(rest) = text.strip_prefix('`') { return rest.split_once('`'); }
    if let Some(rest) = text.strip_prefix('<') { return rest.split_once('>'); }
    let end = text.find(char::is_whitespace).unwrap_or(text.len());
    let target = &text[..end];
    target.contains('.').then_some((target, &text[end..]))
}

fn previous_document(corpus: &Corpus, current: &str, target: &str) -> Option<usize> {
    let target = target.trim_matches(['<', '>']).trim_end_matches(['(', ')', '[', ']', ',', ':', ';', '.']);
    if target.contains(['#', '\\', '?', ':']) { return None; }
    let mut decoded = Vec::with_capacity(target.len());
    let mut bytes = target.bytes();
    while let Some(byte) = bytes.next() {
        let byte = if byte == b'%' {
            let high = (bytes.next()? as char).to_digit(16)? as u8;
            let low = (bytes.next()? as char).to_digit(16)? as u8;
            let raw = high * 16 + low;
            if matches!(raw, b'/' | b'\\' | 0) { return None; }
            raw
        } else { byte };
        decoded.push(byte);
    }
    let path = Path::new(std::str::from_utf8(&decoded).ok()?);
    if !path.extension().and_then(|ext| ext.to_str()).is_some_and(|ext| ext.eq_ignore_ascii_case("md") || ext.eq_ignore_ascii_case("markdown")) {
        return None;
    }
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
    use std::sync::Arc;

    #[test]
    fn predecessor_must_resolve_inside_the_same_root() {
        let docs = ["guide with spaces.md", "guide.md", "updates/latest.md"].into_iter().map(|path| {
            Arc::new(Document::from_text(path, String::new(), 0, 0, String::new()))
        }).collect();
        let corpus = Corpus { docs, ..Corpus::default() };
        let current = "updates/latest.md";
        assert_eq!(previous_document(&corpus, current, "../guide.md"), corpus.position("guide.md"));
        assert_eq!(previous_document(&corpus, current, "../guide%20with%20spaces.md"), corpus.position("guide with spaces.md"));
        for link in ["../../guide.md", "/guide.md", "https://example.org/guide.md", "../guide.md#heading", "..%2fguide.md"] {
            assert_eq!(previous_document(&corpus, current, link), None);
        }
    }

    #[test]
    fn only_the_links_named_by_the_statement_are_predecessors() {
        assert_eq!(revision_targets("This supersedes [the checklist](checklist.md). For approvals, see [guide](guide.md)."), ["checklist.md"]);
        assert_eq!(revision_targets("Supersedes approval #43. See [roadmap](roadmap.md)."), [] as [&str; 0]);
        assert_eq!(revision_targets("Copied forward unchanged (its README: `../v4/README.md`)."), ["../v4/README.md"]);
    }

    #[test]
    fn versions_compare_as_numbers() {
        assert!(edition_number("alpha-round-12.10").unwrap().1 > edition_number("Round 12.2: Alpha").unwrap().1);
        assert_eq!(edition_number("v12.0"), edition_number("Version 12"));
    }
}
