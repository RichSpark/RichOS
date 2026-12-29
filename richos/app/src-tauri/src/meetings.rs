//! **Meeting notes in the app** (Granola PRD V4, richos-hq
//! `docs/prds/2026-10-12-granola-replacement.md`; the CEO's chosen design, round 25.1).
//!
//! The decision of what to do lives in `richos_core::meeting::MeetingMonitor` (pure, unit-tested).
//! This module is its edges, and only those:
//!
//! - **The watcher**: `richos-companion watch`, started at launch, excluding this app's own
//!   microphone use (voice, dictation). Its lines go to the monitor. It exits when the pipe this
//!   module holds closes, so it never outlives the app; if it ends by itself (EOF, a positive
//!   signal) it is started again, never assumed alive from silence.
//! - **The clock**: one tick a second, which is how a call's end is noticed after the grace interval.
//! - **The panel**: the floating window (`ui/meeting-panel.html`) at the top right of the display,
//!   over the meeting app, never taking the keyboard: the prompt, the voice bar, the recording
//!   indicator, a problem beside the call.
//! - **The capture**: `richos-companion capture --json`, started on the one click, stopped with
//!   SIGINT when the call ends (or on Stop). Its JSON lines say when it is really recording, and
//!   any failure, so the app can say so instead of leaving it on stderr. Its own pid is excluded
//!   from the monitor: RichOS holding the microphone is never "the call". Like the watcher, it
//!   holds a pipe from this app (`--end-with-stdin`): when RichOS quits, is relaunched for an
//!   update or crashes, the pipe closes and the recorder finishes its files itself. Its
//!   `meeting.json` is written the moment it starts, so the next launch finds a recording cut
//!   short and still makes its notes ([`quit`], [`meeting_notes::cut_short`]).
//!
//! What happens to a finished recording (transcript, notes, the brief through Rich) is
//! [`Meetings::recording_closed`]'s job.

mod beside;
mod richmeet;
mod apple;
mod calendar;
mod calendar_store;
pub mod calendar_review;
pub mod gaps;
pub mod retry;
pub mod saved;
pub mod notices;
mod briefing;
pub(crate) use briefing::preparation_status;
mod prefix;
pub mod checks;
pub mod source;
pub mod inline;

use crate::call_filing_host::{call_id, recorded_filing, CallFiling, RecordingChat, Rejoin};
use crate::dictation::appkit::{self, Win};
use richos_core::meeting::{parse_watch_line, Action, EndReason, Input, MeetingMonitor, PromptKind, WatchLine};
use richos_core::ledger::AttentionTier;
use richos_core::meeting_calendar::{self, CalendarMeeting};
use richos_core::call_filing::{self as call_filing, Filing, Home};
use richos_core::meeting_notes::{self, meeting_zone, BriefState, MeetingFacts, NextStep, SavedRetry};
use richos_core::util::now_millis;
use richos_voice::dictation_bar::Rect;
use serde::{Deserialize, Serialize};
use std::collections::BTreeMap;
use std::io::{BufRead, BufReader, Read};
use std::os::unix::process::CommandExt;
use std::path::{Path, PathBuf};
use std::process::{Child, ChildStdin, Command, ExitStatus, Stdio};
use std::sync::{mpsc, Arc, Mutex};
use std::time::{Duration, Instant};
use tauri::{AppHandle, Emitter, Manager, WebviewUrl, WebviewWindowBuilder};

/// The floating panel's window label, and the events its page and the main window listen to.
pub const PANEL: &str = "meeting-panel";
pub const EVENT_PANEL: &str = "meeting-panel";
pub const EVENT_STATE: &str = "meeting-state";
/// The voice bar's level, about 20 a second while the bar is up: `{"rms": .., "peak": ..}`.
pub const EVENT_LEVEL: &str = "meeting-level";

/// One calendar sync pass is bounded, so a stuck network never holds the next one back.
const CALENDAR_SYNC_DEADLINE: Duration = Duration::from_secs(3 * 60);
/// Allow time for the existing browser consent and token exchange.
const CALENDAR_RECONNECT_DEADLINE: Duration = Duration::from_secs(6 * 60);
/// A meeting's transcription is bounded (whisper on Apple silicon measured 249 s for a 92-minute
/// channel, `config.js`; two channels of an hour stay well inside this).
const TRANSCRIBE_DEADLINE: Duration = Duration::from_secs(60 * 60);
/// Let a nearly complete live chunk finish. The final pass recovers anything still missing.
const LIVE_TRANSCRIPTION_DRAIN: Duration = Duration::from_secs(3);
const LIVE_EXCERPT_DEADLINE: Duration = Duration::from_secs(30);
/// Keep the saved recording waiting for setup for a bounded time.
const MODEL_WAIT: Duration = Duration::from_secs(5 * 60);
/// One brief attempt (a bug report's is 90 s; an hour of transcript needs longer).
const BRIEF_DEADLINE: Duration = Duration::from_secs(5 * 60);
/// Between failed brief attempts (PRD V4: up to three attempts per session).
const RETRY_AFTER: [Duration; 2] = [Duration::from_secs(30), Duration::from_secs(120)];
/// How long a quit waits for a running recorder to finish its files (its SIGINT finish drains,
/// flushes and rewrites `session.json`: one pump and one fsync).
const QUIT_CLOSE_WAIT: Duration = Duration::from_secs(3);
/// How long a launch waits for a previous launch's recorder to close before making its notes.
const RECORDER_CLOSE_WAIT: Duration = Duration::from_secs(10);

/// The panel's place on the display (round 25.1: `top:35px;right:14px` under a 25px menu bar):
/// its right edge 14 points in from the display's visible right, its top 10 below the menu bar.
/// The page reports its box with the room for its shadow (`meeting-panel.js` `PAD`), so these are
/// the WINDOW's offsets: the panel sits 10 in from the window's right and 6 down from its top.
const PANEL_RIGHT_INSET: f64 = 14.0 - 10.0;
const PANEL_TOP_INSET: f64 = 10.0 - 6.0;

/// What the panel shows. Serialized for `meeting-panel.js` `render`.
#[derive(Debug, Clone, PartialEq, Serialize)]
#[serde(tag = "view", rename_all = "kebab-case")]
pub enum PanelView {
    Hidden,
    Comparison { #[serde(skip)] receipt: Option<Box<PanelView>> },
    Missed { starts:Vec<u64> },
    Retained {
        call: String, company: Option<String>,
        #[serde(rename="startedAt")]
        started_at:u64,
        #[serde(rename="stoppedAt")]
        stopped_at:u64,
    },
    Saved {
        call: String,
        company: Option<String>,
        #[serde(skip)]
        session: String,
        ready: bool,
        failed: bool,
    },
    /// `filing`: the company line under "Starts in 1 minute." (round 146), absent with one company.
    Prompt { title: String, sub: Option<String>, filing: Option<serde_json::Value> },
    Starting,
    Recording {
        #[serde(rename = "startedAt")]
        started_at: u64,
        note: Option<String>,
        /// The microphone gives no sound: shown in the note's place, and the panel does not fold.
        #[serde(skip_serializing_if = "Option::is_none")]
        warning: Option<String>,
        /// "Recording for" and the company, in the part that folds away (round 146).
        filing: Option<serde_json::Value>,
    },
    /// The company question for a held call, once its notes are ready (round 146, "The question").
    Ask { question: serde_json::Value },
    Failed {
        #[serde(rename = "startedAt")]
        started_at: u64,
        #[serde(rename = "stoppedAt")]
        stopped_at: u64,
        saved: bool,
    },
}

/// Keep an explicit Proactive selection distinct from accepting the default.
#[derive(Clone, Copy, Debug, Default, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "kebab-case")]
pub enum HelpLevel {
    OnDemand,
    QuietlyProactive,
    #[default]
    Proactive,
}

impl HelpLevel {
    pub fn prepares(self) -> bool { self == Self::QuietlyProactive || self.briefs() }
    pub fn briefs(self) -> bool { self == Self::Proactive }
}

pub fn help_level(app: &AppHandle) -> HelpLevel {
    meetings(app).ok().and_then(|m| m.inner.lock().ok()?.help.choice).unwrap_or_default()
}

#[derive(Default, Clone, Copy, Debug, PartialEq, Eq, Serialize, Deserialize)]
#[serde(default, rename_all = "camelCase")]
struct Help {
    choice: Option<HelpLevel>,
    comparison_seen: bool,
    calendar_off: bool,
    calendar_slot: u64,
    calendar_private: bool,
    calendar_reselect_apple: bool,
    calendar_can_edit: bool,
    calendar_edit_granted: bool,
    #[serde(skip_serializing_if = "Option::is_none")]
    apple_resume: Option<calendar::AppleResume>,
    count_after: u64,
    count_shown: Option<u64>,
}

impl Help {
    fn show_apple_reselection(self) -> bool {
        self.calendar_reselect_apple && !self.calendar_off
    }
}

fn save_preferences(marker: &Path, seen: bool, paused: bool, help: Help) -> std::io::Result<()> {
    let body = serde_json::json!({"systemAudioSeen":seen,"paused":paused,"help":help});
    let temp = marker.with_extension("json.new");
    std::fs::write(&temp, format!("{body}\n"))?;
    std::fs::rename(temp, marker)
}

/// What the main window shows about meeting notes (Settings rows, the paused chip, the quiet
/// status in the conversation).
#[derive(Debug, Clone, Serialize)]
pub struct MeetingState {
    #[serde(rename = "helpLevel")]
    pub help_level: HelpLevel,
    #[serde(rename = "helpChoice")]
    pub help_choice: Option<HelpLevel>,
    #[serde(rename = "automaticPreparation")]
    pub automatic_preparation: bool,
    #[serde(rename="unansweredCount")]
    pub unanswered_count: usize,
    pub available: bool,
    pub paused: bool,
    pub recording: bool,
    #[serde(rename = "audioBusy")]
    pub audio_busy: bool,
    pub conversation: Option<serde_json::Value>,
    pub review: Option<serde_json::Value>,
    #[serde(rename = "startedAt")]
    pub started_at: Option<u64>,
    /// "preparing", "transcript-failed", "notes-failed", or none.
    pub processing: Option<String>,
    #[serde(rename = "notesReady")]
    pub notes_ready: Option<SavedRetry>,
    #[serde(rename = "retryTurns")]
    pub retry_turns: Vec<String>,
    #[serde(rename = "calendarRecovery")]
    pub calendar_recovery: Vec<CalendarNotice>,
    #[serde(rename = "calendarAccounts")]
    pub calendar_accounts: Vec<String>,
    #[serde(rename = "calendarSetup")]
    pub calendar_setup: calendar::Setup,
    #[serde(rename = "calendarVendor")]
    pub calendar_vendor: Option<String>,
    #[serde(rename = "appleCalendarPermission", skip_serializing_if = "Option::is_none")]
    pub apple_calendar_permission: Option<&'static str>,
    #[serde(rename = "calendarOff")]
    pub calendar_off: bool,
    #[serde(rename = "calendarConnect")]
    pub calendar_connect: calendar::Connection,
    #[serde(rename = "returnToCalendar", skip_serializing_if = "std::ops::Not::not")]
    pub return_to_calendar: bool,
    #[serde(rename = "calendarManaged")]
    pub calendar_managed: bool,
    #[serde(rename = "calendarReselectApple")]
    pub calendar_reselect_apple: bool,
    #[serde(rename = "calendarCanEdit")]
    pub calendar_can_edit: bool,
    #[serde(rename = "calendarEditGranted")]
    pub calendar_edit_granted: bool,
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize)]
pub struct CalendarAccount {
    vendor: String,
    account: String,
}

#[derive(Debug, Clone, Serialize)]
pub struct CalendarNotice {
    #[serde(flatten)]
    account: CalendarAccount,
    reconnecting: bool,
    failed: bool,
    #[serde(rename = "authorizationUrl", skip_serializing_if = "Option::is_none")]
    authorization_url: Option<String>,
}

#[derive(Deserialize)]
#[serde(rename_all = "camelCase")]
struct CalendarSyncStatus {
    calendar_recovery: Option<Vec<String>>,
    calendar_instances: Option<Vec<String>>,
}

#[derive(Deserialize)]
#[serde(rename_all = "camelCase")]
struct CalendarConsentStatus {
    authorization_url: String,
}

fn calendar_sign_in_address(vendor: &str, line: &[u8]) -> Option<String> {
    let report = serde_json::from_slice::<CalendarConsentStatus>(line).ok()?;
    let url = tauri::Url::parse(&report.authorization_url).ok()?;
    if url.scheme() != "https" || !url.username().is_empty() || url.password().is_some() || url.port().is_some() {
        return None;
    }
    let trusted = match (vendor, url.host_str()) {
        ("google", Some("accounts.google.com")) => url.path() == "/o/oauth2/v2/auth",
        ("microsoft", Some("login.microsoftonline.com")) => {
            url.path().trim_start_matches('/').split_once('/')
                .is_some_and(|(tenant, route)| !tenant.is_empty() && route == "oauth2/v2.0/authorize")
        }
        _ => false,
    };
    trusted.then_some(report.authorization_url)
}

/// Read one bounded line as soon as the child writes it.
fn run_bounded_line(command: Command, deadline: Duration, on_status: impl FnOnce(&[u8]) + Send + 'static) -> Result<(ExitStatus, Vec<u8>), String> {
    run_until(command, deadline, || true, on_status)
}

fn run_until(
    mut command: Command,
    deadline: Duration,
    active: impl Fn() -> bool,
    on_status: impl FnOnce(&[u8]) + Send + 'static,
) -> Result<(ExitStatus, Vec<u8>), String> {
    if !active() { return Err("canceled".into()); }
    command.process_group(0);
    let mut child = command.spawn().map_err(|e| e.to_string())?;
    let output = child.stdout.take().map(|stdout| std::thread::spawn(move || {
        let mut bytes = Vec::new();
        // A busy fifteen-minute excerpt can exceed the old single-minute limit.
        BufReader::new(stdout.take(1024 * 1024)).read_until(b'\n', &mut bytes)?;
        on_status(&bytes);
        Ok::<_, std::io::Error>(bytes)
    }));
    let started = std::time::Instant::now();
    let result = loop {
        match child.try_wait() {
            Ok(Some(status)) => break Ok(status),
            Ok(None) if started.elapsed() < deadline && active() => std::thread::sleep(Duration::from_millis(250)),
            Ok(None) => {
                // The command owns this group, including any local decoder.
                unsafe { libc::killpg(child.id() as i32, libc::SIGKILL) };
                logged("reaping the bounded command", child.wait());
                break Err(if active() { "the command took too long" } else { "canceled" }.into());
            }
            Err(e) => {
                logged("stopping the bounded command", child.kill());
                logged("reaping the bounded command", child.wait());
                break Err(e.to_string());
            }
        }
    };
    let bytes = match output {
        Some(reader) => reader.join().map_err(|_| "command output reader stopped".to_string())?
            .map_err(|e| e.to_string())?,
        None => Vec::new(),
    };
    Ok((result?, bytes))
}

/// One recording, from the click to its closed session.
#[derive(Debug, Clone)]
struct CaptureRun {
    pid: u32,
    started_at: u64,
    title: Option<String>,
    event_id: Option<String>,
    manual: bool,
    zone: PathBuf,
    entity: Option<String>,
    thread: Option<String>,
    /// A rejoin's recording: the meeting's first recording's folder name ([`capture_scope`]).
    continues: Option<String>,
    /// Where this call goes, frozen when recording started; only his choice changes it after.
    filing: Filing,
    /// The session directory, once the capture says where it is writing.
    dir: Option<PathBuf>,
    /// The capture reported `started`: audio is really being written.
    recording: bool,
    live_unavailable: bool,
    retry_after: Option<(u64, u64)>,
    stalled: bool,
    stop: Option<EndReason>,
    receipt: Option<u64>,
    /// A side that stalled during the recording, in the capture's own words: the notes must say
    /// the capture is partial instead of reading as complete (PRD V4).
    warnings: Vec<String>,
    /// The recorder's stdin. Held for as long as the recorder runs: it closes with this app,
    /// however the app ends, and the recorder then finishes its files by itself.
    _stdin: Option<Arc<ChildStdin>>,
}

impl CaptureRun {
    fn call_id(&self) -> Option<&str> {
        self.continues.as_deref().or_else(|| self.dir.as_deref()?.file_name()?.to_str())
    }

    fn show_choice(&mut self, home: &Home, rung: &call_filing::Rung) {
        self.entity = home.company().map(str::to_owned);
        self.filing.home = Some(home.clone());
        self.filing.rung = Some(rung.clone());
        self.filing.two = None;
        self.thread = None;
    }

    fn ask_allowed(&self, corpus: &Path, company: &str) -> bool {
        if self.entity.as_deref() != Some(company) { return false; }
        let Some(dir) = &self.dir else { return false };
        richos_core::call_history::recording(corpus, Some(company), &call_id(dir))
            .is_some_and(|(path, facts)| path == *dir && facts.thread == self.thread)
    }

    fn live_scope(&self, entity: &str, thread: &str, request_at: u64) -> Option<(PathBuf, PathBuf)> {
        if self.recording && self.stop.is_none() && request_at >= self.started_at
            && self.entity.as_deref() == Some(entity) && self.thread.as_deref() == Some(thread)
        {
            self.dir.clone().map(|dir| (dir, self.zone.clone()))
        } else {
            None
        }
    }

    /// The first microphone audio clears the initial access suspicion. An actual gap in channel
    /// delivery stays in the record even if that channel later recovers.
    fn update_capture_warning(&mut self, event: &serde_json::Value, message: &str) -> bool {
        let before = self.warnings.len();
        if let Some(cleared) = event["clearsWarning"].as_str() {
            self.warnings.retain(|warning| warning != cleared);
        }
        let cleared = self.warnings.len() != before;
        // A warning about another input takes the former input's place.
        if event["stalled"].as_bool() == Some(true) && !message.is_empty() {
            self.warnings.push(message.to_owned());
            return true;
        }
        cleared
    }

    /// What the app knows about this recording, as `meeting.json` holds it. `ended_at` 0: the
    /// recording has not ended yet (written at its start, so a quit or crash leaves it findable).
    fn facts(&self, ended_at: u64) -> MeetingFacts {
        // A session describes the actual on-disk zone. The current answer
        // lives on the call, even if warnings rewrite this file later.
        let entity = meeting_notes::zone_company(&self.zone).map(str::to_owned);
        let mut filing = self.filing.clone();
        if filing.home.as_ref().and_then(Home::company) != entity.as_deref() {
            filing.home = entity.clone().map(Home::Company);
            filing.rung = None;
        }
        MeetingFacts {
            title: self.title.clone(),
            event_id: self.event_id.clone(),
            date_line: date_line(self.started_at),
            started_at: self.started_at,
            ended_at,
            // Finish meeting is the normal end of a meeting, never "stopped early" (PRD line 33).
            stopped_early: false,
            manual: self.manual,
            thread: self.thread.clone().filter(|_| self.entity == entity),
            entity,
            warnings: self.warnings.clone(),
            continues: self.continues.clone(),
            filing: Some(filing),
        }
    }

    /// A calendar meeting's recording, once it has its session folder: where a rejoin's goes.
    fn continued(&self) -> Option<(String, Continued)> {
        match (&self.event_id, &self.dir, self.manual) {
            (Some(e), Some(dir), false) => Some((e.clone(), Continued { first: dir.clone(), zone: self.zone.clone(), entity: self.entity.clone(), thread: self.thread.clone(), filing: self.filing.clone() })),
            _ => None,
        }
    }
}

/// The recording running was a calendar meeting it started before it was known
/// ([`Action::Recognized`]): it takes the meeting's title and event, and is that meeting's first
/// recording, so a rejoin continues its notes in its company and conversation
/// (rv-20261014T132419Z-a81de6d6-6891 #1).
fn recognized(run: &mut CaptureRun, continued: &mut BTreeMap<String, Continued>, title: &str, event_id: &str) {
    if run.manual || run.event_id.is_some() {
        return;
    }
    run.title.get_or_insert_with(|| title.to_string());
    run.event_id = Some(event_id.to_string());
    if let Some((e, first)) = run.continued() {
        continued.entry(e).or_insert(first);
    }
}

/// A calendar meeting recorded this launch: where its first recording went. A rejoin's recording
/// goes there too and continues its notes ([`capture_scope`]).
#[derive(Debug, Clone, PartialEq)]
struct Continued {
    /// The first recording's session folder.
    first: PathBuf,
    zone: PathBuf,
    entity: Option<String>,
    thread: Option<String>,
    filing: Filing,
}

// The launch cache identifies the call, never its current location. After
// restart require the exact calendar occurrence, not just a recurring ID.
fn continuation(corpus: &Path, cached: Option<Continued>, event: Option<(&str, u64)>) -> Option<Continued> {
    if cached.is_none() && event.is_none() { return None; }
    let id = cached.as_ref().map(|k| call_id(&k.first));
    let calls = call_filing::read_calls(corpus);
    let known = CallFiling::continued_session(corpus, &calls, id.as_deref(), event)
        .map(|(first, facts)| Continued {
            zone: first.parent().unwrap_or(corpus).to_owned(), first,
            entity: facts.entity, thread: facts.thread, filing: facts.filing.unwrap_or_default(),
        });
    known.or_else(|| cached.filter(|_| id.as_ref().is_some_and(|key| calls.get(key).is_none())))
}

/// Where a recording goes: its zone, company and conversation, and the first recording's folder
/// name when it continues a meeting.
#[derive(Debug, Clone, PartialEq)]
struct Scope {
    zone: PathBuf,
    entity: Option<String>,
    thread: Option<String>,
    continues: Option<String>,
}

/// A rejoin of a meeting already recorded this launch (`known`) goes where its first recording
/// went, in that company and conversation whatever the conversation is now, and continues that
/// meeting's notes (rv-20261014T124853Z-b9f32acd-a19d #3: it started new notes, and a company or
/// conversation switched during the break took the rest of the meeting elsewhere). Any other
/// recording goes to the conversation's company at its start.
fn capture_scope(known: Option<&Continued>, active: impl FnOnce() -> (Option<String>, Option<String>), corpus: impl FnOnce() -> PathBuf) -> Scope {
    if let Some(k) = known {
        return Scope { zone: k.zone.clone(), entity: k.entity.clone(), thread: k.thread.clone(), continues: k.first.file_name().map(|n| n.to_string_lossy().into_owned()) };
    }
    let (entity, thread) = active();
    Scope { zone: meeting_zone(&corpus(), entity.as_deref()), entity, thread, continues: None }
}

/// The recorder with this pid, out of the current slot or the ones still finishing after a
/// stop, and whether it was the current one. A stopped recorder drains for seconds after its
/// SIGINT, and the next call's prompt can be answered inside them: its lines and its exit must
/// still find it, and must not touch the recording that started meanwhile.
fn take_run(capture: &mut Option<CaptureRun>, draining: &mut Vec<CaptureRun>, pid: u32) -> Option<(CaptureRun, bool)> {
    if capture.as_ref().is_some_and(|c| c.pid == pid) {
        return capture.take().map(|run| (run, true));
    }
    let i = draining.iter().position(|r| r.pid == pid)?;
    Some((draining.remove(i), false))
}

struct Interrupted {
    started: u64,
    stopped: u64,
    previous: Option<Continued>,
    filing: Filing,
    thread: Option<String>,
}

