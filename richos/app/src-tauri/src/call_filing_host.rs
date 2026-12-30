//! **Every call filed under the right company, automatically: the app's half** (richos-hq
//! `docs/prds/2026-12-10-call-to-company.md`; the CEO's chosen screens, design round 146).
//!
//! The ladder, its reasons and what it learns are richos-core's (`call_filing.rs`, pure and
//! tested). This module is where they meet the app:
//!
//! - **Before the call**, at every calendar sync ([`CallFiling::refresh`]): each upcoming meeting is
//!   decided, so the one-minute prompt already names the company; and every synced meeting that a
//!   certain fact decides teaches the fact sheets (design: "On day one it already knows most of
//!   the people").
//! - **When recording starts** the first session gets its stable entry in `calls.json`
//!   ([`CallFiling::start`]); after that only he changes it (the panel's list).
//! - **After the call** a filed call's notes are said in the meeting's own conversation in its
//!   company ([`CallFiling::meeting_thread`]; the CEO's decision 2: a recurring series keeps one).
//!   A held call stays in his own area: Rich reads the notes and files it, marked as a guess, when
//!   it was plainly about one company (decision 1); otherwise one question is asked
//!   ([`CallFiling::held_notes_ready`]).
//! - **A move** takes the whole call: its recordings and their ingest lines, its notes withdrawn
//!   from the conversation it left, said again where it goes, and what the move teaches
//!   ([`CallFiling::move_call`]). All or none: a step that fails puts back every step before it.
//!
//! Logs name the rung that decided, never a title, a name or an address (design, "Privacy").

use crate::AppState;
use richos_core::read_view::SpineView;
pub(super) mod linked;
use richos_core::brief_changes as bc;
use richos_core::call_filing::{self as cf, Call, CallState, Calls, Company, Decision, Filing, Home, Meeting, Rung};
use richos_core::call_history::{brief_title, History};
use richos_core::meeting_notes::{self, MeetingFacts};
use richos_core::questions::{self, OptionInput, QuestionInput};
use serde_json::{json, Value};
use std::collections::{BTreeMap, BTreeSet};
use std::path::{Path, PathBuf};
use std::sync::{Arc, Mutex};
use tauri::{AppHandle, Emitter, Manager};

/// What the main window and the panel listen to when a call's place changes.
pub const EVENT: &str = "call-filing";
/// One reading of what was said, bounded like one brief attempt.
const GUESS_DEADLINE: std::time::Duration = std::time::Duration::from_secs(3 * 60);
/// The key of the choice he made on a prompt that has no calendar event.
const UNSCHEDULED: &str = "";

#[derive(Clone, Debug, PartialEq, serde::Deserialize)]
pub struct RecordingChat {
    company: String,
    thread: Option<String>,
}

impl RecordingChat {
    pub fn filing(&self, view: &impl SpineView) -> (Filing, Option<String>) {
        let active = view.entity_registry().entities().iter()
            .filter(|e| e.status == richos_core::entity::EntityStatus::Active);
        let valid = active.clone().any(|e| e.id.as_str() == self.company)
            && self.thread.as_ref().is_none_or(|id| view.ledger().threads().iter().any(|t|
                !t.withdrawn && t.id == *id && t.entity_id().is_some_and(|e| e.as_str() == self.company)));
        // StartedHere without a home means the named chat disappeared. Keep that
        // reason in meeting.json so even after a restart we ask instead of guessing.
        let rung = if valid && active.count() == 1 { Rung::OneCompany } else { Rung::StartedHere };
        let home = valid.then(|| Home::Company(self.company.clone()));
        (Filing { home, rung: Some(rung), ..Default::default() }, self.thread.clone().filter(|_| valid))
    }

    pub fn retry(original: &Filing, thread: Option<String>, view: &impl SpineView) -> (Filing, Option<String>) {
        if let Some(Home::Company(company)) = &original.home {
            let chat = Self { company: company.clone(), thread };
            let (checked, here) = chat.filing(view);
            if checked.home.is_none() { return (checked, None); }
            return (original.clone(), here);
        }
        let mut filing = original.clone();
        if filing.home.is_none() && filing.two.is_none() {
            // No original destination. Ask, even if a chat is open by now.
            filing.rung = Some(Rung::StartedHere);
        }
        (filing, None)
    }
}

fn may_guess(filing: &Filing, failed: bool) -> bool {
    !failed && filing.two.is_none() && filing.rung != Some(Rung::StartedHere)
}

pub struct CallFiling {
    app: AppHandle,
    /// One writer of `calls.json` and `facts.json` at a time.
    write: Mutex<()>,
    history: Mutex<Option<Arc<History>>>,
    search: Mutex<BTreeMap<(Option<String>, String), SearchBrief>>,
    upcoming: Mutex<Upcoming>,
    /// Calls being moved now, and where to: the line says "Moving..." from the press on.
    moving: Mutex<BTreeMap<String, Home>>,
    retrying: Mutex<BTreeSet<String>>,
    pub(crate) rejoins: Mutex<BTreeMap<String, usize>>,
    /// The call whose question is being answered on RichBrief's panel now: its own card says
    /// where it went. An answer anywhere else takes the panel's card away.
    panel_answering: Mutex<Option<String>>,
}

type Relocated = (PathBuf, PathBuf, Home, Rung);

/// The first part, every rejoin and recovery all hold the same paths. Only calls.json
/// decides where the recordings go after the last joined brief is written.
pub(crate) struct Rejoin(Arc<CallFiling>, String);

impl Rejoin {
    pub(crate) fn hold(host: &Arc<CallFiling>, holds: &mut BTreeMap<String, usize>, id: String) -> Self {
        *holds.entry(id.clone()).or_default() += 1;
        Self(host.clone(), id)
    }

    fn last(holds: &mut BTreeMap<String, usize>, id: &str) -> bool {
        let Some(count) = holds.get_mut(id) else { return false };
        *count -= 1;
        if *count != 0 { return false; }
        holds.remove(id);
        true
    }
}

impl Drop for Rejoin {
    fn drop(&mut self) {
        let Self(host, id) = self;
        let mut holds = host.rejoins.lock().unwrap();
        if Self::last(&mut holds, id) { host.finish_folder(id); }
    }
}

pub(crate) struct Retrying<'a>(&'a CallFiling,String);
impl Drop for Retrying<'_> {
    fn drop(&mut self) {
        self.0.retrying.lock().unwrap().remove(&self.1);
    }
}

/// File a finished call on a thread of its own, holding an update until it is done.
fn file_in_background(job: Arc<()>, file: impl FnOnce() + Send + 'static) {
    std::thread::Builder::new().name("call-filing".into()).spawn(move || {
        let _job = job;
        file();
    }).ok();
}

impl CallFiling {
    // A failure can be retried before the first visit to Your calls.
    pub(crate) fn retry_history(&self) -> Result<(), String> {
        if self.history.lock().unwrap().is_none() {
            self.history_rows()?;
        }
        Ok(())
    }

    pub(crate) fn reserve_retry(&self, id:&str) -> Result<Retrying<'_>,String> {
        let mut current = self.retrying.lock().unwrap();
        if self.moving.lock().unwrap().contains_key(id) || !current.insert(id.to_owned()) {
            return Err(HISTORY_ERROR.into());
        }
        Ok(Retrying(self,id.to_owned()))
    }
}

#[derive(Default)]
struct Upcoming {
    meetings: BTreeMap<String, Meeting>,
    decided: BTreeMap<String, Decision>,
    /// His own choice on the prompt or the panel, by event id (`None`: decide after the call).
    chosen: BTreeMap<String, Option<Home>>,
    mine: BTreeSet<String>,
}

/// One invitation at a time, and no calendar text or addresses in the panel payload.
#[derive(PartialEq, Eq)]
struct Earlier {
    company: Option<String>,
    event: String,
    meeting: Option<Meeting>,
    mine: BTreeSet<String>,
    reason: Option<&'static str>,
}

impl Earlier {
    fn selection(&self, history: &History) -> Value {
        let mut ids = Vec::new();
        if let (None, Some(company), Some(meeting)) = (&self.reason, &self.company, &self.meeting) {
            for row in &history.calls {
                if row.earlier_for(company, &self.event, meeting, &self.mine) {
                    ids.push(&row.id);
                }
            }
        }
        let reason = self.reason.or_else(|| ids.is_empty().then_some("I couldn’t reliably match this invitation to an earlier call."));
        let title = self.meeting.as_ref().filter(|_| reason.is_none()).map(|m| &m.title);
        json!({"company":self.company,"ids":ids,"reason":reason,"title":title})
    }
}

impl Upcoming {
    fn earlier(&self, event: Option<&str>, companies: &[Company]) -> Earlier {
        let (filing, _) = self.planned(event);
        let company = if companies.len() == 1 {
            Some(companies[0].id.clone())
        } else {
            filing.home.as_ref().and_then(Home::company)
                .filter(|id| companies.iter().any(|c| c.id == *id)).map(str::to_owned)
        };
        let reason = if event.is_none() {
            Some("There’s no calendar invitation for this call.")
        } else if filing.meeting.is_none() {
            Some("The invitation is no longer available.")
        } else if company.is_none() {
            Some("This call isn’t linked to one company.")
        } else {
            None
        };
        Earlier { company, event: event.unwrap_or_default().into(), meeting: filing.meeting, mine: self.mine.clone(), reason }
    }

    // The list shows scheduled calls beside recordings. Keep the two sources
    // separate so a scheduled row has no recording key, notes or coverage.
    fn agenda_rows(&self, events: &[richos_core::meeting_calendar::CalendarMeeting], companies: &[Company],
        recorded: &BTreeSet<&str>, live: Option<&MeetingFacts>) -> Vec<Value> {
        let mut agenda = Vec::new();
        for event in events {
            if recorded.contains(event.event_id.as_str()) || live.and_then(|c| c.event_id.as_deref()) == Some(event.event_id.as_str()) {
                continue;
            }
            let (filing, _) = self.planned(Some(&event.event_id));
            let meeting = filing.meeting.as_ref().filter(|m| m.starts_at == event.starts_at);
            let company = if companies.len() == 1 { companies.first() }
                else { meeting.and_then(|_| filing.home.as_ref()?.company()).and_then(|id| companies.iter().find(|c| c.id == id)) };
            let people = meeting.map(|m| m.others(&self.mine)).unwrap_or_default();
            let invited = people.iter().map(cf::Person::said).collect::<Vec<_>>().join(", ");
            agenda.push(json!({"title":event.title, "startsAt":event.starts_at, "onCalendar":true,
                "invited":invited, "companyId":company.map(|c| &c.id), "companyName":company.map(|c| &c.name)}));
        }
        agenda
    }

    /// Where an upcoming call would go now: his choice on its prompt, else the ladder's answer.
    fn planned(&self, event_id: Option<&str>) -> (Filing, bool) {
        let key = event_id.unwrap_or(UNSCHEDULED);
        let meeting = event_id.and_then(|e| self.meetings.get(e)).cloned();
        if let Some(choice) = self.chosen.get(key) {
            let filing = match choice {
                Some(home) => Filing { home: Some(home.clone()), rung: Some(Rung::Chose), two: None, meeting },
                None => Filing::held(None, meeting),
            };
            return (filing, true);
        }
        match event_id.and_then(|e| self.decided.get(e)) {
            Some(d) => (Filing::of(d.clone(), meeting), false),
            None => (Filing::held(None, meeting), false),
        }
    }

    /// **A choice belongs to its prompt** (review rv-20261211T024857Z-9101bd54-ce8e #1). Take Notes
    /// keeps it for the recording starting now; any other end of the prompt (Not this one, the
    /// call ending, the meeting withdrawn) forgets it, so it never files another call.
    fn prompt_closed(&mut self, event_id: Option<&str>, notes_taken: bool) {
        if !notes_taken {
            self.chosen.remove(event_id.unwrap_or(UNSCHEDULED));
        }
    }
}

/// The one instance of this launch: the question host answers a held call's question with it,
/// and holds no app handle of its own.
static INSTANCE: std::sync::OnceLock<Arc<CallFiling>> = std::sync::OnceLock::new();

pub fn start(app: &AppHandle) {
    let filing = Arc::new(CallFiling {
        app: app.clone(),
        write: Mutex::new(()),
        history: Mutex::new(None),
        search: Mutex::new(BTreeMap::new()),
        upcoming: Mutex::new(Upcoming::default()),
        moving: Mutex::new(BTreeMap::new()),
        retrying: Mutex::new(BTreeSet::new()),
        rejoins: Mutex::default(),
        panel_answering: Mutex::new(None),
    });
    if INSTANCE.set(filing.clone()).is_ok() {
        app.manage(filing.clone());
        filing.serve_rich();
    }
}

pub fn get(app: &AppHandle) -> Option<Arc<CallFiling>> {
    app.try_state::<Arc<CallFiling>>().map(|s| s.inner().clone())
}

pub fn instance() -> Option<Arc<CallFiling>> {
    INSTANCE.get().cloned()
}

impl CallFiling {
    fn corpus(&self) -> PathBuf {
        let state = self.app.state::<AppState>();
        let install = state.loro_install.lock().unwrap();
        crate::meetings_corpus_root(install.as_ref())
    }

    /// His companies, each with the domains its notes name (its website from onboarding).
    pub fn companies(&self) -> Vec<Company> {
        let mine = self.upcoming.lock().unwrap().mine.clone();
        let state = self.app.state::<AppState>();
        let view = state.reader.snapshot();
        let central = richos_core::company::install_central_root();
        view.entity_registry().entities().iter()
            .filter(|e| e.status == richos_core::entity::EntityStatus::Active)
            .map(|e| {
                let notes = central.as_ref()
                    .and_then(|c| std::fs::read_to_string(richos_core::company::company_file(c, &e.id)).ok())
                    .unwrap_or_default();
                Company { id: e.id.to_string(), name: e.display_name.clone(), domains: cf::company_domains(&notes, &e.display_name, &mine) }
            })
            .collect()
    }

    fn about(&self, company: &Company) -> String {
        let notes = richos_core::company::install_central_root()
            .zip(richos_core::entity::EntityId::parse(&company.id).ok())
            .and_then(|(c, id)| std::fs::read_to_string(richos_core::company::company_file(&c, &id)).ok())
            .unwrap_or_default();
        cf::one_line(&notes)
    }

    fn name(&self, home: &Home) -> String {
        match home {
            Home::Company(id) => self.companies().into_iter().find(|c| &c.id == id).map_or_else(|| id.clone(), |c| c.name),
            Home::Personal => "RichBrief".into(),
        }
    }

    // ---- before the call ----------------------------------------------------------------------

