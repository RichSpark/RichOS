//! Read one company's linked calls for an upcoming meeting. The original
//! sources own every item. Do not retain a model response across a change.
use super::*;
use crate::call_filing_host::linked::Linked;
use serde_json::{json, Value};
use sha2::{Digest, Sha256};

// Automatic meeting preparation and its dependent daily briefing ship together.
pub(super) const RELEASED: bool = true;

const INSTRUCTION: &str = include_str!("lead-instruction.txt");
#[derive(Debug, Deserialize, Serialize, PartialEq, Eq, Clone, Copy)]
#[serde(rename_all = "lowercase")]
enum Kind {
    Revision,
    Promise,
    Unreadable,
}

#[derive(Clone, Debug, Deserialize, Serialize)]
#[serde(deny_unknown_fields)]
struct Candidate {
    kind: Kind,
    line: String,
    sources: Vec<usize>,
}

fn eligible(line: &str) -> bool {
    let words = line
        .to_lowercase()
        .split(|c: char| !c.is_alphanumeric())
        .filter(|w| !w.is_empty())
        .collect::<Vec<_>>()
        .join(" ");
    !words.is_empty()
        && line.trim() == line
        && line.chars().count() <= 420
        && !line.chars().any(char::is_control)
        && ![
            "now",
            "still",
            "in force",
            "stands",
            "no later note",
            "you owe",
            "overdue",
        ]
        .iter()
        .any(|phrase| format!(" {words} ").contains(&format!(" {phrase} ")))
}

fn missing(linked: &Linked) -> Option<Candidate> {
    let index = linked.notes.len().checked_sub(1)?;
    let last = &linked.notes[index];
    if last.text.is_some() && !last.partial {
        return None;
    }
    Some(Candidate{
        kind:Kind::Unreadable,
        line:format!("The {} recording is incomplete or has no readable notes. I can’t verify what was decided in that call.",date_line(last.at)),
        sources:vec![index],
    })
}

fn personal_action(notes: &str) -> bool {
    let action = notes
        .split_once("**Your actions:**")
        .and_then(|(_, text)| text.split("**").next())
        .unwrap_or("")
        .trim();
    !action.is_empty()
        && !action.starts_with("None recorded.")
        && !action.contains("~~")
        && !action.contains("Done on your word")
        // Done is saved as " (Done <date>.)". A promise cites the whole
        // call, so a mixed list cannot establish which item it came from.
        && !action.contains(" (Done ")
}

// A changed term needs two readable calls. A personal promise must be in
// the latest one. If neither is possible, no notes need to leave the Mac.
fn needs_reader(linked: &Linked) -> bool {
    let Some(last) = linked.notes.last() else {
        return false;
    };
    if last.partial || last.text.is_none() {
        return false;
    }
    last.text.as_deref().is_some_and(personal_action)
        || linked
            .notes
            .iter()
            .rev()
            .skip(1)
            .any(|n| !n.partial && n.text.is_some())
}

fn validate(linked: &Linked, answer: &str) -> Result<Option<Candidate>, ()> {
    // Accept one complete JSON value, optionally fenced. Never extract a
    // fragment from prose or salvage a truncated claim.
    let raw = answer.trim();
    let fence = "```";
    let answer = raw
        .strip_prefix(fence)
        .and_then(|s| s.strip_suffix(fence))
        .and_then(|body| body.split_once('\n'))
        .filter(|(lang, _)| matches!(lang.trim(), "" | "json"))
        .map_or(raw, |(_, body)| body);
    let Some(item) = serde_json::from_str::<Option<Candidate>>(answer).map_err(|_| ())? else {
        return Ok(None);
    };
    if !eligible(&item.line) || missing(linked).is_some() {
        return Err(());
    }
    let get = |i: usize| {
        linked
            .notes
            .get(i)
            .filter(|n| !n.partial)
            .and_then(|n| n.text.as_deref())
            .ok_or(())
    };
    match (item.kind, item.sources.as_slice()) {
        (Kind::Revision, [later, earlier]) if earlier < later => {
            get(*later)?;
            get(*earlier)?;
        }
        (Kind::Promise, [i]) if Some(*i) == linked.notes.len().checked_sub(1) => {
            if !personal_action(get(*i)?) {
                return Err(());
            }
        }
        _ => return Err(()),
    }
    Ok(Some(item))
}