fn recording_start(
    retry: Option<&Interrupted>, press: Option<&RecordingChat>, view: &impl richos_core::read_view::SpineView,
    resolve: impl FnOnce() -> Option<(Filing, Option<String>)>,
) -> Option<(Filing, Option<String>)> {
    // A failed start may have come from the panel without a named chat. Even
    // then the filing was decided once, before the user switched windows.
    if let Some(failed) = retry {
        return Some(RecordingChat::retry(&failed.filing, failed.thread.clone(), view));
    }
    press.map(|chat| chat.filing(view)).or_else(resolve)
}

impl Interrupted {
    fn before_start(now: u64, filing: Filing, thread: Option<String>) -> Self {
        Self { started: now, stopped: now, previous: None, filing, thread }
    }
}

impl CaptureRun {
    fn interrupted(&self, saved: bool, started: u64, stopped: u64) -> Interrupted {
        Interrupted { started, stopped, previous: self.resume_after_failure(saved),
            filing: self.filing.clone(), thread: self.thread.clone() }
    }

    fn resume_after_failure(&self, saved: bool) -> Option<Continued> {
        // A retry can fail before the companion even supplies a folder.
        if self.continues.is_some() {
            return Some(self.resume_at(&self.zone));
        }
        self.dir.as_deref().filter(|_| saved).map(|dir| self.resume_at(dir))
    }

    fn resume_at(&self, dir: &Path) -> Continued {
        let first = self.continues.as_ref().map_or_else(|| dir.to_owned(), |id| self.zone.join(id));
        Continued { first, zone:self.zone.clone(), entity:self.entity.clone(), thread:self.thread.clone(), filing:self.filing.clone() }
    }
}

struct Inner {
    monitor: MeetingMonitor,
    view: PanelView,
    /// The recording now running (Settings' Stop, the voice bar), if any.
    capture: Option<CaptureRun>,
    // The retry belongs to this failed recording only, even for an unscheduled call.
    retry_capture: Option<Interrupted>,
    /// Recorders told to stop that are still finishing their files ([`take_run`]).
    draining: Vec<CaptureRun>,
    processing: Option<String>,
    // The notes worker is serial. Only its own call can show “notes being written”.
    writing: Option<String>,
    notes_ready: Option<SavedRetry>,
    retry_turns: BTreeMap<String, PathBuf>,
    /// Holding this keeps the watcher's stdin open; dropping it ends the watcher.
    watcher_stdin: Option<ChildStdin>,
    watcher_pid: Option<u32>,
    /// A capture has shown the System Audio Recording grant exists (sound came through its tap).
    /// Only then may the voice bar read the call's level: starting a tap before he has decided
    /// would put the permission dialog up from a prompt he declined.
    system_audio_seen: bool,
    /// The voice bar's level reader (`richos-companion level`) while the bar is up.
    level: Option<LevelRun>,
    /// The synced calendar's meetings that may prompt, as of the last refresh.
    calendar: Vec<CalendarMeeting>,
    connect: calendar::Connection,
    return_to_calendar: bool,
    calendar_accounts: Vec<String>,
    calendar_vendor: Option<String>,
    calendar_recovery: BTreeMap<String, Vec<String>>,
    calendar_reconnecting: Option<CalendarAccount>,
    calendar_reconnect_failed: Option<CalendarAccount>,
    calendar_sign_in_address: Option<String>,
    /// The panel's last reported size, so the log says a size once, not every frame of a fold.
    last_layout: Option<(i64, i64, bool)>,
    /// Each calendar meeting recorded this launch, by event id: where its first recording went.
    continued: BTreeMap<String, Continued>,
    /// The prompt on screen: its calendar event (`None`: a call on no calendar).
    prompt_event: Option<Option<String>>,
    help: Help,
    count_until: Option<Instant>,
    count_check: Option<Instant>,
    quiet_count: Vec<u64>,
    comparison_pending: bool,
    comparison_until: Option<Instant>,
    saved_until: Option<Instant>,
    prompt_prepares: bool,
    prompt_number: u64,
    earlier_mark: bool,
    earlier_revision: u64,
}

/// The level reader: its pid (to end it) and its stdin (dropping it also ends it).
struct LevelRun {
    pid: u32,
    _stdin: Option<ChildStdin>,
}

pub struct Meetings {
    app: AppHandle,
    companion: PathBuf,
    /// `<app data>/meeting-notes.json`: what this Mac has shown about meeting notes (the grant).
    marker: PathBuf,
    calendar_setup: calendar::Setup,
    calendar_commit: Mutex<()>,
    calendar_sync: Mutex<()>,
    calendar_requests: mpsc::Sender<Option<CalendarAccount>>,
    ask: Mutex<Option<(u64, u64)>>,
    checks: Mutex<Option<checks::Book>>,
    notices: Mutex<Option<notices::Notices>>,
    briefing: Mutex<briefing::Briefing>,
    review: Mutex<Option<serde_json::Value>>,
    // Each queued or running notes job holds a clone through its last write.
    // Counting the jobs also covers the gap before the serial notes worker starts.
    notes_jobs: Arc<()>,
    inner: Mutex<Inner>,
    gaps: Mutex<gaps::Gaps>,
}

/// The capture companion this build carries: `RICHOS_COMPANION_BIN` for a developer, else the
/// executable beside the app's own (`Contents/MacOS/richos-companion`, the bundled sidecar).
pub fn companion_path() -> Option<PathBuf> {
    if let Some(p) = std::env::var_os("RICHOS_COMPANION_BIN").map(PathBuf::from).filter(|p| p.is_file()) {
        return Some(p);
    }
    let exe = std::env::current_exe().ok()?;
    let beside = exe.parent()?.join("richos-companion");
    beside.is_file().then_some(beside)
}

/// Start meeting notes for this launch: the managed state, the watcher and the clock. A build
/// without the companion says so once and runs without meeting notes.
pub fn start(app: &AppHandle) {
    let Some(companion) = companion_path() else {
        eprintln!("[richos] meeting notes: no capture companion beside this app; meeting prompts are off");
        return;
    };
    eprintln!("[richos] meeting notes: companion {}", companion.display());
    let marker = app.state::<crate::AppState>().data_dir.join("meeting-notes.json");
    let remembered = std::fs::read(&marker)
        .ok()
        .and_then(|b| serde_json::from_slice::<serde_json::Value>(&b).ok())
        .unwrap_or_default();
    let system_audio_seen = remembered["systemAudioSeen"].as_bool().unwrap_or(false);
    let mut monitor = MeetingMonitor::new();
    // Paused stays paused across a relaunch, "until Resume or the switch" (round 25).
    let _nothing_to_hide = monitor.set_paused(remembered["paused"].as_bool().unwrap_or(false));
    let (calendar_requests, calendar_replies) = mpsc::channel();
    let meetings = Arc::new(Meetings {
        app: app.clone(),
        companion,
        checks: Mutex::new(checks::load(&marker)),
        notices: Mutex::new(notices::Notices::load(&marker)),
        briefing: Default::default(),
        gaps: Mutex::new(gaps::Gaps::load(&marker)),
        review: Mutex::new(None),
        marker,
        calendar_requests,
        calendar_setup: calendar::Setup::load(app),
        calendar_commit: Mutex::new(()),
        calendar_sync: Mutex::new(()),
        ask: Mutex::new(None),
        notes_jobs: Arc::new(()),
        inner: Mutex::new(Inner {
            monitor,
            view: PanelView::Hidden,
            capture: None,
            retry_capture: None,
            draining: Vec::new(),
            processing: None,
            writing: None,
            notes_ready: None,
            retry_turns: BTreeMap::new(),
            watcher_stdin: None,
            watcher_pid: None,
            system_audio_seen,
            level: None,
            calendar: Vec::new(),
            connect: calendar::Connection::default(),
            return_to_calendar: false,
            calendar_accounts: vec![], calendar_vendor: None,
            calendar_recovery: BTreeMap::new(),
            calendar_reconnecting: None,
            calendar_reconnect_failed: None,
            calendar_sign_in_address: None,
            last_layout: None,
            continued: BTreeMap::new(),
            prompt_event: None,
            count_until: None,
            count_check: None,
            quiet_count: Vec::new(),
            help: serde_json::from_value(remembered["help"].clone()).unwrap_or_default(),
            comparison_pending: false,
            comparison_until: None,
            saved_until: None,
            prompt_prepares: false,
            prompt_number: 0,
            earlier_mark: false,
            earlier_revision: 0,
        }),
    });
    let apple_resume = calendar::resume_apple(&meetings);
    app.manage(meetings.clone());
    meetings.invalidate_invites();
    meetings.publish_checks();
    // Meetings recorded before a quit, an update or a crash whose notes were never said: found
    // NOW, before the watcher can start this launch's first recording (whose meeting.json is
    // written at its start and must never be taken for a previous launch's), and finished one at
    // a time on a thread of their own (handover review rv-20261013T141401Z-390d6bea-2e23 #2).
    let unfinished = meeting_notes::unfinished_sessions(&meetings.corpus_root());
    // Held calls whose notes were made and whose filing RichOS never finished (review
    // rv-20261211T014840Z-aec07559-0fae #2): found at the same moment, so a call the notes above
    // finish is filed by finishing them, never taken up twice.
    let unfiled = call_filing::unfinished_filing(&meetings.corpus_root());
    // Protect every original session before the watcher can start a rejoin.
    let recovering = crate::call_filing_host::get(app).map(|calls| {
        let mut holds = calls.rejoins.lock().unwrap();
        unfinished.iter().filter_map(|dir| {
            let id = meeting_notes::read_facts(dir)?.continues.unwrap_or_else(|| call_id(dir));
            Some(Rejoin::hold(&calls, &mut holds, id))
        }).collect::<Vec<_>>()
    });
    let jobs = (!unfinished.is_empty() || !unfiled.is_empty()).then(|| meetings.notes_jobs.clone());
    let resume = meetings.clone();
    std::thread::Builder::new().name("meeting-resume".into()).spawn(move || {
        let retries = meeting_notes::saved_retries(&resume.corpus_root());
        resume.inner.lock().unwrap().retry_turns.extend(retries);
        resume.publish_state();
        resume.resume_unfinished(unfinished);
        resume.resume_filing(unfiled);
        // A previous recorder and any orphaned transcription have released
        // their paths. Finish the moves before the audio storage scan.
        if let Some(calls) = crate::call_filing_host::get(&resume.app) {
            let _job = resume.notes_jobs.clone();
            calls.resume_folders();
        }
        drop(recovering);
        drop(jobs);
        // Calls processed before this launch, or before RichOS kept one compressed copy of a
        // processed call's audio, still holding their WAV files.
        for dir in meeting_notes::sessions_with_wav_audio(&resume.corpus_root()) {
            store_audio(&dir, &resume.corpus_root());
        }
    }).ok();
    let watcher = meetings.clone();
    std::thread::Builder::new().name("meeting-watcher".into()).spawn(move || watcher.run_watcher()).ok();
    let clock = meetings.clone();
    std::thread::Builder::new()
        .name("meeting-clock".into())
        .spawn(move || {
            let mut finding = clock.finding();
            loop {
                std::thread::sleep(Duration::from_secs(1));
                let now = now_millis();
                let actions = {
                    let mut guard = clock.inner.lock().unwrap();
                    let inner = &mut *guard;
                    let actions = inner.monitor.clock(now, &inner.calendar);
                    log_prompt_actions(&inner.monitor, &actions);
                    actions
                };
                clock.apply(actions);
                clock.due(now);
                clock.offer_comparison();
                clock.offer_count(now);
                clock.offer_notice();
                if briefing::RELEASED { clock.check_briefing(); }
                let current = clock.finding();
                if current != finding {
                    finding = current;
                    clock.publish_checks();
                }
            }
        })
        .ok();
    // The calendar: one pass at launch and every five minutes, one at a time (this one thread).
    let calendar = meetings.clone();
    std::thread::Builder::new()
        .name("meeting-calendar".into())
        .spawn(move || {
            let mut known = BTreeMap::new();
            let mut instances = BTreeMap::new();
            // Finish an interrupted connection before the normal refresh can
            // write the same Apple snapshot or overwrite its recovery status.
            if let Some((slot, fresh)) = apple_resume {
                calendar.connect_worker(0, slot, fresh);
            }
            calendar.clear_disconnected();
            let mut retries = 0;
            let mut last_slot = 0;
            loop {
                let started = Instant::now();
                let pending = calendar.retry_upgrade();
                calendar.refresh_calendar(&mut known, &mut instances, &mut last_slot);
                let delay = if pending && retries < 12 {
                    retries += 1;
                    Duration::from_secs(15)
                } else {
                    meeting_calendar::refresh_delay(started.elapsed())
                };
                match calendar_replies.recv_timeout(delay) {
                    Ok(Some(account)) => calendar.reconnect_calendar(account),
                    Ok(None) => {} // Resume invitation sync immediately.
                    Err(mpsc::RecvTimeoutError::Timeout) => {}
                    Err(mpsc::RecvTimeoutError::Disconnected) => break,
                }
            }
        })
        .ok();
}

impl Meetings {
    /// What survives a relaunch (`meeting-notes.json` in the data folder): whether the
    /// system-audio grant has been seen, and whether prompts are paused.
    fn remember(&self, inner: &Inner) -> std::io::Result<()> {
        save_preferences(&self.marker, inner.system_audio_seen, inner.monitor.paused(), inner.help)
    }

    // ---- the calendar ------------------------------------------------------------------------

    /// One calendar pass: `workspace sync <vendor> --once --source calendar` for each connected
    /// vendor (the existing sync and its Keychain grant), then the latest revisions read back.
    /// A failed sync never blocks microphone prompts or capture. The calendar cache can prompt
    /// only for the most recently confirmed eligible account instances, with cached calendars
    /// available before the first status report.
    fn refresh_calendar(&self, known: &mut BTreeMap<String, u64>, instances: &mut BTreeMap<String, Vec<String>>, last_slot: &mut u64) {
        let Some((slot, zone)) = self.selected_zone() else { return };
        if *last_slot != slot {
            known.clear();
            instances.clear();
            *last_slot = slot;
        }
        let vendors = meeting_calendar::connected_vendors(&zone);
        let accounts = meeting_calendar::calendar_accounts(&zone);
        let (configured_changed, disabled, mut recovery) = {
            let mut inner = self.inner.lock().unwrap();
            if slot != inner.help.calendar_slot { return; }
            let vendor = vendors.first().map(|s| (*s).to_string());
            let changed = inner.calendar_accounts != accounts || inner.calendar_vendor != vendor;
            inner.calendar_vendor = vendor;
            if changed { instances.clear(); }
            inner.calendar_accounts = accounts;
            (changed, inner.help.calendar_off, inner.calendar_recovery.clone())
        };
        if configured_changed { self.publish_state(); }
        if disabled { return; }
        recovery.retain(|vendor, _| vendors.contains(&vendor.as_str()));
        instances.retain(|vendor, _| vendors.contains(&vendor.as_str()));
        let syncing = (slot != 0).then(|| self.calendar_sync.lock().unwrap());
        if !self.sync_active(slot) { return; }
        if slot != 0 && vendors == ["apple"] {
            let report = apple::refresh(&zone, false, false, false);
            let failed = report["stage"] != "ready";
            let ids = if failed { vec![] } else { vec!["mac".to_owned()] };
            instances.insert("apple".into(), ids);
            if failed {
                recovery.insert("apple".into(), meeting_calendar::calendar_accounts(&zone));
            } else {
                recovery.remove("apple");
                let mut inner = self.inner.lock().unwrap();
                if inner.help.calendar_slot == slot && !inner.help.calendar_off {
                    calendar::apple_refreshed(self, &mut inner);
                }
            }
        } else if let Some(service) = service_cli() {
            for &vendor in &vendors {
                if vendor == "apple" { continue; }
                if self.inner.lock().unwrap().help.calendar_off { return; }
                let mut command = self.calendar_command(&service);
                command.args(["workspace", "sync", vendor, "--once", "--source", "calendar", "--desktop-calendar"])
                    .stdout(Stdio::piped());
                if slot != 0 && !calendar::available(&service) { return; }
                Self::select_service(&mut command, slot, &zone);
                match run_until(command, CALENDAR_SYNC_DEADLINE, || self.sync_active(slot), |_| {}) {
                    Ok((status, output)) => {
                        let report = serde_json::from_slice::<CalendarSyncStatus>(&output);
                        match report {
                            Ok(CalendarSyncStatus { calendar_recovery: Some(accounts), calendar_instances }) => {
                                if let Some(ids) = calendar_instances {
                                    instances.insert(vendor.to_owned(), ids);
                                }
                                if recovery.get(vendor) != Some(&accounts) {
                                    eprintln!("[richos] meeting notes: calendar recovery ({vendor}): {} accounts need sign-in", accounts.len());
                                }
                                recovery.insert(vendor.to_owned(), accounts);
                            }
                            _ => eprintln!("[richos] meeting notes: calendar status ({vendor}) unavailable"),
                        }
                        if !status.success() {
                            eprintln!("[richos] meeting notes: calendar sync ({vendor}) did not complete: {status}");
                        }
                    }
                    Err(why) => eprintln!("[richos] meeting notes: calendar sync ({vendor}) did not complete: {why}"),
                }
            }
        } else if !vendors.is_empty() {
            eprintln!("[richos] meeting notes: no calendar sync in this build; keeping the last known calendar status");
        }
        drop(syncing);
        let guard = self.calendar_commit.lock().unwrap();
        {
            let inner = self.inner.lock().unwrap();
            if inner.help.calendar_off || inner.help.calendar_slot != slot { return; }
        }
        let invitations_changed = crate::call_filing_host::get(&self.app).is_some_and(|filing| filing.refresh(&zone));
        let current = meeting_calendar::cached_meetings(&zone, &vendors, instances);
        let gone = meeting_calendar::withdrawn(known, &current);
        *known = current.iter().map(|m| (m.event_id.clone(), m.starts_at)).collect();
        let (actions, recovery_changed, changed) = {
            let mut inner = self.inner.lock().unwrap();
            if inner.help.calendar_off { return; }
            let changed = inner.calendar != current;
            inner.calendar = current;
            let recovery_changed = inner.calendar_recovery != recovery;
            if inner.calendar_reconnect_failed.as_ref().is_some_and(|failed|
                !recovery.get(&failed.vendor).is_some_and(|accounts| accounts.contains(&failed.account)))
            {
                inner.calendar_reconnect_failed = None;
            }
            if slot != 0 { calendar::sync_health(&mut inner, recovery.values().any(|r| !r.is_empty())); }
            inner.calendar_recovery = recovery;
            let actions = gone.iter().flat_map(|id| inner.monitor.withdraw(id)).collect::<Vec<_>>();
            log_prompt_actions(&inner.monitor, &actions);
            (actions, recovery_changed, changed)
        };
        drop(guard);
        self.apply(actions);
        self.invalidate_invites();
        if recovery_changed { self.publish_state(); }
        if changed || invitations_changed || recovery_changed {
            if recovery_changed {
                self.reset_briefing();
            } else {
                self.calendar_changed(known);
            }
            refresh_earlier(&self.app);
            drop(self.app.emit("meeting-agenda-changed", ()));
        }
    }

    fn calendar_command(&self, service: &Path) -> Command {
        let mut command = Command::new(node_bin());
        command.arg(service)
            .env("LORO_CORPUS", self.corpus_root())
            .env_remove("RICHOS_ACTIVE_COMPANY")
            .stdin(Stdio::piped())
            .stdout(Stdio::null())
            .stderr(Stdio::null());
        installed_paths(&mut command);
        command
    }

    fn reconnect_calendar(self: &Arc<Self>, account: CalendarAccount) {
        let still_needed = self.inner.lock().unwrap().calendar_recovery
            .get(&account.vendor).is_some_and(|accounts| accounts.contains(&account.account));
        let result = if still_needed {
            service_cli().ok_or_else(|| "the installed calendar service is unavailable".to_string()).and_then(|service| {
                let mut command = self.calendar_command(&service);
                // Keep the existing account's source selection. --source on connect would replace it.
                command.args(["workspace", "connect", &account.vendor, "--account", &account.account, "--desktop-calendar"])
                    .stdout(Stdio::piped());
                let meetings = self.clone();
                let vendor = account.vendor.clone();
                let (status, _) = run_bounded_line(command, CALENDAR_RECONNECT_DEADLINE, move |line| {
                    if let Some(address) = calendar_sign_in_address(&vendor, line) {
                        eprintln!("[richos] meeting notes: calendar reconnect ({vendor}) browser did not open");
                        meetings.inner.lock().unwrap().calendar_sign_in_address = Some(address);
                        meetings.publish_state();
                    }
                })?;
                if status.success() { Ok(()) } else { Err(status.to_string()) }
            })
        } else {
            Ok(())
        };
        if let Err(why) = &result {
            eprintln!("[richos] meeting notes: calendar reconnect ({}) did not complete: {why}", account.vendor);
        }
        {
            let mut inner = self.inner.lock().unwrap();
            inner.calendar_reconnecting = None;
            inner.calendar_sign_in_address = None;
            if result.is_ok() {
                if let Some(accounts) = inner.calendar_recovery.get_mut(&account.vendor) {
                    accounts.retain(|a| a != &account.account);
                }
            } else {
                inner.calendar_reconnect_failed = Some(account);
            }
        }
        self.publish_state();
    }

    // ---- the watcher -----------------------------------------------------------------------

    fn run_watcher(self: Arc<Self>) {
        let mut backoff = Duration::from_secs(2);
        loop {
            let started = std::time::Instant::now();
            match self.watch_once() {
                Ok(()) => eprintln!("[richos] meeting notes: the watcher ended; starting it again"),
                Err(e) => eprintln!("[richos] meeting notes: the watcher could not run: {e}"),
            }
            if started.elapsed() > Duration::from_secs(60) {
                backoff = Duration::from_secs(2);
            }
            std::thread::sleep(backoff);
            backoff = (backoff * 2).min(Duration::from_secs(60));
        }
    }

    fn watch_once(&self) -> Result<(), String> {
        let mut child = Command::new(&self.companion)
            .args(["watch", "--exclude-pid", &std::process::id().to_string(), "--exclude-bundle", "com.richos.app"])
            .stdin(Stdio::piped())
            .stdout(Stdio::piped())
            .stderr(Stdio::null())
            .spawn()
            .map_err(|e| e.to_string())?;
        let stdout = child.stdout.take().ok_or("no stdout")?;
        {
            let mut inner = self.inner.lock().unwrap();
            inner.watcher_stdin = child.stdin.take();
            inner.watcher_pid = Some(child.id());
        }
        for line in BufReader::new(stdout).lines() {
            let Ok(line) = line else { break };
            let Some(parsed) = parse_watch_line(&line) else { continue };
            if let WatchLine::Error { message } = &parsed {
                eprintln!("[richos] meeting notes: watcher: {message}");
                continue;
            }
            if let WatchLine::PromptSkipped { pid, app, reason } = &parsed {
                log_prompt("skipped", reason, app.as_deref(), Some(*pid));
                continue;
            }
            match &parsed {
                WatchLine::Started { pid, family, .. } => eprintln!("[richos] meeting notes: microphone in use: {family} (pid {pid})"),
                WatchLine::Stopped { pid, family, .. } => eprintln!("[richos] meeting notes: microphone released: {family} (pid {pid})"),
                _ => {}
            }
            let actions = {
                let mut inner = self.inner.lock().unwrap();
                let actions = inner.monitor.watch(&parsed, now_millis());
                if let WatchLine::Started { pid, family, app, .. } = &parsed {
                    if !actions.iter().any(|action| matches!(action, Action::ShowPrompt(_))) {
                        let reason = inner.monitor.input_without_prompt(*pid, family);
                        log_prompt("skipped", reason, Some(app.as_deref().unwrap_or(family)), Some(*pid));
                    }
                }
                log_prompt_actions(&inner.monitor, &actions);
                actions
            };
            self.apply(actions);
        }
        // EOF: the watcher ended (a positive signal). Reap it, forget its pipe.
        let status = child.wait().map_err(|e| e.to_string())?;
        let mut inner = self.inner.lock().unwrap();
        inner.watcher_stdin = None;
        inner.watcher_pid = None;
        if status.success() { Ok(()) } else { Err(format!("it exited with {status}")) }
    }

