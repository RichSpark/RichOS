//! The CEO's read-only recording list. A folder can predate both call filing and
//! delivery to a conversation. Never import it, or let a filing path choose what to read.
use crate::call_filing::{Call, Company, Home, Meeting};
use crate::entity::EntityId;
use crate::meeting_notes::{self as notes, MeetingFacts};
use std::collections::{BTreeMap, BTreeSet};
use std::fs;
use std::io::{self, Read};
use std::path::{Path, PathBuf};

#[derive(Debug, Clone)]
pub struct RecordedCall {
    pub id: String,
    pub company: Option<String>,
    pub facts: MeetingFacts,
    pub title: String,
    pub ended_at: u64,
    pub recordings: Vec<String>,
    pub missing_transcripts: usize,
    pub notes_ready: bool,
    pub counts: Option<(usize, usize)>,
    pub interrupted: bool,
    /// End of each prematurely stopped recording and the next actual start.
    pub breaks: Vec<(u64, Option<u64>)>,
    pub failed: bool,
}

#[derive(Debug, Default)]
pub struct History {
    pub calls: Vec<RecordedCall>,
    /// Unreadable or inconsistent records must not look like a complete list.
    pub unavailable: usize,
}

fn regular(path: &Path) -> bool {
    path.symlink_metadata()
        .is_ok_and(|m| m.is_file() && m.len() > 0)
}

// Check the individual components even when a link points back inside the corpus.
// The corpus itself is the app's configured root.
fn checked_folder(corpus: &Path, path: &Path) -> io::Result<()> {
    let mut base = corpus.to_owned();
    for part in path
        .strip_prefix(corpus)
        .map_err(|_| io::ErrorKind::InvalidInput)?
    {
        base.push(part);
        if !base.symlink_metadata()?.is_dir() {
            return Err(io::ErrorKind::InvalidData.into());
        }
    }
    Ok(())
}

fn zone(corpus: &Path, company: Option<&str>) -> io::Result<PathBuf> {
    if let Some(id) = company {
        EntityId::parse(id).map_err(|_| io::ErrorKind::InvalidInput)?;
    }
    let dir = notes::meeting_zone(corpus, company);
    checked_folder(corpus, &dir)?;
    Ok(dir)
}

fn matches_home(facts: &MeetingFacts, company: Option<&str>) -> bool {
    facts.entity.as_deref() == company
        && facts
            .filing
            .as_ref()
            .is_none_or(|f| f.home.as_ref().and_then(Home::company) == company)
}

fn saved_facts(dir: &Path) -> Option<MeetingFacts> {
    if !regular(&dir.join(notes::MEETING_FILE)) {
        return None;
    }
    notes::read_facts(dir)
}

fn facts_in(dir: &Path, company: Option<&str>) -> Option<MeetingFacts> {
    saved_facts(dir).filter(|facts| matches_home(facts, company))
}

/// A live recording need not have a history row yet. Resolve a citation or
/// grant by session name, checking both the recording and its first part.
/// Never follow a path from calls.json outside an actual recording zone.
pub fn recording(
    corpus: &Path, company: Option<&str>, session: &str,
) -> Option<(PathBuf, MeetingFacts)> {
    let calls = crate::call_filing::checked_calls(corpus).ok()?;
    let local = notes::meeting_zone(corpus, company);
    let mut zones = BTreeSet::from([&local]);
    for call in &calls.calls {
        if call.allows(corpus, company) { zones.insert(&call.zone); }
    }
    zones.iter().copied().find_map(|dir| {
        let physical = notes::zone_company(dir);
        if zone(corpus, physical).ok()? != *dir { return None; }
        let first = crate::brief_changes::first_recording(dir, session)?;
        let path = dir.join(session);
        let mut facts = facts_in(&path, physical)?;
        let original = facts_in(&first, physical)?;
        if original.continues.is_some() { return None; }
        if let Some(call) = calls.get(first.file_name()?.to_str()?) {
            if !call.allows(corpus, company) || call.zone != *dir || original.started_at != call.starts_at
                || (dir != &local && original.filing.is_none()) {
                return None;
            }
            facts.thread.clone_from(&call.thread);
            facts.entity = company.map(str::to_owned);
        } else if dir != &local {
            return None;
        }
        Some((path, facts))
    })
}