    /// After a calendar sync: decide every upcoming meeting, and learn from every synced meeting a
    /// certain fact decides.
    pub fn refresh(&self, zone: &Path) -> bool {
        let (meetings, mine) = richos_core::meeting_calendar::invitation_facts(zone);
        // His own addresses first: a company's notes naming one of them makes its domain the company's.
        let addresses_changed = {
            let mut up = self.upcoming.lock().unwrap();
            let changed = up.mine != mine;
            up.mine = mine.clone();
            changed
        };
        let companies = self.companies();
        let corpus = self.corpus();
        let decided = {
            let _one = self.write.lock().unwrap();
            let mut learned = cf::read_learned(&corpus);
            let before = learned.clone();
            let decided = cf::decide_calendar(&meetings, &companies, &mine, &mut learned);
            if learned != before {
                logged("saving what call filing learned", cf::write_learned(&corpus, &learned));
            }
            decided
        };
        // One line per sync: how many synced meetings each rung decided. Never a title, a name or
        // an address (design, "Privacy").
        let mut by_rung: BTreeMap<&str, usize> = BTreeMap::new();
        for d in decided.values() {
            let word = match d { Decision::Filed { rung, .. } => rung.log(), Decision::Two { .. } => "two_companies", Decision::Held => "held" };
            *by_rung.entry(word).or_default() += 1;
        }
        if !by_rung.is_empty() {
            eprintln!("[richos] call filing: synced meetings decided {}", serde_json::to_string(&by_rung).unwrap_or_default());
        }
        let mut upcoming = self.upcoming.lock().unwrap();
        let changed = addresses_changed || upcoming.meetings != meetings || upcoming.decided != decided;
        upcoming.meetings = meetings;
        upcoming.decided = decided;
        changed
    }

    pub(crate) fn external(&self, event: &str, start:u64, companies:&[Company]) -> bool {
        let up = self.upcoming.lock().unwrap();
        let Some(invite) = up.meetings.get(event).filter(|i| i.starts_at == start) else { return false; };
        let own = |domain:&str| companies.iter().flat_map(|c| &c.domains)
            .any(|d| d == domain || domain.ends_with(&format!(".{d}")))
            || up.mine.iter().filter_map(|e| cf::domain_of(e)).any(|d| d == domain && cf::company_domain(&d));
        invite.others(&up.mine).iter().filter_map(|p| cf::domain_of(&p.email)).any(|d| !own(&d))
    }

    fn multi(&self) -> bool {
        self.companies().len() > 1
    }

    /// Where an upcoming call would go now: his choice, else the ladder's answer.
    fn planned(&self, event_id: Option<&str>) -> (Filing, bool) {
        self.upcoming.lock().unwrap().planned(event_id)
    }

    /// The prompt for `event_id` went away; `notes_taken`: by Take Notes, recording it now.
    pub fn prompt_closed(&self, event_id: Option<&str>, notes_taken: bool) {
        self.upcoming.lock().unwrap().prompt_closed(event_id, notes_taken);
    }

    /// The prompt's company line (round 146, "Before the call"), or nothing with one company.
    pub fn prompt_line(&self, event_id: Option<&str>) -> Option<Value> {
        if !self.multi() {
            return None;
        }
        let (filing, _) = self.planned(event_id);
        Some(self.line_for(&filing, true))
    }

    /// What the prompt or the recording panel says about where the call goes, and the list.
    fn line_for(&self, filing: &Filing, before: bool) -> Value {
        let companies = self.companies();
        let name = |id: &str| companies.iter().find(|c| c.id == id).map_or_else(|| id.to_string(), |c| c.name.clone());
        let (current, key, button) = match (&filing.home, &filing.two) {
            (Some(Home::Company(id)), _) => (id.clone(), "Notes go to".to_string(), name(id)),
            (Some(Home::Personal), _) => ("none".into(), "Notes stay in RichBrief.".into(), cf::NOT_A_COMPANY.into()),
            (None, Some((a, b))) => ("held".into(), format!("{} or {}. Rich asks after the call.", name(a), name(b)), "Choose now".into()),
            (None, None) => ("held".into(), "Rich files it after the call.".into(), "Choose now".into()),
        };
        let during = if before { key } else if filing.home.is_none() { String::new() } else { "Recording for".into() };
        json!({
            "key": during,
            "current": current,
            "button": if !before && filing.home.is_none() { "No company yet".to_string() } else { button },
            "held": filing.home.is_none(),
            "companies": companies.iter().map(|c| json!({"id": c.id, "name": c.name})).collect::<Vec<_>>(),
        })
    }

    /// His choice on a prompt (before recording): `choice` is a company id, "none" or "held".
    pub fn choose_before(&self, event_id: Option<&str>, choice: &str) -> Result<(), String> {
        let home = self.home_of(choice)?;
        self.upcoming.lock().unwrap().chosen.insert(event_id.unwrap_or(UNSCHEDULED).to_string(), home);
        Ok(())
    }

    fn home_of(&self, choice: &str) -> Result<Option<Home>, String> {
        match choice {
            "held" => Ok(None),
            "none" => Ok(Some(Home::Personal)),
            id if self.companies().iter().any(|c| c.id == id) => Ok(Some(Home::Company(id.to_string()))),
            _ => Err("That company is not in RichOS.".into()),
        }
    }

    // ---- recording starts -----------------------------------------------------------------------

    /// Freeze where this recording goes. A manual start inside a company's conversation is his
    /// choice of that company and conversation; one company is that company, always.
    pub fn start(&self, event_id: Option<&str>, manual: bool, active: (Option<String>, Option<String>)) -> (Filing, Option<String>) {
        let companies = self.companies();
        let (entity, thread) = active;
        if companies.len() == 1 {
            let only = companies[0].id.clone();
            let here = (entity.as_deref() == Some(only.as_str())).then_some(thread).flatten();
            let meeting = event_id.and_then(|e| self.upcoming.lock().unwrap().meetings.get(e).cloned());
            return (Filing { home: Some(Home::Company(only)), rung: Some(Rung::OneCompany), two: None, meeting }, here);
        }
        if manual {
            if let (Some(e), Some(t)) = (entity, thread) {
                return (Filing { home: Some(Home::Company(e)), rung: Some(Rung::StartedHere), two: None, meeting: None }, Some(t));
            }
        }
        let (filing, _) = self.planned(event_id);
        self.upcoming.lock().unwrap().chosen.remove(event_id.unwrap_or(UNSCHEDULED));
        eprintln!("[richos] call filing: recording starts {}", filing.rung.as_ref().map_or("held", Rung::log));
        (filing, None)
    }

    /// The recording panel's company line, or nothing with one company.
    pub fn recording_line(&self, filing: &Filing) -> Option<Value> {
        (self.multi() && filing.rung != Some(Rung::OneCompany)).then(|| self.line_for(filing, false))
    }

    /// His choice on the recording panel: the new frozen choice and the line it says.
    pub fn choose_during(&self, filing: &Filing, choice: &str) -> Result<(Filing, String), String> {
        let home = self.home_of(choice)?;
        let note = match &home {
            Some(h @ Home::Company(_)) => format!("Notes will go to {}. You chose it.", self.name(h)),
            Some(Home::Personal) => "Not a company call. The notes stay in RichBrief.".to_string(),
            None => "Rich files it after the call.".to_string(),
        };
        let next = Filing { rung: home.as_ref().map(|_| Rung::Chose), two: if home.is_none() { filing.two.clone() } else { None }, home, meeting: filing.meeting.clone() };
        Ok((next, note))
    }

    // ---- the conversation for an explicit question ----

    /// The meeting's own conversation in `company`: the series' conversation when it has one,
    /// else a new one named after the meeting (the CEO's decision 2).
    pub fn meeting_thread(&self, company: &str, title: &str, series: Option<&str>) -> Result<String, String> {
        let corpus = self.corpus();
        let state = self.app.state::<AppState>();
        let entity = richos_core::entity::EntityId::parse(company).map_err(|e| e.to_string())?;
        let key = series.map(|s| Calls::series_key(company, s));
        if let Some(key) = &key {
            let known = cf::read_calls(&corpus).series_threads.get(key).cloned();
            if let Some(thread) = known {
                let view = state.reader.snapshot();
                let alive = view.ledger().threads().iter().any(|t| t.id == thread && !t.withdrawn && t.entity_id() == Some(&entity));
                if alive {
                    return Ok(thread);
                }
            }
        }
        let thread = {
            let mut spine = state.spine.lock().map_err(|_| "the conversation is unavailable".to_string())?;
            spine.create_thread(if title.trim().is_empty() { "Meeting notes" } else { title.trim() }, &entity).map_err(|e| e.to_string())?
        };
        drop(self.app.emit("rich://chat-list-changed", ()));
        crate::tell_the_phone_the_threads(&self.app);
        if let Some(key) = key {
            let _one = self.write.lock().unwrap();
            let mut calls = cf::read_calls(&corpus);
            calls.series_threads.insert(key, thread.clone());
            logged("remembering the meeting's conversation", cf::write_calls(&corpus, &calls));
        }
        Ok(thread)
    }

    // ---- after the call -------------------------------------------------------------------------

    /// Keep explicit conversations and legacy links. Routine notes live on the call.
    pub fn filed(&self, first: &Path, facts: &MeetingFacts, failed: bool) {
        let Some(filing) = facts.filing.clone() else { return };
        let Some(home) = filing.home.clone() else { return };
        let rung = filing.rung.clone().unwrap_or(Rung::Chose);
        if !self.record(first, facts, failed) {
            self.changed(&call_id(first));
            return;
        }
        if cf::teaches(&rung) {
            self.teach(&filing, &home, None);
        }
        eprintln!("[richos] call filing: notes filed ({})", rung.log());
        self.changed(&call_id(first));
    }

    /// A held call, or one he said is not a company call: its notes are ready (or could not be
    /// made). It stays in his own area. A held call is then read and filed, or asked about.
    /// `job` is the caller's hold on an update: filing keeps it until its last write.
    pub fn held_notes_ready(self: &Arc<Self>, first: &Path, facts: &MeetingFacts, failed: bool, job: Arc<()>) {
        let filing = facts.filing.clone().unwrap_or_default();
        let personal = filing.home == Some(Home::Personal);
        if !self.record(first, facts, failed) {
            self.changed(&call_id(first));
            return;
        }
        if personal {
            if filing.rung.as_ref().is_some_and(cf::teaches) {
                self.teach(&filing, &Home::Personal, None);
            }
            self.changed(&call_id(first));
            return;
        }
        self.changed(&call_id(first));
        let me = self.clone();
        let id = call_id(first);
        let brief = first.join(meeting_notes::BRIEF_FILE);
        file_in_background(job, move || {
            let guess = if may_guess(&filing, failed) { me.read_what_was_said(&brief) } else { None };
            match guess {
                Some((company, clause)) => {
                    if let Err(why) = me.move_call(&id, Home::Company(company), Rung::Said { clause }) {
                        eprintln!("[richos] call filing: filing from what was said failed: {why}");
                        me.ask(&id);
                    }
                }
                None => me.ask(&id),
            }
        });
    }

    /// Rich reads the notes, given each company's name and one-line description and nothing
    /// else (design, "Privacy"), and names one only if the call was plainly about it.
    fn read_what_was_said(&self, brief: &Path) -> Option<(String, String)> {
        let notes = std::fs::read_to_string(brief).ok()?;
        let companies = self.companies();
        let state = self.app.state::<AppState>();
        let engine = state.engine_dir.lock().unwrap().clone();
        let instructions = std::fs::read_to_string(engine.join("app/call-filing.md")).ok()?;
        let listed: Vec<(Company, String)> = companies.iter().map(|c| (c.clone(), self.about(c))).collect();
        let prompt = cf::guess_prompt(&instructions, &listed, &notes);
        let (bin, folder) = crate::bug_report::claude_for(&state);
        let input = richos_core::bug_report::writer_input(&prompt, None);
        let dir = brief.parent()?;
        match crate::bug_report::ask_rich_within(&self.app, &bin, folder.as_deref(), dir, &input, GUESS_DEADLINE) {
            Ok(answer) => cf::read_guess(&answer, &companies),
            Err(why) => {
                eprintln!("[richos] call filing: reading what was said did not finish: {why}");
                None
            }
        }
    }

    /// Ask the one question (round 146, "The question"): kept in the question store so it reaches
    /// the phone and Oldest open question, and shown on RichBrief's panel when nothing else is.
    fn ask(&self, id: &str) {
        let _holds = self.rejoins.lock().unwrap();
        let corpus = self.corpus();
        let Some(call) = cf::read_calls(&corpus).get(id).cloned() else { return };
        if !call.held() || call.question.is_some() {
            return;
        }
        let companies = self.companies();
        let (text, options, recommended) = cf::question(&call, &companies, &clock_line(call.starts_at));
        let input = QuestionInput {
            text,
            options: options.iter().map(|(label, description)| OptionInput { label: label.clone(), description: description.clone() }).collect(),
            multiple: false,
            free_answer: false,
            recommended,
        };
        let store = crate::question_host::store(&self.app.state::<AppState>());
        match store.ask_app(id, input) {
            Ok(q) => {
                self.record_call(id, |c| c.question = Some(q.id.clone()));
                eprintln!("[richos] call filing: the company question is asked");
                self.changed(id);
                #[cfg(target_os = "macos")]
                crate::meetings::show_question(&self.app, self.panel_question(id));
            }
            Err(why) => eprintln!("[richos] call filing: the company question could not be asked: {why}"),
        }
    }

    /// What RichBrief's panel shows for the question.
    fn panel_question(&self, id: &str) -> Option<Value> {
        let call = cf::read_calls(&self.corpus()).get(id).cloned()?;
        let companies = self.companies();
        let (two, options): (bool, Vec<Value>) = match &call.state {
            CallState::Held { two: Some((a, b)) } => (true, [a, b].iter().enumerate().filter_map(|(i, id)| companies.iter().find(|c| &c.id == *id)
                .map(|c| json!({"id": c.id, "label": c.name, "rec": i == 0}))).collect()),
            _ => (false, companies.iter().map(|c| json!({"id": c.id, "label": c.name, "rec": false})).collect()),
        };
        let mut options = options;
        options.push(json!({"id": "none", "label": cf::NOT_A_COMPANY, "rec": false}));
        let at = clock_line(call.starts_at);
        let who = call.who();
        let sub = if two {
            format!("{}, {at}. The other company gets a link, not a copy.", call.title)
        } else if who.is_empty() {
            format!("{}, {at}. Your notes are ready.", call.title)
        } else {
            format!("{} with {who}, {at}. Your notes are ready.", call.title)
        };
        Some(json!({
            "call": id,
            "title": if two { "Which company keeps this call?" } else { "Which company was this call for?" },
            "sub": sub,
            "options": options,
        }))
    }

    /// His answer, from the panel, the call's page or his phone (the question store has it).
    pub fn answered(&self, id: &str, label: &str, phone: bool) -> Result<(), String> {
        let companies = self.companies();
        let to = if label == cf::NOT_A_COMPANY {
            Home::Personal
        } else {
            Home::Company(companies.iter().find(|c| c.name == label).ok_or("That company is not in RichOS.")?.id.clone())
        };
        self.move_call(id, to, Rung::Answered { phone })
    }

    /// That's right, on a guess: it becomes his own answer, and teaches.
    pub fn confirm(&self, id: &str) -> Result<(), String> {
        let _holds = self.rejoins.lock().unwrap();
        let corpus = self.corpus();
        let call = cf::read_calls(&corpus).get(id).cloned().ok_or("That call is not in RichBrief.")?;
        let CallState::Filed { home, rung } = &call.state else { return Err("That call is not filed yet.".into()) };
        if !rung.guess() {
            return Ok(());
        }
        self.confirm_company(&call, home)
    }