    // ---- what the monitor decided ------------------------------------------------------------

    fn apply(&self, actions: Vec<Action>) {
        self.apply_pressed(actions, false, None)
    }

    /// The monitor's decisions; `own_start`: they answer a start he pressed with no prompt up
    /// (Settings, RichBrief's page), so the recording is filed as his own start is filed, in the
    /// company conversation on screen, also when it is bound to the call still on the microphone
    /// and so ends with it (review rv-20261214T081838Z-663b1559-d096 #2).
    fn apply_pressed(&self, actions: Vec<Action>, own_start: bool, chat: Option<&RecordingChat>) {
        self.save_intervals();
        let notes_taken = takes_notes(&actions);
        // HidePrompt precedes the new capture. Consume its retry context now.
        let mut retry = if notes_taken {
            self.inner.lock().unwrap().retry_capture.take()
        } else { None };
        for action in actions {
            // One line per decision, so a walk's app log says what the monitor did and when.
            eprintln!("[richos] meeting notes: {action:?}");
            match action {
                Action::ShowPrompt(kind) => {
                    let view = match kind {
                        PromptKind::Unscheduled { app } => {
                            self.inner.lock().unwrap().prompt_event = Some(None);
                            let app = friendly_app(&app);
                            let hint = richmeet::take(&self.marker, &app, self.active_scope().0.as_deref(), now_millis());
                            let (title, sub) = match hint {
                                Some(title) => (title, Some("RichMeet".into())),
                                None => (format!("Call detected in {app}."), None),
                            };
                            PanelView::Prompt { title, sub, filing: self.prompt_line(None) }
                        }
                        PromptKind::Scheduled { title, starts_at, event_id } => {
                            let filing = self.prompt_line(Some(&event_id));
                            self.inner.lock().unwrap().prompt_event = Some(Some(event_id));
                            PanelView::Prompt { title, sub: Some(starts_line(starts_at, now_millis())), filing }
                        }
                    };
                    self.show(view);
                }
                Action::HidePrompt => {
                    let prompting = matches!(self.inner.lock().unwrap().view, PanelView::Prompt { .. } | PanelView::Failed { .. });
                    self.prompt_closed(notes_taken);
                    if prompting {
                        self.show(PanelView::Hidden);
                    }
                }
                Action::StartCapture { title, event_id, manual } => self.start_capture(title, event_id, manual, own_start, chat, retry.take()),
                Action::Recognized { title, event_id } => {
                    let mut guard = self.inner.lock().unwrap();
                    let inner = &mut *guard;
                    if let Some(run) = inner.capture.as_mut() {
                        recognized(run, &mut inner.continued, &title, &event_id);
                        if !run.manual && run.event_id.as_ref() == Some(&event_id) && run.filing.meeting.is_none() {
                            if let Some(calls) = crate::call_filing_host::get(&self.app) {
                                run.filing.meeting = calls.invitation(&event_id);
                                if let Some(dir) = &run.dir {
                                    logged("writing meeting.json", calls.start_session(dir, &run.facts(0)));
                                }
                            }
                        }
                    }
                }
                Action::StopCapture(reason) => self.stop_capture(reason),
            }
        }
        self.publish_state();
    }

    /// The prompt on the panel goes away: a company he chose on it goes with it unless Take
    /// Notes is recording that call now (`call_filing_host.rs` `Upcoming::prompt_closed`).
    fn prompt_closed(&self, notes_taken: bool) {
        let event = {
            let mut inner = self.inner.lock().unwrap();
            if matches!(inner.view, PanelView::Prompt { .. }) { inner.prompt_event.take() } else { None }
        };
        if let (Some(event), Some(filing)) = (event, crate::call_filing_host::get(&self.app)) {
            filing.prompt_closed(event.as_deref(), notes_taken);
        }
    }

    fn show(&self, view: PanelView) {
        if !matches!(view, PanelView::Prompt { .. } | PanelView::Failed { .. }) {
            self.set_level(false);
        }
        let prompt = {
            let mut inner = self.inner.lock().unwrap();
            if !matches!(view, PanelView::Failed { .. }) {
                inner.retry_capture = None;
            }
            inner.view = view;
            inner.prompt_number += 1;
            inner.earlier_mark = false;
            // A new choice takes effect on the next prompt, never mid-call.
            inner.prompt_prepares = matches!(inner.view, PanelView::Prompt { .. })
                && inner.help.choice.unwrap_or_default().prepares();
            inner.prompt_prepares.then_some(inner.prompt_number)
        };
        self.ensure_panel();
        // Hidden too: the page fades the panel out and then reports 0 x 0, which hides the window.
        logged("the panel event", self.app.emit_to(PANEL, EVENT_PANEL, self.panel_view()));
        // Never wait for history on the monitor or delay Take Notes.
        if prompt.is_some() {refresh_earlier(&self.app);}
    }

    /// The capture companion's processes this app started and is holding now (the watcher, the
    /// recording and those still finishing, the voice bar's level reader): RichBrief's own
    /// processes, for My RichOS's memory figures (round 109).
    pub fn companion_pids(&self) -> Vec<i32> {
        let inner = self.inner.lock().unwrap_or_else(|p| p.into_inner());
        inner.watcher_pid.into_iter()
            .chain(inner.capture.iter().map(|c| c.pid))
            .chain(inner.draining.iter().map(|c| c.pid))
            .chain(inner.level.iter().map(|l| l.pid))
            .filter_map(|pid| i32::try_from(pid).ok())
            .collect()
    }

    pub fn state(&self) -> MeetingState {
        let inner = self.inner.lock().unwrap();
        MeetingState {
            help_level: inner.help.choice.unwrap_or_default(),
            help_choice: inner.help.choice,
            automatic_preparation: briefing::RELEASED,
            unanswered_count: inner.quiet_count.len(),
            available: true,
            paused: inner.monitor.paused(),
            recording: inner.capture.is_some(),
            audio_busy: inner.audio_busy(),
            review: self.review.lock().unwrap().clone(),
            conversation: inner.capture.as_ref().filter(|c| c.recording && c.stop.is_none()).and_then(|c| {
                let ask = self.ask.lock().ok()?.filter(|(start, _)| *start == c.started_at);
                Some(serde_json::json!({"thread": c.thread.as_ref()?, "entity": c.entity.as_ref()?,
                    "title": c.title, "ask": ask.map(|(_, id)| id)}))
            }),
            started_at: inner.capture.as_ref().filter(|c| c.recording).map(|c| c.started_at),
            processing: inner.processing.clone(),
            notes_ready: inner.notes_ready.clone(),
            retry_turns: inner.retry_turns.keys().cloned().collect(),
            calendar_accounts: inner.calendar_accounts.clone(),
            calendar_setup: self.calendar_setup,
            calendar_vendor: inner.calendar_vendor.clone(),
            apple_calendar_permission: None,
            calendar_off: inner.help.calendar_off,
            calendar_connect: inner.connect.clone(),
            // The window can read before Meetings is installed. Its first
            // meeting-state event must carry the same unclaimed return as
            // the first explicit read. Opening the page reads and claims it.
            return_to_calendar: inner.return_to_calendar,
            calendar_managed: inner.help.calendar_slot != 0,
            calendar_reselect_apple: inner.help.show_apple_reselection(),
            calendar_can_edit: inner.help.calendar_can_edit,
            calendar_edit_granted: inner.help.calendar_edit_granted || inner.help.calendar_can_edit,
            calendar_recovery: inner.calendar_recovery.iter().flat_map(|(vendor, accounts)| {
                accounts.iter().map(|account| {
                    let account = CalendarAccount { vendor: vendor.clone(), account: account.clone() };
                    let reconnecting = inner.calendar_reconnecting.as_ref() == Some(&account);
                    CalendarNotice {
                        reconnecting,
                        authorization_url: if reconnecting { inner.calendar_sign_in_address.clone() } else { None },
                        failed: inner.calendar_reconnect_failed.as_ref() == Some(&account),
                        account,
                    }
                })
            }).collect(),
        }
    }

    // The existing meeting clock owns deferral. No queue or second notification.
    fn offer_comparison(&self) {
        {
            let mut inner = self.inner.lock().unwrap();
            if matches!(inner.view, PanelView::Comparison { .. }) && (!inner.monitor.between_calls()
                || inner.comparison_until.is_some_and(|until| Instant::now() >= until)) {
                let idle = inner.monitor.between_calls() && !inner.audio_busy();
                saved::close_comparison(&mut inner.view, idle);
            } else if inner.comparison_pending && inner.monitor.between_calls()
                && saved::may_compare(&inner.view, inner.saved_until)
                && !inner.audio_busy() && inner.processing.is_none() {
                inner.comparison_pending = false;
                inner.help.comparison_seen = true;
                if let Err(error) = self.remember(&inner) {
                    inner.help.comparison_seen = false;
                    logged("saving the meeting comparison", Err::<(), _>(error));
                    return;
                }
                saved::compare(&mut inner.view);
                inner.saved_until = None;
                inner.comparison_until = Some(Instant::now() + Duration::from_secs(60));
            } else {
                return;
            }
        }
        self.ensure_panel();
        logged("the meeting comparison", self.app.emit_to(PANEL, EVENT_PANEL, self.panel_view()));
    }

    fn publish_state(&self) {
        logged("the meeting-state event", self.app.emit(EVENT_STATE, self.state()));
    }

    // ---- the panel window --------------------------------------------------------------------

    /// Build the panel window once: transparent, no decorations, above every app on every Space,
    /// a nonactivating panel that takes clicks without taking the keyboard from the meeting app.
    fn ensure_panel(&self) {
        if self.app.get_webview_window(PANEL).is_some() {
            return;
        }
        let built = WebviewWindowBuilder::new(&self.app, PANEL, WebviewUrl::App("meeting-panel.html".into()))
            .title("RichOS meeting notes")
            .decorations(false)
            .transparent(true)
            .shadow(false)
            .resizable(false)
            .focusable(false)
            .focused(false)
            .always_on_top(true)
            .visible_on_all_workspaces(true)
            .skip_taskbar(true)
            .accept_first_mouse(true)
            .visible(false)
            .inner_size(420.0, 200.0)
            .build();
        match built {
            Ok(w) => {
                eprintln!("[richos] meeting notes: the panel window is built");
                if let Ok(ns) = w.ns_window() {
                    let win = Win(ns as *mut _);
                    logged("the panel's setup", self.app.run_on_main_thread(move || {
                        if let Err(why) = win.make_panel(false) {
                            eprintln!("[richos] meeting notes: the panel stays a plain window: {why}");
                        }
                        win.float_everywhere();
                    }));
                }
            }
            Err(e) => eprintln!("[richos] meeting notes: the panel window could not be built: {e}"),
        }
    }

    /// The page laid out a view: size and place the window. `w` and `h` include the shadow room.
    /// A first show goes to the top right of the display under the pointer; after that the panel's
    /// right edge and top stay where they are (the voice bar may have been dragged), except that a
    /// card coming back from the bar near the display's left edge opens to the right instead.
    pub fn laid_out(&self, w: f64, h: f64, number: Option<u64>, aside: bool) {
        let app = self.app.clone();
        let Some(window) = self.app.get_webview_window(PANEL) else { return };
        let Ok(ns) = window.ns_window() else { return };
        let win = Win(ns as *mut _);
        let finding = self.finding().is_some();
        let (hidden, changed) = {
            let mut inner = self.inner.lock().unwrap();
            let hidden = w <= 0.0 || h <= 0.0 || (inner.view == PanelView::Hidden && !finding);
            let now = Some((w.round() as i64, h.round() as i64, hidden));
            let changed = inner.last_layout != now;
            inner.last_layout = now;
            (hidden, changed)
        };
        // Said when the size changes, not for every frame of a fold.
        if changed {
            eprintln!("[richos] meeting notes: the panel laid out {w:.0} x {h:.0}{}", if hidden { " (hidden)" } else { "" });
        }
        logged("placing the panel", self.app.run_on_main_thread(move || {
            if hidden {
                win.hide();
                return;
            }
            let screens = appkit::screen_rects();
            let pointer = appkit::pointer();
            let screen = screens
                .iter()
                .find(|(frame, _)| pointer.is_some_and(|p| frame.contains(p)))
                .or(screens.first())
                .map(|(_, visible)| *visible);
            let Some(visible) = screen else { return };
            let now = win.frame();
            let shown = now.w > 1.0 && now.h > 1.0 && visible.contains((now.x + now.w / 2.0, now.y + 1.0));
            let (right, top) = if shown && win.is_visible() {
                (now.x + now.w, now.y)
            } else {
                (visible.x + visible.w - PANEL_RIGHT_INSET, visible.y + PANEL_TOP_INSET)
            };
            let mut x = right - w;
            if x < visible.x + 8.0 {
                x = now.x.max(visible.x + 8.0); // no room on the left: open to the right
            }
            win.set_frame(Rect { x, y: top, w, h });
            win.show();
            if let (Some(number), Ok(m)) = (number, meetings(&app)) {
                let mut inner = m.inner.lock().unwrap();
                if win.is_visible() && inner.prompt_number == number && matches!(inner.view, PanelView::Prompt { .. }) {
                    inner.monitor.prompt_visible(aside);
                } else if win.is_visible() && inner.prompt_number == number && matches!(inner.view, PanelView::Missed { .. }) {
                    let now = now_millis();
                    if inner.help.count_shown.is_none_or(|at| gaps::local_day(at) != gaps::local_day(now)) {
                        inner.help.count_shown = Some(now);
                        logged("remembering the count", m.remember(&inner));
                    }
                }
            }
        }));
    }

    // ---- the voice bar's level ---------------------------------------------------------------

    /// The bar is up (`on`) or gone. While it is up, and only once the grant has been seen, the
    /// call's sound level is read live through the system tap and sent to the panel; nothing is
    /// recorded or kept (CEO, 2026-10-13: "move with the call's sound as designed"). Before the
    /// grant, or without a reader, the bar rests at the round's resting height.
    fn set_level(&self, on: bool) {
        let mut inner = self.inner.lock().unwrap();
        if !on {
            if let Some(run) = inner.level.take() {
                // SAFETY: our own child, not yet reaped (its reader thread reaps it).
                unsafe {
                    libc::kill(run.pid as i32, libc::SIGTERM);
                }
            }
            return;
        }
        if inner.level.is_some() || !inner.system_audio_seen {
            return;
        }
        let spawned = Command::new(&self.companion)
            .args(["level", "--exclude-pid", &std::process::id().to_string()])
            .stdin(Stdio::piped())
            .stdout(Stdio::piped())
            .stderr(Stdio::null())
            .spawn();
        let mut child = match spawned {
            Ok(c) => c,
            Err(e) => {
                eprintln!("[richos] meeting notes: the voice bar's level did not start: {e}");
                return;
            }
        };
        let pid = child.id();
        inner.level = Some(LevelRun { pid, _stdin: child.stdin.take() });
        drop(inner);
        let stdout = child.stdout.take();
        let app = self.app.clone();
        let me = self.app.state::<Arc<Meetings>>().inner().clone();
        std::thread::Builder::new()
            .name("meeting-level".into())
            .spawn(move || {
                if let Some(out) = stdout {
                    for line in BufReader::new(out).lines() {
                        let Ok(line) = line else { break };
                        let Ok(v) = serde_json::from_str::<serde_json::Value>(&line) else { continue };
                        if v["type"] == "level" {
                            logged("the level event", app.emit_to(PANEL, EVENT_LEVEL, serde_json::json!({"rms": v["rms"], "peak": v["peak"]})));
                        }
                    }
                }
                logged("reaping the level reader", child.wait());
                let mut inner = me.inner.lock().unwrap();
                if inner.level.as_ref().map(|r| r.pid) == Some(pid) {
                    inner.level = None;
                }
            })
            .ok();
    }

    // ---- the capture -------------------------------------------------------------------------

    fn start_capture(&self, title: Option<String>, event_id: Option<String>, manual: bool, own_start: bool, chat: Option<&RecordingChat>, retry: Option<Interrupted>) {
        let calls = crate::call_filing_host::get(&self.app);
        let mut holds = calls.as_ref().map(|c| c.rejoins.lock().unwrap());
        let previous = retry.as_ref().and_then(|r| r.previous.clone());
        let event_id_ref = event_id.as_deref().filter(|_| !manual && retry.is_none());
        let (cached, event) = {
            let inner = self.inner.lock().unwrap();
            let event = event_id_ref.and_then(|id| inner.calendar.iter().find(|item| item.event_id == id)
                .map(|item| (id, item.starts_at)));
            (event_id_ref.and_then(|id| inner.continued.get(id).cloned()), event)
        };
        let known = continuation(&self.corpus_root(), previous.or(cached), event);
        let mut rejoin = match (&known, &calls, &mut holds) {
            (Some(k), Some(calls), Some(holds)) => {
                let id = crate::call_filing_host::call_id(&k.first);
                Some(Rejoin::hold(calls, holds, id))
            }
            _ => None,
        };
        drop(holds);
        let chat = chat.filter(|_| manual || own_start);
        let start = if known.is_some() { None } else {
            recording_start(retry.as_ref(), chat, &*self.app.state::<crate::AppState>().reader.snapshot(), ||
                calls.map(|calls| calls.start(event_id.as_deref(), manual || own_start, self.active_scope())))
        };
        let (Scope { zone, entity, thread, continues }, filing) = match start {
            Some((filing, here)) => {
                let entity = filing.home.as_ref().and_then(Home::company).map(str::to_string);
                let zone = meeting_zone(&self.corpus_root(), entity.as_deref());
                (Scope { zone, entity, thread: here, continues: None }, filing)
            }
            None => {
                let known = known.as_ref();
                let filing = known.map(|k| k.filing.clone()).unwrap_or_default();
                (capture_scope(known, || self.active_scope(), || self.corpus_root()), filing)
            }
        };
        if let Err(e) = std::fs::create_dir_all(&zone) {
            self.start_failed(&e, filing, thread, retry);
            return;
        }
        self.show(PanelView::Starting);
        // Stop any answer already queued before the microphone opens.
        crate::voice_barge_in(self.app.clone());
        if let Some(files) = self.app.try_state::<crate::output_files::OutputFiles>() {
            files.close_meeting_clip();
        }
        logged("stopping meeting playback", self.app.emit("meeting-capture-starting", ()));
        let mut command = Command::new(&self.companion);
        command
            .args(["capture", "--json", "--zone"])
            .arg(&zone)
            .args(["--exclude-pid", &std::process::id().to_string()])
            .args(microphone_args(&self.app.state::<crate::AppState>().data_dir))
            .arg("--end-with-stdin")
            .stdin(Stdio::piped())
            .stdout(Stdio::piped())
            .stderr(Stdio::null());
        if let Some(e) = &entity {
            command.env("RICHOS_ACTIVE_COMPANY", e);
        }
        installed_paths(&mut command);
        let mut child = match command.spawn() {
            Ok(c) => c,
            Err(e) => {
                self.start_failed(&e, filing, thread, retry);
                return;
            }
        };
        let pid = child.id();
        {
            let mut inner = self.inner.lock().unwrap();
            inner.monitor.exclude_pid(pid as i32);
            inner.notes_ready = None;
            inner.capture = Some(CaptureRun {
                pid,
                started_at: now_millis(),
                title,
                event_id,
                manual,
                zone,
                entity,
                thread,
                continues,
                filing,
                dir: None,
                recording: false,
                live_unavailable: false,
                retry_after: retry.as_ref().map(|failed| (failed.started,failed.stopped)),
                stalled: false,
                stop: None, receipt: None,
                warnings: Vec::new(),
                _stdin: child.stdin.take().map(Arc::new),
            });
        }
        let stdout = child.stdout.take();
        let me = self.app.state::<Arc<Meetings>>().inner().clone();
        std::thread::Builder::new()
            .name("meeting-capture".into())
            .spawn(move || {
                let mut live = None;
                if let Some(out) = stdout {
                    for line in BufReader::new(out).lines() {
                        let Ok(line) = line else { break };
                        if let Some((dir, zone)) = me.capture_line(pid, &line, &mut rejoin) {
                            if live.is_none() {
                                live = me.start_live_transcription(pid, &dir, &zone);
                                if live.is_none() {
                                    me.live_ended(&dir);
                                }
                            }
                        }
                    }
                }
                let status = child.wait();
                me.capture_exited(pid, status.ok().and_then(|s| s.code()), live, now_millis(), rejoin);
            })
            .ok();
    }