fn input(event: &CalendarMeeting, people: &[String], linked: &Linked) -> Value {
    let rows: Vec<_> = linked
        .notes
        .iter()
        .enumerate()
        .map(|(id, note)| {
            json!({
                "id":id,
                "at":note.at,"title":note.title,"date":date_line(note.at),
                "text":note.text.as_ref().map(|s|meeting_notes::plain_brief_sources(s)),
                "transcript":!note.partial,
            })
        })
        .collect();
    json!({"invitation":{"title":event.title,"start":event.starts_at,"people":people},"chronologicalNotes":rows})
}

// Automatic preparation has its own validation run. Pin the tested model and effort
// without changing conversation settings or the other one-shot readers.
fn preparation_args() -> Vec<String> {
    let mut args = richos_core::bug_report::writer_args();
    args.extend([
        "--model".into(),
        "claude-fable-5-2".into(),
        "--effort".into(),
        "low".into(),
    ]);
    args
}

fn read(
    m: &Meetings,
    event: &CalendarMeeting,
    people: &[String],
    linked: &Linked,
) -> Result<Option<Candidate>, ()> {
    if linked.notes.is_empty() {
        return Ok(None);
    }
    if let Some(item) = missing(linked) {
        return Ok(Some(item));
    }
    if !needs_reader(linked) {
        return Ok(None);
    }
    let state = m.app.state::<crate::AppState>();
    let (bin, folder) = crate::bug_report::claude_for(&state);
    let message = format!("{INSTRUCTION}\n{}", input(event, people, linked));
    let answer = crate::bug_report::ask_rich_using(
        &m.app,
        &bin,
        folder.as_deref(),
        m.marker.parent().ok_or(())?,
        &richos_core::bug_report::writer_input(&message, None),
        Duration::from_secs(45),
        preparation_args(),
    )
    .map_err(|_| ())?;
    validate(linked, &answer)
}

#[derive(Clone)]
pub(super) struct Lead {
    pub promise: bool,
    pub event: String,
    pub at: u64,
    pub company: String,
    pub version: String,
    pub key: String,
    pub line: String,
    pub sources: Vec<String>,
}

fn lead(event: &CalendarMeeting, company: &str, linked: &Linked, item: Candidate) -> Lead {
    let sources: Vec<_> = item
        .sources
        .iter()
        .map(|i| linked.notes[*i].id.clone())
        .collect();
    let key = format!(
        "{:x}",
        Sha256::digest(json!([company, sources]).to_string())
    );
    Lead {
        promise: item.kind == Kind::Promise,
        event: event.event_id.clone(),
        at: event.starts_at,
        company: company.into(),
        version: linked.version.clone(),
        key,
        line: item.line,
        sources,
    }
}

#[derive(Clone, Copy)]
enum Checked {
    Unavailable,
    Quiet,
    Other,
}

#[derive(Clone, Default)]
pub(super) struct Briefing {
    revision: u64,
    reading: bool,
    day: Option<String>,
    offers: Vec<Lead>,
    prepared: Vec<Lead>,
    checked: BTreeMap<String, Checked>,
    // linked.version covers the company, invitation and every linked note.
    // Keep only this day's results, never the note text or a disk copy.
    readings: BTreeMap<String, Reading>,
    complete: bool,
    offered: bool,
    key: String,
    shown: bool,
}

#[derive(Clone)]
struct Reading {
    version: String,
    calls: Vec<String>,
    result: Result<Option<Candidate>, ()>,
}

impl Briefing {
    fn filing_changed(&mut self, call: &str) {
        self.recheck(|_, r| !r.calls.iter().any(|id| id == call));
    }

    fn calendar_changed(&mut self, current: &BTreeMap<String, u64>) {
        self.recheck(|event, _| current.contains_key(event));
    }

    // Revoke visible items immediately. Rebuild from current links and
    // reuse only successful reads with the same invitation and sources.
    fn recheck(&mut self, keep: impl FnMut(&String, &mut Reading) -> bool) {
        let day = self.day.take();
        let mut readings = std::mem::take(&mut self.readings);
        readings.retain(keep);
        self.clear();
        self.day = day;
        self.readings = readings;
    }

    fn previous(&self, event: &str, version: &str) -> Option<Result<Option<Candidate>, ()>> {
        let reading = self.readings.get(event)?;
        (reading.version == version).then(|| reading.result.clone())
    }

    fn save_reading(
        &mut self,
        event: &str,
        linked: &Linked,
        result: &Result<Option<Candidate>, ()>,
    ) {
        // A failure belongs to this pass only. Retry it on the next real
        // invalidation, without polling or repeating successful reads.
        if result.is_err() {
            self.readings.remove(event);
            return;
        }
        self.readings.insert(
            event.into(),
            Reading {
                version: linked.version.clone(),
                calls: linked.notes.iter().map(|n| n.id.clone()).collect(),
                result: result.clone(),
            },
        );
    }