    // The picker and “That's right” both confirm in place. Moving would
    // withdraw the conversation opened by Ask Rich after the guess.
    fn confirm_company(&self, call: &Call, home: &Home) -> Result<(), String> {
        let line = self.teach_call(call, home, None);
        let corpus = self.corpus();
        {
            let _one = self.write.lock().unwrap();
            Self::save_confirmation(&corpus, &call.id, home, line)?;
        }
        eprintln!("[richos] call filing: a guess confirmed (confirmed)");
        self.changed(&call.id);
        Ok(())
    }

    fn save_confirmation(corpus: &Path, id: &str, home: &Home, line: String) -> Result<(), String> {
        let mut calls = cf::checked_calls(corpus).map_err(|e| e.to_string())?;
        let call = calls.get_mut(id).filter(|c| c.home() == Some(home)).ok_or("That call has changed.")?;
        call.state = CallState::Filed { home: home.clone(), rung: Rung::Confirmed };
        call.learned = Some(line);
        cf::write_calls(corpus, &calls).map_err(|e| e.to_string())
    }

    // ---- moving the whole call ------------------------------------------------------------------

    fn call_to_move(
        corpus: &Path, id: &str, to: &Home, rung: &Rung, moving: &BTreeMap<String, Home>,
    ) -> Result<Option<Call>, String> {
        let call = cf::read_calls(corpus).get(id).cloned().ok_or("That call is not in RichBrief.")?;
        // A guess can only claim a held call. His move may still be copying the recordings.
        if rung.guess() && (!call.held() || moving.contains_key(id)) {
            return Ok(None);
        }
        let accepting_guess = matches!(rung, Rung::Chose)
            && matches!(&call.state, CallState::Filed { rung, .. } if rung.guess());
        if call.home() == Some(to) && !matches!(rung, Rung::Answered { .. }) && !accepting_guess {
            return Ok(None);
        }
        Ok(Some(call))
    }

    /// Commit the filing while the recorder still owns the old paths. Once
    /// released, a different zone on the record is enough to resume the move.
    pub fn move_call(&self, id: &str, to: Home, rung: Rung) -> Result<(), String> {
        let holds = self.rejoins.lock().unwrap();
        let corpus = self.corpus();
        let (call, confirm) = {
            let retrying = self.retrying.lock().unwrap();
            let mut moving = self.moving.lock().unwrap();
            let _one = self.write.lock().unwrap();
            let Some(call) = Self::call_to_move(&corpus, id, &to, &rung, &moving)? else { return Ok(()) };
            if retrying.contains(id) {return Err("The call is still being processed. Try again when its notes are ready.".into());}
            let confirm = matches!(rung, Rung::Chose) && call.home() == Some(&to);
            if !confirm { moving.insert(id.to_string(), to.clone()); }
            (call, confirm)
        };
        if confirm { return self.confirm_company(&call, &to); }
        let from = call.home().cloned();
        self.changed(id);
        let result = self.move_now(&call, &to, &rung, holds.contains_key(id));
        self.moving.lock().unwrap().remove(id);
        match &result {
            Ok(()) => {
                if rung.guess() { eprintln!("[richos] call filing: filed from what was said (said)"); }
                if !holds.contains_key(id) {
                    eprintln!("[richos] call filing: the whole call moved ({})", rung.log());
                }
            }
            Err(why) => {
                eprintln!("[richos] call filing: the move did not finish, the call is where it was: {why}");
                let was = from.as_ref().map(|h| self.name(h)).unwrap_or_else(|| "RichBrief".into());
                self.record_call(id, |c| c.move_failed = Some(was.clone()));
            }
        }
        self.changed(id);
        result
    }

    // The caller holds rejoins, including the interval between selecting a
    // continuation and launching the recorder. Never resume a guessed choice.
    fn finish_folder(&self, id: &str) {
        let corpus = self.corpus();
        let result = {
            let _one = self.write.lock().unwrap();
            Self::reconcile(&corpus, id)
        };
        match result {
            Ok(Some((first, next, home, rung))) => {
                let calls = cf::read_calls(&corpus);
                let saved = calls.get(id);
                #[cfg(target_os = "macos")]
                crate::meetings::call_moved(&self.app, &first, &next, home.company(), saved.and_then(|c| c.thread.as_deref()), &rung);
                eprintln!("[richos] call filing: the whole call moved ({})", rung.log());
                self.changed(id);
                #[cfg(target_os = "macos")]
                if saved.is_some_and(|c| c.notes_ready) {
                    crate::meetings::check_moved_call(&self.app, &next);
                }
            }
            other => logged("moving saved call recordings", other),
        }
    }

    pub(crate) fn resume_folders(&self) {
        let corpus = self.corpus();
        for call in cf::read_calls(&corpus).calls {
            if !notes_finished(&call) && call.home().is_some_and(|h| call.zone == meeting_notes::meeting_zone(&corpus, h.company()))
                && call_id(&call.zone.join(&call.id)) == call.id {
                let state = meeting_notes::read_state(&call.zone.join(&call.id));
                if state.finished() {
                    self.record_call(&call.id, |c| { Self::finish_notes(c, state.failure_said); });
                }
            }
            if call.home().is_some_and(|h| call.zone != meeting_notes::meeting_zone(&corpus, h.company())) {
                let holds = self.rejoins.lock().unwrap();
                if !holds.contains_key(&call.id) { self.finish_folder(&call.id); }
            }
        }
    }

    fn reconcile(corpus: &Path, id: &str) -> Result<Option<Relocated>, String> {
        let mut calls = cf::read_calls(corpus);
        let Some(call) = calls.get_mut(id) else { return Ok(None) };
        let CallState::Filed { home, rung } = call.state.clone() else { return Ok(None) };
        let target = meeting_notes::meeting_zone(corpus, home.company());
        if call.zone == target { return Ok(None); }
        let first = call.zone.join(id);
        if !first.starts_with(corpus) || first.components().any(|c| c == std::path::Component::ParentDir)
            || Path::new(id).file_name().and_then(|n| n.to_str()) != Some(id)
            || home.company().is_some_and(|co| richos_core::EntityId::parse(co).is_err())
            || [&first, &target].iter().any(|p| p.ancestors().take_while(|a| *a != corpus).any(Path::is_symlink))
        {
            return Err(HISTORY_ERROR.into());
        }
        let sessions = meeting_notes::segments(&first);
        let original = sessions.iter().map(|dir| meeting_notes::read_facts(dir).ok_or(HISTORY_ERROR))
            .collect::<Result<Vec<_>, _>>()?;
        let facts = &original[0];
        if !notes_finished(call) {
            let state = meeting_notes::read_state(&first);
            if state.finished() { Self::finish_notes(call, state.failure_said); }
        }
        if facts.started_at != call.starts_at || facts.continues.is_some()
            || facts.entity.as_deref().is_some_and(|co| richos_core::EntityId::parse(co).is_err())
            || call.zone != meeting_notes::meeting_zone(corpus, facts.entity.as_deref())
            || original.iter().any(|f| f.entity != facts.entity)
        {
            return Err(HISTORY_ERROR.into());
        }
        let moved = cf::move_recordings(&sessions, &target)?;
        let old = std::mem::replace(&mut call.zone, target.clone());
        let thread = call.thread.clone();
        let save = || -> std::io::Result<()> {
            for (dir, facts) in moved.iter().zip(&original) {
                Self::write_home(dir, facts.clone(), &home, &rung, thread.clone())?;
            }
            cf::write_calls(corpus, &calls)
        };
        if let Err(e) = save() {
            cf::put_back(&moved, &old)?;
            for (dir, facts) in sessions.iter().zip(&original) {
                logged("restoring recording facts", meeting_notes::write_facts(dir, facts));
            }
            return Err(e.to_string());
        }
        Ok(Some((first, target.join(id), home, rung)))
    }

    fn write_home(dir: &Path, mut facts: MeetingFacts, to: &Home, rung: &Rung, thread: Option<String>) -> std::io::Result<()> {
        facts.entity = to.company().map(str::to_string);
        facts.thread = thread;
        let filing = facts.filing.get_or_insert_with(Filing::default);
        filing.home = Some(to.clone());
        filing.rung = Some(rung.clone());
        meeting_notes::write_facts(dir, &facts)
    }

    fn place(corpus: &Path, call: &Call, to: &Home, recording: bool) -> Result<(PathBuf, Vec<PathBuf>), String> {
        if recording {
            // The recorder may still be writing even the first meeting.json.
            return Ok((call.zone.clone(), Vec::new()));
        }
        let first = call.zone.join(&call.id);
        let sessions = meeting_notes::segments(&first);
        let new_zone = meeting_notes::meeting_zone(corpus, to.company());
        let moved = if new_zone == call.zone { sessions.clone() } else { cf::move_recordings(&sessions, &new_zone)? };
        Ok((new_zone, moved))
    }

    fn save_place(corpus: &Path, id: &str, new_zone: PathBuf, to: &Home, rung: &Rung,
                  learned: Option<String>, link: Option<String>) -> Result<(), String> {
        let mut calls = cf::read_calls(corpus);
        let c = calls.get_mut(id).ok_or("That call is not in RichBrief.")?;
        c.zone = new_zone;
        c.state = CallState::Filed { home: to.clone(), rung: rung.clone() };
        c.thread = None;
        c.turn = None;
        c.turns = Vec::new();
        c.learned = learned;
        c.link = link;
        c.question = None;
        c.move_failed = None;
        cf::write_calls(corpus, &calls).map_err(|e| e.to_string())
    }

    fn move_now(&self, call: &Call, to: &Home, rung: &Rung, recording: bool) -> Result<(), String> {
        let corpus = self.corpus();
        let first = call.zone.join(&call.id);
        let (new_zone, moved) = Self::place(&corpus, call, to, recording)?;
        let undo = |why: String| -> String {
            if new_zone != call.zone {
                if let Err(e) = cf::put_back(&moved, &call.zone) {
                    return format!("{why}; putting the recordings back failed too: {e}");
                }
            }
            why
        };
        let new_first = new_zone.join(&call.id);
        // A move updates the same record. Never start a chat at the destination.
        // Then it leaves where it was: every turn the call was said in.
        if let (Some(old), false) = (&call.thread, call.turns.is_empty()) {
            let state = self.app.state::<AppState>();
            let withdrawn = {
                let mut spine = state.spine.lock().map_err(|_| "the conversation is unavailable".to_string())?;
                spine.withdraw_messages(old, &call.turns, true).or_else(|_| spine.withdraw_messages(old, &call.turns, false))
            };
            if let Err(e) = withdrawn {
                return Err(undo(e.to_string()));
            }
            drop(self.app.emit("rich://chat-list-changed", ()));
            crate::tell_the_phone_the_threads(&self.app);
        }
        // Every recording knows where it is now (a relaunch finishes it there).
        for session in &moved {
            if let Some(facts) = meeting_notes::read_facts(session) {
                logged("updating a moved recording", Self::write_home(session, facts, to, rung, None));
            }
        }
        // What it teaches, and the line it says.
        let from = call.home().cloned();
        let mut learned = None;
        if cf::teaches(rung) {
            let line = self.teach_call(call, to, from.as_ref());
            let left = from.as_ref().filter(|_| !recording).and_then(Home::company).map(|_| format!("Nothing from this call is left in {}. ", self.name(from.as_ref().unwrap())));
            learned = Some(match rung { Rung::Moved { .. } => format!("{}{line}", left.unwrap_or_default()), _ => line });
        }
        let link = match (&call.state, to) {
            (CallState::Held { two: Some((a, b)) }, Home::Company(home)) => [a, b].into_iter().find(|c| *c != home).cloned(),
            // Move it here, from the other company's link: the company it left keeps the link now.
            _ if call.link.is_some() && call.link.as_deref() == to.company() => call.home().and_then(Home::company).map(str::to_string),
            _ => call.link.clone().filter(|l| Some(l.as_str()) != to.company()),
        };
        let question = call.question.clone();
        {
            let _one = self.write.lock().unwrap();
            Self::save_place(&corpus, &call.id, new_zone.clone(), to, rung, learned, link).map_err(undo)?;
        }
        // A rejoin of this meeting later in the launch continues it where it is now.
        #[cfg(target_os = "macos")]
        if recording {
            crate::meetings::show_recorded_choice(&self.app, &call.id, self, to, rung);
        } else {
            crate::meetings::call_moved(&self.app, &first, &new_first, to.company(), None, rung);
        }
        if question.is_some() {
            let store = crate::question_host::store(&self.app.state::<AppState>());
            logged("closing the company question", store.app_settled(&call.id, "The call was filed"));
            let on_panel = self.panel_answering.lock().unwrap().as_deref() == Some(call.id.as_str());
            if !on_panel {
                #[cfg(target_os = "macos")]
                crate::meetings::question_settled(&self.app, &call.id);
            }
        }
        Ok(())
    }

    /// Teach from a call his own act settled, and say the "From now on," line.
    fn teach_call(&self, call: &Call, home: &Home, from: Option<&Home>) -> String {
        let mine = self.upcoming.lock().unwrap().mine.clone();
        let meeting = call.meeting.clone().unwrap_or_else(|| Meeting { title: call.title.clone(), attendees: call.people.clone(), starts_at: call.starts_at, ..Default::default() });
        {
            let corpus = self.corpus();
            let _one = self.write.lock().unwrap();
            let mut learned = cf::read_learned(&corpus);
            cf::teach(&mut learned, &meeting, &mine, home, from);
            logged("saving what call filing learned", cf::write_learned(&corpus, &learned));
        }
        cf::from_now_on(&meeting, &mine, home, &self.companies())
    }

    fn teach(&self, filing: &Filing, home: &Home, from: Option<&Home>) {
        let Some(meeting) = filing.meeting.clone() else { return };
        let mine = self.upcoming.lock().unwrap().mine.clone();
        let corpus = self.corpus();
        let _one = self.write.lock().unwrap();
        let mut learned = cf::read_learned(&corpus);
        cf::teach(&mut learned, &meeting, &mine, home, from);
        logged("saving what call filing learned", cf::write_learned(&corpus, &learned));
    }

    // ---- Rich's two tools -----------------------------------------------------------------------

    /// Carry out what Rich asked (`file_call`, `remember_call_rule`): the requests his tools leave
    /// in the engine state, at launch and the moment one arrives.
    fn serve_rich(self: &Arc<Self>) {
        use notify::Watcher;
        let state_root = self.app.state::<AppState>().data_dir.join("engine-state");
        let dir = cf::requests_dir(&state_root);
        if let Err(e) = std::fs::create_dir_all(&dir) {
            eprintln!("[richos] call filing: Rich's requests cannot be received: {e}");
            return;
        }
        let me = self.clone();
        std::thread::Builder::new().name("call-filing-rich".into()).spawn(move || {
            let (tx, rx) = std::sync::mpsc::sync_channel::<()>(1);
            let watching = notify::recommended_watcher(move |event: notify::Result<notify::Event>| {
                if event.is_ok_and(|e| !e.kind.is_access()) {
                    tx.try_send(()).unwrap_or(());
                }
            }).and_then(|mut w| w.watch(&dir, notify::RecursiveMode::NonRecursive).map(|_| w));
            let _watcher = match watching {
                Ok(w) => w,
                Err(e) => {
                    eprintln!("[richos] call filing: Rich's requests cannot be watched: {e}");
                    return;
                }
            };
            loop {
                for request in cf::pending_requests(&state_root) {
                    let result = me.serve(&request);
                    logged("answering Rich's request", cf::answer_request(&state_root, &request.id, &result));
                }
                if rx.recv().is_err() {
                    return;
                }
            }
        }).ok();
    }