    fn capture_line(&self, pid: u32, line: &str, hold: &mut Option<Rejoin>) -> Option<(PathBuf, PathBuf)> {
        let v = serde_json::from_str::<serde_json::Value>(line).ok()?;
        let kind = v["type"].as_str().unwrap_or("");
        // Same lock order as start_capture and move_call. A first session
        // only learns its ID here, before its panel accepts a choice.
        let filing = (kind == "started").then(|| crate::call_filing_host::get(&self.app)).flatten();
        let mut holds = filing.as_ref().map(|c| c.rejoins.lock().unwrap());
        let mut inner = self.inner.lock().unwrap();
        let grant_known = inner.system_audio_seen;
        let current = inner.capture.as_ref().is_some_and(|c| c.pid == pid);
        let run = if current { inner.capture.as_mut() } else { inner.draining.iter_mut().find(|r| r.pid == pid) };
        let run = run?;
        match kind {
            // A stopped recorder finishing its files: what it reports is logged; the panel and the
            // monitor now belong to whatever came next.
            "started" | "failed" | "stand-down" if !current => {
                eprintln!("[richos] meeting notes: a stopped recorder ({pid}) reported {kind} while finishing: {}", v["message"].as_str().unwrap_or(""));
            }
            "started" => {
                run.recording = true;
                run.started_at = v["at"].as_u64().unwrap_or_else(now_millis);
                run.dir = v["dir"].as_str().map(PathBuf::from);
                let resumed = run.retry_after.map(|(_,stopped)| {
                    let time = |ms| chrono::DateTime::from_timestamp_millis(ms as i64)
                        .map(|t| t.with_timezone(&chrono::Local).format("%-I:%M:%S %p").to_string()).unwrap_or_default();
                    let gap = format!("{} to {} was not recorded.", time(stopped), time(run.started_at));
                    run.warnings.push(gap.clone());
                    format!("Recording again. {gap}")
                });
                let mut replaced = None;
                // Written now, not only when the recording closes: a quit, an update or a crash
                // in the middle of the call still leaves a session the next launch finds.
                if let Some(dir) = &run.dir {
                    let written = if let (Some(calls), Some(holds)) = (&filing, &mut holds) {
                        let id = run.continues.clone().unwrap_or_else(|| call_id(dir));
                        if hold.is_none() {
                            *hold = Some(Rejoin::hold(calls, holds, id));
                        }
                        calls.start_session(dir, &run.facts(0)).map(|call| {
                            run.filing = recorded_filing(&call, Some(&run.filing));
                            run.entity = call.home().and_then(Home::company).map(str::to_owned);
                            run.thread = call.thread;
                        })
                    } else {
                        meeting_notes::write_facts(dir, &run.facts(0))
                    };
                    if written.is_ok() { replaced = run.retry_after; }
                    logged("writing meeting.json at the start", written);
                }
                // A calendar meeting's first recording: a rejoin's goes where this one went.
                let first = run.continued();
                let recording = run.dir.clone().map(|dir| (dir, run.zone.clone()));
                let line = crate::call_filing_host::get(&self.app).and_then(|f| f.recording_line(&run.filing));
                let view = PanelView::Recording { started_at: run.started_at, note: resumed, warning: None, filing: line };
                if let Some((e, first)) = first {
                    inner.continued.entry(e).or_insert(first);
                }
                drop(inner);
                self.show(view);
                if let Some((start,_)) = replaced { self.replace_failure(start); }
                self.publish_state();
                return recording;
            }
            "closed" => {
                run.dir = v["dir"].as_str().map(PathBuf::from).or(run.dir.take());
            }
            "channel" => {
                let message = v["message"].as_str().unwrap_or("");
                eprintln!("[richos] meeting notes: capture: {message}");
                if run.update_capture_warning(&v, message) {
                    // Persist the current warnings for recordings that get cut short.
                    if let Some(dir) = &run.dir {
                        logged("writing meeting.json", meeting_notes::write_facts(dir, &run.facts(0)));
                    }
                }
                // And on the recording panel now, while another input can still be chosen. A gap that
                // is over leaves the panel and stays in the warnings.
                if let (true, PanelView::Recording { warning, .. }) = (current, &mut inner.view) {
                    if microphone_warning(&v, warning) {
                        drop(inner);
                        logged("the panel event", self.app.emit_to(PANEL, EVENT_PANEL, self.panel_view()));
                    }
                }
            }
            // Sound came through the system tap: the grant exists. Remembered, so the voice bar may
            // follow the call's sound from now on (CEO, 2026-10-13).
            "system-audio" if !grant_known => {
                inner.system_audio_seen = true;
                logged("remembering the system-audio grant", self.remember(&inner));
            }
            "alarm" => {
                let message = v["message"].as_str().unwrap_or("");
                eprintln!("[richos] meeting notes: capture alarm: {message}");
                // The companion reports one stalled channel separately. End the run
                // only on the watchdog's whole-file stall, so retry cannot overlap it.
                if current && !run.stalled && message.starts_with("no audio has been written for 15s") {
                    run.stalled = true;
                    // SAFETY: the recording thread owns this child and has not reaped it.
                    unsafe { libc::kill(pid as i32, libc::SIGINT); }
                }
            }
            "info" => eprintln!("[richos] meeting notes: capture: {}", v["message"].as_str().unwrap_or("")),
            // Both terminal messages are followed by exit. Report exactly once
            // when the child no longer holds the recorder and the header is stable.
            "failed" | "stand-down" => {
                run.stalled = true;
                eprintln!("[richos] meeting notes: capture {kind}");
            }
            _ => {}
        }
        None
    }

    /// The capture process ended. After a stop this is the normal end; otherwise the recording
    /// ended by itself, and the monitor is told so the call does not prompt again.
    fn capture_exited(&self, pid: u32, code: Option<i32>, live: Option<Child>, exited_at: u64, rejoin: Option<crate::call_filing_host::Rejoin>) {
        // Take the hold before removing a recording from capture or draining.
        let job = self.notes_jobs.clone();
        let (finished, current) = {
            let mut guard = self.inner.lock().unwrap();
            let inner = &mut *guard;
            let Some((run, current)) = take_run(&mut inner.capture, &mut inner.draining, pid) else {
                drop(guard);
                finish_live_transcription(live);
                return;
            };
            if current && run.stop.is_none() {
                inner.monitor.input(Input::CaptureEnded);
            }
            (run, current)
        };
        eprintln!(
            "[richos] meeting notes: capture {} ended (exit {:?}, {}), session {}",
            pid,
            code,
            match finished.stop {
                Some(EndReason::CallEnded) => "the call ended",
                Some(EndReason::Finished) => "finished",
                None => "by itself",
            },
            finished.dir.as_deref().map(Path::display).map(|d| d.to_string()).unwrap_or_else(|| "none".into())
        );
        let mut finished = finished;
        let clean = code == Some(0) && !finished.stalled && finished.stop.is_some();
        let duration = finished.dir.as_deref().filter(|_| finished.recording).and_then(prefix::saved_ms);
        let stopped = duration.map(|ms| finished.started_at.saturating_add(ms).min(exited_at));
        let saved = stopped.is_some();
        if let Some(dir) = finished.dir.as_deref().filter(|_| !clean && finished.recording) {
            logged("retiring interrupted capture", prefix::interrupted(dir,stopped.unwrap_or(exited_at)));
        }
        if !clean && saved {
            finished.warnings.push(meeting_notes::ENDED_BY_ITSELF_WARNING.into());
        }
        if let Some(dir) = finished.dir.as_ref().filter(|_| !saved) {
            self.inner.lock().unwrap().continued.retain(|_, k| k.first != *dir);
        }
        if current && !clean {
            let (started, stopped) = if saved {
                (finished.started_at, stopped.unwrap_or(exited_at))
            } else {
                finished.retry_after.unwrap_or((finished.started_at, exited_at))
            };
            self.warn_stopped(finished.interrupted(saved, started, stopped), saved);
        }
        if saved {
            let generation = finished.receipt.filter(|_| clean);
            self.recording_closed(finished, live, (rejoin, job), generation, if clean { exited_at } else { stopped.unwrap_or(exited_at) });
        } else {
            if finished.continues.is_none() {
                let start = finished.retry_after.map_or(finished.started_at, |(start, _)| start);
                self.record_failure(start, exited_at);
            }
            let had_live_worker = live.is_some();
            finish_live_transcription(live);
            if let Some(dir) = finished.dir.as_deref().filter(|_| finished.recording) {
                if had_live_worker { clear_live_staging(dir, &finished.zone); }
                if let Some(calls) = crate::call_filing_host::get(&self.app) {
                    logged("saving the call", calls.discard_empty(dir, &finished.facts(0)));
                }
                // No readable WAV prefix. Leave the audio itself untouched.
                logged("retiring the empty recording", std::fs::remove_file(dir.join(meeting_notes::MEETING_FILE)));
            }
        }
        self.publish_state();
    }

    fn stop_capture(&self, reason: EndReason) {
        let pid = {
            let mut inner = self.inner.lock().unwrap();
            let Some(mut run) = inner.capture.take() else { return };
            run.stop = Some(reason);
            inner.prompt_number += 1;
            run.receipt = Some(inner.prompt_number);
            inner.view = PanelView::Hidden;
            let pid = run.pid;
            // Finishing from here on; the slot is free for the next call's recording.
            inner.draining.push(run);
            pid
        };
        // SIGINT is the recorder's own clean finish: drain, flush, close the session.
        // SAFETY: `pid` is the child this module spawned and has not reaped (the capture thread
        // reaps it after this signal makes it exit).
        unsafe {
            libc::kill(pid as i32, libc::SIGINT);
        }
        self.emit_saved();
    }

    fn start_failed(&self, error: &std::io::Error, filing: Filing, thread: Option<String>, retry: Option<Interrupted>) {
        eprintln!("[richos] meeting notes: recorder could not start: {error}");
        let now = now_millis();
        self.inner.lock().unwrap().monitor.input(Input::CaptureEnded);
        if retry.is_none() { self.record_failure(now, now); }
        self.warn_stopped(retry.unwrap_or_else(|| Interrupted::before_start(now, filing, thread)), false);
    }

    fn warn_stopped(&self, failed: Interrupted, saved: bool) {
        // Install the retry and the warning under the same lock. A draining
        // recorder cannot overwrite a newer call or bring back a retired prompt.
        {
            let mut inner = self.inner.lock().unwrap();
            if inner.capture.is_some() || !inner.monitor.capture_failed() { return }
            inner.prompt_number += 1;
            inner.view = PanelView::Failed { started_at:failed.started, stopped_at:failed.stopped, saved };
            inner.retry_capture = Some(failed);
        }
        self.ensure_panel();
        logged("recording failure", self.app.emit_to(PANEL, EVENT_PANEL, self.panel_view()));
    }

    /// A recording is closed on disk: write down what the app knows about it (`meeting.json`),
    /// then prepare the notes on that recording.
    fn recording_closed(&self, run: CaptureRun, live: Option<Child>,
        job: (Option<crate::call_filing_host::Rejoin>, Arc<()>), generation:Option<u64>, exited_at: u64) {
        let Some(dir) = run.dir.clone() else {
            finish_live_transcription(live);
            eprintln!("[richos] meeting notes: the recorder closed without naming its session");
            return;
        };
        let facts = ended_facts(&run, exited_at);
        eprintln!(
            "[richos] meeting notes: recorded {} ({}, company {}, partial: {}) into {}",
            facts.title.as_deref().unwrap_or("a call"),
            if facts.manual { "manual" } else { "prompted" },
            run.entity.as_deref().unwrap_or("none"),
            if facts.warnings.is_empty() { "no".to_string() } else { facts.warnings.join(" / ") },
            dir.display()
        );
        if let Err(error) = meeting_notes::write_facts(&dir,&facts) {
            eprintln!("[richos] meeting notes: saving the end of the recording failed: {error}");
            finish_live_transcription(live);
            self.set_processing(Some("notes-failed"));
            logged("reporting a save failure", self.app.emit_to(PANEL, "meeting-panel-error", "RichBrief could not save the call details."));
            return;
        }
        let zone = run.zone.clone();
        let me = self.app.state::<Arc<Meetings>>().inner().clone();
        std::thread::Builder::new()
            .name("meeting-notes".into())
            .spawn(move || {
                let _job = job;
                if let Some(number) = generation {
                    let mut receipt = facts.clone();
                    let id = facts.continues.clone().unwrap_or_else(|| call_id(&dir));
                    if let Some(call) = call_filing::read_calls(&me.corpus_root()).get(&id) {
                        receipt.entity = call.home().and_then(Home::company).map(str::to_owned);
                    }
                    me.show_saved(&dir,&receipt,number);
                }
                finish_live_transcription(live);
                me.prepare_notes(&dir, &zone, facts);
            })
            .ok();
    }

    /// Every meeting a previous launch recorded and never finished ([`meeting_notes::unfinished_sessions`]),
    /// oldest first: its notes are prepared from where they stopped, exactly as at the call's end.
    /// A recording the previous launch never saw end (quit, update or crash mid-call) is first given
    /// the moment its recorder finishes its files, then its end and the line saying it was cut short.
    fn resume_unfinished(&self, sessions: Vec<PathBuf>) {
        for dir in sessions {
            let Some(mut facts) = meeting_notes::read_facts(&dir) else {
                eprintln!("[richos] meeting notes: {} has an unreadable meeting.json; left as it is", dir.display());
                continue;
            };
            let Some(zone) = dir.parent().map(Path::to_path_buf) else { continue };
            eprintln!("[richos] meeting notes: finishing the notes a previous launch left unfinished ({})", dir.display());
            if facts.ended_at == 0 {
                let closed = wait_for_recorder(&dir, RECORDER_CLOSE_WAIT);
                facts = meeting_notes::cut_short(&dir, facts, now_millis());
                eprintln!(
                    "[richos] meeting notes: its recording was cut short by the previous launch's end; the recorder {}",
                    if closed { "had closed its files" } else { "never closed its files (it ends where it stopped)" }
                );
                logged("writing meeting.json", meeting_notes::write_facts(&dir, &facts));
            }
            wait_for_orphaned_transcription(&dir);
            if !dir.join(meeting_notes::TRANSCRIPT_FILE).exists() && !dir.join(meeting_notes::STORED_RECORDING).exists()
                && prefix::saved_ms(&dir).is_none() && meeting_notes::recorder_closed(&dir) {
                if let Some(calls) = crate::call_filing_host::get(&self.app) {
                    logged("saving the call", calls.discard_empty(&dir, &facts));
                }
                logged("retiring the empty recording", std::fs::remove_file(dir.join(meeting_notes::MEETING_FILE)));
                continue;
            }
            self.prepare_notes(&dir, &zone, facts);
        }
    }

    /// Every held call a previous launch left unfiled ([`call_filing::unfinished_filing`]): Rich
    /// reads its notes and files it, or asks the question, exactly as when its notes were made.
    fn resume_filing(&self, calls: Vec<(PathBuf, bool)>) {
        let Some(filing) = crate::call_filing_host::get(&self.app) else { return };
        for (first, failed) in calls {
            let Some(facts) = meeting_notes::read_facts(&first) else { continue };
            eprintln!("[richos] call filing: taking up a held call a previous launch left unfiled");
            filing.held_notes_ready(&first, &facts, failed, self.notes_jobs.clone());
        }
    }

    /// RichOS is quitting (Quit, or the relaunch an update asks for): every recording still running
    /// is told to finish its files now, and its `meeting.json` says where and why it ends, so the
    /// next launch makes its notes ([`Self::resume_unfinished`]). Bounded: a recorder that has not
    /// closed by then still does, by itself, when this app's pipe to it closes.
    fn finish_for_quit(&self, bound: Duration) {
        let runs: Vec<CaptureRun> = {
            let mut inner = self.inner.lock().unwrap();
            let mut runs: Vec<CaptureRun> = inner.draining.drain(..).collect();
            runs.extend(inner.capture.take());
            runs
        };
        if runs.is_empty() {
            return;
        }
        let now = now_millis();
        for run in &runs {
            if let (Some(dir), Some(facts)) = (run.dir.as_deref(), quit_facts(run, now)) {
                logged("writing meeting.json at the quit", meeting_notes::write_facts(dir, &facts));
            }
            if run.stop.is_none() {
                // SAFETY: `pid` is a recorder this module spawned; its capture thread has not
                // reaped it (it was still in the slot this lock just emptied).
                unsafe {
                    libc::kill(run.pid as i32, libc::SIGINT);
                }
            }
        }
        let dirs: Vec<&Path> = runs.iter().filter(|r| r.recording).filter_map(|r| r.dir.as_deref()).collect();
        let deadline = std::time::Instant::now() + bound;
        while dirs.iter().any(|d| !meeting_notes::recorder_closed(d)) && std::time::Instant::now() < deadline {
            std::thread::sleep(Duration::from_millis(50));
        }
        let closed = dirs.iter().filter(|d| meeting_notes::recorder_closed(d)).count();
        eprintln!(
            "[richos] meeting notes: quitting with {} recorder(s) running; {closed} of {} recording(s) closed within {} ms; their notes come at the next launch",
            runs.len(),
            dirs.len(),
            bound.as_millis()
        );
    }

    fn register_retry(&self, turn: String, dir: PathBuf) {
        self.inner.lock().unwrap().retry_turns.insert(turn, dir);
        self.publish_state();
    }

    fn retry_saved(self: &Arc<Self>, turn: String) -> Result<(), String> {
        const UNAVAILABLE: &str = "This saved meeting can't be retried here.";
        let (entity, thread) = self.active_scope();
        let dir = self.inner.lock().unwrap().retry_turns.get(&turn).cloned().ok_or(UNAVAILABLE)?;
        let state = meeting_notes::read_state(&dir);
        let retry = state.retry.filter(|r| r.turn == turn && Some(r.thread.as_str()) == thread.as_deref())
            .filter(|_| state.failure_said && !state.delivered && !state.filed).ok_or(UNAVAILABLE)?;
        let facts = meeting_notes::retry_facts(&self.corpus_root(), &dir, entity.as_deref(), &retry).ok_or(UNAVAILABLE)?;
        let zone = dir.parent().ok_or(UNAVAILABLE)?.to_path_buf();
        // Removing the action claims this one retry. Two clicks cannot queue two jobs.
        self.inner.lock().unwrap().retry_turns.remove(&turn).ok_or(UNAVAILABLE)?;
        self.publish_state();
        let job = self.notes_jobs.clone();
        let (worker, saved) = (self.clone(), dir.clone());
        if let Err(e) = std::thread::Builder::new().name("meeting-notes-retry".into())
            .spawn(move || {
                let _job = job;
                worker.run_notes(&saved, &zone, facts, Some(retry));
                store_audio(&saved, &worker.corpus_root());
            })
        {
            self.register_retry(turn, dir);
            eprintln!("[richos] meeting notes: starting saved retry failed: {e}");
            return Err("RichBrief couldn't start the retry. Your recording is still saved.".into());
        }
        Ok(())
    }

    fn set_processing(&self, what: Option<&str>) {
        {
            let mut inner = self.inner.lock().unwrap();
            inner.processing = what.map(str::to_string);
            if what.is_some() {
                inner.notes_ready = None;
            }
        }
        self.publish_state();
    }

    /// Routine notes finish in history. Explicit conversations stay separate.
    fn prepare_notes(&self, dir: &Path, zone: &Path, facts: MeetingFacts) {
        self.run_notes(dir, zone, facts, None);
        self.app.state::<Arc<Meetings>>().inner().finish_selection(dir);
        store_audio(dir, &self.corpus_root());
    }

    fn run_notes(&self, dir: &Path, zone: &Path, facts: MeetingFacts, retry: Option<SavedRetry>) {
        // One meeting's notes at a time: a rejoin's notes are written from the earlier recordings'
        // transcripts, so those are finished first, and never overwritten by an earlier run.
        let _one_at_a_time = NOTES_RUN.lock().unwrap_or_else(|poisoned| poisoned.into_inner());
        if let Some(request) = &retry {
            let mut state = meeting_notes::read_state(dir);
            if !state.begin_retry(request) {
                return;
            }
            if let Err(e) = meeting_notes::write_state(dir, &state) {
                eprintln!("[richos] meeting notes: claiming the saved retry failed: {e}");
                self.register_retry(request.turn.clone(), dir.to_path_buf());
                return;
            }
            eprintln!("[richos] meeting notes: retrying a saved recording");
        }
        let requested = retry.is_some();
        self.run_claimed(dir, zone, facts, retry, requested);
    }

    fn run_claimed(&self, dir:&Path, zone:&Path, facts:MeetingFacts, retry:Option<SavedRetry>, requested:bool) {
        self.saved_result(dir,false,false);
        self.write_claimed(dir,zone,facts,retry,requested);
        let state = meeting_notes::read_state(dir);
        let ready = state.filed || state.delivered;
        self.saved_result(dir,ready,!ready);
        drop(self.app.emit("meeting-agenda-changed", ()));
    }

    fn write_claimed(&self, dir:&Path, zone:&Path, facts:MeetingFacts, retry:Option<SavedRetry>, requested:bool) {
        self.inner.lock().unwrap().writing = dir.file_name().and_then(|n| n.to_str()).map(str::to_owned);
        self.set_processing(Some("preparing"));
        if !dir.join(meeting_notes::TRANSCRIPT_FILE).is_file() {
            if let Err(why) = self.transcribe(dir, zone, &facts) {
                eprintln!("[richos] meeting notes: transcription failed: {why}");
                let first = facts.continues.as_ref().map(|id| zone.join(id));
                self.failed_job(dir, first.as_deref().unwrap_or(dir), &facts);
                return;
            }
        }
        // The transcription's own warnings join the capture's, so a span it found missing is said
        // in the notes rather than written up as complete; kept in meeting.json beside them.
        let mut facts = facts;
        for w in meeting_notes::transcription_warnings(dir) {
            if !facts.warnings.contains(&w) {
                facts.warnings.push(w);
            }
        }
        logged("writing meeting.json", meeting_notes::write_facts(dir, &facts));
        // A rejoin's recording: the meeting's notes, in its first recording's folder, are written
        // again from every recording so far, without starting another conversation.
        let first = facts.continues.as_ref().map(|name| zone.join(name))
            .or_else(|| (requested || dir.join(meeting_notes::BRIEF_FILE).is_file()).then(|| dir.to_path_buf()));
        if let Some(first) = first {
            let parts = meeting_notes::brief_segments(&first, dir, requested);
            if parts.len() > 1 || facts.continues.is_some() {
                let (transcript, missing) = meeting_notes::joined_transcript(&parts);
                let latest = parts.last().and_then(|s| meeting_notes::read_facts(s)).unwrap_or_else(|| facts.clone());
                let mut notes = meeting_notes::joined_facts(&parts[..parts.len() - 1], &latest, missing);
                if let Some(request) = &retry {
                    notes.thread = Some(request.thread.clone());
                }
                let transcripts: Vec<PathBuf> = parts.iter().map(|s| s.join(meeting_notes::TRANSCRIPT_FILE)).filter(|t| t.is_file()).collect();
                eprintln!("[richos] meeting notes: a rejoin continues the notes of {} ({} recordings)", first.display(), parts.len());
                self.notes_from(dir, &first, &notes, &transcript, &transcripts, true);
                return;
            }
        }
        let transcript = match std::fs::read_to_string(dir.join(meeting_notes::TRANSCRIPT_FILE)) {
            Ok(t) => t,
            Err(e) => {
                eprintln!("[richos] meeting notes: reading the transcript failed: {e}");
                self.failed_job(dir, dir, &facts);
                return;
            }
        };
        self.notes_from(dir, dir, &facts, &transcript, &[dir.join(meeting_notes::TRANSCRIPT_FILE)], false);
    }

    /// The one brief, written into `brief_dir`, with `session`'s attempt
    /// record. `joined`: a rejoin's recording, whose notes are the first recording's brief written
    /// again from every recording ([`meeting_notes::next_step_joined`]).
    fn notes_from(&self, session: &Path, brief_dir: &Path, facts: &MeetingFacts, transcript: &str, transcripts: &[PathBuf], joined: bool) {
        let current = CallFiling::for_notes(&self.corpus_root(), brief_dir, facts.clone());
        let facts = &current;
        let preparation = prepare_brief(
            session,
            joined,
            || self.write_brief_once(brief_dir, facts, transcript, transcripts),
            |n| std::thread::sleep(RETRY_AFTER[(n as usize - 1).min(RETRY_AFTER.len() - 1)]),
        );
        match preparation {
            Ok(PreparedBrief::Deliver(mut state)) => {
                state.filed = true;
                if meeting_notes::write_state(session, &state).is_err() {
                    self.set_processing(Some("notes-failed"));
                    return;
                }
                {
                    let mut inner = self.inner.lock().unwrap();
                    inner.comparison_pending = !inner.help.comparison_seen && inner.help.choice.is_none();
                }
                self.finish_job(brief_dir, facts, false);
            }
            Ok(PreparedBrief::Done) => self.set_processing(None),
            Ok(PreparedBrief::GiveUp) => self.failed_job(session, brief_dir, facts),
            Err((stage, error)) => {
                eprintln!("[richos] meeting notes: {stage} failed, ending this notes run: {error}");
                self.failed_job(session,brief_dir,facts);
            }
        }
    }