    fn add(&mut self, item: Lead) {
        if self.offers.len() >= 3 || self.offers.iter().any(|old| old.key == item.key) {
            return;
        }
        self.offers.push(item)
    }
    fn for_prompt(&self, event: &str, start: u64) -> Option<Lead> {
        self.prepared
            .iter()
            .find(|l| l.event == event && l.at == start)
            .cloned()
    }
    fn remember(&mut self, item: Lead, external: bool) {
        // The agenda is chronological. Keep an unchanged promise on the first
        // eligible invitation even if later invitations have different titles.
        if item.promise && self.prepared.iter().any(|p| p.promise && p.key == item.key) {
            return;
        }
        if external {
            self.add(item.clone());
        }
        self.prepared.push(item);
    }
    fn expire(&mut self, now: u64) -> bool {
        let count = self.offers.len();
        self.offers.retain(|item| item.at > now);
        if self.offers.is_empty() {
            self.shown = false;
        }
        count != self.offers.len()
    }
    fn resume(&mut self, day: &str) -> bool {
        if self.reading || self.complete {
            return false;
        }
        self.day = Some(day.into());
        self.reading = true;
        true
    }
    fn finish(&mut self, revision: u64, day: &str, complete: bool) {
        self.reading = false;
        if self.revision == revision && complete {
            self.seal(day);
        }
    }
    fn seal(&mut self, day: &str) {
        self.complete = true;
        self.day = Some(day.into());
        self.key = format!(
            "day-{:x}",
            Sha256::digest(
                json!([
                    day,
                    self.offers.iter().map(|l| &l.version).collect::<Vec<_>>()
                ])
                .to_string()
            )
        );
    }
    pub(super) fn clear(&mut self) {
        self.revision += 1;
        self.day = None;
        self.offers.clear();
        self.prepared.clear();
        self.checked.clear();
        self.readings.clear();
        self.complete = false;
        self.offered = false;
        self.shown = false;
    }
    fn fallback(&self, event: &str) -> Option<&'static str> {
        match self.checked.get(event) {
            Some(Checked::Unavailable) => Some(
                "I couldn’t check the notes for this meeting. You can read the earlier calls here.",
            ),
            Some(Checked::Quiet) => Some("Nothing of the three kinds I prepare."),
            None if self.reading => {
                Some("I’m checking today’s calls. You can read the earlier calls here.")
            }
            _ => None,
        }
    }

    pub(super) fn visible(&self) -> Option<&str> {
        self.shown.then_some(self.key.as_str())
    }
}

fn at_risk(m: &Meetings) -> bool {
    let inner = m.inner.lock().unwrap();
    inner.help.calendar_off
        || inner
            .calendar_recovery
            .values()
            .any(|accounts| !accounts.is_empty())
}

pub(crate) fn preparation_status(app: &AppHandle, event: &str) -> Option<&'static str> {
    if !RELEASED || !help_level(app).prepares() {
        return None;
    }
    meetings(app).ok()?.briefing.lock().ok()?.fallback(event)
}

impl Meetings {
    pub(super) fn filing_changed(&self, call: &str) {
        if RELEASED {
            self.briefing.lock().unwrap().filing_changed(call);
            drop(self.app.emit("meeting-notice-changed", ()));
        }
    }

    pub(super) fn calendar_changed(&self, current: &BTreeMap<String, u64>) {
        if RELEASED {
            self.briefing.lock().unwrap().calendar_changed(current);
            drop(self.app.emit("meeting-notice-changed", ()));
        }
    }

    pub(super) fn reset_briefing(&self) {
        if !RELEASED {
            return;
        }
        self.briefing.lock().unwrap().clear();
        drop(self.app.emit("meeting-notice-changed", ()));
    }
    fn current_lead(&self, lead: &Lead, now: u64, daily: bool) -> Option<Value> {
        if (daily && lead.at <= now) || date_line(lead.at) != date_line(now) || at_risk(self) {
            return None;
        }
        let event = self
            .inner
            .lock()
            .ok()?
            .calendar
            .iter()
            .find(|e| e.event_id == lead.event && e.starts_at == lead.at)?
            .clone();
        let filing = crate::call_filing_host::get(&self.app)?;
        let (company, label, _, external) = filing.briefing_scope(&event)?;
        if company != lead.company || (daily && !external) {
            return None;
        }
        let linked = filing.linked_for(&lead.event, lead.at, &company).ok()?;
        if linked.version != lead.version {
            return None;
        }
        let points: Vec<_> = lead
            .sources
            .iter()
            .map(|id| {
                let note = linked.notes.iter().find(|n| n.id == *id)?;
                Some(json!({"id":id,"companyId":company,"title":note.title,"at":note.at}))
            })
            .collect::<Option<_>>()?;
        Some(
            json!({"company":label,"at":event.starts_at,"title":event.title,"line":lead.line,"points":points,"count":linked.notes.len(),"last":linked.notes.last()?.at}),
        )
    }

