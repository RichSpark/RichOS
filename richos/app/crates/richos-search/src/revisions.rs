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
    number: Vec<u32>,
    series: Series,
    stem: Vec<String>,
    title: Vec<String>,
}

#[derive(PartialEq, Eq, Hash)]
struct Series {
    directory: String,
    kind: &'static str,
    folder_name: Option<Vec<String>>,
}

impl Edition {
    fn same_series(&self, other: &Self) -> bool {
        if self.series != other.series { return false; }
        // A recurring filename or named enclosing folder establishes identity.
        // Otherwise require the headings to agree, allowing a shortened title.
        (!self.stem.is_empty() && self.stem == other.stem)
            || self.series.folder_name.as_ref().is_some_and(|name| !name.is_empty())
            || title_subset(&self.title, &other.title)
            || title_subset(&other.title, &self.title)
            || (self.number[0] == other.number[0] && self.title.iter().any(|word| other.title.binary_search(word).is_ok()))
    }
}

fn title_subset(a: &[String], b: &[String]) -> bool {
    !a.is_empty() && a.iter().all(|word| b.binary_search(word).is_ok())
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

    /// An explicit replacement can omit the original topic from its own text.
    /// A latest-topic query follows the link from its ordinary search result.
    pub(crate) fn add_linked_results(&self, rows: &mut Vec<Ranked>, docs: Documents<'_>, topic: &[String],
        current: &impl Fn(usize) -> bool,
    ) {
        let (kind, subject) = topic_words(topic);
        if subject.is_empty() { return; }
        let mut seen: HashSet<_> = rows.iter().map(|row| row.doc).collect();
        let mut queue: VecDeque<_> = rows.iter().filter(|row| {
            self.link_anchor(row.doc, kind) && on_topic(&docs[row.doc], &subject).0 && current(row.doc)
        }).map(|row| row.doc).take(MAX_WALK).collect();
        let mut visited: HashSet<_> = queue.iter().copied().collect();
        for _ in 0..MAX_WALK {
            let Some(doc) = queue.pop_front() else { break; };
            for &next in self.successors.get(&doc).into_iter().flatten() {
                if !current(next) { continue; }
                if seen.insert(next) {
                    rows.push(Ranked { doc: next, why: Why::Meaning, spans: 0, lexical_rank: None,
                        semantic_rank: None, fused: 0.0, semantic_passage: None });
                }
                if self.successors.contains_key(&next) && visited.insert(next) {
                    queue.push_back(next);
                }
            }
        }
    }

    fn link_anchor(&self, doc: usize, kind: Option<&str>) -> bool {
        self.successors.contains_key(&doc) && (matches!(kind, None | Some("version"))
            || self.editions.get(&doc).is_some_and(|edition| Some(edition.series.kind) == kind))
    }

    /// Reorder the ordinary result list. Each candidate has already passed
    /// retrieval, scope and quote checks. A title or explicit revision link
    /// connects successive documents, and only the newest related row moves.
    pub(crate) fn promote(&self, rows: &mut [Ranked], docs: Documents<'_>, topic: &[String],
        current: impl Fn(usize) -> bool,
    ) -> Option<Vec<usize>> {
        let (kind, subject) = topic_words(topic);
        if subject.is_empty() { return None; }

        let positions: HashMap<_, _> = rows.iter().enumerate().map(|(position, row)| (row.doc, position)).collect();
        let allowed = |doc| positions.contains_key(&doc) && current(doc);
        let mut numbered = HashMap::<&Series, Vec<_>>::new();
        let mut linked_path = None;
        let mut anchors = Vec::new();
        for row in rows.iter() {
            let edition = self.editions.get(&row.doc).filter(|edition| kind.is_none_or(|kind| kind == edition.series.kind));
            let linked = self.link_anchor(row.doc, kind);
            if edition.is_none() && !linked { continue; }

            let (topical, in_title) = on_topic(&docs[row.doc], &subject);
            if !topical { continue; }

            let title_matches = subject.iter().filter(|word| has_word(&docs[row.doc].folded_title, word)).count();
            if let Some(edition) = edition.filter(|_| in_title) {
                numbered.entry(&edition.series).or_default().push((row.doc, edition));
            }
            anchors.push((row.doc, edition, linked, title_matches));
        }

        // A documented replacement may have a completely different title.
        // Prefer that evidence to matching filenames or heading words.
        for &(seed, _, linked, _) in &anchors {
            if !linked { continue; }
            if let Some(path) = self.latest_branch(seed, docs, &allowed) {
                linked_path = Some(path);
                break;
            }
        }

        // Keep the ordinary order for equally strong titles. Pick one
        // anchor and look for other editions relative to that series.
        anchors.sort_by_key(|(_, _, _, title_matches)| std::cmp::Reverse(*title_matches));
        let named_subject = subject.first().filter(|_| subject.len() == 1).copied();
        let numbered_path = anchors.into_iter().find_map(|(seed, edition, _, title_matches)| {
            let edition = edition.filter(|_| title_matches > 0)?;
            let members = numbered.get(&edition.series)?;
            if members.len() < 2 || !allowed(seed) { return None; }

            let generic_folder_topic = named_subject.filter(|_| edition.series.folder_name.as_ref().is_some_and(Vec::is_empty));
            // Prefer a title that leads with the named subject over a title that mentions it.
            if generic_folder_topic.is_some_and(|word| !starts_with_subject(&docs[seed], word)
                && members.iter().any(|(doc, _)| starts_with_subject(&docs[*doc], word) && allowed(*doc)))
            {
                return None;
            }
            let mut distinct = false;
            let mut newest = (seed, edition);
            for &(doc, member) in members {
                let same_series = edition.same_series(member) || generic_folder_topic
                    .is_some_and(|word| starts_with_subject(&docs[doc], word));
                if !same_series || member.number == edition.number || !allowed(doc) { continue; }
                distinct = true;
                if (member.number.as_slice(), std::cmp::Reverse(positions[&doc]))
                    > (newest.1.number.as_slice(), std::cmp::Reverse(positions[&newest.0]))
                {
                    newest = (doc, member);
                }
            }
            distinct.then_some(vec![seed, newest.0])
        });

        let path = match (linked_path, numbered_path) {
            (Some(linked), Some(numbered)) => {
                let linked_seed = &docs[linked[0]];
                let linked_title = subject.iter().any(|word| has_word(&linked_seed.folded_title, word));
                let first = *linked.last()?;
                let second = *numbered.last()?;
                let dated_editions = self.editions.get(&first).zip(self.editions.get(&second));
                let newer_in_same_series = dated_editions.is_some_and(|(a, b)| a.same_series(b) && a.number < b.number);
                let newer_in_numbered_topic = dated_editions.is_some_and(|(older, newer)| {
                    older.series == newer.series && older.series.folder_name.as_ref().is_some_and(Vec::is_empty)
                        && older.number < newer.number && named_subject.is_some_and(|word| {
                            has_word(&docs[first].folded_title, word) && starts_with_subject(&docs[second], word)
                        })
                });
                let numbered_title = &docs[numbered[0]].folded_title;
                let competing_series = dated_editions.is_some_and(|(a, b)| a.series != b.series)
                    || (dated_editions.is_some_and(|(a, b)| a.series.folder_name.is_none() && !a.same_series(b)));
                let better_topic = competing_series && subject.iter().all(|word| has_word(numbered_title, word))
                    && !subject.iter().all(|word| has_word(&linked_seed.folded_title, word));
                let incidental_link = !linked_title && dated_editions.is_some_and(|(a, b)| a.series == b.series && a.number < b.number);
                // A primary numbered topic can beat a chain that merely mentions it.
                // When the chain actually names the topic, keep its documented link.
                let incidental_product = named_subject.is_some_and(|word| !linked_title
                    && (starts_with_subject(&docs[numbered[0]], word)
                        || dated_editions.is_some_and(|(older, newer)| older.series == newer.series
                            && older.number < newer.number && starts_with_subject(&docs[second], word))
                        || self.editions[&numbered[0]].stem.iter().any(|term| has_word(term, word))));
                if newer_in_same_series || newer_in_numbered_topic || better_topic || incidental_link || incidental_product {
                    numbered
                } else {
                    linked
                }
            }
            (Some(path), None) | (None, Some(path)) => path,
            (None, None) => return None,
        };
        let at = positions[path.last()?];
        rows[..=at].rotate_right(1);
        rows[0].why = Why::Revision;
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

fn topic_words(topic: &[String]) -> (Option<&'static str>, Vec<&str>) {
    let kind = topic.iter().find_map(|word| series_kind(word));
    let subject = topic.iter().filter(|word| series_kind(word).is_none()).map(String::as_str).collect();
    (kind, subject)
}

fn on_topic(doc: &Document, subject: &[&str]) -> (bool, bool) {
    let title = subject.iter().any(|word| has_word(&doc.folded_title, word));
    let lead = subject.iter().any(|word| has_word(prefix(&doc.folded_text, 360), word));
    let topical = (title || lead) && subject.iter().all(|word| {
        has_word(&doc.folded_title, word) || has_word(&doc.folded_text, word)
    });
    (topical, title)
}

fn starts_with_subject(doc: &Document, subject: &str) -> bool {
    let mut words = doc.folded_title.split(|ch: char| !ch.is_alphanumeric())
        .filter(|word| word.starts_with(char::is_alphabetic) && series_kind(word).is_none());
    words.find(|word| !matches!(*word, "a" | "an" | "the"))
        .is_some_and(|word| has_word(word, subject))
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
    let path = Path::new(&doc.rel_path);
    let parent = path.parent()?;
    let stem = path.file_stem()?.to_str()?;
    let heading = edition_parts(&doc.folded_title, true);
    let title = heading.as_ref().map_or_else(|| title_words(&doc.folded_title), |(_, _, words)| words.clone());

    if matches!(stem.to_ascii_lowercase().as_str(), "readme" | "index") {
        if let Some((kind, number, name)) = parent.file_name().and_then(|name| name.to_str()).and_then(|name| edition_parts(name, false)) {
            let directory = parent.parent()?.to_str()?.to_owned();
            let series = Series { directory, kind, folder_name: Some(name) };
            return Some(Edition { series, number, stem: Vec::new(), title });
        }
    }

    let named = edition_parts(stem, false);
    let bare = edition_parts(stem, true);
    let (kind, number, name) = match (named, bare, heading) {
        (Some(named), _, _) => named,
        (None, Some((kind, number, stem)), Some((heading_kind, heading_number, _))) => {
            (if number == heading_number { heading_kind } else { kind }, number, stem)
        }
        (None, Some(bare), None) => bare,
        (None, None, Some((kind, number, _))) => (kind, number, Vec::new()),
        (None, None, None) => return None,
    };
    let series = Series { directory: parent.to_str()?.to_owned(), kind, folder_name: None };
    Some(Edition { series, number, stem: name, title })
}

fn title_words(text: &str) -> Vec<String> {
    let mut words: Vec<_> = fold(text).split(|c: char| !c.is_alphanumeric())
        .filter(|word| word.starts_with(char::is_alphabetic) && !crate::text::STOP_WORDS.contains(word) && series_kind(word).is_none())
        .map(str::to_owned).collect();
    words.sort_unstable();
    words.dedup();
    words
}

fn edition_parts(text: &str, bare_suffix: bool) -> Option<(&'static str, Vec<u32>, Vec<String>)> {
    let text = fold(text);
    let tokens: Vec<_> = text.split(|c: char| !c.is_alphanumeric() && c != '.').filter(|token| !token.is_empty()).collect();
    for (index, &token) in tokens.iter().enumerate() {
        let explicit = series_kind(token).zip(tokens.get(index + 1).copied()).or_else(|| {
            token.strip_prefix('v').map(|version| ("version", version))
        });
        if let Some((kind, number)) = explicit.and_then(|(kind, version)| ordinal(version).map(|number| (kind, number))) {
            let following = index + if series_kind(token).is_some() { 2 } else { 1 };
            let name = format!("{} {}", tokens[..index].join(" "), tokens[following..].join(" "));
            return Some((kind, number, title_words(&name)));
        }
    }
    let (suffix, stem) = tokens.split_last()?;
    if !bare_suffix || !stem.last()?.starts_with(char::is_alphabetic) { return None; }
    Some(("version", ordinal(suffix)?, title_words(&stem.join(" "))))
}

fn ordinal(text: &str) -> Option<Vec<u32>> {
    let mut number = text.trim_end_matches('.').split('.').map(str::parse::<u32>).collect::<Result<Vec<_>, _>>().ok()?;
    while number.len() > 1 && number.last() == Some(&0) { number.pop(); }
    Some(number)
}

fn revision_targets(paragraph: &str) -> Vec<&str> {
    // ASCII-only folding preserves offsets into UTF-8 source text.
    let lower = paragraph.to_ascii_lowercase();
    let mut targets = Vec::new();
    for cue in ["copied forward", "supersedes", "updated version of", "revision of", "revised version of", "replaces"] {
        for (at, _) in lower.match_indices(cue) {
            if lower[..at].chars().next_back().is_some_and(char::is_alphanumeric)
                || lower[at + cue.len()..].starts_with(char::is_alphanumeric) { continue; }
            let mut tail = paragraph[at + cue.len()..].trim_start();
            if cue == "copied forward" {
                let Some(at) = tail.find(['[', '`', '<']) else { continue };
                let lead = &tail[..at];
                if lead.contains(['.', ';', '!', '?']) || lead.split_whitespace().count() > 8 { continue; }
                tail = &tail[at..];
            } else {
                let article = tail.split_whitespace().next().unwrap_or_default();
                if ["a", "an", "the"].iter().any(|word| article.eq_ignore_ascii_case(word)) {
                    tail = tail[article.len()..].trim_start();
                }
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
        let (_, rest) = link.split_once(']')?;
        let rest = rest.strip_prefix('(')?;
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
        assert_eq!(revision_targets("Supersedes the [prior guide](guide.md)."), ["guide.md"]);
        assert_eq!(revision_targets("Supersedes [the checklist][checks]. See [guide](guide.md)."), [] as [&str; 0]);
    }

    #[test]
    fn versions_compare_as_numbers() {
        assert!(edition_parts("alpha-round-12.10", false).unwrap().1 > edition_parts("Round 12.2: Alpha", false).unwrap().1);
        assert_eq!(edition_parts("v12.0", false), edition_parts("Version 12", false));
    }
}