    fn call_model(&self) -> Result<PathBuf, String> {
        use std::sync::atomic::Ordering;
        let resolving = || richos_voice::stt::resolve_model(CALL_MODEL);
        if let Ok(model) = resolving() {
            return Ok(model);
        }
        let downloading = || {
            crate::setup_view::video_tools_downloading()
                || self.app.try_state::<Arc<crate::voice_provision::ModelFetchState>>()
                    .is_some_and(|state| state.in_flight.load(Ordering::SeqCst))
        };
        if downloading() {
            self.set_processing(Some("waiting-model"));
            let start = std::time::Instant::now();
            while downloading() && start.elapsed() < MODEL_WAIT {
                if let Ok(model) = resolving() {
                    eprintln!("[richos] meeting notes: transcription model ready after {} ms", start.elapsed().as_millis());
                    self.set_processing(Some("preparing"));
                    return Ok(model);
                }
                std::thread::sleep(Duration::from_millis(500));
            }
            let model = resolving();
            eprintln!("[richos] meeting notes: transcription model wait ended after {} ms, available={}", start.elapsed().as_millis(), model.is_ok());
            if let Ok(model) = model {
                self.set_processing(Some("preparing"));
                return Ok(model);
            }
        }
        Err("the call transcription model is not installed yet".into())
    }

    fn live_context(&self, binding: &richos_core::entity::ThreadBinding, request_at: u64) -> Option<meeting_notes::LiveMeetingSource> {
        let corpus = self.corpus_root();
        let (dir, zone, rejoin) = {
            let inner = self.inner.lock().ok()?;
            let run = inner.capture.as_ref()?;
            if !run.ask_allowed(&corpus, binding.entity_id().as_str()) { return None; }
            let (dir, zone) = run.live_scope(binding.entity_id().as_str(), binding.thread_id(), request_at)?;
            let rejoin = run.continues.as_ref().zip(run.event_id.as_ref()).map(|(first, event)| meeting_notes::LiveRejoin {
                first: first.clone(), event: event.clone(), entity: binding.entity_id().as_str().to_owned(),
                thread: binding.thread_id().to_owned(),
            });
            (dir, zone, rejoin)
        };
        Some(meeting_notes::LiveMeetingSource {
            rejoin, dir, zone, request_at, corpus,
            runtime_bin: richos_voice::stt::delivered_runtime_bin_dir(),
        })
    }

    /// Start the live pass when the bundled decoder is already available.
    fn start_live_transcription(&self, recorder_pid: u32, dir: &Path, zone: &Path) -> Option<Child> {
        let Ok(model) = richos_voice::stt::resolve_model(CALL_MODEL) else {
            eprintln!("[richos] meeting notes: live transcription skipped because the model is unavailable");
            return None;
        };
        let command = transcription_command("live-transcribe", dir, zone, &model, &self.corpus_root());
        let result = command.and_then(|mut command| {
            command.arg("--passages").arg("--recorder-pid").arg(recorder_pid.to_string())
                .process_group(0)
                .stdout(Stdio::piped())
                .stderr(Stdio::inherit())
                .spawn()
                .map_err(|e| e.to_string())
        });
        match result {
            Ok(mut child) => {
                if let Some(pipe) = child.stdout.take() {
                    let owner = self.app.state::<Arc<Meetings>>().inner().clone();
                    let dir = dir.to_owned();
                    std::thread::spawn(move || checks::stream(owner, dir, pipe));
                }
                Some(child)
            },
            Err(e) => {
                eprintln!("[richos] meeting notes: live transcription could not start: {e}");
                None
            }
        }
    }

    /// The final pipeline writes its detailed output to `pipeline.log` beside the session.
    fn transcribe(&self, dir: &Path, zone: &Path, facts: &MeetingFacts) -> Result<(), String> {
        let model = self.call_model()?;
        let mut command = transcription_command("run", dir, zone, &model, &self.corpus_root())?;
        let log = std::fs::File::create(dir.join("pipeline.log")).map_err(|e| e.to_string())?;
        command.stdout(log.try_clone().map_err(|e| e.to_string())?).stderr(log);
        if std::fs::read_dir(dir.join(".live-transcription")).is_ok_and(|mut files| {
            files.any(|entry| entry.is_ok_and(|entry| entry.path().extension().is_some_and(|ext| ext == "json")))
        }) {
            command.arg("--live-checkpoints");
        }
        let first = facts.continues.as_ref().map(|id| zone.join(id));
        let current = CallFiling::for_notes(&self.corpus_root(), first.as_deref().unwrap_or(dir), facts.clone());
        match &current.entity {
            Some(e) => command.env("RICHOS_ACTIVE_COMPANY", e),
            None => command.env_remove("RICHOS_ACTIVE_COMPANY"),
        };
        let mut child = command.spawn().map_err(|e| format!("the transcription service did not start: {e}"))?;
        // Its pid beside the session: a quit or crash of the app does not end it, and the next
        // launch must not start a second one on the same files ([`wait_for_orphaned_transcription`]).
        let marker = dir.join(TRANSCRIBING_FILE);
        logged("noting the transcription's pid", std::fs::write(&marker, child.id().to_string()));
        let started = std::time::Instant::now();
        let result = loop {
            match child.try_wait() {
                Ok(Some(status)) if status.success() => break Ok(()),
                Ok(Some(status)) => {
                    break Err(format!("the transcription ended with {status}"));
                }
                Ok(None) if started.elapsed() < TRANSCRIBE_DEADLINE => std::thread::sleep(Duration::from_millis(500)),
                _ => {
                    logged("stopping the transcription", child.kill());
                    logged("reaping the transcription", child.wait());
                    break Err("the transcription took longer than an hour".into());
                }
            }
        };
        logged("removing the transcription's pid", std::fs::remove_file(&marker));
        result
    }

    /// One attempt at the brief: one tool-free call under the conversation's account (Bust a
    /// bug's execution), the answer checked, `brief.md` written atomically.
    fn write_brief_once(&self, dir: &Path, facts: &MeetingFacts, transcript: &str, transcripts: &[PathBuf]) -> Result<(), String> {
        let state = self.app.state::<crate::AppState>();
        let (bin, folder) = crate::bug_report::claude_for(&state);
        let engine = state.engine_dir.lock().unwrap().clone();
        let (annotated, citations) = meeting_notes::brief_sources(transcripts)
            .unwrap_or_else(|_| (transcript.to_owned(), Default::default()));
        // His confirmed changes to this meeting's notes: the writer is told them, and the write
        // below reapplies each one or keeps the confirmed notes (`brief_changes`).
        let confirmed = richos_core::brief_changes::confirmed(dir);
        let prompt = meeting_notes::writer_prompt(&engine, facts, &annotated, &confirmed)
            .map_err(|err| format!("meeting writer instructions could not be loaded: {err}"))?;
        let input = richos_core::bug_report::writer_input(&prompt, None);
        let answer = crate::bug_report::ask_rich_within(&self.app, &bin, folder.as_deref(), dir, &input, BRIEF_DEADLINE)?;
        let brief = meeting_notes::accept_brief(&answer)?;
        let brief = meeting_notes::link_brief_sources(&brief, &citations);
        richos_core::brief_changes::write_regenerated(dir, &brief).map(|_| ())
    }

    /// Deliver an explicitly requested check in its own conversation.
    fn say(&self, facts: &MeetingFacts, text: &str, files: &[PathBuf]) -> Result<SavedRetry, String> {
        if facts.filing.is_some() && facts.thread.is_none() {
            return Err("this call has no conversation to say it in".into());
        }
        let state = self.app.state::<crate::AppState>();
        let mut spine = state.spine.lock().map_err(|_| "the conversation is unavailable".to_string())?;
        let turn = spine.raise_proactive(facts.thread.as_deref(), AttentionTier::Digest, text).map_err(|e| e.to_string())?;
        let thread = facts.thread.clone().or_else(|| spine.active_thread().map(str::to_string)).ok_or("no conversation")?;
        if !files.is_empty() {
            spine.witness_app_files(&thread, &turn, files).map_err(|e| e.to_string())?;
        }
        Ok(SavedRetry { turn, thread })
    }

    // ---- scope: which company this meeting belongs to ----------------------------------------

    /// The prompt's company line (round 146), or nothing with one company.
    fn prompt_line(&self, event_id: Option<&str>) -> Option<serde_json::Value> {
        crate::call_filing_host::get(&self.app).and_then(|f| f.prompt_line(event_id))
    }

    fn failed_job(&self, session: &Path, first: &Path, facts: &MeetingFacts) {
        let mut state = meeting_notes::read_state(session);
        state.failure_said = true;
        if meeting_notes::write_state(session,&state).is_err() {
            self.set_processing(Some("notes-failed"));
            return;
        }
        self.finish_job(first, facts, true);
    }

    fn finish_job(&self, first:&Path, facts:&MeetingFacts, failed:bool) {
        if let Some(calls) = crate::call_filing_host::get(&self.app) {
            let latest = CallFiling::for_notes(&self.corpus_root(), first, facts.clone());
            let facts = &latest;
            if held(facts) {
                calls.held_notes_ready(first, facts, failed, self.notes_jobs.clone());
            } else {
                calls.filed(first, facts, failed);
                // A delayed move invalidates history. Run that comparison
                // after the last writer releases the folder instead.
                if !failed && first.parent() == Some(meeting_zone(&self.corpus_root(), facts.entity.as_deref()).as_path()) {
                    self.check_change(first, facts);
                }
            }
        }
        self.set_processing(None);
    }

    /// Capture the displayed conversation's binding without waiting for a running turn.
    fn active_scope(&self) -> (Option<String>, Option<String>) {
        let state = self.app.state::<crate::AppState>();
        use richos_core::read_view::SpineView;
        let view = state.reader.snapshot();
        if let Some(b) = view.active_binding() {
            return (Some(b.entity_id().as_str().to_string()), Some(b.thread_id().to_string()));
        }
        (None, None)
    }

    /// The corpus the service writes meeting evidence into: the app's resolved corpus, else the
    /// service's own default (`tools/richos-service/lib/config.js` `DEFAULT_CORPUS_ROOT`).
    fn corpus_root(&self) -> PathBuf {
        let state = self.app.state::<crate::AppState>();
        let install = state.loro_install.lock().unwrap();
        crate::meetings_corpus_root(install.as_ref())
    }
}

fn finish_live_transcription(live: Option<Child>) {
    let Some(mut child) = live else { return };
    let start = Instant::now();
    loop {
        match child.try_wait() {
            Ok(Some(status)) => {
                eprintln!("[richos] meeting notes: live transcription ended with {status}");
                return;
            }
            Ok(None) if start.elapsed() < LIVE_TRANSCRIPTION_DRAIN => {
                std::thread::sleep(Duration::from_millis(100));
            }
            _ => {
                // This child is the leader of a group created for this recording only. End
                // its decoder too, so the final pass can take over the missing chunk.
                unsafe { libc::killpg(child.id() as i32, libc::SIGKILL) };
                logged("reaping live transcription", child.wait());
                eprintln!("[richos] meeting notes: live transcription did not drain; finishing from retained audio");
                return;
            }
        }
    }
}

/// Once a call is processed its WAV audio is no longer needed in that shape: the service replaces
/// it with one compressed copy (`richos-service store-audio`, `audio-storage.js`) and refuses a
/// call whose transcript is not made yet. What it kept and removed goes to the call's `pipeline.log`.
/// It runs with the call model `live-excerpt` reads with ([`read_live_excerpt`]), so the live
/// checkpoints a rejoin quotes stay verified once the WAV is gone; with no call model on this Mac
/// yet, the WAV stays until a later launch.
fn store_audio(dir: &Path, corpus: &Path) {
    let Some(zone) = dir.parent() else { return };
    let Ok(model) = richos_voice::stt::resolve_model(CALL_MODEL) else {
        eprintln!("[richos] meeting notes: no call model yet, so a processed call keeps its WAV audio for now");
        return;
    };
    let mut command = match transcription_command("store-audio", dir, zone, &model, corpus) {
        Ok(command) => command,
        Err(e) => {
            eprintln!("[richos] meeting notes: storing a processed call's audio: {e}");
            return;
        }
    };
    let log = match std::fs::OpenOptions::new().create(true).append(true).open(dir.join("pipeline.log")) {
        Ok(log) => log,
        Err(e) => {
            eprintln!("[richos] meeting notes: the call's log could not be opened to store its audio: {e}");
            return;
        }
    };
    match log.try_clone() {
        Ok(out) => command.stdout(out).stderr(log),
        Err(_) => command.stdout(Stdio::null()).stderr(log),
    };
    match command.status() {
        Ok(status) if status.success() => {}
        Ok(status) => eprintln!("[richos] meeting notes: storing a processed call's audio ended with {status}; its WAV files stay"),
        Err(e) => eprintln!("[richos] meeting notes: storing a processed call's audio did not start: {e}"),
    }
}

fn clear_live_staging(dir: &Path, zone: &Path) {
    let Some(service) = service_cli() else { return };
    let mut command = Command::new(node_bin());
    command.arg(service).arg("clear-live-staging").arg(dir).arg("--zone").arg(zone).stdin(Stdio::null());
    installed_paths(&mut command);
    if !command.status().is_ok_and(|status| status.success()) {
        eprintln!("[richos] meeting notes: live transcription staging could not be cleared after capture failed");
    }
}

/// The transcription service this launch carries: `RICHOS_SERVICE_BIN` (the pointer the app
/// already honors for the vocabulary service), else the copy the engine archive carries in the
/// voice delivery contract's product layout, `<engine>/service/tools/richos-service/...`, whose
/// relative imports reach `<engine>/service/engine/voice` and the extension module beside it
/// (`make-engine-asset.sh`). Never a checkout found by walking up.
pub fn service_cli() -> Option<PathBuf> {
    if let Some(p) = std::env::var_os("RICHOS_SERVICE_BIN").map(PathBuf::from).filter(|p| p.is_file()) {
        return Some(p);
    }
    let engine = richos_voice::stt::delivered_runtime_bin_dir()?.parent()?.parent()?.to_path_buf();
    let p = engine.join(SERVICE_ENTRY);
    p.is_file().then_some(p)
}

pub fn live_context(app: &AppHandle, binding: &richos_core::entity::ThreadBinding, request_at: u64) -> Option<meeting_notes::LiveMeetingSource> {
    app.try_state::<Arc<Meetings>>()?.live_context(binding, request_at)
}

fn transcription_command(action: &str, dir: &Path, zone: &Path, model: &Path, corpus: &Path) -> Result<Command, String> {
    let service = service_cli().ok_or("this build has no transcription service installed")?;
    let mut command = Command::new(node_bin());
    command.arg(service).arg(action).arg(dir).env("RICHOS_DROP_ZONE", zone)
        .env("LORO_CORPUS", corpus).env("RICHOS_WHISPER_MODEL", model).stdin(Stdio::null());
    installed_paths(&mut command);
    if let Ok(whisper) = richos_voice::stt::resolve_whisper_bin() {
        command.env("RICHOS_WHISPER_BIN", whisper);
    }
    Ok(command)
}

// The call record can supersede both the company and the chat in
// meeting.json. Name only siblings verified against that same call.
fn rejoin_recordings(source: &meeting_notes::LiveMeetingSource, link: &meeting_notes::LiveRejoin) -> Option<Vec<String>> {
    let calls = call_filing::checked_calls(&source.corpus).ok()?;
    let call = calls.get(&link.first)?;
    if !call.allows(Some(&link.entity)) || call.zone != source.zone
        || call.thread.as_ref() != Some(&link.thread) || call_id(&source.zone.join(&link.first)) != link.first {
        return Some(Vec::new());
    }
    let first = source.zone.join(&link.first);
    let original = meeting_notes::read_facts(&first)?;
    Some(meeting_notes::segments(&first).into_iter().filter_map(|dir| {
        let name = call_id(&dir);
        let saved = meeting_notes::read_facts(&dir)?;
        if saved.thread.is_some() && saved.thread != original.thread && saved.thread != call.thread {
            return None;
        }
        let (path, facts) = richos_core::call_history::recording(&source.corpus, Some(&link.entity), &name)?;
        (dir == path && facts.event_id.as_ref() == Some(&link.event)
            && facts.thread.as_ref() == Some(&link.thread)).then_some(name)
    }).collect())
}

/// Runs in the status MCP process only when Rich asks for current-call evidence.
pub fn read_live_excerpt(source: &meeting_notes::LiveMeetingSource, seconds: u32) -> serde_json::Value {
    use std::os::unix::fs::DirBuilderExt;
    let started = Instant::now();
    richos_voice::stt::set_delivered_runtime_bin(source.runtime_bin.clone());
    let result = (|| {
        let model = richos_voice::stt::resolve_model(CALL_MODEL).ok()?;
        let mut command = transcription_command("live-excerpt", &source.dir, &source.zone, &model, &source.corpus).ok()?;
        let now = std::time::SystemTime::now().duration_since(std::time::UNIX_EPOCH).ok()?.as_nanos();
        let scratch = std::env::temp_dir().join(format!("richbrief-live-tool-{}-{now}", std::process::id()));
        std::fs::DirBuilder::new().mode(0o700).create(&scratch).ok()?;
        if let Some(rejoin) = &source.rejoin {
            let mut grant = serde_json::to_value(rejoin).ok()?;
            if let Some(names) = rejoin_recordings(source, rejoin) {
                grant["recordings"] = serde_json::json!(names);
            }
            command.arg("--rejoin").arg(grant.to_string());
        }
        command.arg("--at").arg(source.request_at.to_string())
            .arg("--seconds").arg(seconds.to_string()).arg("--save-partial").env("TMPDIR", &scratch)
            .stdout(Stdio::piped()).stderr(Stdio::null());
        let result = run_bounded_line(command, LIVE_EXCERPT_DEADLINE, |_| {});
        let excerpt = result.ok().filter(|(status, _)| status.success())
            .and_then(|(_, bytes)| serde_json::from_slice::<serde_json::Value>(&bytes).ok())
            .filter(|value| value["passages"].is_array())
            .or_else(|| serde_json::from_slice(&std::fs::read(scratch.join("partial.json")).ok()?).ok());
        logged("removing the live meeting excerpt scratch", std::fs::remove_dir_all(scratch));
        excerpt
    })();
    eprintln!("[richos] meeting notes: live excerpt available={} elapsed_ms={}", result.is_some(), started.elapsed().as_millis());
    match result {
        Some(excerpt) => serde_json::json!({ "status": "available",
            "coverageReference": source::coverage(&source.dir, &excerpt), "excerpt": excerpt }),
        None => serde_json::json!({ "status": "unavailable" }),
    }
}

enum PreparedBrief {
    Deliver(BriefState),
    Done,
    GiveUp,
}

/// Runs under NOTES_RUN. A failed checkpoint ends this run before a retry or delivery can
/// act on stale disk state. The transcript and any brief already saved stay available.
fn prepare_brief(
    session: &Path,
    joined: bool,
    mut write: impl FnMut() -> Result<(), String>,
    mut wait: impl FnMut(u32),
) -> Result<PreparedBrief, (&'static str, std::io::Error)> {
    let mut state = meeting_notes::read_state(session);
    loop {
        let step = if joined { meeting_notes::next_step_joined(&state) } else { meeting_notes::next_step(session, &state) };
        match step {
            NextStep::Write(n) => match write() {
                Ok(()) => {
                    eprintln!("[richos] meeting notes: brief written on attempt {n}");
                    if joined {
                        state.written = true;
                        meeting_notes::write_state(session, &state).map_err(|e| ("recording the joined brief", e))?;
                    }
                }
                Err(why) => {
                    eprintln!("[richos] meeting notes: brief attempt {n} failed: {why}");
                    state.attempts = n;
                    state.last_error = Some(why);
                    meeting_notes::write_state(session, &state).map_err(|e| ("recording the attempt", e))?;
                    if n < meeting_notes::MAX_ATTEMPTS {
                        wait(n);
                    }
                }
            },
            NextStep::Deliver => return Ok(PreparedBrief::Deliver(state)),
            NextStep::Done => return Ok(PreparedBrief::Done),
            NextStep::GiveUp => return Ok(PreparedBrief::GiveUp),
        }
    }
}

/// The running transcription's pid, beside its session while it runs.
const TRANSCRIBING_FILE: &str = "transcribing.pid";

/// Held while one meeting's notes are prepared ([`Meetings::prepare_notes`]).
static NOTES_RUN: Mutex<()> = Mutex::new(());

/// RichOS is quitting: finish every running recording's files and keep what the next launch
/// needs to make its notes (handover review rv-20261013T145354Z-da4ac5cf-c86a #1). Called from the
/// app's exit path; a launch without meeting notes has nothing to do.
pub fn quit(app: &AppHandle) {
    if let Some(meetings) = app.try_state::<Arc<Meetings>>() {
        meetings.finish_for_quit(QUIT_CLOSE_WAIT);
    }
}

/// What a closed recording's `meeting.json` says: a normal end (the call ended, or Finish meeting)
/// as it is, and a recorder that ended by itself, told by nobody, cut off where it ended (PRD line
/// 33: "Distinguish normal finish from a cut-off recording").
fn ended_facts(run: &CaptureRun, ended_at: u64) -> MeetingFacts {
    let mut facts = run.facts(ended_at);
    if run.stop.is_none() && !facts.warnings.iter().any(|w| w == meeting_notes::ENDED_BY_ITSELF_WARNING) {
        facts.warnings.push(meeting_notes::ENDED_BY_ITSELF_WARNING.to_string());
    }
    facts
}

/// What a quit writes as a recording's `meeting.json`: one already told to stop (the call ended,
/// or Finish meeting) ended where it was told to; one still running is cut short by the quit, and its notes
/// say so. Nothing for a recorder that never started writing.
fn quit_facts(run: &CaptureRun, now: u64) -> Option<MeetingFacts> {
    let dir = run.dir.as_deref().filter(|_| run.recording)?;
    Some(if run.stop.is_some() { run.facts(now) } else { meeting_notes::cut_short(dir, run.facts(0), now) })
}

/// Wait, at most `bound`, for a recorder to close its session's files (a previous launch's
/// recorder finishes them when that launch's pipe to it closes). True when it did.
fn wait_for_recorder(dir: &Path, bound: Duration) -> bool {
    let deadline = std::time::Instant::now() + bound;
    while !meeting_notes::recorder_closed(dir) {
        if std::time::Instant::now() >= deadline {
            return false;
        }
        std::thread::sleep(Duration::from_millis(200));
    }
    true
}

/// A transcription a previous launch started may still be running: quitting or a crash of the app
/// does not end its child, and two runs on one session would write the same files. The next launch
/// waits for it (at most [`TRANSCRIBE_DEADLINE`]), then goes on from what it left. It is recognized
/// by the pid it left AND its own command line naming this session, never by a process name.
fn wait_for_orphaned_transcription(dir: &Path) {
    let Some(pid) = std::fs::read_to_string(dir.join(TRANSCRIBING_FILE)).ok().and_then(|s| s.trim().parse::<u32>().ok()) else {
        return;
    };
    let started = std::time::Instant::now();
    let mut waited = false;
    while transcription_running(pid, dir) && started.elapsed() < TRANSCRIBE_DEADLINE {
        if !waited {
            eprintln!("[richos] meeting notes: the previous launch's transcription (pid {pid}) is still running; waiting for it");
            waited = true;
        }
        std::thread::sleep(Duration::from_secs(2));
    }
    if waited {
        eprintln!("[richos] meeting notes: the previous launch's transcription (pid {pid}) ended after {} s", started.elapsed().as_secs());
    }
}