    pub(super) fn daily(&self, key: Option<&str>, dismiss: bool) -> Option<Value> {
        if !self.can_offer() || at_risk(self) {
            return None;
        }
        let state = self.briefing.lock().ok()?.clone();
        let active = state.visible()?;
        let Some(key) = key else {
            return Some(json!({"key":active}));
        };
        if key != active {
            return None;
        }
        if dismiss {
            let mut current = self.briefing.lock().ok()?;
            if current.visible() != Some(key) {
                return None;
            }
            current.offers.clear();
            current.shown = false;
            drop(current);
            drop(self.app.emit("meeting-notice-changed", ()));
            return Some(json!({"dismissed":true}));
        }
        let now = now_millis();
        let rows: Vec<_> = state
            .offers
            .iter()
            .filter_map(|item| self.current_lead(item, now, true))
            .collect();
        if rows.is_empty() {
            self.reset_briefing();
            refresh_earlier(&self.app);
            return None;
        }
        if !self.can_offer() || self.briefing.lock().ok()?.visible() != Some(key) {
            return None;
        }
        Some(json!({"key":key,"briefing":rows}))
    }

    // No provider work on the button path. Recheck the current invitation and
    // the exact notes on every press. A stale page falls back to the list.
    pub(super) fn prompt_lead(&self, number: u64) -> Option<Lead> {
        if !RELEASED {
            return None;
        }
        let (event, at) = {
            let inner = self.inner.lock().ok()?;
            if inner.prompt_number != number
                || !inner.prompt_prepares
                || !inner.help.choice.unwrap_or_default().prepares()
                || !matches!(inner.view, PanelView::Prompt { .. })
            {
                return None;
            }
            let event = inner.prompt_event.clone().flatten()?;
            let at = inner
                .calendar
                .iter()
                .find(|e| e.event_id == event)?
                .starts_at;
            (event, at)
        };
        self.briefing.lock().ok()?.for_prompt(&event, at)
    }
    // Reserve the promise when marking a prompt, even if it is never opened.
    pub(super) fn mark_preparation(&self, number: u64) -> bool {
        let Some(lead) = self.prompt_lead(number) else {
            return false;
        };
        if !lead.promise {
            return true;
        }
        let mut allowed = false;
        self.edit_notices(|s| allowed = s.claim_promise(&lead))
            .is_some()
            && allowed
    }

    pub(super) fn open_preparation(&self, number: u64, revision: u64) -> Option<Value> {
        let lead = self.prompt_lead(number)?;
        let mut page = self.current_lead(&lead, now_millis(), false)?;
        page["version"] = json!(lead.version);
        if self.prompt_lead(number)?.version != lead.version {
            return None;
        }
        let inner = self.inner.lock().ok()?;
        (inner.earlier_revision == revision && inner.earlier_mark && inner.prompt_number == number)
            .then_some(page)
    }
    pub(super) fn same_prompt(&self, number: u64, revision: u64) -> bool {
        let inner = self.inner.lock().unwrap();
        inner.prompt_number == number
            && inner.earlier_revision == revision
            && inner.prompt_prepares
            && inner.help.choice.unwrap_or_default().prepares()
            && matches!(inner.view, PanelView::Prompt { .. })
    }

    pub(super) fn prompt_history(&self, number: u64) -> Option<(String, String, Linked)> {
        if at_risk(self) {
            return None;
        }
        let event = earlier_event(&self.app, number)??;
        let start = self
            .inner
            .lock()
            .ok()?
            .calendar
            .iter()
            .find(|e| e.event_id == event)?
            .starts_at;
        let filing = crate::call_filing_host::get(&self.app)?;
        let company = filing.prompt_company(number)?;
        let linked = filing.linked_for(&event, start, &company).ok()?;
        (!linked.notes.is_empty()).then_some((event, company, linked))
    }

    pub(super) fn unmarked_page(&self, number: u64) -> Value {
        let Some((event, _, linked)) = self.prompt_history(number) else {
            let reason = if earlier_event(&self.app, number).flatten().is_none() {
                "There’s no calendar invitation for this call."
            } else if at_risk(self) {
                "I couldn’t check the calendar for this meeting."
            } else {
                "I couldn’t reliably match this invitation to an earlier call."
            };
            return json!({"reason":reason});
        };
        let gaps: Vec<_> = linked
            .notes
            .iter()
            .filter(|n| n.partial || n.text.is_none())
            .map(|n| n.at)
            .collect();
        let status = preparation_status(&self.app, &event);
        json!({"version":linked.version, "count":linked.notes.len(), "last":linked.notes.last().map(|n| n.at),
            "line":status, "gaps":gaps, "points":[]})
    }