// The recording panel writes a choice immediately. The recorder keeps
// writing in its original folder until it closes. Do not expose the old
// path to either company or suggest a retry during that handoff.
fn awaiting_filing(dir: &Path, facts: &MeetingFacts) -> bool {
    let Some(filing) = &facts.filing else {
        return false;
    };
    let state = dir.join(notes::STATE_FILE);
    facts.continues.is_none()
        && filing.home.as_ref().and_then(Home::company) == facts.entity.as_deref()
        && matches!(filing.rung, Some(crate::call_filing::Rung::Chose) | None)
        && !dir.join(notes::BRIEF_FILE).exists()
        && !state.exists()
}

/// Use the writer's title for older unscheduled calls. Never load a whole brief for a row.
pub fn brief_title(dir: &Path) -> Option<String> {
    brief_preview(dir).0
}

// Count the writer's displayed items, never sentences inside an item.
// Missing, truncated and unfamiliar sections do not mean zero.
fn section_count(section: &str) -> Option<usize> {
    let mut lines = section
        .lines()
        .map(str::trim)
        .filter(|line| !line.is_empty());
    let first = lines.next()?;
    let bullet = |line: &str| line.starts_with("- ") || line.starts_with("* ");
    if first == "None recorded." {
        return lines.next().is_none().then_some(0);
    }
    if first.starts_with("**") {
        return None;
    }
    let mut count = 1;
    for line in lines {
        if !bullet(first) || !bullet(line) {
            return None;
        }
        count += 1;
    }
    Some(count)
}

fn brief_counts(text: &str) -> Option<(usize, usize)> {
    let (_, rest) = text.split_once("\n**Decisions:**")?;
    let (decisions, rest) = rest.split_once("\n**Your actions:**")?;
    let (actions, _) = rest.split_once("\n**Other commitments:**")?;
    Some((section_count(decisions)?, section_count(actions)?))
}

fn brief_preview(dir: &Path) -> (Option<String>, Option<(usize, usize)>) {
    let path = dir.join(notes::BRIEF_FILE);
    let mut bytes = Vec::new();
    if !regular(&path)
        || fs::File::open(path)
            .and_then(|f| f.take(8192).read_to_end(&mut bytes))
            .is_err()
    {
        return (None, None);
    }
    // A split UTF-8 character at the bound cannot affect a complete section.
    let text = String::from_utf8_lossy(&bytes);
    let title = text.lines().next().and_then(|line| {
        let title = line
            .trim()
            .trim_matches('*')
            .trim()
            .split(" · ")
            .next()?
            .trim();
        (!title.is_empty() && title.len() < 1024).then(|| title.to_owned())
    });
    (title, brief_counts(&text))
}

struct Part {
    id: String,
    facts: MeetingFacts,
    transcript: bool,
}

