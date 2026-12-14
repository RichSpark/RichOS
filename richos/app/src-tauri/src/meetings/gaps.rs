//! Local, non-recorded intervals. A calendar entry alone never makes a row.
//! No invitation text or contact details are copied to this file.
use super::*;
use richos_core::meeting::{CallInterval, Unrecorded};
use sha2::{Digest, Sha256};
use std::io;

#[derive(Clone, Debug, Serialize, Deserialize, PartialEq)]
#[serde(tag="kind", rename_all="kebab-case")]
enum Outcome {
    Private,
    Unknown,
    Unanswered {
        app: String,
        #[serde(skip_serializing_if="Option::is_none")]
        occurrence: Option<String>,
    },
    Failed,
}

#[derive(Clone, Debug, Serialize, Deserialize, PartialEq)]
struct Gap {
    start: u64,
    end: u64,
    #[serde(flatten)]
    outcome: Outcome,
}

fn occurrence(id: &str, start: u64) -> String {
    format!("{:x}", Sha256::digest(format!("{start}:{id}").as_bytes()))
}

impl From<CallInterval> for Gap {
    fn from(interval: CallInterval) -> Self {
        let outcome = match interval.outcome {
            Unrecorded::Private => Outcome::Private,
            Unrecorded::Unknown => Outcome::Unknown,
            Unrecorded::Unanswered { app, invitation } => Outcome::Unanswered {
                app: friendly_app(&app).chars().filter(|c| !c.is_control()).take(80).collect(),
                occurrence: invitation.map(|(event, start)| occurrence(&event, start)),
            },
        };
        Self { start: interval.start, end: interval.end, outcome }
    }
}

pub(super) struct Gaps {
    file: PathBuf,
    rows: Vec<Gap>,
    unreadable: bool,
}

impl Gaps {
    pub(super) fn load(marker: &Path) -> Self {
        let file = marker.with_file_name("meeting-gaps.json");
        let rows = match std::fs::read(&file) {
            Err(e) if e.kind() == io::ErrorKind::NotFound => Some(Vec::new()),
            Ok(bytes) => serde_json::from_slice(&bytes).ok(),
            Err(_) => None,
        };
        Self { file, unreadable: rows.is_none(), rows: rows.unwrap_or_default() }
    }

    fn save(&self) -> Result<(), String> {
        let error = "Could not save the call status.";
        if self.unreadable { return Err(error.into()) }
        let next = self.file.with_extension("json.new");
        let bytes = serde_json::to_vec(&self.rows).map_err(|_| error)?;
        std::fs::write(&next, bytes).and_then(|_| std::fs::rename(next, &self.file)).map_err(|_| error.into())
    }

    fn private(&mut self, start: u64) -> Result<(), String> {
        let Some(i) = self.rows.iter().position(|g| g.start == start && matches!(g.outcome, Outcome::Unanswered { .. })) else {
            return Err("This call is no longer waiting for a choice.".into())
        };
        let old = std::mem::replace(&mut self.rows[i].outcome, Outcome::Private);
        if let Err(e) = self.save() {
            self.rows[i].outcome = old;
            return Err(e)
        }
        Ok(())
    }

    fn rows(&self, calendar: &[CalendarMeeting]) -> Result<Vec<serde_json::Value>, String> {
        if self.unreadable { return Err("Could not read the call status.".into()) }
        let events: BTreeMap<_, _> = calendar.iter().map(|e| (occurrence(&e.event_id, e.starts_at), e)).collect();
        Ok(self.rows.iter().map(|gap| {
            let mut row = serde_json::json!({"startsAt":gap.start, "endsAt":gap.end});
            let kind = match &gap.outcome {
                Outcome::Private => "private",
                Outcome::Unknown => "unknown",
                Outcome::Failed => "failed",
                Outcome::Unanswered { app, occurrence } => {
                    row["app"] = serde_json::json!(app);
                    if let Some(event) = occurrence.as_ref().and_then(|id| events.get(id)) {
                        row["calendarTitle"] = serde_json::json!(event.title);
                    }
                    "unanswered"
                }
            };
            row["gap"] = serde_json::json!(kind);
            row
        }).collect())
    }
}

impl Meetings {
    pub(super) fn record_failure(&self, start: u64, end: u64) {
        let mut gaps = self.gaps.lock().unwrap();
        if let Some(previous) = gaps.rows.iter_mut().find(|g| g.start == start && g.outcome == Outcome::Failed) {
            previous.end = end;
        } else {
            gaps.rows.push(Gap { start, end, outcome:Outcome::Failed });
        }
        logged("saving recording failure",gaps.save());
        drop(gaps);
        drop(self.app.emit("meeting-agenda-changed", ()));
    }