    fn may_prepare(&self) -> bool {
        let inner = self.inner.lock().unwrap();
        inner.help.choice.unwrap_or_default().prepares()
            && !inner.monitor.paused()
            && !inner.audio_busy()
            && (inner.monitor.between_calls() || inner.monitor.unjoined_calendar_prompt().is_some())
    }
    pub(super) fn check_briefing(&self) {
        let now = now_millis();
        let day = date_line(now);
        let prepare = self.may_prepare() && !at_risk(self);
        let deliver = prepare && self.can_offer();
        let mut state = self.briefing.lock().unwrap();
        let was_shown = state.shown;
        if state.day.as_ref().is_some_and(|d| d != &day) {
            state.clear();
        }
        let expired = state.expire(now);
        if expired && state.complete && !state.offers.is_empty() {
            state.seal(&day);
        }
        if deliver && state.complete && !state.offered && !state.offers.is_empty() && gaps::in_use()
        {
            if let Ok(guard) = self.notices.lock() {
                if let Some(store) = guard.as_ref() {
                    let old_len = state.offers.len();
                    state.offers.retain(|lead| store.new_item(lead));
                    if state.offers.len() != old_len {
                        state.seal(&day);
                    }
                }
            }
            let eligible = !state.offers.is_empty()
                && self
                    .notices
                    .lock()
                    .ok()
                    .and_then(|s| {
                        s.as_ref().map(|s| {
                            s.briefed.as_ref() != Some(&day)
                                && s.pending.is_empty()
                                && s.shown.is_none()
                        })
                    })
                    .unwrap_or(false);
            let mut accepted = false;
            if eligible
                && self
                    .edit_notices(|s| accepted = s.claim_day(&day, &state.offers))
                    .is_some()
                && accepted
            {
                state.offered = true;
            }
        }
        state.shown = state.offered && deliver && !state.offers.is_empty();
        if expired || state.shown != was_shown {
            drop(state);
            drop(self.app.emit("meeting-notice-changed", ()));
            return;
        }
        if !prepare || !state.resume(&day) {
            return;
        }
        let Ok(m) = meetings(&self.app) else {
            state.reading = false;
            return;
        };
        let revision = state.revision;
        drop(state);
        std::thread::spawn(move || {
            let mut events = agenda(&m.app).0;
            events.sort_by_key(|e| e.starts_at);
            let mut complete = false;
            if let Some(filing) = crate::call_filing_host::get(&m.app) {
                complete = true;
                for event in events {
                    if !m.may_prepare() || at_risk(&m) {
                        complete = false;
                        break;
                    }
                    {
                        let state = m.briefing.lock().unwrap();
                        if state.revision != revision {
                            break;
                        }
                        if state.checked.contains_key(&event.event_id) {
                            continue;
                        }
                    }
                    let Some((company, _, people, external)) = filing.briefing_scope(&event) else {
                        continue;
                    };
                    let Ok(linked) = filing.linked_for(&event.event_id, event.starts_at, &company)
                    else {
                        continue;
                    };
                    let started = Instant::now();
                    let previous = {
                        let state = m.briefing.lock().unwrap();
                        if state.revision != revision {
                            break;
                        }
                        state.previous(&event.event_id, &linked.version)
                    };
                    let reused = previous.is_some();
                    let result = previous.unwrap_or_else(|| read(&m, &event, &people, &linked));
                    let outcome = match &result {
                        _ if reused => "unchanged sources",
                        Err(_) => "unavailable",
                        Ok(Some(item)) if item.kind == Kind::Unreadable => "incomplete recording",
                        Ok(Some(_)) => "prepared",
                        Ok(None) if !needs_reader(&linked) => "no eligible sources",
                        Ok(None) => "quiet",
                    };
                    crate::chat_list::record(
                        "RichBrief preparation",
                        outcome,
                        Some(started.elapsed().as_millis()),
                    );
                    {
                        let mut state = m.briefing.lock().unwrap();
                        if state.revision != revision {
                            break;
                        }
                        if !reused {
                            state.save_reading(&event.event_id, &linked, &result);
                        }
                        let checked = match result {
                            Err(_) => Checked::Unavailable,
                            Ok(None) if !linked.notes.is_empty() => Checked::Quiet,
                            _ => Checked::Other,
                        };
                        state.checked.insert(event.event_id.clone(), checked);
                    }
                    let Ok(Some(item)) = result else { continue };
                    let item = lead(&event, &company, &linked, item);
                    if m.current_lead(&item, now_millis(), false).is_none() {
                        continue;
                    }
                    let mut state = m.briefing.lock().unwrap();
                    if state.revision != revision {
                        break;
                    }
                    if item.promise
                        && !m.notices.lock().ok().is_some_and(|s| {
                            s.as_ref().is_some_and(|store| store.first_meeting(&item))
                        })
                    {
                        continue;
                    }
                    // Publish incrementally so the first call never waits on later ones.
                    state.remember(item, external);
                    drop(state);
                    let active = m.inner.lock().unwrap().prompt_event.clone().flatten();
                    if active.as_deref() == Some(event.event_id.as_str()) {
                        refresh_earlier(&m.app);
                    }
                }
            }
            let mut state = m.briefing.lock().unwrap();
            state.finish(revision, &day, complete && date_line(now_millis()) == day);
            drop(state);
            drop(m.app.emit("meeting-agenda-changed", ()));
        });
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::call_filing_host::linked::Note;
    #[test]
    fn preparation_pins_model_and_effort_and_keeps_the_isolated_reader() {
        let mut args = preparation_args();
        assert_eq!(args.pop().as_deref(), Some("low"));
        assert_eq!(args.pop().as_deref(), Some("--effort"));
        assert_eq!(args.pop().as_deref(), Some("claude-fable-5-2"));
        assert_eq!(args.pop().as_deref(), Some("--model"));
        assert_eq!(args, richos_core::bug_report::writer_args());
        assert!(!args.iter().any(|arg| arg == "--model" || arg == "--effort"));
    }

    fn history() -> Linked {
        let notes = (1..=3)
            .map(|at| Note {
                id: at.to_string(),
                at,
                title: "Project".into(),
                partial: false,
                text: Some("**Your actions:** Send by Friday.".into()),
            })
            .collect();
        Linked {
            notes,
            version: "first".into(),
        }
    }
    #[test]
    fn no_provider_for_a_single_call_without_a_personal_action() {
        let mut linked = history();
        linked.notes.truncate(1);
        assert!(needs_reader(&linked));
        for action in [
            "None recorded.",
            "None recorded. A suggestion only.",
            "~~Send it.~~",
            "Done on your word",
            "",
        ] {
            linked.notes[0].text = Some(format!(
                "**Your actions:** {action}\n**Other commitments:** Send the contract."
            ));
            assert!(!needs_reader(&linked));
        }
        let mut pair = history();
        pair.notes[2].text = Some("**Your actions:** None recorded.".into());
        assert!(needs_reader(&pair));
        pair.notes[1].partial = true;
        pair.notes[0].text = None;
        assert!(!needs_reader(&pair));
        pair.notes[2].partial = true;
        assert!(missing(&pair).is_some());
        assert!(!needs_reader(&pair));
        linked.notes.clear();
        assert!(!needs_reader(&linked));
    }

    #[test]
    fn dated_completion_blocks_a_stale_promise_even_if_another_call_needs_a_read() {
        let mut linked = history();
        let done = richos_core::brief_changes::done_mark("Send by Friday.", "17 December 2026");
        let promise = r#"{"kind":"promise","line":"You agreed to send it.","sources":[2]}"#;
        let saved = linked.notes[2].text.clone();
        for extra in ["", "\n- Another open item."] {
            let notes = format!("**Your actions:** {done}{extra}");
            assert!(!personal_action(&notes));
            linked.notes[2].text = Some(notes);
            assert!(needs_reader(&linked));
            assert!(validate(&linked, promise).is_err());
        }
        linked.notes[2].text = saved;
        assert!(validate(&linked, promise).unwrap().is_some());
        linked.notes.truncate(1);
        linked.notes[0].text = Some(format!("**Your actions:** {done}"));
        assert!(!needs_reader(&linked));
    }

    #[test]
    fn accept_only_ordered_evidence_and_the_first_later_opportunity() {
        let mut linked = history();
        let review = |kind: &str, sources: Vec<usize>, line: &str| {
            json!({"kind":kind,"line":line,"sources":sources}).to_string()
        };
        let promise = review("promise", vec![2], "The notes record a promise on May 2.");
        assert!(validate(&linked, &promise).unwrap().is_some());
        for invalid in [
            review("promise", vec![1], "Past promise"),
            review("promise", vec![2], "You STILL owe a reply."),
            review("revision", vec![0, 2], "Wrong order."),
            review("revision", vec![2, 2], "Same meeting."),
            review("revision", vec![3, 1], "Outside the meeting list."),
            review("unreadable", vec![2], "Unverified."),
        ] {
            assert!(validate(&linked, &invalid).is_err())
        }
        assert!(validate(&linked, "null").unwrap().is_none());
        assert!(validate(&linked, &format!("```json\n{promise}\n```"))
            .unwrap()
            .is_some());
        assert!(validate(&linked, "```\nnull\n```").unwrap().is_none());
        for invalid in [
            "null\nnull",
            "Explanation.\nnull",
            "```json\nnull",
            "```json\nnull\n``` ok",
        ] {
            assert!(validate(&linked, invalid).is_err());
        }
        assert!(validate(&linked, &review("promise", vec![2], &"x".repeat(421))).is_err());
        let meeting = CalendarMeeting {
            event_id: "id".into(),
            title: "Review".into(),
            starts_at: 4,
            ends_at: None,
            app: None,
        };
        let supplied = input(&meeting, &[], &linked);
        assert_eq!(supplied["chronologicalNotes"][0]["id"], 0);
        assert_eq!(supplied["chronologicalNotes"][2]["id"], 2);
        linked.notes[0].partial = true;
        assert!(missing(&linked).is_none());
        linked.notes[2].text = None;
        assert_eq!(missing(&linked).unwrap().sources, [2]);
        assert!(validate(&linked, &promise).is_err());
    }
    #[test]
    fn a_filing_refresh_retries_only_failed_or_changed_reads() {
        let mut state = Briefing::default();
        let notes = history();
        state.save_reading("quiet", &notes, &Ok(None));
        state.save_reading("missing", &notes, &Err(()));
        state.checked.insert("missing".into(), Checked::Unavailable);
        assert!(state
            .fallback("missing")
            .unwrap()
            .contains("couldn’t check"));
        state.filing_changed("unrelated");
        assert!(state.previous("quiet", &notes.version).is_some());
        assert!(state.previous("missing", &notes.version).is_none());
        assert!(state.fallback("missing").is_none());
    }

    #[test]
    fn sync_reuses_only_current_unchanged_reads_and_revokes_visible_items() {
        let mut state = Briefing::default();
        let notes = history();
        assert!(state.resume("today"));
        for event in ["unchanged", "moved", "removed"] {
            state.save_reading(event, &notes, &Ok(None));
            state.checked.insert(event.into(), Checked::Quiet);
        }
        state.finish(0, "today", true);
        state.calendar_changed(&BTreeMap::from([
            ("unchanged".into(), 10),
            ("moved".into(), 30),
        ]));
        assert_eq!(state.revision, 1);
        assert_eq!(state.day.as_deref(), Some("today"));
        assert!(state.checked.is_empty());
        assert!(state.resume("today"));
        assert!(state.previous("unchanged", &notes.version).is_some());
        assert!(state.previous("moved", "changed invitation").is_none());
        assert!(state.previous("removed", &notes.version).is_none());
        state.clear();
        assert!(state.previous("unchanged", &notes.version).is_none());
    }

    #[test]
    fn filing_an_unrelated_call_does_not_repeat_the_days_reads() {
        let mut state = Briefing::default();
        let mut notes = history();
        let mut reads = 0;
        let check = |state: &mut Briefing, count: &mut usize, event: &str, data: &Linked| {
            if state.previous(event, &data.version).is_none() {
                *count += 1;
                state.save_reading(event, data, &Ok(None));
            }
        };
        assert!(state.resume("today"));
        for id in ["first", "second"] {
            check(&mut state, &mut reads, id, &notes);
        }
        state.finish(0, "today", false);
        state.filing_changed("unrelated");
        assert!(state.resume("today"));
        for id in ["first", "second", "third", "fourth"] {
            check(&mut state, &mut reads, id, &notes);
        }
        assert_eq!(reads, 4);
        notes.version = "new linked call".into();
        check(&mut state, &mut reads, "first", &notes);
        assert_eq!(reads, 5);
        state.filing_changed(&notes.notes[0].id);
        assert!(state.readings.is_empty());
        check(&mut state, &mut reads, "second", &notes);
        assert_eq!(reads, 6);
        state.clear();
        assert!(state.previous("second", &notes.version).is_none());
    }

    #[test]
    fn interrupted_preparation_resumes_only_unchecked_calls_and_discards_invalid_work() {
        let mut state = Briefing::default();
        assert!(state.resume("today"));
        assert!(!state.resume("today"));
        let generation = state.revision;
        state.checked.insert("first".into(), Checked::Quiet);
        state.finish(generation, "today", false);
        assert!(!state.complete);
        assert!(state.resume("today"));
        let pending: Vec<_> = ["first", "second"]
            .into_iter()
            .filter(|event| !state.checked.contains_key(*event))
            .collect();
        assert_eq!(pending, ["second"]);
        assert_eq!(
            state.fallback("first"),
            Some("Nothing of the three kinds I prepare.")
        );
        assert!(state.fallback("second").unwrap().contains("checking"));
        state.finish(generation, "today", true);
        assert!(!state.resume("today"));
        state.clear();
        assert!(state.checked.is_empty());
        assert!(state.resume("tomorrow"));
        let old = state.revision;
        state.clear();
        assert!(!state.resume("tomorrow"));
        state.finish(old, "tomorrow", true);
        assert!(state.resume("tomorrow"));
    }

    #[test]
    fn a_failed_reader_explains_only_that_meeting_and_resets_on_changes() {
        let mut state = Briefing::default();
        assert!(state.fallback("early").is_none());
        state.reading = true;
        assert!(state.fallback("early").unwrap().contains("checking"));
        state.checked.insert("early".into(), Checked::Unavailable);
        state.reading = false;
        assert!(state.fallback("early").unwrap().contains("couldn’t check"));
        assert!(state.fallback("later").is_none());
        state.clear();
        assert!(state.fallback("early").is_none());
    }

    #[test]
    fn an_ignored_promise_stays_with_its_first_meeting_across_rebuilds_and_restart() {
        let mut day = Briefing::default();
        let first = Lead {
            promise: true,
            event: "private invitation".into(),
            company: "one".into(),
            version: "first".into(),
            key: "source digest".into(),
            at: 1,
            line: "private line".into(),
            sources: vec![],
        };
        let mut later = first.clone();
        later.event = "next invitation".into();
        later.at = 2;
        day.remember(first.clone(), true);
        day.remember(later.clone(), true);
        assert!(day.for_prompt(&first.event, 1).is_some());
        assert!(day.for_prompt(&later.event, 2).is_none());
        let mut store = notices::Notices::default();
        assert!(store.claim_promise(&first));
        let bytes = serde_json::to_string(&store).unwrap();
        assert!(!bytes.contains("private"));
        let mut store: notices::Notices = serde_json::from_str(&bytes).unwrap();
        assert!(store.claim_promise(&first));
        assert!(!store.claim_promise(&later));
        assert!(!store.new_item(&later));
        later.key = "another source".into();
        assert!(store.new_item(&later));
        let mut daily = notices::Notices::default();
        assert!(daily.claim_day("today", &day.offers));
        assert!(daily.claim_promise(&first));
        assert!(!daily.new_item(&first));
    }

    #[test]
    fn group_at_most_three_disjoint_leads_and_revoke_on_change() {
        let mut daily = Briefing::default();
        for key in ["a", "a", "b", "c", "d"] {
            daily.add(Lead {
                promise: false,
                event: key.into(),
                company: key.into(),
                version: key.into(),
                key: key.into(),
                at: 2,
                line: "".into(),
                sources: vec![],
            });
        }
        let mut private = daily.offers[0].clone();
        private.event = "internal".into();
        let mut quiet = Briefing::default();
        quiet.remember(private, false);
        assert!(quiet.offers.is_empty());
        assert!(quiet.for_prompt("internal", 2).is_some());
        assert!(quiet.for_prompt("internal", 3).is_none());
        quiet.clear();
        assert!(quiet.for_prompt("internal", 2).is_none());
        daily.seal("day");
        daily.shown = true;
        assert_eq!(
            daily
                .offers
                .iter()
                .map(|x| x.key.as_str())
                .collect::<Vec<_>>(),
            ["a", "b", "c"]
        );
        assert!(daily.visible().is_some());
        let mut store = notices::Notices::default();
        assert!(!store.claim_day("today", &[]));
        assert!(store.claim_day("today", &daily.offers));
        let mut loaded: notices::Notices =
            serde_json::from_str(&serde_json::to_string(&store).unwrap()).unwrap();
        assert!(!loaded.claim_day("today", &daily.offers));
        assert!(!loaded.claim_day("tomorrow", &daily.offers));
        daily.offers[0].at = 1;
        assert!(daily.expire(1));
        assert_eq!(daily.offers.len(), 2);
        assert!(daily.visible().is_some());
        assert!(daily.expire(2));
        assert!(daily.visible().is_none());
        daily.clear();
        assert!(daily.visible().is_none());
        assert!(daily.offers.is_empty());
    }
}