    fn serve(&self, request: &cf::ToolRequest) -> Value {
        if request.tool == bc::TOOL {
            return self.serve_notes(request);
        }
        let refuse = |say: &str| json!({"status": "refused", "say": say});
        let companies = self.companies();
        let said = request.arguments["company"].as_str().unwrap_or("");
        let Some(to) = cf::named_home(said, &companies) else {
            return refuse("No company of his has that name. Ask him which company he means.");
        };
        if request.tool == cf::FILE_CALL_TOOL {
            let corpus = self.corpus();
            let calls = cf::read_calls(&corpus);
            // Only a call of this conversation's company, or one filed nowhere yet: a call in
            // another company is never reached from here (a company is a privacy boundary).
            let mut mine: Vec<&Call> = calls.calls.iter().filter(|c| notes_finished(c)).filter(|c| match c.home() {
                Some(Home::Company(id)) => id == &request.entity_id,
                _ => true,
            }).collect();
            mine.sort_by_key(|c| std::cmp::Reverse(c.starts_at));
            let named = request.arguments["call"].as_str().map(|t| t.trim().to_lowercase()).filter(|t| !t.is_empty());
            let found = match &named {
                Some(title) => mine.iter().find(|c| c.title.to_lowercase().contains(title.as_str())).copied(),
                None => mine.iter().find(|c| c.thread.as_deref() == Some(request.thread_id.as_str())).copied(),
            };
            let Some(call) = found.cloned() else {
                return refuse("No recorded call matches. Ask him which call he means.");
            };
            let from = call.home().map(|h| self.name(h)).unwrap_or_else(|| "RichBrief".into());
            return match self.move_call(&call.id, to.clone(), Rung::Moved { from }) {
                Ok(()) => {
                    let now = cf::read_calls(&self.corpus()).get(&call.id).cloned();
                    let line = now.as_ref().map(|c| match &c.state {
                        CallState::Filed { home, rung } => format!("{} {}", match home { Home::Company(_) => format!("Filed under {}.", self.name(home)), Home::Personal => "Not a company call, kept in RichBrief.".into() }, cf::reason(rung, home, &companies)),
                        CallState::Held { .. } => String::new(),
                    }).unwrap_or_default();
                    json!({"status": "moved", "line": line, "learned": now.and_then(|c| c.learned)})
                }
                Err(why) => json!({"status": "failed", "say": format!("The call could not be moved and all of it is still where it was: {why}")}),
            };
        }
        // A rule about a person: his own statement, so it is certain and teaches.
        let person = request.arguments["person"].as_str().unwrap_or("").trim().to_lowercase();
        let corpus = self.corpus();
        let _one = self.write.lock().unwrap();
        let mut learned = cf::read_learned(&corpus);
        let calls = cf::read_calls(&corpus);
        let mut known: Vec<cf::Person> = learned.people.iter().map(|(email, t)| cf::Person::new(email, &t.name)).collect();
        known.extend(calls.calls.iter().filter(|c| notes_finished(c)).flat_map(|c| c.people.iter().cloned()));
        let matched: BTreeSet<String> = known.iter()
            .filter(|p| p.email == person || (!p.name.is_empty() && p.name.to_lowercase().contains(&person)) || p.email.split('@').next() == Some(person.as_str()))
            .map(|p| p.email.clone()).collect();
        if matched.is_empty() {
            return refuse("No one by that name has been in his recorded or synced calls yet. Ask him for their email address.");
        }
        let mut names = Vec::new();
        for email in &matched {
            let name = known.iter().find(|p| &p.email == email).map(|p| p.said()).unwrap_or_default();
            let ties = learned.people.entry(email.clone()).or_default();
            if ties.name.is_empty() { ties.name = name.clone(); }
            ties.homes = [to.clone()].into();
            names.push(name);
        }
        logged("saving his rule", cf::write_learned(&corpus, &learned));
        let who = names.first().cloned().unwrap_or_default();
        let line = match &to { Home::Company(_) => format!("From now on, calls with {who} go to {}.", self.name(&to)), Home::Personal => format!("From now on, calls with {who} stay in RichBrief, in no company.") };
        eprintln!("[richos] call filing: a rule from him recorded (answered)");
        json!({"status": "remembered", "line": line})
    }

    // ---- the record -----------------------------------------------------------------------------

    fn new_call(first: &Path, facts: &MeetingFacts, mine: &BTreeSet<String>) -> Call {
        let filing = facts.filing.clone().unwrap_or_default();
        let state = match filing.home {
            Some(home) => CallState::Filed { home, rung: filing.rung.unwrap_or(Rung::Chose) },
            None => CallState::Held { two: filing.two },
        };
        Call {
            id: call_id(first),
            title: facts.title.clone().filter(|t| !t.trim().is_empty())
                .or_else(|| brief_title(first)).unwrap_or_else(|| "Call".into()),
            starts_at: facts.started_at,
            people: filing.meeting.as_ref().map(|m| m.others(mine)).unwrap_or_default(),
            meeting: filing.meeting,
            zone: first.parent().map(Path::to_path_buf).unwrap_or_default(),
            state, thread: facts.thread.clone(), turn: None, turns: Vec::new(), link: None, question: None,
            learned: None, notes_ready: false, move_failed: None, failure_pending: false,
        }
    }

    pub(crate) fn continued_session(corpus: &Path, calls: &Calls, id: Option<&str>,
                                    event: Option<(&str, u64)>) -> Option<(PathBuf, MeetingFacts)> {
        calls.calls.iter().rev().find_map(|call| {
            if let Some(id) = id {
                if call.id != id { return None; }
            } else if call.meeting.as_ref()?.starts_at != event?.1 {
                return None;
            }
            if let (Some((_, at)), Some(meeting)) = (event, &call.meeting) {
                if meeting.starts_at != at { return None; }
            }
            let first = call.zone.join(&call.id);
            if call_id(&first) != call.id || !first.starts_with(corpus)
                || first.canonicalize().ok()? != corpus.canonicalize().ok()?.join(first.strip_prefix(corpus).ok()?)
            { return None; }
            let mut facts = meeting_notes::read_facts(&first)?;
            if facts.started_at != call.starts_at || facts.continues.is_some()
                || facts.entity.as_ref().is_some_and(|e| richos_core::EntityId::parse(e).is_err())
                || meeting_notes::meeting_zone(corpus, facts.entity.as_deref()) != call.zone
                || (id.is_none() && (facts.manual || facts.event_id.as_deref() != Some(event?.0)))
            { return None; }
            facts.entity = call.home().and_then(Home::company).map(str::to_owned);
            facts.filing = Some(recorded_filing(call, facts.filing.as_ref()));
            facts.thread.clone_from(&call.thread);
            Some((first, facts))
        })
    }

    pub(crate) fn invitation(&self, event: &str) -> Option<Meeting> {
        self.upcoming.lock().unwrap().meetings.get(event).cloned()
    }

    pub(crate) fn start_session(&self, dir: &Path, facts: &MeetingFacts) -> std::io::Result<Call> {
        let _one = self.write.lock().unwrap();
        Self::start_session_dir(&self.corpus(), dir, facts, &self.upcoming.lock().unwrap().mine)
    }

    fn start_session_dir(corpus: &Path, dir: &Path, facts: &MeetingFacts, mine: &BTreeSet<String>) -> std::io::Result<Call> {
        meeting_notes::write_facts(dir, facts)?;
        let mut calls = cf::read_calls(corpus);
        let first = facts.continues.as_ref().map(|id| dir.with_file_name(id));
        let first = first.as_deref().unwrap_or(dir);
        if let Some(saved) = calls.get_mut(&call_id(first)) {
            if saved.zone.join(&saved.id) != first || (facts.continues.is_none() && saved.starts_at != facts.started_at) {
                return Err(std::io::ErrorKind::AlreadyExists.into());
            }
            // A calendar match can arrive after the first audio. Fill in the
            // occurrence for restart without replacing the user's answer.
            if let Some(meeting) = facts.filing.as_ref().and_then(|f| f.meeting.clone())
                .filter(|_| facts.continues.is_none() && saved.meeting.is_none()) {
                saved.people = meeting.others(mine);
                saved.meeting = Some(meeting);
                let updated = saved.clone();
                cf::write_calls(corpus, &calls)?;
                return Ok(updated);
            }
            return Ok(saved.clone());
        }
        let original = meeting_notes::read_facts(first).ok_or(std::io::ErrorKind::InvalidData)?;
        let call = Self::new_call(first, &original, mine);
        calls.upsert(call.clone());
        cf::write_calls(corpus, &calls)?;
        Ok(call)
    }

    pub(crate) fn discard_empty(&self, dir: &Path, facts: &MeetingFacts) -> std::io::Result<()> {
        let _one = self.write.lock().unwrap();
        Self::forget_empty(&self.corpus(), dir, facts)
    }

    fn forget_empty(corpus: &Path, dir: &Path, facts: &MeetingFacts) -> std::io::Result<()> {
        if facts.continues.is_some() { return Ok(()); }
        let mut calls = cf::read_calls(corpus);
        let id = call_id(dir);
        if calls.get(&id).is_some_and(|c| !notes_finished(c) && c.starts_at == facts.started_at && c.zone.join(&id) == dir) {
            calls.calls.retain(|c| c.id != id);
            cf::write_calls(corpus, &calls)?;
        }
        Ok(())
    }

    // Only the disk record can supply a newer choice. Keep meeting.json in
    // the physical company's scope until every recorder has released it.
    pub(crate) fn for_notes(corpus: &Path, first: &Path, mut facts: MeetingFacts) -> MeetingFacts {
        let calls = cf::read_calls(corpus);
        if let Some(call) = calls.get(&call_id(first)).filter(|c| c.zone.join(&c.id) == first) {
            facts.entity = call.home().and_then(Home::company).map(str::to_owned);
            facts.filing = Some(recorded_filing(call, facts.filing.as_ref()));
            facts.thread.clone_from(&call.thread);
        }
        facts
    }

    fn record(&self, first: &Path, facts: &MeetingFacts, failed: bool) -> bool {
        let corpus = self.corpus();
        let _one = self.write.lock().unwrap();
        let mut calls = cf::read_calls(&corpus);
        let mut call = calls.get(&call_id(first)).cloned().unwrap_or_else(|| {
            let original = meeting_notes::read_facts(first);
            Self::new_call(first, original.as_ref().unwrap_or(facts), &self.upcoming.lock().unwrap().mine)
        });
        let initial = !notes_finished(&call) && call.learned.is_none() && call.home().is_some()
            && call.home() == facts.filing.as_ref().and_then(|f| f.home.as_ref());
        if !notes_finished(&call) && call.title == "Call" {
            call.title = facts.title.clone().filter(|t| !t.trim().is_empty()).or_else(|| brief_title(first)).unwrap_or(call.title);
        }
        let unfiled = Self::finish_notes(&mut call, failed);
        calls.upsert(call);
        logged("saving the call", cf::write_calls(&corpus, &calls));
        unfiled || initial
    }

    fn finish_notes(call: &mut Call, failed: bool) -> bool {
        let unfiled = call.held();
        call.notes_ready = !failed;
        call.failure_pending = failed;
        unfiled
    }

    pub(crate) fn remember_thread(&self, id: &str, company: &str, thread: &str) {
        self.record_call(id, |c| {
            if c.home().and_then(Home::company) == Some(company) {
                c.thread = Some(thread.to_owned());
            }
        });
    }

    fn record_call(&self, id: &str, edit: impl FnOnce(&mut Call)) {
        let corpus = self.corpus();
        let _one = self.write.lock().unwrap();
        let mut calls = cf::read_calls(&corpus);
        if let Some(call) = calls.get_mut(id) {
            edit(call);
            logged("saving the call", cf::write_calls(&corpus, &calls));
        }
    }

    pub(crate) fn changed(&self, id: &str) {
        self.history.lock().unwrap().take();
        crate::meetings::notices::invalidate(&self.app,id);
        crate::meetings::refresh_earlier(&self.app);
        drop(self.app.emit(EVENT, id));
        // The phone's list holds each held call whose question is open (phone/bridge.rs).
        crate::tell_the_phone_the_threads(&self.app);
    }

    // ---- what the windows show ------------------------------------------------------------------

    // Read once per visit or filing change. The rail never triggers a folder
    // scan. Keep the app's copy for lookups, without trusting a path from JS.
    // Snapshot the same logical calls as Your calls. Only company totals
    // leave the host. No invitation, private time or other company's name.
    pub(crate) fn panel_counts(&self, company: &str) -> Option<Value> {
        let list = self.history_rows().ok()?;
        panel_counts(&list, company)
    }

    fn history_rows(&self) -> Result<Value, String> {
        // Snapshot capture before taking the history lock. The monitor
        // never needs to wait for a history scan under its own lock.
        let (events, live, writing) = crate::meetings::agenda(&self.app);
        let gaps = crate::meetings::gaps::list(&self.app);
        let mut cached = self.history.lock().unwrap();
        *cached = None;
        let corpus = self.corpus();
        let companies = self.companies();
        let mut history = History::read(&corpus, &companies).map_err(|_| HISTORY_ERROR)?;
        let calls = cf::checked_calls(&corpus).map_err(|_| HISTORY_ERROR)?;
        let filed: BTreeMap<_, _> = calls.calls.iter().filter(|c| completed(c)).map(|c| (&c.id, c)).collect();
        let state = self.app.state::<AppState>();
        let view = state.reader.snapshot();
        let threads: BTreeMap<_, _> = view.ledger().threads().iter().filter(|t| !t.withdrawn)
            .map(|t| (&t.id, t.entity_id().map(|id| id.as_str()))).collect();
        let names = state.nav.lock().unwrap().state().renamed_threads.clone();
        // Project the recorded choice before computing any company labels or counts.
        let before = history.calls.len();
        history.calls.retain_mut(|row| filed.get(&row.id).is_none_or(|call| row.show_filing(call, &corpus)));
        history.unavailable += before - history.calls.len();
        let unavailable = history.unavailable;
        let mut rows = Vec::with_capacity(history.calls.len());
        for row in &history.calls {
            let record = filed.get(&row.id).copied();
            let (title, company_name) = history_labels(row, record, &threads, &names, &companies);
            let personal = record.map_or_else(|| row.facts.filing.as_ref().is_some_and(|f| f.home == Some(Home::Personal)),
                |c| c.home() == Some(&Home::Personal));
            rows.push(json!({
                "id": row.id, "companyId": row.company, "companyName": company_name,
                "title": title, "startsAt": row.facts.started_at, "endsAt": row.ended_at,
                "scheduled": row.facts.filing.as_ref().and_then(|f| f.meeting.as_ref()).map(|m| m.starts_at),
                "counts": row.counts, "breaks":row.breaks,
                "writing": writing.as_ref().is_some_and(|id| row.recordings.contains(id)),
                "people": record.map(|c| c.people.iter().filter(|p| !p.name.trim().is_empty())
                    .map(|p| &p.name).collect::<Vec<_>>()),
                "invited": record.map(Call::who), "personal": personal, "filed": record.is_some(),
                "recordings": row.recordings.len(), "missing": row.missing_transcripts,
                "ready": row.notes_ready, "interrupted": row.interrupted, "failed": row.failed,
            }));
        }
        let recorded = history.calls.iter().filter_map(|c| c.facts.event_id.as_deref()).collect();
        let mut agenda = self.upcoming.lock().unwrap().agenda_rows(&events, &companies, &recorded, live.as_ref());
        if let Some(run) = live {
            // Keep the first brief reachable while new notes are being recorded.
            rows.retain(|r| {
                let recording = r["endsAt"] == 0 && r["startsAt"] == run.started_at;
                let resumed = run.continues.as_ref().is_some_and(|first| r["id"] == first.as_str());
                !recording && (!resumed || r["ready"] == true)
            });
            let filed_home = run.continues.as_ref().and_then(|id| calls.get(id)).and_then(Call::home)
                .or_else(|| run.filing.as_ref()?.home.as_ref());
            let company = companies.iter().find(|c| Some(c.id.as_str()) == filed_home.map_or(run.entity.as_deref(), Home::company));
            agenda.push(json!({"live":true, "startsAt":run.started_at,
                "title":run.title.as_deref().unwrap_or("Call"), "companyId":company.map(|c| &c.id),
                "companyName":company.map(|c| &c.name), "personal":filed_home.map_or_else(|| run.filing.as_ref().is_some_and(|f| f.home == Some(Home::Personal)), |h| h == &Home::Personal)}));
        }
        *cached = Some(Arc::new(history));
        let choices: Vec<_> = companies.iter().map(|c| json!({"id":c.id, "name":c.name})).collect();
        Ok(json!({"rows": rows, "agenda": agenda, "gapStatusUnavailable":gaps.is_err(), "gaps":gaps.unwrap_or_default(), "unavailable": unavailable, "companies": choices}))
    }