    // Only remove a no-audio marker once a recording exists to carry its warning.
    pub(super) fn replace_failure(&self, start: u64) {
        let mut gaps = self.gaps.lock().unwrap();
        let before = gaps.rows.len();
        gaps.rows.retain(|g| g.start != start || g.outcome != Outcome::Failed);
        if gaps.rows.len() != before {
            logged("replacing recording failure", gaps.save());
        }
    }

    pub(super) fn save_intervals(&self) {
        let calls = self.inner.lock().unwrap().monitor.take_unrecorded();
        if calls.is_empty() { return }
        let mut gaps = self.gaps.lock().unwrap();
        gaps.rows.extend(calls.into_iter().map(Gap::from));
        logged("saving unrecorded intervals", gaps.save());
        drop(gaps);
        drop(self.app.emit("meeting-agenda-changed", ()));
    }
}

pub(crate) fn list(app: &AppHandle) -> Result<Vec<serde_json::Value>, String> {
    let Ok(m) = meetings(app) else { return Ok(Vec::new()) };
    let events = m.inner.lock().unwrap().calendar.clone();
    let rows = m.gaps.lock().unwrap().rows(&events);
    rows
}

#[richos_command::command]
pub fn meeting_gap_private(app: AppHandle, start: u64) -> Result<(), String> {
    let m = meetings(&app)?;
    m.gaps.lock().unwrap().private(start)?;
    drop(app.emit("meeting-agenda-changed", ()));
    Ok(())
}

pub(super) fn in_use() -> bool {
    #[link(name = "CoreGraphics", kind = "framework")]
    unsafe extern "C" {
        fn CGEventSourceSecondsSinceLastEventType(state: i32, event: u32) -> f64;
    }
    // SAFETY: query only the age of the last combined session input, no
    // event contents, polling tap, permission or persistent activity log.
    let idle = unsafe { CGEventSourceSecondsSinceLastEventType(0, u32::MAX) };
    (0.0..60.0).contains(&idle)
}

#[cfg(test)]
mod tests {
    use super::*;

    fn unanswered() -> Gap {
        Gap::from(CallInterval { start:200, end:300, outcome:Unrecorded::Unanswered {
            app:"zoom.us".into(), invitation:Some(("secret-invite".into(), 150)),
        } })
    }

    #[test]
    fn on_purpose_removes_the_last_link_and_the_app_from_disk() {
        let root = tempfile::tempdir().unwrap();
        let file = root.path().join("marker");
        let mut log = Gaps::load(&file);
        log.rows.push(unanswered());
        log.save().unwrap();
        let stored = std::fs::read_to_string(&log.file).unwrap();
        assert!(!stored.contains("secret-invite"));
        let mut log = Gaps::load(&file);
        let mut e = CalendarMeeting { event_id:"secret-invite".into(), starts_at:150, ends_at:Some(500), title:"Secret".into(), app:None };
        assert_eq!(log.rows(std::slice::from_ref(&e)).unwrap()[0]["calendarTitle"], "Secret");
        e.starts_at += 1;
        assert!(log.rows(&[e]).unwrap()[0].get("calendarTitle").is_none());
        log.private(200).unwrap();
        assert!(log.private(200).is_err());
        let stored: serde_json::Value = serde_json::from_slice(&std::fs::read(&log.file).unwrap()).unwrap();
        assert_eq!(stored, serde_json::json!([{"start":200,"end":300,"kind":"private"}]));
        assert_eq!(Gaps::load(&file).rows(&[]).unwrap()[0]["gap"], "private");
    }

    #[test]
    fn failed_privacy_change_and_damaged_store_do_not_claim_success() {
        let root = tempfile::tempdir().unwrap();
        let mut log = Gaps::load(&root.path().join("missing/marker"));
        log.rows.push(unanswered());
        assert!(log.private(200).is_err());
        assert_eq!(log.rows, [unanswered()]);
        let target = root.path().join("meeting-gaps.json");
        std::fs::write(&target, "broken").unwrap();
        let log = Gaps::load(&target);
        assert!(log.save().is_err());
        assert!(log.rows(&[]).is_err());
        assert_eq!(std::fs::read_to_string(target).unwrap(),"broken");
    }

    #[test]
    fn unknown_and_failed_keep_time_and_outcome_only() {
        let root = tempfile::tempdir().unwrap();
        let mut log = Gaps::load(&root.path().join("marker"));
        log.rows.push(Gap { start:20,end:40,outcome:Outcome::Failed });
        log.rows.push(Gap::from(CallInterval { start:80,end:100,outcome:Unrecorded::Unknown }));
        log.save().unwrap();
        assert_eq!(Gaps::load(&log.file).rows(&[]).unwrap(), [
            serde_json::json!({"startsAt":20,"endsAt":40,"gap":"failed"}),
            serde_json::json!({"startsAt":80,"endsAt":100,"gap":"unknown"}),
        ]);
    }
}