impl History {
    /// Read each meeting.json once. Group inside its own zone, even when a
    /// different company has an identically named folder. Do not call segments()
    /// here: that would scan the entire year again for every row.
    pub fn read(corpus: &Path, companies: &[Company]) -> io::Result<Self> {
        let mut history = Self::default();
        for company in companies.iter().map(|c| Some(c.id.as_str())).chain([None]) {
            let dir = match zone(corpus, company) {
                Ok(dir) => dir,
                Err(e) if e.kind() == io::ErrorKind::NotFound => continue,
                Err(e) => return Err(e),
            };
            let mut groups: BTreeMap<String, Vec<Part>> = BTreeMap::new();
            for entry in fs::read_dir(&dir)? {
                let entry = entry?;
                if !entry.file_type()?.is_dir() {
                    continue;
                }
                let folder = entry.path();
                if !folder.join(notes::MEETING_FILE).try_exists()? {
                    continue;
                }
                let Some(facts) = saved_facts(&folder) else {
                    history.unavailable += 1;
                    continue;
                };
                if !matches_home(&facts, company) {
                    if !awaiting_filing(&folder, &facts) {
                        history.unavailable += 1;
                    }
                    continue;
                }
                let Ok(id) = entry.file_name().into_string() else {
                    history.unavailable += 1;
                    continue;
                };
                let first = facts.continues.as_ref().unwrap_or(&id).clone();
                groups.entry(first).or_default().push(Part {
                    id,
                    facts,
                    transcript: regular(&folder.join(notes::TRANSCRIPT_FILE)),
                });
            }
            for (id, mut parts) in groups {
                parts.sort_by(|a, b| {
                    (a.facts.continues.is_some(), a.facts.started_at, &a.id).cmp(&(
                        b.facts.continues.is_some(),
                        b.facts.started_at,
                        &b.id,
                    ))
                });
                let first = &parts[0];
                // A link, including an orphan or a path from JSON, never supplies a path.
                if first.facts.continues.is_some() || first.id != id {
                    history.unavailable += 1;
                    continue;
                }
                let folder = dir.join(&first.id);
                let (preview, counts) = brief_preview(&folder);
                let title = first
                    .facts
                    .title
                    .clone()
                    .filter(|s| !s.trim().is_empty())
                    .or(preview)
                    .unwrap_or_else(|| "Call".into());
                let notes_ready = regular(&folder.join(notes::BRIEF_FILE));
                // A failed rejoin still needs Retry even with an older brief.
                let failed = parts.iter().any(|part| {
                    let dir = dir.join(&part.id);
                    (!notes_ready || part.facts.continues.is_some() || !part.transcript)
                        && regular(&dir.join(notes::STATE_FILE))
                        && notes::read_state(&dir).failure_said
                });
                history.calls.push(RecordedCall {
                    id,
                    company: company.map(str::to_owned),
                    title,
                    facts: first.facts.clone(),
                    ended_at: parts.last().unwrap().facts.ended_at,
                    recordings: parts.iter().map(|p| p.id.clone()).collect(),
                    missing_transcripts: parts.iter().filter(|p| !p.transcript).count(),
                    notes_ready,
                    counts,
                    failed,
                    breaks: parts.iter().enumerate().filter_map(|(i, part)| {
                        let facts = &part.facts;
                        (facts.ended_at != 0 && facts.warnings.iter().any(|w| w == notes::ENDED_BY_ITSELF_WARNING))
                            .then(|| (facts.ended_at, parts.get(i+1).map(|next| next.facts.started_at)))
                    }).collect(),
                    interrupted: parts
                        .iter()
                        .any(|p| p.facts.stopped_early || !p.facts.warnings.is_empty()),
                });
            }
        }
        history
            .calls
            .sort_by_key(|c| std::cmp::Reverse(c.facts.started_at));
        Ok(history)
    }
}

/// A title may narrow the list of old recordings. It never identifies a
/// person or supports an automatic finding. Ignore generic meeting words
/// and require at least two words so a first name alone cannot match.
fn distinctive(title: &str) -> bool {
    let lower = title.to_lowercase();
    let mut words = lower
        .split(|c: char| !c.is_alphanumeric())
        .filter(|w| !w.is_empty());
    let generic = |w: &str| {
        matches!(
            w,
            "a" | "an"
                | "the"
                | "with"
                | "and"
                | "call"
                | "meeting"
                | "catch"
                | "up"
                | "catchup"
                | "check"
                | "in"
                | "checkin"
                | "sync"
                | "chat"
                | "zoom"
                | "teams"
                | "meet"
                | "google"
                | "video"
                | "weekly"
                | "daily"
                | "monthly"
                | "quarterly"
                | "review"
                | "team"
                | "update"
                | "follow"
                | "one"
                | "on"
                | "to"
                | "1"
                | "1on1"
                | "standup"
        )
    };
    let Some(first) = words.next() else {
        return false;
    };
    let Some(second) = words.next() else {
        return false;
    };
    !generic(first) || !generic(second) || words.any(|w| !generic(w))
}

impl RecordedCall {
    /// Compare the frozen invitation, never text from the brief, the custom
    /// display title, a person's name or the user's own calendar address.
    pub fn earlier_for(
        &self,
        company: &str,
        event: &str,
        upcoming: &Meeting,
        mine: &BTreeSet<String>,
    ) -> bool {
        self.matches_invitation(company, event, upcoming, mine, true)
    }

    // A distinctive title can narrow a list. Only a series, the same
    // invitation or a known address can carry evidence into a review.
    pub fn linked_to(
        &self,
        company: &str,
        event: &str,
        upcoming: &Meeting,
        mine: &BTreeSet<String>,
    ) -> bool {
        self.matches_invitation(company, event, upcoming, mine, false)
    }