    // A prompt can arrive while the window is showing a different company.
    // Recheck its identity, current company and invitation after reading the list.
    fn earlier(&self, prompt: u64) -> Result<Value, String> {
        let current = || {
            let event = crate::meetings::earlier_event(&self.app, prompt)?;
            let companies = self.companies();
            Some(self.upcoming.lock().unwrap().earlier(event.as_deref(), &companies))
        };
        let scope = current().ok_or(HISTORY_ERROR)?;
        if self.history.lock().unwrap().is_none() && scope.reason.is_none() {
            self.history_rows()?;
        }
        let history = self.history.lock().unwrap().clone().unwrap_or_default();
        let mut result = scope.selection(&history);
        if result["reason"].is_null() {
            if let Some(status) = crate::meetings::preparation_status(&self.app, &scope.event) {
                result["preparation"] = json!(status);
            }
        }
        if current().as_ref() != Some(&scope) { return Err(HISTORY_ERROR.into()); }
        Ok(result)
    }

    pub(crate) fn prompt_company(&self, prompt: u64) -> Option<String> {
        let event = crate::meetings::earlier_event(&self.app, prompt)??;
        let companies = self.companies();
        let scope = self.upcoming.lock().ok()?.earlier(Some(&event), &companies);
        scope.company.filter(|_| scope.reason.is_none())
    }

    pub(crate) fn prepared_list(&self, prompt: u64) -> bool {
        measured_history("RichBrief earlier calls", || {
            let event = crate::meetings::earlier_event(&self.app, prompt).flatten().ok_or(HISTORY_ERROR)?;
            let companies = self.companies();
            let target = self.upcoming.lock().unwrap().earlier(Some(&event), &companies);
            let company = target.company.as_deref().ok_or(HISTORY_ERROR)?;
            let start = target.meeting.as_ref().ok_or(HISTORY_ERROR)?.starts_at;
            // Preparation and an explicit review use the same full, corrected notes.
            // Never send them to the floating window. A click reselects the list.
            let linked = self.linked_for(&event,start,company)?;
            Ok(!linked.notes.is_empty() && crate::meetings::earlier_event(&self.app,prompt)
                .flatten().as_deref() == Some(event.as_str()))
        }).unwrap_or(false)
    }

    // Reuse the list from the page. A palette opened in a conversation
    // may be the first reader since launch. The projection lives in memory.
    fn search_history(&self, text: &str, company: Option<&str>) -> Result<Value, String> {
        let query = richos_search::query::parse(text);
        if query.unmatched_quote { return Ok(json!({"rows":[], "unmatched":true})); }
        let corpus = self.corpus();
        let companies = self.companies();
        let scope = |id: Option<&str>| id.is_none_or(|id| companies.iter().any(|c| c.id == id));
        if !scope(company) { return Err(HISTORY_ERROR.into()); }
        if self.history.lock().unwrap().is_none() {
            self.history_rows()?;
        }
        let history = self.history.lock().unwrap().clone().ok_or(HISTORY_ERROR)?;
        let calls = cf::checked_calls(&corpus).map_err(|_| HISTORY_ERROR)?;
        let filed: BTreeMap<_, _> = calls.calls.iter().filter(|c| completed(c)).map(|c| (&c.id, c)).collect();
        let state = self.app.state::<AppState>();
        let view = state.reader.snapshot();
        let threads: BTreeMap<_, _> = view.ledger().threads().iter().filter(|t| !t.withdrawn)
            .map(|t| (&t.id, t.entity_id().map(|id| id.as_str()))).collect();
        let names = state.nav.lock().unwrap().state().renamed_threads.clone();
        let mut briefs = self.search.lock().unwrap();
        let live: BTreeSet<_> = history.calls.iter().map(|r| (r.company.clone(), r.id.clone())).collect();
        briefs.retain(|key, _| live.contains(key));
        let mut matches = Vec::new();
        // The list already reports unreadable folders. A search retry can
        // only recover failures reading calls that made it into that list.
        let mut unavailable = 0usize;
        let mut incomplete = history.unavailable != 0;
        for row in &history.calls {
            if company.is_some() && row.company.as_deref() != company { continue; }
            if !scope(row.company.as_deref()) || self.moving.lock().unwrap().contains_key(&row.id) { continue; }
            let record = filed.get(&row.id).copied();
            if record.is_some_and(|c| !row.belongs_to(c, &corpus)) {
                incomplete = true;
                continue;
            }
            let (title, company_name) = history_labels(row, record, &threads, &names, &companies);
            let people = record.map(|c| c.people.clone()).or_else(|| row.facts.filing.as_ref()
                .and_then(|f| f.meeting.as_ref()).map(|m| m.others(&BTreeSet::new()))).unwrap_or_default();
            let key = (row.company.clone(),row.id.clone());
            let mut hit = json!({"id":row.id, "companyId":row.company, "companyName":company_name,
                "title":title, "startsAt":row.facts.started_at});
            let Some(brief) = search_brief(row, &corpus, record, briefs.entry(key).or_default()) else {
                unavailable += 1;
                continue;
            };
            // The first heading can be the writer's old title. A rename wins.
            let body = search_body(brief);
            if call_matches(&call_search_text(&hit, &people, body), &query) {
                hit["detail"] = json!(search_detail(body, &people, &query));
                matches.push(hit);
            }
        }
        drop(briefs);
        if self.history.lock().unwrap().as_ref().is_none_or(|now| !Arc::ptr_eq(&history, now))
            || self.companies().iter().map(|c| &c.id).ne(companies.iter().map(|c| &c.id)) {
            return Err(HISTORY_ERROR.into());
        }
        Ok(json!({"rows":matches, "unavailable":unavailable, "incomplete":incomplete}))
    }

    pub(crate) fn with_history<T>(&self, id: &str, company: Option<&str>,
        read: impl FnOnce(&richos_core::call_history::RecordedCall, &Path, Option<&Call>) -> Result<T, String>,
    ) -> Result<T, String> {
        let corpus = self.corpus();
        let companies = self.companies();
        if company.is_some_and(|id| !companies.iter().any(|c| c.id == id))
            || self.moving.lock().unwrap().contains_key(id) {
            return Err(HISTORY_ERROR.into());
        }
        let history = self.history.lock().unwrap().clone().ok_or(HISTORY_ERROR)?;
        let row = history.calls.iter().find(|r| r.id == id && r.company.as_deref() == company).ok_or(HISTORY_ERROR)?;
        let calls = cf::checked_calls(&corpus).map_err(|_| HISTORY_ERROR)?;
        let value = read(row, &corpus, calls.get(id))?;
        if self.moving.lock().unwrap().contains_key(id)
            || row.current_folder(&corpus, cf::checked_calls(&corpus).map_err(|_| HISTORY_ERROR)?.get(id)).is_err()
            || company.is_some_and(|id| !self.companies().iter().any(|c| c.id == id)) {
            return Err(HISTORY_ERROR.into());
        }
        Ok(value)
    }

    fn open_history(&self, id: &str, company: Option<&str>) -> Result<Option<String>, String> {
        let corpus = self.corpus();
        let history = self.history.lock().unwrap().clone().ok_or(HISTORY_ERROR)?;
        let row = history.calls.iter().find(|r| r.id == id && r.company.as_deref() == company).ok_or(HISTORY_ERROR)?;
        if let Some(call) = cf::checked_calls(&corpus).map_err(|_| HISTORY_ERROR)?.get(id).filter(|c| !row.belongs_to(c, &corpus)) {
            let notes = row.owner_brief(&corpus, call).map_err(|_| HISTORY_ERROR)?;
            if cf::checked_calls(&corpus).map_err(|_| HISTORY_ERROR)?.get(id) != Some(call) { return Err(HISTORY_ERROR.into()); }
            return Ok(notes);
        }
        self.with_history(id, company, |row, corpus, filed| {
            row.brief(corpus, filed).map_err(|_| HISTORY_ERROR.into())
        })
    }

    /// Everything the main window draws: whether he has more than one company, his companies,
    /// and every call with where it is and why.
    pub fn view(&self) -> Value {
        let corpus = self.corpus();
        let companies = self.companies();
        let calls = cf::read_calls(&corpus);
        let moving = self.moving.lock().unwrap().clone();
        let store = crate::question_host::store(&self.app.state::<AppState>());
        let questions: BTreeMap<String, questions::Question> = store.app_questions().unwrap_or_default()
            .into_iter().map(|q| (q.id.clone(), q)).collect();
        Self::filing_view(&companies, &calls, &moving, &questions)
    }

    fn filing_view(companies: &[Company], calls: &Calls, moving: &BTreeMap<String, Home>,
                   questions: &BTreeMap<String, questions::Question>) -> Value {
        let name = |id: &str| companies.iter().find(|c| c.id == id).map_or_else(|| id.to_string(), |c| c.name.clone());
        let rows: Vec<Value> = calls.listed().into_iter().filter(|c| notes_finished(c)).map(|c| {
            let (state, company, reason, guess) = match &c.state {
                CallState::Filed { home: Home::Company(id), rung } => ("filed", Some(json!({"id": id, "name": name(id)})), cf::reason(rung, &Home::Company(id.clone()), companies), rung.guess()),
                CallState::Filed { home: Home::Personal, rung } => ("personal", None, match rung { Rung::Chose | Rung::Answered { .. } | Rung::Moved { .. } => "You said so".into(), r => cf::reason(r, &Home::Personal, companies) }, false),
                CallState::Held { .. } => ("held", None, String::new(), false),
            };
            let question = c.question.as_ref().and_then(|q| questions.get(q)).filter(|q| q.state == questions::State::Open).map(|q| q.item(0));
            json!({
                "id": c.id, "title": c.title, "startsAt": c.starts_at, "who": c.who(), "state": state,
                "company": company, "reason": reason, "guess": guess, "learned": c.learned,
                "thread": c.thread, "turns": c.turns,
                "link": c.link.as_ref().map(|l| json!({"id": l, "name": name(l)})),
                "two": match &c.state { CallState::Held { two: Some((a, b)) } => json!([a, b]), _ => Value::Null },
                "question": question, "notesReady": c.notes_ready,
                "moving": moving.get(&c.id).map(|h| match h { Home::Company(id) => json!({"id": id, "name": name(id)}), Home::Personal => json!({"id": "none", "name": "RichBrief"}) }),
                "failed": c.move_failed,
                "noCalendar": c.meeting.is_none(),
            })
        }).collect();
        json!({
            "multi": companies.len() > 1,
            "companies": companies.iter().map(|c| json!({"id": c.id, "name": c.name})).collect::<Vec<_>>(),
            "calls": rows,
        })
    }

    /// A held call with an open question, for the phone's list (`call:<id>`, title and time of the notes).
    pub fn phone_threads(&self) -> Vec<(String, String, u64)> {
        let calls = cf::read_calls(&self.corpus());
        calls.calls.iter().filter(|c| c.question.is_some() && c.held())
            .map(|c| (questions::call_thread(&c.id), c.title.clone(), c.starts_at)).collect()
    }

    /// What the phone shows for a held call: the line, its notes and the open question, in the
    /// payload shape every conversation has.
    pub fn phone_payload(&self, thread: &str) -> Result<Value, String> {
        let id = questions::call_of(thread).ok_or("This call is not in RichBrief.")?;
        let calls = cf::read_calls(&self.corpus());
        let call = calls.get(id).filter(|c| c.held() && c.question.is_some()).ok_or("This call is not in RichBrief.")?;
        let brief = std::fs::read_to_string(call.zone.join(&call.id).join(meeting_notes::BRIEF_FILE)).unwrap_or_default();
        let text = format!("**Not filed yet.** Nothing from this call is in any company.\n\n{}", meeting_notes::plain_brief_sources(&brief).trim());
        let mut items = vec![json!({
            "kind": "rich_message", "id": format!("call-notes:{id}"), "turnId": format!("call-notes:{id}"),
            "threadId": thread, "entityId": questions::OWN_AREA, "createdAt": call.starts_at, "slot": "stream",
            "visibility": "ceo", "phase": "proactive", "text": text, "closed": true,
        })];
        let store = crate::question_host::store(&self.app.state::<AppState>());
        items.extend(store.list(questions::OWN_AREA, thread)?.iter().map(|q| q.item(0)));
        if cf::read_calls(&self.corpus()).get(id) != Some(call) {
            return Err("This call is not in RichBrief.".into());
        }
        Ok(json!({ "threadId": thread, "title": call.title, "items": items }))
    }
}

// A filing decision is complete even while its notes are being written.
// Saved receipts and history must already agree on (company, call).
fn completed(call: &Call) -> bool {
    call.home().is_some() || notes_finished(call)
}

// Questions and the filing inbox still wait for the notes.
fn notes_finished(call: &Call) -> bool {
    call.notes_ready || call.failure_pending || call.question.is_some()
}

pub(crate) fn recorded_filing(call: &Call, original: Option<&Filing>) -> Filing {
    match &call.state {
        CallState::Filed { home, rung } => Filing {
            home: Some(home.clone()), rung: Some(rung.clone()), two: None, meeting: call.meeting.clone(),
        },
        CallState::Held { two } => Filing {
            home: None, two: two.clone(), meeting: call.meeting.clone(),
            rung: original.and_then(|f| f.rung.clone()).filter(|r| *r == Rung::StartedHere),
        },
    }
}

/// A call's id: its first recording's folder name.
pub fn call_id(first: &Path) -> String {
    first.file_name().map(|n| n.to_string_lossy().into_owned()).unwrap_or_default()
}

