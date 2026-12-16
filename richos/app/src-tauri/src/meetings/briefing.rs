//! Read one company's linked calls for an upcoming meeting. The original
//! sources own every item. Do not retain a model response across a change.
use super::*;
use crate::call_filing_host::linked::Linked;
use serde_json::{json, Value};
use sha2::{Digest, Sha256};

// Keep private automatic summaries off until evidence, volume and guest checks pass.
pub(super) const RELEASED: bool = false;

const INSTRUCTION: &str = include_str!("lead-instruction.txt");
#[derive(Debug, Deserialize, Serialize, PartialEq, Eq, Clone, Copy)]
#[serde(rename_all = "lowercase")]
enum Kind {
    Revision,
    Promise,
    Unreadable,
}

#[derive(Debug, Deserialize, Serialize)]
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
            let notes = get(*i)?;
            let own = notes
                .split_once("**Your actions:**")
                .ok_or(())?
                .1
                .split("**")
                .next()
                .unwrap_or("")
                .trim();
            if own.is_empty()
                || own == "None recorded."
                || own.contains("~~")
                || own.contains("Done on your word")
            {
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

// Automatic preparation has its own validation run. Keep its effort reproducible
// without changing conversation settings or the other one-shot readers.
fn preparation_args() -> Vec<String> {
    let mut args = richos_core::bug_report::writer_args();
    args.extend(["--effort".into(), "high".into()]);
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
        event: event.event_id.clone(),
        at: event.starts_at,
        company: company.into(),
        version: linked.version.clone(),
        key,
        line: item.line,
        sources,
    }
}

#[derive(Clone, Default)]
pub(super) struct Briefing {
    revision: u64,
    reading: bool,
    day: Option<String>,
    offers: Vec<Lead>,
    key: String,
    shown: bool,
}

impl Briefing {
    fn add(&mut self, item: Lead) {
        if self.offers.len() >= 3 || self.offers.iter().any(|old| old.key == item.key) {
            return;
        }
        self.offers.push(item)
    }
    fn expire(&mut self, now: u64) -> bool {
        let count = self.offers.len();
        self.offers.retain(|item| item.at > now);
        if self.offers.is_empty() {
            self.shown = false;
        }
        count != self.offers.len()
    }
    fn seal(&mut self, day: &str) {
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
        self.shown = false;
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

impl Meetings {
    pub(super) fn reset_briefing(&self) {
        if !RELEASED {
            return;
        }
        self.briefing.lock().unwrap().clear();
        drop(self.app.emit("meeting-notice-changed", ()));
    }
    fn current_lead(&self, lead: &Lead, now: u64) -> Option<Value> {
        if lead.at <= now || date_line(lead.at) != date_line(now) || at_risk(self) {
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
        let (company, label, _) = filing.briefing_scope(&event)?;
        if company != lead.company {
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
            json!({"company":label,"at":event.starts_at,"title":event.title,"line":lead.line,"points":points}),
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
            self.reset_briefing();
            return Some(json!({"dismissed":true}));
        }
        let now = now_millis();
        let rows: Vec<_> = state
            .offers
            .iter()
            .filter_map(|item| self.current_lead(item, now))
            .collect();
        if rows.is_empty() {
            self.reset_briefing();
            return None;
        }
        if !self.can_offer() || self.briefing.lock().ok()?.visible() != Some(key) {
            return None;
        }
        Some(json!({"key":key,"briefing":rows}))
    }

    pub(super) fn check_briefing(&self) {
        let now = now_millis();
        let day = date_line(now);
        let eligible = self.can_offer() && !at_risk(self);
        let mut state = self.briefing.lock().unwrap();
        if state.day.as_ref().is_some_and(|d| d != &day) {
            state.clear();
            drop(state);
            drop(self.app.emit("meeting-notice-changed", ()));
            return;
        }
        if state.expire(now) {
            drop(state);
            drop(self.app.emit("meeting-notice-changed", ()));
            return;
        }
        if !eligible {
            return;
        }
        if state.reading || state.shown || state.day.as_ref() == Some(&day) || !gaps::in_use() {
            return;
        }
        let Some(store) = self.notices.lock().ok().and_then(|s| {
            s.as_ref()
                .map(|s| (s.briefed.clone(), s.pending.is_empty()))
        }) else {
            return;
        };
        if store.0.as_ref() == Some(&day) || !store.1 {
            return;
        }
        let Ok(m) = meetings(&self.app) else { return };
        let revision = state.revision;
        state.reading = true;
        drop(state);
        std::thread::spawn(move || {
            let mut next = Briefing {
                revision,
                ..Default::default()
            };
            let mut events = agenda(&m.app).0;
            events.sort_by_key(|e| e.starts_at);
            if let Some(filing) = crate::call_filing_host::get(&m.app) {
                for event in events {
                    if !m.can_offer()
                        || at_risk(&m)
                        || m.briefing.lock().unwrap().revision != revision
                    {
                        break;
                    }
                    let Some((company, _, people)) = filing.briefing_scope(&event) else {
                        continue;
                    };
                    let Ok(linked) = filing.linked_for(&event.event_id, event.starts_at, &company)
                    else {
                        continue;
                    };
                    let Ok(Some(item)) = read(&m, &event, &people, &linked) else {
                        continue;
                    };
                    let item = lead(&event, &company, &linked, item);
                    if m.current_lead(&item, now_millis()).is_some() {
                        next.add(item)
                    }
                    if next.offers.len() == 3 {
                        break;
                    }
                }
            }
            let mut state = m.briefing.lock().unwrap();
            state.reading = false;
            if revision != state.revision
                || !m.can_offer()
                || at_risk(&m)
                || date_line(now_millis()) != day
            {
                return;
            }
            next.seal(&day);
            if !next.offers.is_empty() {
                if !gaps::in_use() {
                    return;
                }
                let mut accepted = false;
                if m.edit_notices(|s| accepted = s.claim_day(&day, &next.offers))
                    .is_none()
                    || !accepted
                {
                    return;
                }
                next.shown = true;
            }
            *state = next;
            drop(state);
            drop(m.app.emit("meeting-notice-changed", ()));
        });
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::call_filing_host::linked::Note;
    #[test]
    fn preparation_pins_effort_and_keeps_the_isolated_reader() {
        let mut args = preparation_args();
        assert_eq!(args.pop().as_deref(), Some("high"));
        assert_eq!(args.pop().as_deref(), Some("--effort"));
        assert_eq!(args, richos_core::bug_report::writer_args());
        assert!(!args.iter().any(|arg| arg == "--effort"));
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
    fn group_at_most_three_disjoint_leads_and_revoke_on_change() {
        let mut daily = Briefing::default();
        for key in ["a", "a", "b", "c", "d"] {
            daily.add(Lead {
                event: key.into(),
                company: key.into(),
                version: key.into(),
                key: key.into(),
                at: 2,
                line: "".into(),
                sources: vec![],
            });
        }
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
        assert!(loaded.claim_day("tomorrow", &daily.offers));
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