    fn matches_invitation(
        &self,
        company: &str,
        event: &str,
        upcoming: &Meeting,
        mine: &BTreeSet<String>,
        allow_title: bool,
    ) -> bool {
        if company.is_empty()
            || self.company.as_deref() != Some(company)
            || !matches_home(&self.facts, Some(company))
            || self.ended_at == 0
            || self.ended_at >= upcoming.starts_at
        {
            return false;
        }
        let Some(past) = self.facts.filing.as_ref().and_then(|f| f.meeting.as_ref()) else {
            return (!event.trim().is_empty() && self.facts.event_id.as_deref() == Some(event))
                || (allow_title && self.facts.title.as_deref() == Some(&upcoming.title)
                    && distinctive(&upcoming.title));
        };
        if upcoming
            .series
            .as_ref()
            .is_some_and(|key| !key.trim().is_empty() && past.series.as_ref() == Some(key))
        {
            return true;
        }
        let invited = upcoming.others(mine);
        past.others(mine)
            .iter()
            .any(|p| invited.iter().any(|q| p.email.contains('@') && q.email == p.email))
    }

    /// Your calls can show the owner's filed choice before the recorder releases
    /// its folder. Company readers still require belongs_to and current_folder.
    pub fn show_filing(&mut self, call: &Call, corpus: &Path) -> bool {
        if self.belongs_to(call, corpus) {
            return true;
        }
        if !self.can_show_filing(call, corpus) {
            return false;
        }
        self.company = call.home().and_then(Home::company).map(str::to_owned);
        true
    }

    fn can_show_filing(&self, call: &Call, corpus: &Path) -> bool {
        call.home().is_some()
            && self.id == call.id
            && self.facts.started_at == call.starts_at
            && call.zone == notes::meeting_zone(corpus, self.facts.entity.as_deref())
            && self.facts.filing.is_some()
    }

    /// The owner can also open a proposed filing before the folder moves.
    pub fn owner_brief(&self, corpus: &Path, call: &Call) -> io::Result<Option<String>> {
        if !self.can_show_filing(call, corpus)
            || self.company.as_deref() != call.home().and_then(Home::company)
        {
            return Err(io::ErrorKind::InvalidInput.into());
        }
        let mut physical = self.clone();
        physical.company.clone_from(&self.facts.entity);
        physical.brief(corpus, None)
    }

    /// Only attach conversation, invitation and filing data from this same home.
    pub fn belongs_to(&self, call: &Call, corpus: &Path) -> bool {
        call.allows(corpus, self.company.as_deref())
            && self.id == call.id
            && if self.company == self.facts.entity {
                call.zone == notes::meeting_zone(corpus, self.company.as_deref())
                    && self.facts.filing.as_ref().is_none_or(|f| f.home.as_ref() == call.home())
            } else {
                self.can_show_filing(call, corpus)
            }
    }

    /// The caller looks up this row in the app's current list, checks the active
    /// companies and supplies the current filing record. No paths come from the window.
    pub fn current_folder(&self, corpus: &Path, filed: Option<&Call>) -> io::Result<PathBuf> {
        let company = self.facts.entity.as_deref();
        let dir = zone(corpus, company)?;
        if (self.company != self.facts.entity && filed.is_none())
            || Path::new(&self.id).file_name().and_then(|n| n.to_str()) != Some(&self.id)
            || filed.is_some_and(|call| !self.belongs_to(call, corpus))
        {
            return Err(io::ErrorKind::InvalidInput.into());
        }
        let folder = dir.join(&self.id);
        checked_folder(corpus, &folder)?;
        let current = facts_in(&folder, company).ok_or(io::ErrorKind::InvalidData)?;
        if current.continues.is_some()
            || current.started_at != self.facts.started_at
            || current.filing.as_ref().map(|f| &f.home)
                != self.facts.filing.as_ref().map(|f| &f.home)
        {
            return Err(io::ErrorKind::InvalidData.into());
        }
        Ok(folder)
    }