/// "2:00 PM" in his own time zone, for the question.
pub fn clock_line(at_ms: u64) -> String {
    let secs = (at_ms / 1000) as libc::time_t;
    // SAFETY: localtime_r writes into the tm we own; a zeroed tm is a valid initial value.
    let mut tm: libc::tm = unsafe { std::mem::zeroed() };
    if unsafe { libc::localtime_r(&secs, &mut tm).is_null() } {
        return String::new();
    }
    let hour = match tm.tm_hour % 12 { 0 => 12, h => h };
    format!("{hour}:{:02} {}", tm.tm_min, if tm.tm_hour < 12 { "AM" } else { "PM" })
}

fn logged<T, E: std::fmt::Display>(what: &str, result: Result<T, E>) {
    if let Err(e) = result {
        eprintln!("[richos] call filing: {what} failed: {e}");
    }
}

fn filing(app: &AppHandle) -> Result<Arc<CallFiling>, String> {
    get(app).ok_or_else(|| "Call filing is not available in this build.".into())
}

// ---- window commands ------------------------------------------------------------------------------

const HISTORY_ERROR: &str = "The call list could not be read.";

pub(super) fn measured_history<T>(stage: &'static str, read: impl FnOnce() -> Result<T, String>) -> Result<T, String> {
    let started = std::time::Instant::now();
    let result = read();
    crate::chat_list::record(stage, if result.is_ok() { "read" } else { "unavailable" }, Some(started.elapsed().as_millis()));
    result
}

/// Page request to first mounted buttons, reported by the window. No user
/// strings or identifiers. The chat list collector keeps the last 24 entries.
#[richos_command::command]
pub fn call_history_rendered(rows: u32, elapsed_ms: u32, search: Option<bool>) {
    let stage = if search == Some(true) { "RichBrief search" } else { "RichBrief list" };
    crate::chat_list::record(stage, "first rows mounted", Some(elapsed_ms.into()));
    if search == Some(true) {
        eprintln!("[richos] RichBrief search: first rows mounted rows={rows} elapsed_ms={elapsed_ms}");
    } else {
        eprintln!("[richos] RichBrief list: first rows mounted rows={rows} elapsed_ms={elapsed_ms}");
    }
}

fn panel_counts(list: &Value, company: &str) -> Option<Value> {
    let name = list["companies"].as_array()?.iter().find(|c| c["id"] == company)?["name"].as_str()?;
    let (mut full, mut partial, mut missing) = (0, 0, 0);
    let (mut first, mut last) = (u64::MAX, 0);
    for row in list["rows"].as_array()? {
        if row["companyId"] != company || row["personal"] != false || row["endsAt"].as_u64()? == 0 {
            continue;
        }
        let at = row["startsAt"].as_u64()?;
        first = first.min(at);
        last = last.max(at);
        if row["missing"] == row["recordings"] {
            missing += 1;
        } else if row["missing"] != 0 || row["interrupted"] == true {
            partial += 1;
        } else {
            full += 1;
        }
    }
    Some(json!({"company":name, "first":first.min(last), "last":last,
        "full":full, "partial":partial, "missing":missing, "incomplete":list["unavailable"] != 0}))
}

#[test]
fn panel_counts_exclude_private_live_and_other_companies_and_count_a_rejoin_once() {
    let row = |company: &str, personal: bool, end: u64, missing: usize| json!({
        "companyId":company, "personal":personal, "startsAt":120, "endsAt":end,
        "recordings":2, "missing":missing, "interrupted":false
    });
    let list = json!({"companies":[{"id":"a","name":"A"}], "unavailable":1, "rows":[
        row("b",false,150,0), row("a",true,160,0), row("a",false,0,0),
        row("a",false,190,1), row("a",false,195,2), row("a",false,200,0)
    ]});
    assert!(panel_counts(&list, "b").is_none());
    assert_eq!(panel_counts(&list, "a").unwrap(), json!({"company":"A","first":120,"last":120,
        "full":1,"partial":1,"missing":1,"incomplete":true}));
}

#[richos_command::command]
pub fn call_history_rows(app: AppHandle, prompt: Option<u64>) -> Result<Value, String> {
    measured_history("RichBrief list", || {
        let calls = filing(&app)?;
        let mut list = calls.history_rows()?;
        if let Some(id) = prompt {
            list["earlier"] = calls.earlier(id).unwrap_or_else(|_| json!({
                "expired":true, "company":null, "ids":[], "reason":"The meeting changed. Open its prompt again or find a call."
            }));
        }
        Ok(list)
    })
}

#[richos_command::command]
pub fn call_history_notes(app: AppHandle, call: String, company: Option<String>) -> Result<Option<String>, String> {
    measured_history("RichBrief notes", || filing(&app)?.open_history(&call, company.as_deref()))
}

/// Every call, where it is and why (RichBrief's page, the filing line, the sidebar's rows).
#[richos_command::command]
pub fn call_filing_state(app: AppHandle) -> Result<Value, String> {
    Ok(filing(&app)?.view())
}

/// Change on the filing line, or a row's Move it here: `to` is a company id or "none".
#[richos_command::command]
pub fn call_filing_move(app: AppHandle, call: String, to: String) -> Result<Value, String> {
    let f = filing(&app)?;
    let from = cf::read_calls(&f.corpus()).get(&call).and_then(|c| c.home().cloned());
    let target = f.home_of(&to)?.ok_or("Pick a company or Not a company call.")?;
    let was = from.as_ref().map(|h| f.name(h)).unwrap_or_else(|| "RichBrief".into());
    f.move_call(&call, target, Rung::Moved { from: was })?;
    Ok(f.view())
}

/// That's right, on Rich's guess.
#[richos_command::command]
pub fn call_filing_confirm(app: AppHandle, call: String) -> Result<Value, String> {
    let f = filing(&app)?;
    f.confirm(&call)?;
    Ok(f.view())
}

/// An answer on RichBrief's panel: the same answer as on the card, so both close.
#[richos_command::command]
pub fn call_filing_answer(app: AppHandle, call: String, choice: String) -> Result<Value, String> {
    let f = filing(&app)?;
    let state = app.state::<AppState>();
    let store = crate::question_host::store(&state);
    let thread = questions::call_thread(&call);
    let q = store.list(questions::OWN_AREA, &thread)?.into_iter().find(|q| q.state == questions::State::Open)
        .ok_or("This question was already answered.")?;
    let label = match choice.as_str() {
        "none" => cf::NOT_A_COMPANY.to_string(),
        id => f.companies().into_iter().find(|c| c.id == id).map(|c| c.name).ok_or("That company is not in RichOS.")?,
    };
    let option = q.options.iter().find(|o| o.label == label).ok_or("That answer is not on the question.")?;
    *f.panel_answering.lock().unwrap() = Some(call.clone());
    let request = questions::AnswerRequest { question_id: q.id.clone(), client_id: format!("panel-{}", richos_core::util::now_millis()), option_ids: vec![option.id.clone()], text: String::new(), expected_revision: None };
    let result = crate::question_host::answer(&state, &thread, request, "click", "mac");
    *f.panel_answering.lock().unwrap() = None;
    result?;
    Ok(f.view())
}

// Keep only the text of a validated brief. A replacement, edit or move
// invalidates the entry even if the displayed recording title stays the same.
#[derive(Default)]
struct SearchBrief {
    version: Option<(u64, u64, u64, i64, i64)>,
    text: String,
}

fn search_brief<'a>(row: &richos_core::call_history::RecordedCall, corpus: &Path,
    record: Option<&Call>, cached: &'a mut SearchBrief) -> Option<&'a str> {
    use std::os::unix::fs::MetadataExt;
    let dir = row.current_folder(corpus, record).ok()?;
    let path = dir.join(meeting_notes::BRIEF_FILE);
    let version = match path.symlink_metadata() {
        Err(e) if e.kind() == std::io::ErrorKind::NotFound => None,
        Ok(m) if m.is_file() => Some((m.dev(),m.ino(),m.size(),m.ctime(),m.ctime_nsec())),
        _ => return None,
    };
    if cached.version != version {
        cached.text = if version.is_some() { std::fs::read_to_string(path).ok()? } else { String::new() };
        cached.version = version;
    }
    Some(&cached.text)
}

// The palette and Your calls share this text projection. Results are ordered
// by the local calendar, never by how often someone said a word. No transcript
// or regular document-folder permission is involved.
fn call_search_text(row: &Value, people: &[cf::Person], brief: &str) -> String {
    use chrono::TimeZone;
    let mut fields = Vec::new();
    for name in ["title", "companyName"] {
        if let Some(s) = row[name].as_str() { fields.push(s.to_owned()); }
    }
    for person in people {
        fields.push(person.name.clone());
        fields.push(person.email.clone());
    }
    if let Some(date) = row["startsAt"].as_i64().and_then(|ms| chrono::Local.timestamp_millis_opt(ms).single()) {
        fields.push(date.format("%A %B %-d %Y %Y-%m-%d %a %b").to_string());
    }
    fields.push(meeting_notes::plain_brief_sources(brief));
    richos_search::text::fold(&fields.join("\n"))
}

fn search_body(brief: &str) -> &str {
    match brief.split_once('\n') {
        Some((heading, body)) if heading.starts_with("**") && heading.contains(" · ") => body,
        _ => brief,
    }
}

fn includes_term(text: &str, word: &str) -> bool {
    if word.chars().all(|c| c.is_ascii_digit()) { richos_search::text::has_word(text, word) }
    else { text.contains(word) }
}

fn search_detail(brief: &str, people: &[cf::Person], query: &richos_search::query::ParsedQuery) -> Option<String> {
    use richos_search::text::fold;
    for person in people {
        let who = fold(&format!("{} {}", person.name, person.email));
        if query.words.iter().any(|w| includes_term(&who, w)) {
            return Some(format!("{} (invited)", person.said()));
        }
    }
    for line in brief.lines() {
        let plain = meeting_notes::plain_brief_sources(line);
        let folded = fold(&plain);
        if query.words.iter().any(|w| includes_term(&folded, w)) {
            return Some(plain.trim().replace("**", "").chars().take(160).collect());
        }
    }
    None
}

fn call_matches(text: &str, query: &richos_search::query::ParsedQuery) -> bool {
    !query.is_empty() && query.words.iter().all(|word| includes_term(text, word))
        && query.spans.iter().all(|span| richos_search::text::has_span(text, span))
}

fn history_labels<'a>(
    row: &'a richos_core::call_history::RecordedCall, record: Option<&'a Call>,
    threads: &BTreeMap<&String, Option<&str>>, names: &'a BTreeMap<String, String>, companies: &'a [Company],
) -> (&'a str, Option<&'a str>) {
    let thread = record.map_or(row.facts.thread.as_ref(), |c| c.thread.as_ref())
        .filter(|t| row.company.is_some() && threads.get(*t) == Some(&row.company.as_deref()));
    let title = thread.and_then(|id| names.get(id))
        .or_else(|| record.map(|c| &c.title).filter(|s| !s.trim().is_empty())).unwrap_or(&row.title);
    let company = companies.iter().find(|c| Some(&c.id) == row.company.as_ref());
    (title, company.map(|c| c.name.as_str()))
}

#[richos_command::command]
pub fn call_history_search(app: AppHandle, query: String, company: Option<String>) -> Result<Value, String> {
    measured_history("RichBrief search", || filing(&app)?.search_history(&query, company.as_deref()))
}

// ---- one write for a correction, Done and Undo (brief_changes; PRD section 2, review B1) ---------

impl CallFiling {
    /// The meeting's first recording folder, in `company`'s meeting folder (his own area for
    /// `None`), from a recording folder name. Never a path from a window or from Rich.
    fn notes_folder(&self, company: Option<&str>, recording: &str) -> Result<PathBuf, bc::Refused> {
        if company.is_some_and(|id| !self.companies().iter().any(|c| c.id == id)) {
            return Err(bc::Refused::NoMeeting);
        }
        let (dir, facts) = richos_core::call_history::recording(&self.corpus(), company, recording)
            .ok_or(bc::Refused::NoMeeting)?;
        let first = facts.continues.map_or_else(|| dir.clone(), |name| dir.with_file_name(name));
        if self.moving.lock().unwrap().contains_key(&call_id(&first)) {
            return Err(bc::Refused::Moving);
        }
        Ok(first)
    }

    /// **The one operation** for both entrances: the call page and Rich's tool.
    pub fn change_notes(&self, company: Option<&str>, recording: &str, arguments: &Value, source: bc::Source) -> Result<bc::Saved, bc::Refused> {
        let first = self.notes_folder(company, recording)?;
        let now = richos_core::util::now_millis();
        let result = {
            let moving = self.moving.lock().unwrap();
            if moving.contains_key(&call_id(&first)) { return Err(bc::Refused::Moving); }
            bc::apply(&first, arguments, source, &today(), now)
        };
        match &result {
            Ok(saved) => {
                eprintln!("[richos] meeting notes: a confirmed change saved ({:?}, {:?})", saved.change.kind, source);
                // A page save re-reads its own lines and leaves Undo in place.
                // An edit through Rich must also replace the open call's notes.
                let id = call_id(&first);
                if source == bc::Source::Rich {
                    self.changed(&id);
                } else {
                    self.history.lock().unwrap().take();
                    crate::meetings::notices::invalidate(&self.app,&id);
                    crate::meetings::refresh_earlier(&self.app);
                }
                drop(self.app.emit(NOTES_EVENT, json!({"call":id, "source":source})));
            }
            Err(refused) => eprintln!("[richos] meeting notes: a change was refused ({})", refused_log(refused)),
        }
        result
    }

    /// Rich's `change_call_notes`, in the company and conversation he asked from.
    fn serve_notes(&self, request: &cf::ToolRequest) -> Value {
        let named = request.arguments["recording"].as_str().map(str::trim).filter(|s| !s.is_empty()).map(str::to_string);
        let recording = named.or_else(|| {
            cf::read_calls(&self.corpus()).calls.into_iter()
                .find(|c| c.thread.as_deref() == Some(request.thread_id.as_str()) && c.home() == Some(&Home::Company(request.entity_id.clone())))
                .map(|c| c.id)
        });
        let result = match recording {
            Some(recording) => self.change_notes(Some(&request.entity_id), &recording, &request.arguments, bc::Source::Rich),
            None => Err(bc::Refused::NoMeeting),
        };
        bc::answer(&result)
    }

    /// The call page's Undo list: the meeting's confirmed changes, any interrupted save finished.
    // A transcript button must work even on a restored conversation before
    // Your calls has ever been opened. Reuse the edit path's home checks.
    pub(crate) fn sourced_action(&self, company: &str, call: &str, marker: &str) -> Option<Value> {
        let first = self.notes_folder(Some(company), call).ok()?;
        let history = bc::recover(&first).ok()?;
        let file = first.join(meeting_notes::BRIEF_FILE);
        if !file.symlink_metadata().ok()?.is_file() { return None; }
        let notes = std::fs::read_to_string(file).ok()?;
        if self.notes_folder(Some(company), call).ok()? != first { return None; }
        action_at(&notes, marker, &history)
    }

    pub fn notes_changes(&self, company: Option<&str>, recording: &str) -> Result<Vec<bc::Change>, bc::Refused> {
        let first = self.notes_folder(company, recording)?;
        bc::recover(&first).map(|h| h.changes).map_err(|e| bc::Refused::Failed(e.to_string()))
    }
}