/// Process `pid` is running and is the transcription of this session (`richos-service run <dir>`).
fn transcription_running(pid: u32, dir: &Path) -> bool {
    let out = Command::new("/bin/ps").args(["-ww", "-p", &pid.to_string(), "-o", "command="]).stdin(Stdio::null()).stderr(Stdio::null()).output();
    out.is_ok_and(|o| o.status.success() && String::from_utf8_lossy(&o.stdout).contains(&*dir.to_string_lossy()))
}

/// The call-transcription model: the service's default tier ("quantized"), the batch ladder's
/// top (`engine/voice/models`), and one of the two models setup already fetches.
pub const CALL_MODEL: &str = "large-v3-turbo-q5_0";

/// Where the engine archive puts the service's entry point (`make-engine-asset.sh`).
pub const SERVICE_ENTRY: &str = "service/tools/richos-service/bin/richos-service.js";

/// The runtime's Node, else `RICHOS_NODE_BIN`, else the first on PATH (a development launch).
fn node_bin() -> PathBuf {
    richos_voice::stt::delivered_runtime_bin_dir()
        .map(|b| b.join("node"))
        .filter(|n| n.is_file())
        .or_else(|| std::env::var_os("RICHOS_NODE_BIN").map(PathBuf::from))
        .unwrap_or_else(|| PathBuf::from("node"))
}

/// The recorder's word about the microphone side, for the recording panel: a warning is shown and
/// goes once that very warning is taken back or its gap is over. True when it changed.
fn microphone_warning(event: &serde_json::Value, shown: &mut Option<String>) -> bool {
    let next = if event["channel"] != "microphone" {
        return false;
    } else if event["stalled"] == true {
        event["message"].as_str().map(str::to_owned)
    } else if shown.is_some() && [&event["clearsWarning"], &event["ended"]].iter().any(|over| shown.as_deref() == over.as_str()) {
        None
    } else {
        return false;
    };
    let changed = *shown != next;
    *shown = next;
    changed
}

/// The input picked in RichOS, for the recorder: the same pick Talk to Rich listens to.
fn microphone_args(data_dir: &Path) -> Vec<String> {
    richos_voice::microphone::choice(data_dir)
        .map(|pick| vec!["--microphone".into(), pick.input, "--instead-of".into(), pick.instead_of])
        .unwrap_or_default()
}

/// Explicit installed paths for a child: the runtime's `bin` first on PATH (so the companion's
/// coordinator, which runs `/usr/bin/env node`, gets the runtime's Node), its ffmpeg named, and
/// the service CLI for the coordinator (`RICHOS_SERVICE_CLI`). Nothing is found by walking up a
/// checkout; a launch with no delivered runtime keeps its own PATH.
fn installed_paths(command: &mut Command) {
    if let Some(bin) = richos_voice::stt::delivered_runtime_bin_dir() {
        command.env("PATH", format!("{}:/usr/bin:/bin:/usr/sbin:/sbin", bin.display()));
        if bin.join("ffmpeg").is_file() {
            command.env("RICHOS_FFMPEG_BIN", bin.join("ffmpeg"));
        }
    }
    if let Some(cli) = service_cli() {
        command.env("RICHOS_SERVICE_CLI", cli);
    }
}

/// "12 October 2026" for the meeting's local day (the design's example brief).
pub fn date_line(at_ms: u64) -> String {
    const MONTHS: [&str; 12] = ["January", "February", "March", "April", "May", "June", "July", "August", "September", "October", "November", "December"];
    let secs = (at_ms / 1000) as libc::time_t;
    // SAFETY: localtime_r writes into the tm we own; a zeroed tm is a valid initial value.
    let mut tm: libc::tm = unsafe { std::mem::zeroed() };
    let ok = unsafe { !libc::localtime_r(&secs, &mut tm).is_null() };
    if !ok {
        return String::new();
    }
    format!("{} {} {}", tm.tm_mday, MONTHS[(tm.tm_mon.clamp(0, 11)) as usize], tm.tm_year + 1900)
}

fn log_prompt_actions(monitor: &MeetingMonitor, actions: &[Action]) {
    for action in actions {
        let Action::ShowPrompt(kind) = action else { continue };
        let (pid, app) = monitor.prompt_source().map_or((None, None), |(pid, app)| (Some(pid), Some(app)));
        let reason = match kind {
            PromptKind::Unscheduled { .. } => "app_input_with_playback",
            PromptKind::Scheduled { .. } => "calendar_due",
        };
        log_prompt("shown", reason, app, pid);
    }
}

fn log_prompt(outcome: &str, reason: &str, app: Option<&str>, pid: Option<i32>) {
    // No event title, window title, account, executable path or microphone content.
    let app = app.map(|name| friendly_app(name).chars().filter(|ch| !ch.is_control()).take(120).collect::<String>());
    let record = serde_json::json!({ "outcome": outcome, "reason": reason, "app": app, "pid": pid });
    let line = format!("[richos] RichBrief prompt: {record}");
    eprintln!("{line}");
    crate::launch_timing::keep(&line);
}

/// The name a person calls the app. macOS names Zoom's process "zoom.us"; the design says "Call
/// detected in Zoom." Anything else is its own localized name.
pub fn friendly_app(name: &str) -> String {
    match name {
        "zoom.us" | "us.zoom.xos" => "Zoom".into(),
        n if n.starts_with("Microsoft Teams") || n == "com.microsoft.teams2" => "Microsoft Teams".into(),
        "com.google.Chrome" => "Google Chrome".into(),
        n => n.to_string(),
    }
}

/// "Starts in 1 minute." / "Starting now." for a calendar prompt.
pub fn starts_line(starts_at: u64, now: u64) -> String {
    let secs = starts_at.saturating_sub(now) / 1000;
    match (secs + 30) / 60 {
        0 => "Starting now.".into(),
        1 => "Starts in 1 minute.".into(),
        n => format!("Starts in {n} minutes."),
    }
}

// ---- window commands -------------------------------------------------------------------------

/// A result nothing can act on is still said: one log line, never a silent discard.
fn logged<T, E: std::fmt::Display>(what: &str, result: Result<T, E>) {
    if let Err(e) = result {
        eprintln!("[richos] meeting notes: {what} failed: {e}");
    }
}

pub(crate) fn meeting_hold(audio: bool, monitor: &MeetingMonitor, notes: &Arc<()>) -> Option<&'static str> {
    // The monitor records from the click on, before the recorder has started.
    if audio || monitor.is_recording() { Some("RichBrief is recording or saving a call.") }
    else if monitor.in_a_call() { Some("A call is in progress.") }
    else if Arc::strong_count(notes) > 1 { Some("RichBrief is preparing your meeting notes.") }
    else { None }
}

pub(crate) fn update_hold(app: &AppHandle) -> Option<&'static str> {
    let m = app.try_state::<Arc<Meetings>>()?;
    let Ok(inner) = m.inner.try_lock() else {
        return Some("RichOS is checking whether your meeting has finished.");
    };
    meeting_hold(inner.audio_busy(), &inner.monitor, &m.notes_jobs)
}

fn meetings(app: &AppHandle) -> Result<Arc<Meetings>, String> {
    app.try_state::<Arc<Meetings>>().map(|s| s.inner().clone()).ok_or_else(|| "Meeting notes are not available in this build.".into())
}

/// What the panel should show now (its page asks once when it loads).
#[richos_command::command]
pub fn meeting_panel_state(app: AppHandle) -> Option<serde_json::Value> {
    meetings(&app).ok().map(|m| m.panel_view())
}

/// The panel's page laid out a view: the window it needs, shadow room included.
#[richos_command::command]
pub fn meeting_panel_laid_out(app: AppHandle, w: f64, h: f64, aside: bool, number: Option<u64>) {
    if let Ok(m) = meetings(&app) {
        m.laid_out(w, h, number, aside);
        m.set_level(aside && w > 0.0 && h > 0.0);
    }
}

/// The voice bar's grip was pressed: the window follows the pointer (AppKit's own window drag).
/// From Rust, so the page needs no window permission of its own.
#[richos_command::command]
pub fn meeting_panel_drag(app: AppHandle) {
    if let Some(w) = app.get_webview_window(PANEL) {
        logged("dragging the panel", w.start_dragging());
    }
}

impl Meetings {
    /// Ask Rich during a filed call whose meeting has no conversation yet: it is made now, so
    /// he asks where the notes will go. A held call has no company to ask in yet.
    fn ensure_conversation(&self, start: u64, company: Option<&str>) -> Result<(), String> {
        let corpus = self.corpus_root();
        let (entity, title, series) = {
            let inner = self.inner.lock().unwrap();
            let run = inner.capture.as_ref().filter(|run| run.recording && run.started_at == start
                && company.is_none_or(|c| run.entity.as_deref() == Some(c))).ok_or("That call has changed.")?;
            if run.entity.as_deref().is_some_and(|id| !run.ask_allowed(&corpus, id)) {
                return Err("That call has changed.".into());
            }
            if run.thread.is_some() {
                return Ok(());
            }
            let Some(entity) = run.entity.clone() else {
                // A build without call filing keeps its old answer; a held call is chosen first.
                return match crate::call_filing_host::get(&self.app) {
                    Some(_) => Err("Pick where this call goes first, then ask Rich.".into()),
                    None => Ok(()),
                };
            };
            (entity, run.title.clone().unwrap_or_default(), run.filing.meeting.as_ref().and_then(|m| m.series.clone()))
        };
        let calls = crate::call_filing_host::get(&self.app).ok_or("Call filing is not available in this build.")?;
        let thread = calls.meeting_thread(&entity, &title, series.as_deref())?;
        let mut inner = self.inner.lock().unwrap();
        if let Some(run) = inner.capture.as_mut().filter(|r| r.started_at == start && r.thread.is_none() && r.entity.as_deref() == Some(entity.as_str())
            && r.filing.home.as_ref().and_then(Home::company) == Some(entity.as_str())) {
            if let Some(dir) = run.dir.as_deref() {
                let id = run.continues.clone().unwrap_or_else(|| call_id(dir));
                calls.remember_thread(&id, &entity, &thread);
            }
            run.thread = Some(thread);
            if let Some(dir) = run.dir.clone() {
                logged("writing meeting.json", meeting_notes::write_facts(&dir, &run.facts(0)));
            }
        }
        Ok(())
    }
}

impl Inner {
    fn between_prompts(&self) -> bool {
        matches!(self.view, PanelView::Hidden | PanelView::Saved { ready: true, failed: false, .. })
    }

    fn audio_busy(&self) -> bool {
        self.capture.is_some() || !self.draining.is_empty() || self.view == PanelView::Starting
    }
}

/// Is a call filed nowhere (held, or not a company call)? Only a recording made since call
/// filing existed: an older one keeps the old path.
/// One batch of the monitor's decisions takes notes from the prompt it hides: Take Notes (and a
/// manual start or a retry) hides the prompt and starts the recording together.
fn takes_notes(actions: &[Action]) -> bool {
    actions.iter().any(|action| matches!(action, Action::StartCapture { .. }))
}

fn held(facts: &MeetingFacts) -> bool {
    facts.filing.as_ref().is_some_and(|f| f.home.as_ref().and_then(Home::company).is_none())
}

/// RichBrief's panel asks the company question, unless something else is on it (never during
/// a call: the question then waits in RichBrief, under Needs you and on the phone).
pub fn show_question(app: &AppHandle, question: Option<serde_json::Value>) {
    let (Ok(m), Some(question)) = (meetings(app), question) else { return };
    let free = {
        let inner = m.inner.lock().unwrap();
        inner.capture.is_none() && matches!(inner.view, PanelView::Hidden | PanelView::Saved { .. } | PanelView::Ask { .. } | PanelView::Comparison { .. })
    };
    if free {
        m.show(PanelView::Ask { question });
    }
}

/// The company on the prompt or the recording panel was changed: a company id, "none" or "held".
#[richos_command::command]
pub fn meeting_call_company(app: AppHandle, choice: String) -> Result<(), String> {
    let m = meetings(&app)?;
    let calls = crate::call_filing_host::get(&app).ok_or("Call filing is not available in this build.")?;
    let view = m.inner.lock().unwrap().view.clone();
    match view {
        PanelView::Prompt { title, sub, .. } => {
            let event = m.inner.lock().unwrap().prompt_event.clone().unwrap_or(None);
            calls.choose_before(event.as_deref(), &choice)?;
            eprintln!("[richos] call filing: chosen on the prompt (chose)");
            m.show(PanelView::Prompt { title, sub, filing: calls.prompt_line(event.as_deref()) });
        }
        PanelView::Recording { started_at, .. } => {
            let (id, filing, note) = {
                let inner = m.inner.lock().unwrap();
                let run = inner.capture.as_ref().filter(|r| r.started_at == started_at).ok_or("That recording has changed.")?;
                let id = run.call_id().ok_or("That recording has changed.")?;
                let (filing, note) = calls.choose_during(&run.filing, &choice)?;
                (id.to_owned(), filing, note)
            };
            // "Decide after the call" is only offered while still held.
            if let Some(home) = filing.home {
                calls.move_call(&id, home, call_filing::Rung::Chose)?;
            }
            eprintln!("[richos] call filing: chosen during the call (chose)");
            let mut inner = m.inner.lock().unwrap();
            if let PanelView::Recording { started_at: current, note: line, .. } = &mut inner.view {
                if *current == started_at { *line = Some(note); }
            }
            drop(inner);
            logged("the panel event", app.emit_to(PANEL, EVENT_PANEL, m.panel_view()));
        }
        _ => return Err("That call has changed.".into()),
    }
    drop(app.emit("meeting-agenda-changed", ()));
    Ok(())
}

// The choice replaces the conversation but never redirects an active writer.
pub(super) fn show_recorded_choice(app: &AppHandle, id: &str, calls: &crate::call_filing_host::CallFiling,
                                    home: &Home, rung: &call_filing::Rung) {
    let Ok(m) = meetings(app) else { return };
    m.forget_drafts(id, home.company());
    let mut inner = m.inner.lock().unwrap();
    let receipt = match &mut inner.view {
        PanelView::Comparison { receipt: Some(saved) } => saved.as_mut(),
        view => view,
    };
    if let PanelView::Saved { call, company, .. } | PanelView::Retained { call, company, .. } = receipt {
        if call == id { *company = home.company().map(str::to_owned); }
    }
    if let Some(previous) = inner.retry_capture.as_mut().and_then(|r| r.previous.as_mut())
        .filter(|p| call_id(&p.first) == id) {
        previous.entity = home.company().map(str::to_owned);
        previous.thread = None;
        previous.filing.home = Some(home.clone());
        previous.filing.rung = Some(rung.clone());
    }
    if let Some(run) = inner.capture.as_mut().filter(|r| r.call_id() == Some(id)) {
        run.show_choice(home, rung);
        let line = calls.recording_line(&run.filing);
        if let PanelView::Recording { filing, note, .. } = &mut inner.view {
            *filing = line;
            *note = None;
        }
    }
    drop(inner);
    m.publish_state();
    m.publish_checks();
}

pub(super) fn check_moved_call(app: &AppHandle, first: &Path) {
    let Ok(m) = meetings(app) else { return };
    let sessions = meeting_notes::segments(first);
    let Some(latest) = sessions.last().and_then(|dir| meeting_notes::read_facts(dir)) else { return };
    m.check_change(first, &latest);
}

/// A call was moved (call_filing_host.rs): a rejoin of its meeting later in this launch continues
/// it in its new place, company and conversation, never the one it left (mid-job review
/// rv-20261210T234739Z-4587586f-cbc1).
pub fn call_moved(app: &AppHandle, old_first: &Path, new_first: &Path, entity: Option<&str>, thread: Option<&str>, rung: &call_filing::Rung) {
    let Ok(m) = meetings(app) else { return };
    let mut inner = m.inner.lock().unwrap();
    let inner = &mut *inner;
    let retry = inner.retry_capture.iter_mut().filter_map(|r| r.previous.as_mut());
    for known in inner.continued.values_mut().chain(retry).filter(|k| k.first == old_first) {
        known.first = new_first.to_path_buf();
        known.zone = new_first.parent().map(Path::to_path_buf).unwrap_or_default();
        known.entity = entity.map(str::to_string);
        known.thread = thread.map(str::to_string);
        known.filing.home = Some(entity.map_or(Home::Personal, |e| Home::Company(e.to_string())));
        known.filing.rung = Some(rung.clone());
    }
}

/// The call's question was answered somewhere else (the call's page, his phone) or the call was
/// filed another way: the panel's card for it goes.
pub fn question_settled(app: &AppHandle, call: &str) {
    let Ok(m) = meetings(app) else { return };
    let asking = matches!(&m.inner.lock().unwrap().view, PanelView::Ask { question } if question["call"] == call);
    if asking {
        m.show(PanelView::Hidden);
    }
}

/// The panel's question card was put away (Later) or finished: the panel goes.
#[richos_command::command]
pub fn meeting_question_done(app: AppHandle) {
    if let Ok(m) = meetings(&app) {
        if matches!(m.inner.lock().unwrap().view, PanelView::Ask { .. }) {
            m.show(PanelView::Hidden);
        }
    }
}

/// Use the same eligible accounts, latest revisions and timed invitations as
/// the monitor. A row here cannot start capture or contribute to coverage.
pub(super) fn agenda(app: &AppHandle) -> (Vec<CalendarMeeting>, Option<MeetingFacts>, Option<String>) {
    let Ok(m) = meetings(app) else { return Default::default() };
    let inner = m.inner.lock().unwrap();
    let now = now_millis();
    let today = date_line(now);
    let events = inner.calendar.iter()
        .filter(|event| event.starts_at >= now && event.starts_at - now < 26 * 60 * 60_000)
        .filter(|event| date_line(event.starts_at) == today)
        .filter(|event| !inner.monitor.answered_occurrence(&event.event_id, event.starts_at))
        .cloned().collect();
    let active = inner.capture.as_ref().filter(|run| run.recording && run.stop.is_none());
    let writing = match inner.processing.as_deref() {
        Some("preparing" | "waiting-model") => inner.writing.clone(),
        _ => match &inner.view {
            PanelView::Saved {session,ready:false,failed:false,..} => Some(session.clone()),
            _ => None,
        },
    };
    (events, active.map(|run| {
        let mut live = run.facts(0);
        live.entity.clone_from(&run.entity);
        live.filing = Some(run.filing.clone());
        live
    }), writing)
}

// Called on durable changes as well as invitation refresh. A slow older
// read cannot put the ready label back after a newer change.
pub(crate) fn refresh_earlier(app: &AppHandle) {
    let Ok(m) = meetings(app) else { return };
    let (number, revision) = {
        let mut inner = m.inner.lock().unwrap();
        if !inner.prompt_prepares || !matches!(inner.view, PanelView::Prompt { .. }) {return;}
        inner.earlier_revision += 1;
        inner.earlier_mark = false;
        (inner.prompt_number,inner.earlier_revision)
    };
    // Even an unmarked prompt may have an open page or a question in flight.
    logged("updating earlier calls", app.emit_to(PANEL, EVENT_PANEL, m.panel_view()));
    std::thread::spawn(move || {
        let Some(calls) = crate::call_filing_host::get(&m.app) else {return};
        if !calls.prepared_list(number) || !m.mark_preparation(number) {return;}
        let mut inner = m.inner.lock().unwrap();
        if inner.prompt_number != number || inner.earlier_revision != revision ||
            !matches!(inner.view, PanelView::Prompt { .. }) {return;}
        inner.earlier_mark = true;
        drop(inner);
        logged("earlier calls", m.app.emit_to(PANEL, EVENT_PANEL, m.panel_view()));
    });
}

/// Accept only the current prompt. No event id or company supplied by the window.
pub(super) fn earlier_event(app: &AppHandle, prompt: u64) -> Option<Option<String>> {
    let m = meetings(app).ok()?;
    let inner = m.inner.lock().ok()?;
    if inner.prompt_number != prompt || !inner.prompt_prepares || !matches!(inner.view, PanelView::Prompt { .. }) {
        return None;
    }
    inner.prompt_event.clone()
}

#[richos_command::command]
pub fn meeting_earlier(app: AppHandle, prompt: u64, revision: Option<u64>, ask: Option<bool>) -> Result<Option<serde_json::Value>, String> {
    if let Some(revision) = revision {
        let m = meetings(&app)?;
        if !m.same_prompt(prompt, revision) { return Ok(None); }
        if ask == Some(true) {
            open_call_window(app, "ask-saved-calls", serde_json::json!(""))?;
            return Ok(None);
        }
        if let Some(page) = m.open_preparation(prompt, revision) {
            return Ok(Some(page));
        }
        let page = m.unmarked_page(prompt);
        return Ok(m.same_prompt(prompt, revision).then_some(page));
    }
    earlier_event(&app, prompt).ok_or("This meeting prompt has changed.")?;
    open_call_window(app, "earlier-calls", serde_json::json!(prompt))?;
    Ok(None)
}

/// Open the notes from the panel: the main window comes forward on the call where it lives.
#[richos_command::command]
pub fn meeting_open_call(app: AppHandle, call: String) -> Result<(), String> {
    open_call_window(app, "call-filing-open", serde_json::json!(call))
}

fn open_call_window(app: AppHandle, event: &'static str, value: serde_json::Value) -> Result<(), String> {
    let owner = app.clone();
    app.run_on_main_thread(move || {
        if crate::conversation_window(&owner).is_none() {
            crate::rebuild_conversation(&owner, false);
        }
        if let Some(window) = crate::conversation_window(&owner) {
            logged("showing the window", window.unminimize());
            logged("showing the window", window.show());
            logged("focusing the window", window.set_focus());
        }
        logged("opening the call", owner.emit(event, value));
    }).map_err(|e| e.to_string())
}

pub fn capturing(app: &AppHandle) -> bool {
    meetings(app).is_ok_and(|m| m.inner.lock().map_or(true, |i| i.audio_busy()))
}