    /// Resolve only a recording that belongs to this call, even if a citation
    /// in the brief names a real recording in the same company's folder.
    pub fn source_folder(
        &self,
        corpus: &Path,
        filed: Option<&Call>,
        session: &str,
    ) -> io::Result<PathBuf> {
        let first = self.current_folder(corpus, filed)?;
        if session == self.id {
            return Ok(first);
        }
        let Some(name) = self.recordings.iter().find(|name| *name == session) else {
            return Err(io::ErrorKind::NotFound.into());
        };
        if Path::new(name).file_name().and_then(|n| n.to_str()) != Some(name) {
            return Err(io::ErrorKind::InvalidInput.into());
        }
        let folder = first.with_file_name(name);
        checked_folder(corpus, &folder)?;
        let current =
            facts_in(&folder, self.facts.entity.as_deref()).ok_or(io::ErrorKind::InvalidData)?;
        if current.continues.as_ref() != Some(&self.id) {
            return Err(io::ErrorKind::InvalidData.into());
        }
        Ok(folder)
    }

    pub fn brief(&self, corpus: &Path, filed: Option<&Call>) -> io::Result<Option<String>> {
        let path = self.current_folder(corpus, filed)?.join(notes::BRIEF_FILE);
        match path.symlink_metadata() {
            Err(e) if e.kind() == io::ErrorKind::NotFound => Ok(None),
            Ok(meta) if meta.is_file() => fs::read_to_string(path).map(Some),
            Ok(_) => Err(io::ErrorKind::InvalidData.into()),
            Err(e) => Err(e),
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::call_filing::{CallState, Filing, Rung};

    #[test]
    fn list_counts_only_complete_saved_sections() {
        let preview = |d: &str, a: &str| {
            format!("Title\n**Decisions:** {d}\n\n**Your actions:** {a}\n\n**Other commitments:**")
        };
        assert_eq!(
            brief_counts(&preview("One. Two.", "None recorded.")),
            Some((1, 0))
        );
        assert_eq!(
            brief_counts(&preview("\n- One\n- Two", "Sign.")),
            Some((2, 1))
        );
        assert_eq!(brief_counts(&preview("", "Sign.")), None);
        assert_eq!(brief_counts(&preview("Mixed\n- Two", "Sign.")), None);
        assert_eq!(
            brief_counts("Title\n**Decisions:** Yes.\n**Your actions:** No"),
            None
        );
    }

    struct Fixture(PathBuf);
    impl Fixture {
        fn new() -> Self {
            Self(std::env::temp_dir().join(uuid::Uuid::new_v4().to_string()))
        }
        fn add(&self, co: Option<&str>, id: &str, at: u64, first: Option<&str>) -> PathBuf {
            let dir = notes::meeting_zone(&self.0, co).join(id);
            fs::create_dir_all(&dir).unwrap();
            notes::write_facts(
                &dir,
                &MeetingFacts {
                    started_at: at,
                    ended_at: at + 5,
                    continues: first.map(String::from),
                    entity: co.map(String::from),
                    ..Default::default()
                },
            )
            .unwrap();
            dir
        }
        fn read(&self) -> History {
            let companies = ["a", "b"].map(|id| Company {
                id: id.into(),
                name: id.into(),
                domains: Default::default(),
            });
            History::read(&self.0, &companies).unwrap()
        }
    }
    impl Drop for Fixture {
        fn drop(&mut self) {
            fs::remove_dir_all(&self.0).unwrap();
        }
    }

    #[test]
    fn earlier_calls_use_only_the_matching_company_and_invitation() {
        use crate::call_filing::Person;
        let f = Fixture::new();
        f.add(Some("a"), "past", 10, None);
        let mut row = f.read().calls.remove(0);
        let mut next = Meeting {
            starts_at: 50,
            title: "Orchid pricing".into(),
            ..Default::default()
        };
        let matches = |row: &RecordedCall, next: &Meeting| {
            row.earlier_for(
                "a",
                "event",
                next,
                &BTreeSet::from(["me@example.org".into()]),
            )
        };
        row.title.clone_from(&next.title);
        assert!(!matches(&row, &next)); // display name alone
        row.facts.title = Some(next.title.clone());
        assert!(matches(&row, &next));
        assert!(!row.linked_to("a", "event", &next, &BTreeSet::new()));
        assert!(!row.earlier_for("b", "event", &next, &BTreeSet::new()));
        assert!(!row.earlier_for(
            "a",
            "event",
            &Meeting {
                starts_at: 15,
                ..next.clone()
            },
            &BTreeSet::new()
        ));
        for weak in [
            "",
            "Lee",
            "Catch-up",
            "Call",
            "Weekly sync",
            "1:1",
            "Team meeting",
            "Google Meet",
        ] {
            next.title = weak.into();
            row.facts.title = Some(weak.into());
            assert!(!matches(&row, &next), "{weak}");
        }
        row.facts.event_id = Some("event".into());
        assert!(matches(&row, &next));
        assert!(row.linked_to("a", "event", &next, &BTreeSet::new()));
        let me = Person::new("me@example.org", "Me");
        next.attendees = vec![me.clone(), Person::new("lee@new.example", "Lee")];
        next.series = Some("next".into());
        let mut past = Meeting {
            attendees: vec![me, Person::new("lee@old.example", "Lee")],
            series: Some("old".into()),
            ..next.clone()
        };
        let mut filing = Filing::held(None, Some(past.clone()));
        filing.home = Some(Home::Company("a".into()));
        row.facts.filing = Some(filing);
        assert!(!matches(&row, &next)); // names, self and old event id cannot override different guests
        next.series = past.series.take();
        assert!(matches(&row, &next));
        assert!(row.linked_to("a", "event", &next, &BTreeSet::new()));
        next.series = None;
        next.attendees[1] = Person::new("lee@old.example", "L");
        assert!(matches(&row, &next));
        for home in [None, Some(Home::Personal), Some(Home::Company("b".into()))] {
            row.facts.filing.as_mut().unwrap().home = home;
            assert!(!matches(&row, &next));
        }
    }

    #[test]
    fn source_rechecks_the_recording_and_its_home_on_each_open() {
        let f = Fixture::new();
        let first = f.add(Some("a"), "first", 1, None);
        let later = f.add(Some("a"), "later", 2, Some("first"));
        f.add(Some("a"), "other", 3, None);
        f.add(Some("b"), "separate", 4, None);
        let h = f.read();
        let row = h.calls.iter().find(|c| c.id == "first").unwrap();
        let source = |id| row.source_folder(&f.0, None, id);
        assert_eq!(source("first").unwrap(), first);
        assert_eq!(source("later").unwrap(), later);
        for id in ["other", "separate", "../first", "/other", ""] {
            assert!(source(id).is_err());
        }
        f.add(Some("a"), "later", 2, Some("other"));
        assert!(source("later").is_err());
        f.add(Some("a"), "later", 2, Some("first"));
        fs::rename(&first, first.with_file_name("moved")).unwrap();
        assert!(source("later").is_err());
    }

    #[test]
    fn stopped_audio_keeps_the_actual_gap_across_retry() {
        let f = Fixture::new();
        let first = f.add(Some("a"), "first", 100, None);
        let mut facts = notes::read_facts(&first).unwrap();
        facts.warnings.push(notes::ENDED_BY_ITSELF_WARNING.into());
        notes::write_facts(&first, &facts).unwrap();
        assert_eq!(f.read().calls[0].breaks, [(105, None)]);
        f.add(Some("a"), "next", 500, Some("first"));
        let h = f.read();
        assert_eq!(h.calls.len(), 1);
        assert!(h.calls[0].interrupted);
        assert_eq!(h.calls[0].breaks, [(105, Some(500))]);
    }

    #[test]
    fn one_row_for_rejoins_and_no_cross_company_joins_or_writes() {
        let f = Fixture::new();
        let first = f.add(Some("a"), "first", 1, None);
        fs::write(first.join(notes::TRANSCRIPT_FILE), "words").unwrap();
        fs::write(
            first.join(notes::BRIEF_FILE),
            "**Review · Friday**\nprivate",
        )
        .unwrap();
        f.add(Some("a"), "third", 21, Some("first"));
        f.add(Some("a"), "second", 10, Some("first"));
        f.add(Some("b"), "orphan", 30, Some("first"));
        f.add(None, "other", 40, None);
        let h = f.read();
        assert_eq!(h.unavailable, 1);
        assert_eq!(h.calls.len(), 2);
        assert_eq!(h.calls[0].company, None);
        let c = &h.calls[1];
        assert_eq!(c.recordings, ["first", "second", "third"]);
        assert_eq!((c.ended_at, c.missing_transcripts), (26, 2));
        assert_eq!(c.title, "Review");
        assert!(c.notes_ready);
        assert!(!crate::call_filing::folder(&f.0).exists());
        fs::write(first.join(notes::BRIEF_FILE), "corrected").unwrap();
        assert_eq!(c.brief(&f.0, None).unwrap().unwrap(), "corrected");
        fs::rename(first, notes::meeting_zone(&f.0, Some("b")).join("first")).unwrap();
        assert!(c.brief(&f.0, None).is_err());
        assert_eq!(f.read().calls.len(), 1);
    }

    #[test]
    fn choice_during_capture_keeps_the_recording_private_until_the_move() {
        let f = Fixture::new();
        let dir = f.add(Some("a"), "session", 5, None);
        let mut facts = notes::read_facts(&dir).unwrap();
        facts.entity = Some("b".into());
        facts.filing = Some(Filing {
            home: Some(Home::Company("b".into())),
            rung: Some(Rung::Chose),
            ..Default::default()
        });
        for end in [0, 10] {
            facts.ended_at = end;
            notes::write_facts(&dir, &facts).unwrap();
            let h = f.read();
            assert!(h.calls.is_empty());
            assert_eq!(h.unavailable, 0);
        }
        fs::write(dir.join(notes::BRIEF_FILE), "Filed").unwrap();
        assert_eq!(f.read().unavailable, 1);
        let target = notes::meeting_zone(&f.0, Some("b"));
        fs::create_dir_all(&target).unwrap();
        fs::rename(dir, target.join("session")).unwrap();
        let h = f.read();
        assert_eq!(h.unavailable, 0);
        assert_eq!(h.calls.len(), 1);
        assert_eq!(h.calls[0].company.as_deref(), Some("b"));
    }

    #[test]
    fn filing_must_match_real_folder_and_current_home() {
        let f = Fixture::new();
        let dir = f.add(Some("a"), "x", 5, None);
        let home = Home::Company("a".into());
        let mut facts = notes::read_facts(&dir).unwrap();
        facts.filing = Some(Filing {
            home: Some(home.clone()),
            ..Default::default()
        });
        notes::write_facts(&dir, &facts).unwrap();
        let mut filed = Call {
            id: "x".into(),
            title: "custom".into(),
            starts_at: 5,
            people: vec![],
            meeting: None,
            zone: dir.parent().unwrap().to_owned(),
            state: CallState::Filed {
                home,
                rung: Rung::OneCompany,
            },
            thread: None,
            turn: None,
            turns: vec![],
            failure_pending: false,
            link: None,
            question: None,
            learned: None,
            notes_ready: false,
            move_failed: None,
        };
        let c = f.read().calls.pop().unwrap();
        assert!(c.belongs_to(&filed, &f.0));
        assert_eq!(c.brief(&f.0, Some(&filed)).unwrap(), None);
        filed.zone = notes::meeting_zone(&f.0, Some("b"));
        assert!(c.brief(&f.0, Some(&filed)).is_err());
        filed.zone = dir.parent().unwrap().to_owned();
        filed.state = CallState::Held { two: None };
        assert!(c.brief(&f.0, Some(&filed)).is_err());
    }

    #[cfg(unix)]
    #[test]
    fn no_links_or_forged_rejoins_and_damaged_records_are_reported() {
        use std::os::unix::fs::symlink;
        let f = Fixture::new();
        let dir = f.add(Some("a"), "x", 1, None);
        let other = f.add(Some("b"), "x", 2, None);
        fs::write(other.join(notes::BRIEF_FILE), "different").unwrap();
        symlink(other.join(notes::BRIEF_FILE), dir.join(notes::BRIEF_FILE)).unwrap();
        symlink(&other, dir.with_file_name("link")).unwrap();
        f.add(Some("a"), "bad", 3, Some("../x"));
        let broken = f.add(Some("a"), "broken", 4, None);
        fs::write(broken.join(notes::MEETING_FILE), "{").unwrap();
        let h = f.read();
        assert_eq!(h.unavailable, 2);
        assert_eq!(h.calls.len(), 2);
        assert_eq!(h.calls[0].brief(&f.0, None).unwrap().unwrap(), "different");
        assert!(h.calls[1].brief(&f.0, None).is_err());
        assert!(!h.calls[1].notes_ready);
        assert!(History::read(
            &f.0,
            &[Company {
                id: "..".into(),
                name: String::new(),
                domains: Default::default()
            }]
        )
        .is_err());
    }
}