// The reader cannot choose an action, a completion date or a change id.
// Only an exact transcript reference in the saved personal action qualifies.
fn action_at(notes: &str, marker: &str, history: &bc::History) -> Option<Value> {
    let mut own = false;
    let mut hit = None;
    for (i, line) in notes.lines().enumerate() {
        let text = line.trim();
        let item = if let Some(rest) = text.strip_prefix("**Your actions:**") {
            own = true;
            rest.trim()
        } else if !own || text.is_empty() {
            continue;
        } else if let Some(rest) = text.strip_prefix("- ").or_else(|| text.strip_prefix("* ")) {
            rest.trim()
        } else {
            own = false;
            continue;
        };
        if !item.contains(marker) { continue; }
        if hit.is_some() { return None; }
        let closed = history.active().find(|change| change.kind == bc::Kind::Done
            && change.line_index == Some(i) && change.line == line);
        if closed.is_none() && item.contains(" (Done ") { return None; }
        hit = Some(json!({"item":item, "closed":closed.map(|c| json!({"change":c.id,"at":c.at}))}));
    }
    hit
}

#[test]
fn action_buttons_require_one_exact_personal_source_in_current_notes() {
    let marker = "`meeting-source rejoin 7 02:15`";
    let action = format!("Send by May 14. {marker}");
    let text = format!("**Decisions:** Same time. {marker}\n**Your actions:**\n- {action}\n**Other commitments:**\n- Pay tomorrow. {marker}");
    let history = bc::History::default();
    assert_eq!(action_at(&text,marker,&history).unwrap()["item"],action);
    assert!(action_at(&text,"`meeting-source first 7 02:15`",&history).is_none());
    assert!(action_at(&text,"`meeting-source rejoin 6 02:15`",&history).is_none());
    assert!(action_at(&format!("{text}\n**Your actions:** Another item. {marker}"),marker,&history).is_none());
    assert!(action_at(&format!("**Your actions:** {action} (Done Jan 3.)"),marker,&history).is_none());
}

/// "14 December 2026", his local day, the way the notes date a meeting.
fn today() -> String {
    #[cfg(target_os = "macos")]
    return crate::meetings::date_line(richos_core::util::now_millis());
    #[cfg(not(target_os = "macos"))]
    String::new()
}

/// What the main window and the panel listen to when a meeting's notes change.
pub const NOTES_EVENT: &str = "call-notes-changed";

fn refused_log(refused: &bc::Refused) -> &'static str {
    match refused {
        bc::Refused::NoNotes => "no notes",
        bc::Refused::NotFound => "not found",
        bc::Refused::Ambiguous(_) => "ambiguous",
        bc::Refused::Invalid(_) => "invalid",
        bc::Refused::AlreadyDone => "already done",
        bc::Refused::NoChange => "no change",
        bc::Refused::Conflict => "conflict",
        bc::Refused::Failed(_) => "write failed",
        bc::Refused::NoMeeting => "no meeting",
        bc::Refused::Moving => "moving",
    }
}

/// Correct, Done or Undo on a call's page: `change` is `{action, before, after, item, on, change}`
/// as Rich's tool takes them. The answer is the tool's: `saved` with the exact change, or
/// `refused` with the line to show; the notes are read again after a save.
#[richos_command::command]
pub fn call_notes_change(app: AppHandle, call: String, company: Option<String>, change: Value) -> Result<Value, String> {
    let f = filing(&app)?;
    let mut change = change;
    // Done on the page is done today, his own press.
    if change["action"] == "done" && change["on"].as_str().is_none_or(|on| on.trim().is_empty()) && change.is_object() {
        change["on"] = Value::String(today());
    }
    if let Err(why) = bc::check_arguments(&change) {
        return Ok(json!({"status": "refused", "say": why}));
    }
    let result = f.change_notes(company.as_deref(), &call, &change, bc::Source::CallPage);
    Ok(bc::answer(&result))
}