/// A press on the panel: `take` (Take Notes), `not-this-one` (the voice bar's ×), `finish`
/// (Finish meeting), `retry`.
#[richos_command::command]
pub fn meeting_answer(app: AppHandle, answer: String, started_at: Option<u64>) -> Result<(), String> {
    let m = meetings(&app)?;
    if answer == "ask" {
        // After a recording breaks there is no live excerpt. Open an explicit
        // question about saved calls instead. Never send or create a chat here.
        let failed_company = {
            let inner = m.inner.lock().unwrap();
            match inner.view {
                PanelView::Failed { started_at: start, .. } if Some(start) == started_at =>
                    Some(inner.retry_capture.as_ref().and_then(|r| r.previous.as_ref()).and_then(|p| p.entity.clone())),
                PanelView::Recording { started_at: start, .. } if Some(start) == started_at => None,
                _ => return Ok(()),
            }
        };
        if let Some(company) = failed_company {
            return open_call_window(app, "ask-saved-calls", serde_json::json!(company));
        }
        m.ensure_conversation(started_at.ok_or("That call has changed.")?, None)?;
        let state = m.state();
        let start = started_at.filter(|_| started_at == state.started_at && state.conversation.is_some())
            .ok_or("This recording has no active company conversation. Open RichOS to choose a chat.")?;
        let id = now_millis();
        *m.ask.lock().unwrap() = Some((start, id));
        let owner = m.clone();
        return app.clone().run_on_main_thread(move || {
            let result = beside::show(&app);
            eprintln!("[richos] meeting notes: ask placement={} elapsed_ms={}", result.is_ok(), now_millis().saturating_sub(id));
            if let Err(why) = result {
                *owner.ask.lock().unwrap() = None;
                logged("placement notice", app.emit_to(PANEL, "meeting-panel-error", why));
            }
            owner.publish_state();
        }).map_err(|e| e.to_string());
    }
    if answer == "opened" {
        let mut ask = m.ask.lock().unwrap();
        if ask.is_some_and(|(_, id)| Some(id) == started_at) { *ask = None; }
        return Ok(());
    }
    let mut input = answer_input(&answer)?;
    let (actions, view, retained) = {
        let mut inner = m.inner.lock().unwrap();
        // A repeated or stale Finish meeting, against a recording that is not the one on the
        // panel now, is ignored: it never finishes the next recording (PRD line 33).
        if answer == "retry" && (!inner.monitor.capture_failed() ||
            !matches!(inner.view, PanelView::Failed { started_at: start, .. } if Some(start) == started_at)) {
            return Ok(());
        }
        if answer == "finish" && !match inner.view {
            PanelView::Failed { started_at: start, .. } => {
                input = Input::NotThisOne;
                started_at == Some(start)
            }
            PanelView::Recording { started_at: start, .. } => started_at == Some(start),
            PanelView::Starting => started_at.is_none(),
            _ => false,
        } {
            eprintln!("[richos] meeting notes: a Finish meeting press for a recording that is no longer on the panel was ignored");
            return Ok(());
        }
        let actions = inner.monitor.input(input);
        log_prompt_actions(&inner.monitor, &actions);
        let retained = if answer == "finish" {
            match (&inner.view,&inner.retry_capture) {
                (PanelView::Failed {started_at,stopped_at,saved:true},Some(Interrupted {previous: Some(call),..})) =>
                    Some((crate::call_filing_host::call_id(&call.first),call.entity.clone(),*started_at,*stopped_at)),
                _ => None,
            }
        } else {None};
        (actions, inner.view.clone(), retained)
    };
    // The panel is closed by `show`, the one place that emits the page's transition, and never
    // by writing the view behind its back (second review rv-20261013T100322Z-8bfcf4fe-37ac #2).
    if hides_panel(&answer, &view, &actions) {
        m.prompt_closed(false);
        m.show(PanelView::Hidden);
    }
    m.apply(actions);
    if let Some((call,company,start,end)) = retained {
        m.show_retained(call,company,start,end);
    }
    if answer == "not-this-one" { drop(app.emit("meeting-agenda-changed", ())); }
    Ok(())
}

/// The panel's buttons, as the monitor's inputs. "Try again" is its own input: the monitor
/// repeats the failed recording, a detected call still armed (second review #1).
fn answer_input(answer: &str) -> Result<Input, String> {
    match answer {
        "take" => Ok(Input::TakeNotes),
        "retry" => Ok(Input::Retry),
        "not-this-one" => Ok(Input::NotThisOne),
        "finish" => Ok(Input::Stop),
        other => Err(format!("unknown answer {other}")),
    }
}

/// Does this answer close the panel here, rather than through the monitor's `HidePrompt`? The
/// x / "Not this one" always closes it: on a problem card (the monitor may hold nothing to hide)
/// and when the monitor answered nothing at all. A prompt the monitor hides is left to `apply`.
fn hides_panel(answer: &str, view: &PanelView, actions: &[Action]) -> bool {
    answer == "not-this-one" && (actions.is_empty() || matches!(view, PanelView::Failed { .. }))
}

/// Settings and RichBrief's page: "Start meeting notes" (`intent` "start", Take Notes with no
/// prompt) or, while recording, "Stop meeting notes" (`intent` "finish", Finish meeting, naming the
/// recording the button showed by its `started_at`). A press whose intent no longer fits, a second
/// start while one records or a finish for a recording that is not running any more, changes
/// nothing: a double press never starts an unasked recording or finishes the next one.
#[richos_command::command]
pub fn meeting_start_or_stop(app: AppHandle, intent: Option<String>, started_at: Option<u64>, chat: Option<RecordingChat>) -> Result<MeetingState, String> {
    let m = meetings(&app)?;
    let (actions, own_start) = {
        let mut inner = m.inner.lock().unwrap();
        let own_start = inner.monitor.nothing_up();
        let input = match start_or_finish(intent.as_deref(), inner.capture.as_ref().map(|c| c.recording.then_some(c.started_at)), started_at)? {
            Some(input) => input,
            None => {
                eprintln!("[richos] meeting notes: a {} press that no longer fits the recording was ignored", intent.as_deref().unwrap_or("start or stop"));
                drop(inner);
                return Ok(m.state());
            }
        };
        let actions = inner.monitor.input(input);
        log_prompt_actions(&inner.monitor, &actions);
        (actions, own_start)
    };
    m.apply_pressed(actions, own_start, chat.as_ref());
    Ok(m.state())
}

/// The monitor input a Start or Stop meeting notes press is, or None when it no longer fits.
/// `current` is the running recording (`Some(None)` while it is still starting, `Some(Some(t))`
/// once recording since `t`), `shown` the recording the pressed button showed.
fn start_or_finish(intent: Option<&str>, current: Option<Option<u64>>, shown: Option<u64>) -> Result<Option<Input>, String> {
    Ok(match (intent, current) {
        (Some("start") | None, None) => Some(Input::ManualStart),
        (Some("start"), Some(_)) => None,
        (Some("finish"), Some(running)) => (running == shown).then_some(Input::Stop),
        (Some("finish"), None) => None,
        (None, Some(_)) => Some(Input::Stop),
        (Some(other), _) => return Err(format!("unknown meeting notes press {other}")),
    })
}

#[richos_command::command]
pub fn meeting_set_help(app: AppHandle, level: HelpLevel) -> Result<MeetingState, String> {
    let m = meetings(&app)?;
    {
        let mut inner = m.inner.lock().unwrap();
        let after = if !inner.help.choice.unwrap_or_default().prepares() && level.prepares() {
            now_millis()
        } else { inner.help.count_after };
        let help = Help { choice: Some(level), comparison_seen: true, count_after:after, ..inner.help };
        if save_preferences(&m.marker, inner.system_audio_seen, inner.monitor.paused(), help).is_err() {
            crate::chat_list::record("RichBrief preference", "save failed", None);
            return Err("Your choice couldn’t be saved. Try again.".into());
        }
        inner.help = help;
        if matches!(inner.view, PanelView::Comparison { .. }) {
            inner.comparison_until = Some(Instant::now() + Duration::from_secs(60));
        }
        inner.comparison_pending = false;
    }
    if !level.briefs() {m.cancel_notices();}
    m.reset_briefing();
    refresh_earlier(&app);
    crate::chat_list::record("RichBrief preference", "saved", None);
    m.publish_state();
    if matches!(m.inner.lock().unwrap().view, PanelView::Comparison { .. }) {
        logged("the meeting comparison", app.emit_to(PANEL, EVENT_PANEL, m.panel_view()));
    }
    Ok(m.state())
}

#[richos_command::command]
pub fn meeting_close_comparison(app: AppHandle) -> Result<(), String> {
    let m = meetings(&app)?;
    {
        let mut inner = m.inner.lock().unwrap();
        let idle = inner.monitor.between_calls() && !inner.audio_busy();
        if !saved::close_comparison(&mut inner.view, idle) { return Ok(()); }
    }
    logged("closing the meeting comparison", app.emit_to(PANEL, EVENT_PANEL, m.panel_view()));
    Ok(())
}

/// Settings: "Pause meeting prompts" and the chip's Resume.
#[richos_command::command]
pub fn meeting_set_paused(app: AppHandle, paused: bool) -> Result<MeetingState, String> {
    let m = meetings(&app)?;
    let actions = {
        let mut inner = m.inner.lock().unwrap();
        let actions = inner.monitor.set_paused(paused);
        logged("remembering the pause", m.remember(&inner));
        actions
    };
    m.apply(actions);
    m.publish_checks();
    Ok(m.state())
}

/// Retry a previously saved session from its own failure message, without opening a microphone.
#[richos_command::command]
pub fn meeting_retry_saved(app: AppHandle, turn_id: String) -> Result<(), String> {
    meetings(&app)?.retry_saved(turn_id)
}

#[richos_command::command]
pub fn meeting_connect_calendar(app: AppHandle, action: String) -> Result<MeetingState, String> {
    calendar::start(meetings(&app)?, &action)
}

pub fn return_to_calendar(app: &AppHandle) {
    calendar::return_to_settings(app);
}

/// The workspace grant may also serve mail and files. Change only
/// RichBrief's use of invitations, never the account or its scopes.
#[richos_command::command]
pub fn meeting_use_calendar(app: AppHandle, enabled: bool) -> Result<MeetingState, String> {
    let m = meetings(&app)?;
    if enabled && m.inner.lock().unwrap().help.calendar_slot != 0 {
        return calendar::start(m, "connect");
    }
    let gate = m.calendar_commit.lock().unwrap();
    let (actions, slot) = {
        let mut inner = m.inner.lock().unwrap();
        if calendar::busy(&inner) { return Err("Finish signing in first.".into()); }
        if inner.calendar_accounts.is_empty() { return Err("No calendar is connected.".into()); }
        if inner.calendar_reconnecting.is_some() { return Err("Finish signing in first.".into()); }
        let help = Help { calendar_off: !enabled, apple_resume: None, ..inner.help };
        if help == inner.help {
            drop(inner);
            return Ok(m.state());
        }
        save_preferences(&m.marker, inner.system_audio_seen, inner.monitor.paused(), help)
            .map_err(|_| "The calendar setting couldn’t be saved. Try again.".to_string())?;
        inner.help = help;
        let actions = if enabled {
            let _wake = m.calendar_requests.send(None);
            vec![]
        } else {
            inner.connect = calendar::Connection::default();
            inner.calendar.clear();
            inner.calendar_recovery.clear();
            inner.calendar_reconnect_failed = None;
            inner.monitor.disconnect_calendar()
        };
        (actions, help.calendar_slot)
    };
    let cleanup = if !enabled && slot != 0 {
        let _sync = m.calendar_sync.lock().unwrap();
        calendar_store::retire(&m.marker, &m.corpus_root(), slot)
    } else { Ok(()) };
    drop(gate);
    m.apply(actions);
    m.invalidate_invites();
    m.reset_briefing();
    refresh_earlier(&app);
    m.publish_state();
    drop(app.emit("meeting-agenda-changed", ()));
    cleanup.map_err(|_| "Calendar disconnected. Some downloaded events could not be removed.".to_string())?;
    Ok(m.state())
}

/// Re-authorize a calendar account that the desktop sync identified as needing recovery.
#[richos_command::command]
pub fn meeting_reconnect_calendar(app: AppHandle, vendor: String, account: String) -> Result<MeetingState, String> {
    let m = meetings(&app)?;
    if m.inner.lock().unwrap().help.calendar_slot != 0 {
        return calendar::start(m, "reconnect");
    }
    let account = CalendarAccount { vendor, account };
    {
        let mut inner = m.inner.lock().unwrap();
        if calendar::busy(&inner) || inner.calendar_reconnecting.is_some() {
            return Err("Finish signing in to the other calendar first.".into());
        }
        if !inner.calendar_recovery.get(&account.vendor).is_some_and(|accounts| accounts.contains(&account.account)) {
            drop(inner);
            return Ok(m.state());
        }
        m.calendar_requests.send(Some(account.clone())).map_err(|_| "Calendar sign-in couldn't start.".to_string())?;
        inner.calendar_reconnect_failed = None;
        inner.calendar_reconnecting = Some(account);
    }
    m.publish_state();
    Ok(m.state())
}