/// The meeting's confirmed changes, newest last, for Undo on the call page.
#[richos_command::command]
pub fn call_notes_changes(app: AppHandle, call: String, company: Option<String>) -> Result<Value, String> {
    let f = filing(&app)?;
    Ok(match f.notes_changes(company.as_deref(), &call) {
        Ok(changes) => json!({"status": "read", "changes": changes}),
        Err(refused) => json!({"status": "refused", "say": refused.say()}),
    })
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn agenda_is_never_a_recording_and_never_picks_a_default_company() {
        let event = |id: &str| richos_core::meeting_calendar::CalendarMeeting {
            event_id:id.into(), title:"Review".into(), starts_at:100, ends_at:Some(200), app:None,
        };
        let events = [event("a"), event("b")];
        let both = ["north", "east"].map(|id| Company { id:id.into(), name:id.into(), domains:Default::default() });
        let mut up = Upcoming::default();
        let recorded = BTreeSet::from(["a"]);
        let rows = up.agenda_rows(&events, &both, &recorded, None);
        assert_eq!(rows.len(), 1);
        assert_eq!(rows[0]["onCalendar"], true);
        assert!(rows[0]["companyId"].is_null() && rows[0].get("id").is_none());
        let _old = up.chosen.insert("b".into(), Some(Home::Company("east".into())));
        let _old = up.meetings.insert("b".into(), Meeting { starts_at:100, attendees:vec![cf::Person::new("guest@example.org","Guest")], ..Default::default() });
        let rows = up.agenda_rows(&events, &both, &recorded, None);
        assert_eq!(rows[0]["companyId"], "east");
        assert_eq!(rows[0]["invited"], "Guest");
        up.meetings.get_mut("b").unwrap().starts_at = 101;
        let rows = up.agenda_rows(&events, &both, &recorded, None);
        assert!(rows[0]["companyId"].is_null());
        assert_eq!(rows[0]["invited"], "");
    }

    #[test]
    fn manual_recording_uses_the_pressed_chat_or_asks_if_it_disappeared() {
        use richos_core::{entity::{EntityId, EntityRegistry}, ledger::Ledger, spine::Spine};
        let dir = tempfile::tempdir().unwrap();
        let mut spine = Spine::new(Ledger::open(dir.path().join("events")).unwrap());
        let ids = ["northwind", "lumen"].map(|id| EntityId::parse(id).unwrap());
        spine.set_entity_registry(EntityRegistry::from_existing_ids(&ids));
        let lumen = spine.create_thread("Other", &ids[1]).unwrap();
        let old = spine.create_thread("Previous", &ids[0]).unwrap();
        spine.switch_thread(&old).unwrap();
        assert_eq!(spine.active_thread(), Some(old.as_str()));
        let press = |thread: Option<String>| serde_json::from_value::<RecordingChat>(
            json!({"company": "lumen", "thread": thread})).unwrap();
        for thread in [None, Some(lumen.clone())] {
            let (filing, here) = press(thread.clone()).filing(&spine);
            assert_eq!(filing.home, Some(Home::Company("lumen".into())));
            assert_eq!(here, thread);
        }
        let ask = |(filing, here): (Filing, Option<String>)| {
            assert_eq!((filing.home.as_ref(), here), (None, None));
            let facts = MeetingFacts { filing: Some(filing), ..Default::default() };
            meeting_notes::write_facts(dir.path(), &facts).unwrap();
            let saved = meeting_notes::read_facts(dir.path()).unwrap().filing.unwrap();
            assert!(!may_guess(&saved, false));
        };
        ask(press(Some(old)).filing(&spine));
        ask(press(Some("missing".into())).filing(&spine));
        spine.set_entity_registry(EntityRegistry::from_existing_ids(&ids[..1]));
        ask(press(None).filing(&spine));
        assert!(may_guess(&Filing::held(None, None), false));
    }

    #[test]
    fn earlier_calls_keep_the_prompt_company_and_explain_no_match() {
        let mut up = Upcoming::default();
        let both = ["a", "b"].map(|id| Company { id:id.into(), name:id.into(), domains:Default::default() });
        let history = History::default();
        let read = |scope: Earlier| {
            let value = scope.selection(&history);
            assert_eq!(value["ids"], json!([]));
            assert!(value["title"].is_null());
            value
        };
        assert_eq!(read(up.earlier(None, &both))["reason"], "There’s no calendar invitation for this call.");
        assert_eq!(read(up.earlier(Some("missing"), &both))["reason"], "The invitation is no longer available.");
        up.meetings.insert("event".into(), Meeting {title:"Sync".into(), ..Default::default()});
        assert_eq!(read(up.earlier(Some("event"), &both))["reason"], "This call isn’t linked to one company.");
        assert_eq!(read(up.earlier(Some("event"), &both[..1]))["company"], "a");
        up.chosen.insert("event".into(), Some(Home::Company("b".into())));
        let weak = read(up.earlier(Some("event"), &both));
        assert_eq!(weak["company"], "b");
        assert_eq!(weak["reason"], "I couldn’t reliably match this invitation to an earlier call.");
        up.chosen.insert("event".into(), Some(Home::Personal));
        assert!(read(up.earlier(Some("event"), &both))["company"].is_null());
    }

    #[test]
    fn filing_moments_empty_recording_has_no_row_and_an_empty_rejoin_keeps_the_first() {
        let root = tempfile::tempdir().unwrap();
        let corpus = root.path();
        let zone = meeting_notes::meeting_zone(corpus, None);
        let first = zone.join("first");
        let second = zone.join("second");
        let mut facts = MeetingFacts { started_at: 1, filing: Some(Filing::default()), ..Default::default() };
        for path in [&first, &second] { std::fs::create_dir_all(path).unwrap(); }
        CallFiling::start_session_dir(corpus, &first, &facts, &BTreeSet::new()).unwrap();
        let saved = cf::read_calls(corpus);
        assert_eq!(saved.calls.len(), 1);
        assert!(!notes_finished(&saved.calls[0]) && saved.calls[0].question.is_none());
        facts.continues = Some("first".into());
        CallFiling::start_session_dir(corpus, &second, &facts, &BTreeSet::new()).unwrap();
        CallFiling::forget_empty(corpus, &second, &facts).unwrap();
        assert_eq!(cf::read_calls(corpus), saved);
        facts.continues = None;
        CallFiling::forget_empty(corpus, &first, &facts).unwrap();
        assert!(cf::read_calls(corpus).calls.is_empty());
    }

    #[test]
    fn filing_moments_keep_one_record_and_one_folder() {
        // Each boundary is also a cold read. The first notes may finish on
        // either side of the rejoin. Exercise each action with a fresh store.
        for (moment, ended, ready, second, closed) in [
            ("first running", false, false, false, false),
            ("first draining", true, false, false, false),
            ("first notes", true, false, false, false),
            ("first ready", true, true, false, false),
            ("second running", true, false, true, false),
            ("second after notes", true, true, true, false),
            ("second ended", true, false, true, true),
            ("second ready", true, true, true, true),
        ] {
            for action in ["guess", "confirm guess", "choose", "change"] {
                let choice = matches!(action, "choose" | "change");
                let change = action == "change";
                let root = tempfile::tempdir().unwrap();
                let corpus = root.path();
                let zone = meeting_notes::meeting_zone(corpus, None);
                let first = zone.join("first");
                let start = |name: &str, at, continues, done| {
                    let dir = zone.join(name);
                    std::fs::create_dir_all(&dir).unwrap();
                    let mut facts = MeetingFacts { started_at: at, continues, event_id: Some("meeting".into()),
                        filing: Some(Filing::held(None, Some(Meeting { starts_at: 1, ..Default::default() }))), ..Default::default() };
                    CallFiling::start_session_dir(corpus, &dir, &facts, &BTreeSet::new()).unwrap();
                    if done {
                        facts.ended_at = at + 1;
                        meeting_notes::write_facts(&dir, &facts).unwrap();
                    }
                    if done && moment != "first draining" {
                        std::fs::write(dir.join(meeting_notes::TRANSCRIPT_FILE), name).unwrap();
                    }
                };
                start("first", 1, None, ended);
                if ready {
                    let mut calls = cf::read_calls(corpus);
                    std::fs::write(first.join(meeting_notes::BRIEF_FILE), "First notes").unwrap();
                    meeting_notes::write_state(&first, &meeting_notes::BriefState { filed: true, ..Default::default() }).unwrap();
                    CallFiling::finish_notes(calls.get_mut("first").unwrap(), false);
                    cf::write_calls(corpus, &calls).unwrap();
                }
                if second { start("second", 3, Some("first".into()), closed); }
                let disk = cf::read_calls(corpus);
                assert_eq!(disk.calls.len(), 1, "{moment}: first session missing or duplicated");
                let rows = CallFiling::filing_view(&[], &disk, &BTreeMap::new(), &BTreeMap::new());
                assert_eq!(rows["calls"].as_array().unwrap().len(), usize::from(ready), "{moment}");
                let mut holds = BTreeMap::<String, usize>::new();
                for dir in meeting_notes::unfinished_sessions(corpus) {
                    let id = meeting_notes::read_facts(&dir).unwrap().continues.unwrap_or_else(|| call_id(&dir));
                    *holds.entry(id).or_default() += 1;
                }
                assert_eq!(holds.get("first").copied().unwrap_or_default(), usize::from(!ready) + usize::from(second));
                let pick = |home: &Home, rung: Rung| {
                    let Some(c) = CallFiling::call_to_move(corpus, "first", home, &rung, &BTreeMap::new()).unwrap() else { return false };
                    let (physical, moved) = CallFiling::place(corpus, &c, home, holds.contains_key("first")).unwrap();
                    for path in moved {
                        CallFiling::write_home(&path, meeting_notes::read_facts(&path).unwrap(), home, &rung, None).unwrap();
                    }
                    CallFiling::save_place(corpus, &c.id, physical, home, &rung, None, None).unwrap();
                    true
                };
                let company = |id: &str| Home::Company(id.into());
                if choice { assert!(pick(&company("acme"), Rung::Chose)); }
                let guess = || pick(&company("other"), Rung::Said { clause: "review".into() });
                assert_eq!(guess(), !choice, "{moment}");
                if change { assert!(pick(&company("lumen"), Rung::Chose)); }
                assert!(!guess());
                let expected = company(if change { "lumen" } else if choice { "acme" } else { "other" });
                let mut calls = cf::read_calls(corpus);
                let call = calls.get_mut("first").unwrap();
                assert_eq!(call.home(), Some(&expected), "{moment}");
                let target = meeting_notes::meeting_zone(corpus, expected.company());
                let physical = if holds.is_empty() { &target } else { &zone };
                assert_eq!(&call.zone, physical);
                // Ask Rich and Open the call use the filed company even
                // before finish_notes or a folder move, including a guess.
                let company = expected.company().unwrap();
                let recording = if second { "second" } else { "first" };
                let access = |id| richos_core::call_history::recording(corpus, Some(id), recording);
                assert!(access(company).is_some(), "{moment} Ask Rich in {company}");
                for other in ["acme", "lumen", "other"] {
                    if other != company { assert!(access(other).is_none(), "{moment} leaked to {other}"); }
                }
                let companies = [Company { id: company.into(), name: company.into(), domains: Default::default() }];
                let mut row = History::read(corpus, &companies).unwrap().calls.remove(0);
                assert!(completed(call) && row.show_filing(call, corpus));
                assert_eq!(row.company.as_deref(), Some(company), "{moment} saved receipt");
                let notes = ready.then_some("First notes");
                assert_eq!(row.brief(corpus, Some(call)).unwrap().as_deref(), notes, "{moment} Open the call in {company}");
                assert_eq!(row.owner_brief(corpus, call).unwrap().as_deref(), notes);
                assert!(row.source_folder(corpus, Some(call), recording).is_ok(), "{moment} source");
                call.thread = Some("ask".into());
                assert!(!CallFiling::finish_notes(call, false));
                cf::write_calls(corpus, &calls).unwrap();
                if action == "confirm guess" {
                    assert!(CallFiling::call_to_move(corpus, "first", &expected, &Rung::Chose, &BTreeMap::new()).unwrap().is_some());
                    CallFiling::save_confirmation(corpus, "first", &expected, String::new()).unwrap();
                    let late = Rung::Said { clause: "another company".into() };
                    assert!(!pick(&Home::Company("lumen".into()), late), "{moment} late guess");
                    let confirmed = cf::read_calls(corpus);
                    assert!(matches!(confirmed.get("first").unwrap().state, CallState::Filed { rung: Rung::Confirmed, .. }));
                }
                let resume = || CallFiling::continued_session(corpus, &cf::read_calls(corpus), None, Some(("meeting",1))).unwrap();
                let (first, original) = resume();
                assert_eq!(first, physical.join("first"));
                assert_eq!(original.thread.as_deref(), Some("ask"), "{moment} {action} chat");
                assert_eq!(original.filing.as_ref().unwrap().home.as_ref(), Some(&expected));
                if !second {
                    let next = physical.join("second");
                    std::fs::create_dir_all(&next).unwrap();
                    // A recorder persists the physical identity in meeting.json.
                    let facts = MeetingFacts { started_at:3, ended_at:4, continues:Some("first".into()),
                        ..meeting_notes::read_facts(&first).unwrap() };
                    CallFiling::start_session_dir(corpus, &next, &facts, &BTreeSet::new()).unwrap();
                    *holds.entry("first".into()).or_default() += 1;
                }
                for name in ["first","second"] {
                    std::fs::write(physical.join(name).join(meeting_notes::TRANSCRIPT_FILE), name).unwrap();
                }
                let latest = meeting_notes::read_facts(&physical.join("second")).unwrap();
                let notes = CallFiling::for_notes(corpus, &first, meeting_notes::joined_facts(std::slice::from_ref(&first), &latest, 0));
                assert_eq!(notes.filing.unwrap().home, Some(expected.clone()), "{moment}");
                assert_eq!(notes.entity.as_deref(), Some(company), "{moment} change check");
                if holds["first"] == 2 {
                    assert!(!Rejoin::last(&mut holds, "first"));
                    assert!(first.is_dir());
                }
                assert!(Rejoin::last(&mut holds, "first"));
                CallFiling::reconcile(corpus, "first").unwrap();
                assert!(CallFiling::reconcile(corpus, "first").unwrap().is_none());
                assert_eq!(resume().0, target.join("first"));
                let saved = richos_core::call_history::recording(corpus, Some(company), "second").unwrap().1;
                assert_eq!(saved.thread.as_deref(), Some("ask"), "{moment} after move");
                assert_eq!(cf::read_calls(corpus).get("first").unwrap().zone, target);
                let parts = meeting_notes::segments(&target.join("first"));
                let (text, missing) = meeting_notes::joined_transcript(&parts);
                assert_eq!((parts.len(), missing), (2, 0));
                assert!(text.contains("first") && text.contains("second"));
            }
        }
    }

    #[test]
    fn rejoin_filing_shows_the_answer_while_the_recorder_keeps_both_paths() {
        let dir = tempfile::tempdir().unwrap();
        let corpus = dir.path();
        let zone = meeting_notes::meeting_zone(corpus, None);
        let first = zone.join("first");
        let second = zone.join("second");
        for (path, at, continues) in [(&first, 1, None), (&second, 3, Some("first".into()))] {
            std::fs::create_dir_all(path).unwrap();
            meeting_notes::write_facts(path, &MeetingFacts {
                started_at: at, ended_at: at + 1, continues, filing: Some(Filing::held(None, None)),
                ..Default::default()
            }).unwrap();
        }
        std::fs::write(first.join(meeting_notes::BRIEF_FILE), "First notes").unwrap();
        std::fs::write(first.join(meeting_notes::TRANSCRIPT_FILE), "First half").unwrap();
        let calls: Calls = serde_json::from_value(json!({"calls": [{
            "id": "first", "title": "Review", "starts_at": 1, "zone": zone,
            "state": {"state": "held"}, "notes_ready": true, "question": "where"
        }]})).unwrap();
        cf::write_calls(corpus, &calls).unwrap();
        let companies = ["acme", "other"].map(|id| Company { id:id.into(), name:id.into(), domains:Default::default() });
        let choose = |id: &str| {
            let home = Home::Company(id.into());
            let rung = Rung::Answered { phone: false };
            let call = CallFiling::call_to_move(corpus, "first", &home, &rung, &BTreeMap::new()).unwrap().unwrap();
            let (physical, _) = CallFiling::place(corpus, &call, &home, true).unwrap();
            CallFiling::save_place(corpus, &call.id, physical, &home, &rung, None, None).unwrap();
            let calls = cf::read_calls(corpus);
            let view = CallFiling::filing_view(&companies, &calls, &BTreeMap::new(), &BTreeMap::new());
            let shown = &view["calls"][0];
            assert_eq!(shown["company"]["id"], id);
            assert!(shown["moving"].is_null());
            let call = calls.get("first").unwrap();
            assert!(call.question.is_none());
            let mut late = call.clone();
            assert!(!CallFiling::finish_notes(&mut late, false));
            assert_eq!(late, *call);
            assert!(call.zone.join("second").is_dir(), "the recorder lost its path");
            let mut row = History::read(corpus, &companies).unwrap().calls.remove(0);
            assert!(row.show_filing(call, corpus));
            assert_eq!(row.company.as_deref(), Some(id));
            if row.facts.entity != row.company {
                assert_eq!(row.brief(corpus, Some(call)).unwrap().as_deref(), Some("First notes"));
                assert_eq!(row.owner_brief(corpus, call).unwrap().as_deref(), Some("First notes"));
            }
        };
        choose("acme");
        choose("other");
        choose("acme");

        std::fs::write(second.join(meeting_notes::TRANSCRIPT_FILE), "Second half").unwrap();
        let (joined, missing) = meeting_notes::joined_transcript(&meeting_notes::segments(&first));
        assert_eq!(missing, 0);
        assert!(joined.contains("First half") && joined.contains("Second half"));
        let destination = meeting_notes::meeting_zone(corpus, Some("acme"));
        std::fs::create_dir_all(&destination).unwrap();
        let collision = destination.join("second");
        std::fs::write(&collision, "unrelated").unwrap();
        let saved = cf::read_calls(corpus);
        assert!(CallFiling::reconcile(corpus, "first").is_err());
        assert_eq!(cf::read_calls(corpus).get("first"), saved.get("first"));
        assert!(first.is_dir() && second.is_dir());
        assert_eq!(std::fs::read_to_string(&collision).unwrap(), "unrelated");
        std::fs::remove_file(collision).unwrap();

        // Relaunch has no recording holds or other in-memory state.
        CallFiling::reconcile(corpus, "first").unwrap().unwrap();
        let current = destination.join("first");
        assert_eq!(meeting_notes::joined_transcript(&meeting_notes::segments(&current)), (joined, 0));
        let calls = cf::read_calls(corpus);
        let call = calls.get("first").unwrap();
        assert_eq!(call.zone, destination);
        let row = History::read(corpus, &companies).unwrap().calls.remove(0);
        assert_eq!(row.brief(corpus, Some(call)).unwrap().as_deref(), Some("First notes"));

        // Moving back to the physical company leaves nothing to do on release.
        choose("other");
        choose("acme");
        assert!(CallFiling::reconcile(corpus, "first").unwrap().is_none());
        assert!(current.is_dir());
    }

    #[test]
    fn a_guess_finishing_after_his_move_leaves_the_call_where_he_put_it() {
        let dir = tempfile::tempdir().unwrap();
        let corpus = dir.path();
        let mut calls: Calls = serde_json::from_value(json!({"calls": [{
            "id": "call", "title": "Review", "starts_at": 1, "zone": corpus,
            "state": {"state": "held"}, "notes_ready": true
        }]})).unwrap();
        cf::write_calls(corpus, &calls).unwrap();

        let (started, waiting) = std::sync::mpsc::channel();
        let (release, guess) = std::sync::mpsc::channel();
        let root = corpus.to_owned();
        let pending = std::thread::spawn(move || {
            let to = Home::Company("other".into());
            let rung = Rung::Said { clause: "the review".into() };
            assert!(CallFiling::call_to_move(&root, "call", &to, &rung, &BTreeMap::new()).unwrap().is_some());
            let moving = BTreeMap::from([("call".into(), Home::Company("acme".into()))]);
            assert!(CallFiling::call_to_move(&root, "call", &to, &rung, &moving).unwrap().is_none());
            started.send(()).unwrap();
            guess.recv().unwrap();
            CallFiling::call_to_move(&root, "call", &to, &rung, &BTreeMap::new()).unwrap()
        });

        waiting.recv().unwrap();
        let home = Home::Company("acme".into());
        let rung = Rung::Moved { from: "RichBrief".into() };
        let mut call = CallFiling::call_to_move(corpus, "call", &home, &rung, &BTreeMap::new()).unwrap().unwrap();
        call.state = CallState::Filed { home, rung };
        calls.upsert(call);
        cf::write_calls(corpus, &calls).unwrap();
        release.send(()).unwrap();
        assert_eq!(pending.join().unwrap(), None, "the late guess must not start another move");
    }

    #[test]
    fn a_call_being_filed_holds_the_update_until_it_is_filed() {
        let jobs = Arc::new(());
        let (started, filing) = std::sync::mpsc::channel();
        let (finish, finished) = std::sync::mpsc::channel::<()>();
        file_in_background(jobs.clone(), move || {
            started.send(()).unwrap();
            finished.recv().unwrap();
        });
        // The notes job that started the filing has ended; the filing runs on.
        filing.recv_timeout(std::time::Duration::from_secs(10)).unwrap();
        assert_eq!(Arc::strong_count(&jobs), 2, "an update may restart RichOS while the call is being filed");
        finish.send(()).unwrap();
        let deadline = std::time::Instant::now() + std::time::Duration::from_secs(10);
        while Arc::strong_count(&jobs) > 1 && std::time::Instant::now() < deadline {
            std::thread::sleep(std::time::Duration::from_millis(5));
        }
        assert_eq!(Arc::strong_count(&jobs), 1, "the hold outlived the filing");
    }

    #[test]
    fn a_call_on_no_calendar_takes_the_title_its_notes_give_it() {
        let dir = tempfile::tempdir().unwrap();
        std::fs::write(dir.path().join(meeting_notes::BRIEF_FILE), "**Supplier terms · 7 December 2026**\n\n**Decisions:** None recorded.\n").unwrap();
        assert_eq!(brief_title(dir.path()).as_deref(), Some("Supplier terms"));
        assert_eq!(call_id(&dir.path().join("2026-12-07T09-30-00Z--system--call")), "2026-12-07T09-30-00Z--system--call");
    }

    /// Review rv-20261211T024857Z-9101bd54-ce8e #1: a company chosen on a no-calendar prompt that
    /// went away without notes never files the next, unrelated call; Take Notes keeps it.
    #[test]
    fn a_choice_on_a_prompt_that_went_away_never_files_the_next_call() {
        let borealis = Home::Company("borealis".into());
        let mut up = Upcoming::default();
        up.chosen.insert(UNSCHEDULED.into(), Some(borealis.clone()));
        up.prompt_closed(None, false);
        assert_eq!(up.planned(None), (Filing::held(None, None), false));
        up.chosen.insert("event-1".into(), Some(borealis.clone()));
        up.prompt_closed(Some("event-1"), false);
        assert_eq!(up.planned(Some("event-1")).0.home, None);
        up.chosen.insert(UNSCHEDULED.into(), Some(borealis.clone()));
        up.prompt_closed(None, true);
        assert_eq!(up.planned(None), (Filing { home: Some(borealis), rung: Some(Rung::Chose), two: None, meeting: None }, true));
    }

    #[test]
    fn the_question_says_the_time_as_a_clock_does() {
        let line = clock_line(1_797_000_000_000);
        assert!(line.ends_with(" AM") || line.ends_with(" PM"), "{line}");
        let (hour, minute) = line.split_once(' ').unwrap().0.split_once(':').unwrap();
        assert!((1..=12).contains(&hour.parse::<u32>().unwrap()) && minute.len() == 2);
    }
}

#[cfg(test)]
mod search_tests {
    use super::*;

    #[test]
    fn call_history_search_reads_only_current_notes_in_the_same_home() {
        use std::fs;
        let root = tempfile::tempdir().unwrap();
        let corpus = root.path();
        let folder = meeting_notes::meeting_zone(corpus, None).join("session");
        fs::create_dir_all(&folder).unwrap();
        meeting_notes::write_facts(&folder, &MeetingFacts { started_at: 1, ended_at: 2, ..Default::default() }).unwrap();
        let row = History::read(corpus, &[]).unwrap().calls.pop().unwrap();
        let brief = folder.join(meeting_notes::BRIEF_FILE);
        let mut cache = SearchBrief::default();
        assert_eq!(search_brief(&row, corpus, None, &mut cache), Some(""));
        fs::write(&brief, "January 04").unwrap();
        assert_eq!(search_brief(&row, corpus, None, &mut cache), Some("January 04"));
        fs::write(folder.join("corrected"), "January 14").unwrap();
        fs::rename(folder.join("corrected"), &brief).unwrap();
        assert_eq!(search_brief(&row, corpus, None, &mut cache), Some("January 14"));
        fs::rename(&folder, corpus.join("moved")).unwrap();
        assert_eq!(search_brief(&row, corpus, None, &mut cache), None);
    }

    #[test]
    fn call_history_search_combines_title_people_date_and_current_note() {
        use chrono::TimeZone;
        let time = chrono::Local.with_ymd_and_hms(2026, 9, 15, 9, 30, 0).unwrap();
        let row = json!({"title":"Operations weekly", "companyName":"Example", "startsAt":time.timestamp_millis()});
        let people = [cf::Person::new("j@example.test","Jane Mason")];
        let hit = |query, note| call_matches(&call_search_text(&row, &people, note), &richos_search::query::parse(query));
        assert!(!hit("January 4", "Deadline January 14"));
        assert!(!hit("obsolete", search_body("**Obsolete · September 15**\nConfirmed.")));
        assert!(hit("Operations launch sep", "Launch in Q4."));
        assert!(hit("Jane example 2026-09-15", ""));
        assert!(hit("mas Sep 15", ""));
        assert!(!hit("launch operations", "Moved to Q4."));
        assert!(!hit("secret", "`meeting-source secret 2 01:05`"));
        assert!(hit("\"firm date\"", "firm date"));
        assert!(!hit("\"firm date\"", "firm but no date"));
        assert!(!hit("   ", "something"));
    }
}