/// The main window's view of meeting notes.
#[richos_command::command]
pub fn meeting_state(app: AppHandle) -> MeetingState {
    match meetings(&app) {
        Ok(m) => {
            let mut state = m.state();
            state.apple_calendar_permission = Some(apple::permission());
            if state.return_to_calendar {
                state.return_to_calendar = std::mem::take(&mut m.inner.lock().unwrap().return_to_calendar);
                if state.return_to_calendar {
                    crate::launch_timing::keep("[richos] RichBrief calendar: settings return claimed");
                }
            }
            state
        }
        Err(_) => MeetingState { unanswered_count: 0, help_level: help_level(&app), help_choice: None, automatic_preparation: false, available: false, paused: false, recording: false, audio_busy: false, conversation: None, review: None, started_at: None, processing: None, notes_ready: None, retry_turns: Vec::new(), calendar_recovery: Vec::new(), calendar_accounts: vec![], calendar_setup: calendar::Setup::default(), calendar_vendor: None, apple_calendar_permission: None, calendar_off: false, calendar_connect: calendar::Connection::default(), return_to_calendar: false, calendar_managed: false, calendar_reselect_apple: false, calendar_can_edit: false, calendar_edit_granted: false },
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    /// Review rv-20261211T024857Z-9101bd54-ce8e #1: only the batch that records the prompt's call
    /// keeps the company chosen on it; Not this one and the call ending forget it.
    #[test]
    fn help_choice_persists_independently_of_pause_and_the_default() {
        let root = tempfile::tempdir().unwrap();
        let marker = root.path().join("meeting-notes.json");
        let initial = Help::default();
        assert!(initial.choice.is_none());
        assert_eq!(initial.choice.unwrap_or_default(), HelpLevel::Proactive);
        for (level, prepares, briefs) in [(HelpLevel::OnDemand, false, false),
            (HelpLevel::QuietlyProactive, true, false), (HelpLevel::Proactive, true, true)] {
            let saved = Help { choice: Some(level), comparison_seen: true, calendar_off: true, ..Default::default() };
            save_preferences(&marker, true, true, saved).unwrap();
            let read: serde_json::Value = serde_json::from_slice(&std::fs::read(&marker).unwrap()).unwrap();
            assert_eq!(read["paused"], true);
            assert_eq!(read["systemAudioSeen"], true);
            let help: Help = serde_json::from_value(read["help"].clone()).unwrap();
            assert_eq!(help, saved);
            assert_eq!((level.prepares(), level.briefs()), (prepares, briefs));
        }
        assert!(save_preferences(&root.path().join("missing/file"), false, false, initial).is_err());
    }

    #[test]
    fn only_take_notes_keeps_the_company_chosen_on_the_prompt() {
        let started = WatchLine::Started { pid: 10, family: "us.zoom.xos".into(), app: Some("zoom.us".into()), at: 0 };
        let stopped = WatchLine::Stopped { pid: 10, family: "us.zoom.xos".into(), exited: false, at: 30_000 };
        // Not this one.
        let mut monitor = MeetingMonitor::new();
        assert!(monitor.watch(&started, 0).iter().any(|a| matches!(a, Action::ShowPrompt(_))));
        let dismissed = monitor.input(Input::NotThisOne);
        assert!(dismissed.contains(&Action::HidePrompt) && !takes_notes(&dismissed), "{dismissed:?}");
        // The call ends with the prompt still up.
        let mut monitor = MeetingMonitor::new();
        monitor.watch(&started, 0);
        monitor.watch(&stopped, 30_000);
        let ended = monitor.tick(30_000 + richos_core::meeting::END_GRACE_MS);
        assert!(ended.contains(&Action::HidePrompt) && !takes_notes(&ended), "{ended:?}");
        // Take Notes.
        let mut monitor = MeetingMonitor::new();
        monitor.watch(&started, 0);
        let taken = monitor.input(Input::TakeNotes);
        assert!(taken.contains(&Action::HidePrompt) && takes_notes(&taken), "{taken:?}");
    }

    #[test]
    fn a_failed_attempt_checkpoint_ends_the_run_before_backoff() {
        let session = tempfile::tempdir().unwrap();
        std::fs::create_dir(session.path().join(meeting_notes::STATE_FILE)).unwrap();
        let mut calls = 0;
        let mut waits = 0;

        let result = prepare_brief(session.path(), false, || {
            calls += 1;
            assert_eq!(calls, 1, "a retry requires a saved attempt");
            Err("fixture writer unavailable".into())
        }, |_| waits += 1);
        assert!(matches!(result, Err(("recording the attempt", _))));
        assert_eq!(calls, 1);
        assert_eq!(waits, 0);
        assert_eq!(meeting_notes::read_state(session.path()).attempts, 0);

        let later = tempfile::tempdir().unwrap();
        let result = prepare_brief(later.path(), false, || {
            meeting_notes::write_brief(later.path(), "Later meeting").map_err(|e| e.to_string())?;
            Ok(())
        }, |_| panic!("a successful write needs no backoff"));
        assert!(matches!(result, Ok(PreparedBrief::Deliver(_))));
    }

    #[test]
    fn a_failed_joined_checkpoint_ends_the_run_with_the_brief_saved() {
        let zone = tempfile::tempdir().unwrap();
        let first = zone.path().join("01-first");
        let rejoin = zone.path().join("02-rejoin");
        let later = zone.path().join("03-later");
        let pending = zone.path().join("04-pending");
        std::fs::create_dir(&first).unwrap();
        for part in [&rejoin, &later, &pending] {
            std::fs::create_dir(part).unwrap();
            meeting_notes::write_facts(part, &MeetingFacts {
                continues: Some("01-first".into()),
                ended_at: 1,
                ..Default::default()
            }).unwrap();
        }
        std::fs::create_dir(rejoin.join(meeting_notes::STATE_FILE)).unwrap();
        meeting_notes::write_brief(&first, "Original brief").unwrap();
        std::fs::write(first.join(meeting_notes::TRANSCRIPT_FILE), "First").unwrap();
        std::fs::write(rejoin.join(meeting_notes::TRANSCRIPT_FILE), "Rejoin").unwrap();
        assert_eq!(meeting_notes::brief_segments(&first, &rejoin, false), [first.clone(), rejoin.clone()]);

        let mut calls = 0;
        let result = prepare_brief(&rejoin, true, || {
            calls += 1;
            assert_eq!(calls, 1, "the joined brief has already been written");
            meeting_notes::write_brief(&first, "Brief including rejoin").map_err(|e| e.to_string())?;
            Ok(())
        }, |_| panic!("a successful write needs no backoff"));
        assert!(matches!(result, Err(("recording the joined brief", _))));
        assert_eq!(calls, 1);
        assert_eq!(std::fs::read_to_string(first.join(meeting_notes::BRIEF_FILE)).unwrap(), "Brief including rejoin\n");
        assert!(!meeting_notes::read_state(&rejoin).written);

        // Another job can now publish a newer brief. Recovering the earlier job must use the
        // later recording too, even if the later job also failed to save its checkpoint.
        std::fs::write(later.join(meeting_notes::TRANSCRIPT_FILE), "Later").unwrap();
        let result = prepare_brief(&later, true, || {
            meeting_notes::write_brief(&first, "Brief including later recording").map_err(|e| e.to_string())?;
            Ok(())
        }, |_| panic!("a successful write needs no backoff"));
        assert!(matches!(result, Ok(PreparedBrief::Deliver(state)) if state.written));
        assert!(meeting_notes::read_state(&later).written);
        std::fs::remove_file(later.join(meeting_notes::STATE_FILE)).unwrap();
        let parts = meeting_notes::brief_segments(&first, &rejoin, false);
        assert_eq!(parts, [first, rejoin, later]);
        let (transcript, missing) = meeting_notes::joined_transcript(&parts);
        assert_eq!(missing, 0);
        assert_eq!(transcript, ["First", "Rejoin", "Later"].join(&format!("\n\n{}\n\n", meeting_notes::REJOINED_MARK)));
    }

    #[test]
    fn calendar_reconnect_accepts_only_the_selected_providers_sign_in_endpoint() {
        let address = |vendor, url| {
            let line = serde_json::to_vec(&serde_json::json!({"authorizationUrl": url})).unwrap();
            calendar_sign_in_address(vendor, &line)
        };
        let google = "https://accounts.google.com/o/oauth2/v2/auth?state=example";
        let microsoft = "https://login.microsoftonline.com/consumers/oauth2/v2.0/authorize?state=example";
        assert_eq!(address("google", google).as_deref(), Some(google));
        assert_eq!(address("microsoft", microsoft).as_deref(), Some(microsoft));
        assert!(address("microsoft", google).is_none());
        assert!(address("google", "https://accounts.google.com.example.test/o/oauth2/v2/auth").is_none());
        assert!(address("google", "https://accounts.google.com@elsewhere.example.test/o/oauth2/v2/auth").is_none());
    }

    fn run(pid: u32) -> CaptureRun {
        CaptureRun {
            pid,
            started_at: 0,
            title: None,
            event_id: None,
            manual: false,
            zone: PathBuf::new(),
            entity: None,
            thread: None,
            continues: None,
            filing: Filing::default(),
            dir: None,
            recording: true,
            live_unavailable: false,
            retry_after: None,
            stalled: false,
            stop: None, receipt: None,
            warnings: Vec::new(),
            _stdin: None,
        }
    }

    #[test]
    fn a_silent_microphone_is_on_the_recording_panel_until_it_is_heard() {
        let warning = "The microphone (Capture card) is giving RichOS only silence.";
        let silent = serde_json::json!({"channel": "microphone", "stalled": true, "message": warning});
        let heard = serde_json::json!({"channel": "microphone", "stalled": false, "message": "Back.", "clearsWarning": warning});
        let mut shown = None;
        assert!(!microphone_warning(&heard, &mut shown));
        assert!(microphone_warning(&silent, &mut shown));
        assert_eq!(shown.as_deref(), Some(warning));
        assert!(!microphone_warning(&serde_json::json!({"channel": "system-audio", "stalled": true, "message": "x"}), &mut shown));
        assert!(microphone_warning(&heard, &mut shown));
        assert_eq!(shown, None);
        // Audio that stopped arriving: the panel says so until it is back, the notes keep the gap.
        let gap = "The microphone stopped sending audio; your side is silent from here.";
        let stopped = serde_json::json!({"channel": "microphone", "stalled": true, "message": gap});
        let back = serde_json::json!({"channel": "microphone", "stalled": false, "message": "Back.", "ended": gap});
        let mut capture = run(9);
        assert!(capture.update_capture_warning(&stopped, gap) && microphone_warning(&stopped, &mut shown));
        assert_eq!(shown.as_deref(), Some(gap));
        assert!(!capture.update_capture_warning(&back, "Back."));
        assert!(microphone_warning(&back, &mut shown), "the panel still says the side is silent");
        assert_eq!((shown.take(), capture.facts(0).warnings), (None, vec![gap.to_string()]));
    }

    #[test]
    fn microphone_audio_clears_the_access_warning_and_keeps_channel_gaps() {
        let mut capture = run(9);
        let stalled = serde_json::json!({"stalled": true});
        let access_warning = "The microphone may be giving only silence.";
        let gap = "System audio stopped arriving.";
        assert!(capture.update_capture_warning(&stalled, access_warning));
        assert!(capture.update_capture_warning(&stalled, gap));
        assert_eq!(capture.facts(0).warnings, [access_warning, gap]);
        let headset = "The microphone (Headset) may be giving only silence.";
        let replaced = serde_json::json!({"stalled": true, "clearsWarning": access_warning});
        assert!(capture.update_capture_warning(&replaced, headset));
        assert_eq!(capture.facts(0).warnings, [gap, headset], "the warning still names the former input");
        let replaced = serde_json::json!({"stalled": true, "clearsWarning": headset});
        assert!(capture.update_capture_warning(&replaced, access_warning));

        let recovered = serde_json::json!({"stalled": false, "clearsWarning": access_warning});
        assert!(capture.update_capture_warning(&recovered, "The microphone is sending audio again."));
        assert_eq!(capture.facts(0).warnings, [gap]);
        assert!(!capture.update_capture_warning(&recovered, "The microphone is sending audio again."));
    }

    #[test]
    fn live_excerpt_is_bound_to_the_current_recordings_company_and_thread() {
        let mut capture = run(9);
        capture.entity = Some("acme".into());
        capture.thread = Some("original-thread".into());
        capture.started_at = 100;
        capture.zone = PathBuf::from("/corpus/acme/evidence/meetings");
        let dir = capture.zone.join("this-call");
        capture.dir = Some(dir.clone());
        assert_eq!(capture.live_scope("acme", "original-thread", 101), Some((dir, capture.zone.clone())));
        assert!(capture.live_scope("other", "original-thread", 101).is_none());
        assert!(capture.live_scope("acme", "other-thread", 101).is_none());
        assert!(capture.live_scope("acme", "original-thread", 99).is_none());
        capture.stop = Some(EndReason::CallEnded);
        assert!(capture.live_scope("acme", "original-thread", 101).is_none());
    }

    #[test]
    fn filing_moments_ask_follows_the_choice_and_revokes_the_old_chat() {
        let root = tempfile::tempdir().unwrap();
        let corpus = root.path();
        let zone = meeting_zone(corpus, Some("old"));
        let mut capture = run(1);
        capture.zone = zone.clone();
        capture.entity = Some("old".into());
        capture.thread = Some("original".into());
        capture.event_id = Some("event".into());
        capture.filing.home = Some(Home::Company("old".into()));
        for name in ["first", "second"] {
            let dir = zone.join(name);
            capture.dir = Some(dir.clone());
            capture.continues = (name == "second").then(|| "first".into());
            std::fs::create_dir_all(&dir).unwrap();
            meeting_notes::write_facts(&dir, &capture.facts(0)).unwrap();
        }
        let calls = serde_json::from_value(serde_json::json!({"calls":[{
            "id":"first","starts_at":0,"zone":zone,"title":"Meeting","thread":"new","notes_ready":false,
            "state":{"state":"filed","home":Home::Company("new".into()),"rung":call_filing::Rung::Chose}
        }]})).unwrap();
        call_filing::write_calls(corpus, &calls).unwrap();
        assert!(!capture.ask_allowed(corpus, "old"));
        capture.show_choice(&Home::Company("new".into()), &call_filing::Rung::Chose);
        capture.thread = Some("new".into());
        assert!(capture.ask_allowed(corpus, "new"));
        let foreign = zone.join("foreign");
        std::fs::create_dir_all(&foreign).unwrap();
        meeting_notes::write_facts(&foreign, &MeetingFacts {
            thread: Some("unrelated".into()), ..capture.facts(0)
        }).unwrap();
        let source = meeting_notes::LiveMeetingSource {
            dir: zone.join("second"), zone, corpus: corpus.to_owned(), runtime_bin: None, request_at: 10, rejoin: None,
        };
        let mut link = meeting_notes::LiveRejoin {
            first: "first".into(), entity: "new".into(), thread: "new".into(), event: "event".into(),
        };
        assert_eq!(rejoin_recordings(&source, &link).unwrap(), ["first", "second"]);
        link.entity = "old".into();
        assert!(rejoin_recordings(&source, &link).unwrap().is_empty());
    }

    #[test]
    fn filing_moments_rejoin_uses_the_record_after_a_live_choice() {
        let root = tempfile::tempdir().unwrap();
        let corpus = root.path();
        let zone = meeting_zone(corpus, Some("acme"));
        let first = zone.join("first");
        std::fs::create_dir_all(&first).unwrap();
        let mut capture = run(1);
        capture.zone = meeting_zone(corpus, None);
        capture.dir = Some(capture.zone.join("first"));
        let stale = capture.resume_at(&capture.zone.join("first"));
        for part in ["first", "second"] {
            capture.dir = Some(capture.zone.join(part));
            capture.continues = (part == "second").then(|| "first".into());
            assert_eq!(capture.call_id(), Some("first"));
            capture.show_choice(&Home::Company("acme".into()), &call_filing::Rung::Chose);
            assert_eq!(capture.filing.home.as_ref().and_then(Home::company), Some("acme"));
            assert_eq!(capture.entity.as_deref(), Some("acme"));
            capture.thread = Some("ask".into());
            assert!(capture.live_scope("acme", "ask", 12).is_some());
            capture.show_choice(&Home::Company("lumen".into()), &call_filing::Rung::Chose);
            assert!(capture.live_scope("acme", "ask", 12).is_none());
            let closed = ended_facts(&capture, 12);
            assert!(closed.entity.is_none() && closed.filing.unwrap().home.is_none());
        }
        let meeting = call_filing::Meeting { starts_at: 10, ..Default::default() };
        let calls = serde_json::from_value(serde_json::json!({"calls": [{
            "id":"first","title":"Review","starts_at":11,"zone":zone,"meeting":meeting,
            "state":{"state":"filed","home":Home::Company("acme".into()),"rung":call_filing::Rung::Chose},
            "notes_ready":true
        }]})).unwrap();
        call_filing::write_calls(corpus, &calls).unwrap();
        meeting_notes::write_facts(&first, &MeetingFacts { started_at:11, ended_at:12, event_id:Some("event".into()),
            entity:Some("acme".into()), ..Default::default() }).unwrap();
        assert!(continuation(corpus, Some(stale.clone()), Some(("event",20))).is_none());
        for cached in [Some(stale), None] {
            let known = continuation(corpus, cached, Some(("event",10))).unwrap();
            assert_eq!(known.first, first);
            assert_eq!(known.filing.home, Some(Home::Company("acme".into())));
            assert_eq!(known.zone, zone);
            assert_eq!(known.entity.as_deref(), Some("acme"));
        }
        assert!(continuation(corpus, None, Some(("event",20))).is_none(), "next occurrence");
    }

    #[test]
    fn retry_without_a_named_chat_uses_the_first_filing_or_asks() {
        use richos_core::{entity::{EntityId, EntityRegistry}, ledger::Ledger, spine::Spine};
        let dir = tempfile::tempdir().unwrap();
        let mut spine = Spine::new(Ledger::open(dir.path().join("events")).unwrap());
        let ids = ["northwind", "lumen"].map(|id| EntityId::parse(id).unwrap());
        spine.set_entity_registry(EntityRegistry::from_existing_ids(&ids));
        let first = spine.create_thread("First", &ids[0]).unwrap();
        let later = spine.create_thread("Other", &ids[1]).unwrap();
        spine.switch_thread(&later).unwrap();
        let at = |index: usize| Filing {
            home: Some(Home::Company(ids[index].to_string())), rung: Some(call_filing::Rung::StartedHere),
            ..Default::default()
        };
        let mut capture = run(1);
        capture.filing = at(0);
        capture.thread = Some(first.clone());
        let retry = |run: &CaptureRun| recording_start(Some(&run.interrupted(false, 1, 2)), None, &spine,
            || Some((at(1), Some(later.clone())))).unwrap();
        let failed = Interrupted::before_start(1, at(0), Some(first.clone()));
        assert_eq!(recording_start(Some(&failed), None, &spine, || panic!()).unwrap(), (at(0), Some(first.clone())));
        assert_eq!(retry(&capture), (at(0), Some(first)));
        capture.thread = Some(later.clone());
        let (stale, here) = retry(&capture);
        assert!(stale.home.is_none() && here.is_none());
        capture.filing = Filing::held(None, None);
        capture.thread = None;
        let (held, here) = retry(&capture);
        assert!(held.home.is_none() && here.is_none());
        assert_eq!(held.rung, Some(call_filing::Rung::StartedHere));
    }

    #[test]
    fn retry_without_audio_keeps_the_chat_that_started_the_recording() {
        use richos_core::{entity::{EntityId, EntityRegistry}, ledger::Ledger, spine::Spine};
        let dir = tempfile::tempdir().unwrap();
        let mut spine = Spine::new(Ledger::open(dir.path().join("events")).unwrap());
        let ids = ["northwind", "lumen"].map(|id| EntityId::parse(id).unwrap());
        spine.set_entity_registry(EntityRegistry::from_existing_ids(&ids));
        let lumen = spine.create_thread("First", &ids[1]).unwrap();
        let chat = |company: &str, thread: Option<&str>| serde_json::from_value::<RecordingChat>(
            serde_json::json!({"company": company, "thread": thread})).unwrap();
        let other = chat("northwind", None);
        for original in [chat("lumen", None), chat("lumen", Some(&lumen))] {
            let mut run = run(7);
            let (filing, thread) = recording_start(None, Some(&original), &spine, || panic!()).unwrap();
            let mut failure = Interrupted::before_start(1, filing, thread);
            for press in [None, Some(&other), None] {
                (run.filing, run.thread) = recording_start(Some(&failure), press, &spine, || panic!()).unwrap();
                assert_eq!((run.filing.clone(), run.thread.clone()), original.filing(&spine));
                failure = run.interrupted(false, 1, 2);
            }
        }
    }

    #[test]
    fn an_unscheduled_retry_and_a_second_break_keep_the_original_scope() {
        let mut run = run(1);
        run.zone = PathBuf::from("meetings");
        run.entity = Some("original".into());
        run.thread = Some("first-chat".into());
        let known = run.resume_at(&run.zone.join("first"));
        let next = capture_scope(Some(&known), || panic!("switched company"), || panic!("new call"));
        assert_eq!(next.continues.as_deref(),Some("first"));
        assert_eq!(next.entity.as_deref(),Some("original"));
        assert_eq!(next.thread.as_deref(),Some("first-chat"));
        run.continues = next.continues;
        assert_eq!(run.resume_at(&run.zone.join("second")),known);
        run.dir = None;
        assert_eq!(run.resume_after_failure(false), Some(known));
        run.continues = None;
        assert_eq!(run.resume_after_failure(false), None);
    }

    #[test]
    fn a_rejoin_goes_where_the_meetings_first_recording_went() {
        let corpus = PathBuf::from("/corpus");
        let known = Continued {
            first: PathBuf::from("/corpus/companies/acme/evidence/meetings/2026-10-14T10-00-00Z--system--call"),
            zone: PathBuf::from("/corpus/companies/acme/evidence/meetings"),
            entity: Some("acme".into()),
            thread: Some("t1".into()),
            filing: Filing::default(),
        };
        // He switched to another company's conversation during the break.
        let now = || (Some("globex".to_string()), Some("t2".to_string()));
        assert_eq!(
            capture_scope(Some(&known), now, || corpus.clone()),
            Scope { zone: known.zone.clone(), entity: Some("acme".into()), thread: Some("t1".into()), continues: Some("2026-10-14T10-00-00Z--system--call".into()) },
            "the rejoin's recording went to the conversation he is in now, as a new meeting"
        );
        assert_eq!(
            capture_scope(None, now, || corpus.clone()),
            Scope { zone: meeting_zone(&corpus, Some("globex")), entity: Some("globex".into()), thread: Some("t2".into()), continues: None }
        );
    }

    #[test]
    fn an_early_joins_recording_is_the_calendar_meeting_its_rejoin_continues() {
        // rv-20261014T132419Z-a81de6d6-6891 #1 (`fixtures/rejoin_review.py`): joined 100 s early,
        // notes started before the calendar reminder was due, so the recording had no event; the
        // monitor learned at the call's end that it WAS that meeting, but the recording was never
        // told, and the rejoin started separate notes in whatever conversation was open then.
        use richos_core::meeting::MeetingApp;
        let early = CalendarMeeting { event_id: "Early".into(), title: "Early".into(), starts_at: 300_000, ends_at: Some(2_100_000), app: Some(MeetingApp::Zoom) };
        let calendar = [early];
        let zoom = |pid: i32, on: bool, at: u64| {
            if on {
                WatchLine::Started { pid, family: "us.zoom.xos".into(), app: Some("zoom.us".into()), at }
            } else {
                WatchLine::Stopped { pid, family: "us.zoom.xos".into(), exited: false, at }
            }
        };
        let corpus = PathBuf::from("/corpus");
        let mut continued: BTreeMap<String, Continued> = BTreeMap::new();
        let mut m = MeetingMonitor::new();
        m.clock(0, &calendar);
        m.watch(&zoom(1, true, 200_000), 200_000);
        let first = m.input(Input::TakeNotes);
        assert!(first.contains(&Action::StartCapture { title: None, event_id: None, manual: false }), "{first:?}");
        // The first recording starts in Acme's conversation and names its session folder.
        let scope = capture_scope(None, || (Some("acme".into()), Some("t1".into())), || corpus.clone());
        let mut capture = CaptureRun { zone: scope.zone.clone(), entity: scope.entity, thread: scope.thread, dir: Some(scope.zone.join("2026-10-14T09-58-20Z--system--call")), ..run(9) };
        let mut actions = Vec::new();
        for t in 201..=908u64 {
            if t == 900 {
                actions.extend(m.watch(&zoom(1, false, 900_000), 900_000));
            }
            actions.extend(m.clock(t * 1000, &calendar));
        }
        let stop = actions.iter().position(|a| *a == Action::StopCapture(EndReason::CallEnded)).expect("the call's end stops the recording");
        // What the app does with each decision, in order, while the recording is still its own.
        for action in &actions[..stop] {
            if let Action::Recognized { title, event_id } = action {
                recognized(&mut capture, &mut continued, title, event_id);
            }
        }
        assert_eq!((capture.title.as_deref(), capture.event_id.as_deref()), (Some("Early"), Some("Early")), "the first recording was never told it was the meeting: {actions:?}");
        // He switched to Globex's conversation during the break, then rejoined.
        let rejoin = m.watch(&zoom(2, true, 930_000), 930_000);
        assert!(rejoin.contains(&Action::StartCapture { title: Some("Early".into()), event_id: Some("Early".into()), manual: false }), "{rejoin:?}");
        let resumed = capture_scope(continued.get("Early"), || (Some("globex".into()), Some("t2".into())), || corpus.clone());
        assert_eq!(
            (resumed.entity.as_deref(), resumed.thread.as_deref(), resumed.continues.as_deref()),
            (Some("acme"), Some("t1"), Some("2026-10-14T09-58-20Z--system--call")),
            "the rejoin started separate notes where he is now"
        );
    }

    #[test]
    fn a_stopped_recorder_finishing_late_never_takes_the_next_recording_with_it() {
        // The next call's prompt shows the moment a call ends (rv-20261013T130528Z #3), so Take
        // Notes can come while the stopped recorder is still draining: its exit is its own.
        let mut capture = Some(run(20));
        let mut draining = vec![run(10)];
        let (old, current) = take_run(&mut capture, &mut draining, 10).unwrap();
        assert_eq!((old.pid, current), (10, false));
        assert_eq!(capture.as_ref().map(|c| c.pid), Some(20), "the new recording keeps running");
        assert!(draining.is_empty());
        let (new, current) = take_run(&mut capture, &mut draining, 20).unwrap();
        assert_eq!((new.pid, current), (20, true));
        assert!(take_run(&mut capture, &mut draining, 20).is_none());
    }

    /// PRD line 33: a normal finish is not "stopped early", and a recorder that ended by itself is
    /// a cut-off recording whose notes say so.
    #[test]
    fn finish_meeting_is_a_normal_end_and_a_recorder_ending_by_itself_is_cut_off() {
        let mut finished = run(40);
        finished.stop = Some(EndReason::Finished);
        let facts = ended_facts(&finished, 9_000);
        assert!(!facts.stopped_early && facts.warnings.is_empty(), "{facts:?}");
        let mut ended = run(41);
        ended.stop = Some(EndReason::CallEnded);
        assert!(ended_facts(&ended, 9_000).warnings.is_empty());
        let by_itself = run(42);
        assert_eq!(ended_facts(&by_itself, 9_000).warnings, vec![meeting_notes::ENDED_BY_ITSELF_WARNING.to_string()]);
    }

    /// A Start or Stop meeting notes press does what its button said, or nothing: a double press
    /// never starts an unasked recording, and a stale Stop never finishes the next recording.
    #[test]
    fn a_start_or_finish_press_that_no_longer_fits_changes_nothing() {
        assert_eq!(start_or_finish(Some("start"), None, None), Ok(Some(Input::ManualStart)));
        assert_eq!(start_or_finish(Some("start"), Some(Some(5)), None), Ok(None), "a second start while recording");
        assert_eq!(start_or_finish(Some("finish"), Some(Some(5)), Some(5)), Ok(Some(Input::Stop)));
        assert_eq!(start_or_finish(Some("finish"), None, Some(5)), Ok(None), "a repeated finish: nothing to finish, nothing started");
        assert_eq!(start_or_finish(Some("finish"), Some(Some(9)), Some(5)), Ok(None), "a stale finish against the next recording");
        assert_eq!(start_or_finish(Some("finish"), Some(None), None), Ok(Some(Input::Stop)), "finishing while it starts");
        assert_eq!(start_or_finish(None, None, None), Ok(Some(Input::ManualStart)));
        assert_eq!(start_or_finish(None, Some(Some(5)), None), Ok(Some(Input::Stop)));
        assert!(start_or_finish(Some("restart"), None, None).is_err());
    }

    #[test]
    fn a_quit_during_a_recording_keeps_it_and_says_it_was_cut_short() {
        // Handover review rv-20261013T145354Z-da4ac5cf-c86a #1: Quit during a recording left it
        // running and unrecoverable. The quit now writes each recording's meeting.json.
        let dir = std::env::temp_dir().join(format!("richos-quit-facts-{}", std::process::id()));
        std::fs::create_dir_all(&dir).unwrap();
        let mut running = run(30);
        running.dir = Some(dir.clone());
        running.started_at = 1_000;
        let facts = quit_facts(&running, 7_000).expect("a running recording is kept");
        assert_eq!(facts.ended_at, 7_000, "it ends at the quit (the recorder had not closed yet)");
        assert_eq!(facts.warnings, vec![meeting_notes::CUT_SHORT_WARNING.to_string()]);
        assert!(!facts.stopped_early);
        // One the call's end had already stopped ended where it was told to: no cut-short line.
        let mut stopped = running.clone();
        stopped.stop = Some(EndReason::CallEnded);
        let facts = quit_facts(&stopped, 7_000).unwrap();
        assert_eq!((facts.ended_at, facts.warnings.len()), (7_000, 0));
        // A recorder that never started writing has nothing to keep.
        let mut starting = running.clone();
        starting.recording = false;
        assert!(quit_facts(&starting, 7_000).is_none());
        std::fs::remove_dir_all(&dir).unwrap();
    }

    #[test]
    fn a_previous_launchs_transcription_is_known_by_its_pid_and_its_session() {
        // Handover review rv-20261013T141401Z-390d6bea-2e23 #2: the next launch resumes the notes,
        // and must wait for a transcription the killed launch left running on the same session.
        let dir = std::env::temp_dir().join(format!("richos-orphan-{}", std::process::id()));
        let other = std::env::temp_dir().join(format!("richos-orphan-other-{}", std::process::id()));
        // Keep the session argument on a process that waits for input. A shell can replace
        // itself with sleep and lose the argument before ps reads it.
        let mut child = Command::new("/bin/cat").arg("-").arg(&dir)
            .stdin(Stdio::piped()).stdout(Stdio::null()).spawn().unwrap();
        let pid = child.id();
        let is_current = transcription_running(pid, &dir);
        let is_other = transcription_running(pid, &other);
        child.kill().unwrap();
        child.wait().unwrap();
        assert!(is_current);
        assert!(!is_other, "another session's run is not this one");
        assert!(!transcription_running(pid, &dir), "an ended run is not waited for");
        // No pid beside the session, or the pid of a run that has ended: it returns (a wait here
        // would hang the test, not pass it).
        wait_for_orphaned_transcription(&dir);
        std::fs::create_dir_all(&dir).unwrap();
        std::fs::write(dir.join(TRANSCRIBING_FILE), pid.to_string()).unwrap();
        wait_for_orphaned_transcription(&dir);
        std::fs::remove_dir_all(&dir).unwrap();
    }

    #[test]
    fn the_brief_dates_the_meeting_by_its_local_day() {
        // 2026-10-12T12:00:00Z: the same calendar day in every zone within eleven hours of UTC.
        assert_eq!(date_line(1_791_806_400_000), "12 October 2026");
    }

    #[test]
    fn the_prompt_names_the_app_as_a_person_does() {
        assert_eq!(friendly_app("zoom.us"), "Zoom");
        assert_eq!(friendly_app("Microsoft Teams (work or school)"), "Microsoft Teams");
        assert_eq!(friendly_app("Google Chrome"), "Google Chrome");
        assert_eq!(friendly_app("com.google.Chrome"), "Google Chrome");
        assert_eq!(friendly_app("Webex"), "Webex");
    }

    #[test]
    fn the_calendar_prompt_counts_minutes() {
        assert_eq!(starts_line(60_000, 0), "Starts in 1 minute.");
        assert_eq!(starts_line(70_000, 0), "Starts in 1 minute.");
        assert_eq!(starts_line(10_000, 0), "Starting now.");
        assert_eq!(starts_line(0, 5_000), "Starting now.");
        assert_eq!(starts_line(180_000, 0), "Starts in 3 minutes.");
    }

    #[test]
    fn the_panel_views_serialize_for_the_page() {
        let v = serde_json::to_value(PanelView::Recording { started_at: 5, note: None, warning: None, filing: None }).unwrap();
        assert_eq!(v, serde_json::json!({"view": "recording", "startedAt": 5, "note": null, "filing": null}));
        let p = serde_json::to_value(PanelView::Prompt { title: "Call detected in zoom.us.".into(), sub: None, filing: None }).unwrap();
        assert_eq!(p["view"], "prompt");
    }

    #[test]
    fn closing_a_failed_captures_bar_goes_through_show_and_try_again_is_a_retry() {
        // Second review rv-20261013T100322Z-8bfcf4fe-37ac #2: the x on a put-aside problem card
        // set the view to Hidden without emitting, so the page kept the bar on screen. The rule
        // now: on a problem card the x closes through `show` (which emits) whatever the monitor
        // answers; `apply`'s HidePrompt then finds it hidden and emits nothing twice.
        let problem = PanelView::Failed { started_at: 10, stopped_at: 20, saved: false };
        let prompt = PanelView::Prompt { title: "Call detected in Zoom.".into(), sub: None, filing: None };
        assert!(hides_panel("not-this-one", &problem, &[Action::HidePrompt]));
        assert!(hides_panel("not-this-one", &problem, &[]));
        assert!(hides_panel("not-this-one", &PanelView::Hidden, &[]));
        assert!(!hides_panel("not-this-one", &prompt, &[Action::HidePrompt]), "apply hides a prompt the monitor hides");
        assert!(!hides_panel("retry", &problem, &[]));
        assert_eq!(answer_input("retry"), Ok(Input::Retry));
        assert_eq!(answer_input("take"), Ok(Input::TakeNotes));
        assert_eq!(answer_input("finish"), Ok(Input::Stop));
        assert!(answer_input("aside").is_err());
    }
}
