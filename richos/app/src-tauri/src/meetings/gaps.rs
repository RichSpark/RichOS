//! Local, non-recorded intervals. A calendar entry alone never makes a row.
//! No invitation text or contact details are copied to this file.
use super::*;
use richos_core::meeting::{CallInterval, Unrecorded};
use sha2::{Digest, Sha256};
use std::io;

#[derive(Clone, Debug, Serialize, Deserialize, PartialEq)]
#[serde(tag = "kind", rename_all = "kebab-case")]
enum Outcome {
    Private,
    Unknown,
    Unanswered {
        app: String,
        #[serde(skip_serializing_if = "Option::is_none")]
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
                app: friendly_app(&app)
                    .chars()
                    .filter(|c| !c.is_control())
                    .take(80)
                    .collect(),
                occurrence: invitation.map(|(event, start)| occurrence(&event, start)),
            },
        };
        Self {
            start: interval.start,
            end: interval.end,
            outcome,
        }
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
        Self {
            file,
            unreadable: rows.is_none(),
            rows: rows.unwrap_or_default(),
        }
    }

    fn save(&self) -> Result<(), String> {
        let error = "Could not save the call status.";
        if self.unreadable {
            return Err(error.into());
        }
        let next = self.file.with_extension("json.new");
        let bytes = serde_json::to_vec(&self.rows).map_err(|_| error)?;
        std::fs::write(&next, bytes)
            .and_then(|_| std::fs::rename(next, &self.file))
            .map_err(|_| error.into())
    }

    fn private(&mut self, start: u64) -> Result<(), String> {
        let Some(i) = self
            .rows
            .iter()
            .position(|g| g.start == start && matches!(g.outcome, Outcome::Unanswered { .. }))
        else {
            return Err("This call is no longer waiting for a choice.".into());
        };
        let old = std::mem::replace(&mut self.rows[i].outcome, Outcome::Private);
        if let Err(e) = self.save() {
            self.rows[i].outcome = old;
            return Err(e);
        }
        Ok(())
    }

    fn rows(&self, calendar: &[CalendarMeeting]) -> Result<Vec<serde_json::Value>, String> {
        if self.unreadable {
            return Err("Could not read the call status.".into());
        }
        let events: BTreeMap<_, _> = calendar
            .iter()
            .map(|e| (occurrence(&e.event_id, e.starts_at), e))
            .collect();
        Ok(self
            .rows
            .iter()
            .map(|gap| {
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
            })
            .collect())
    }
}

impl Meetings {
    pub(super) fn record_failure(&self, start: u64, end: u64) {
        let mut gaps = self.gaps.lock().unwrap();
        if let Some(previous) = gaps
            .rows
            .iter_mut()
            .find(|g| g.start == start && g.outcome == Outcome::Failed)
        {
            previous.end = end;
        } else {
            gaps.rows.push(Gap {
                start,
                end,
                outcome: Outcome::Failed,
            });
        }
        logged("saving recording failure", gaps.save());
        drop(gaps);
        drop(self.app.emit("meeting-agenda-changed", ()));
    }

    // Only remove a no-audio marker once a recording exists to carry its warning.
    pub(super) fn replace_failure(&self, start: u64) {
        let mut gaps = self.gaps.lock().unwrap();
        let before = gaps.rows.len();
        gaps.rows
            .retain(|g| g.start != start || g.outcome != Outcome::Failed);
        if gaps.rows.len() != before {
            logged("replacing recording failure", gaps.save());
        }
    }

    pub(super) fn save_intervals(&self) {
        let calls = self.inner.lock().unwrap().monitor.take_unrecorded();
        if calls.is_empty() {
            return;
        }
        let mut gaps = self.gaps.lock().unwrap();
        gaps.rows.extend(calls.into_iter().map(Gap::from));
        logged("saving unrecorded intervals", gaps.save());
        drop(gaps);
        drop(self.app.emit("meeting-agenda-changed", ()));
    }
}

pub(crate) fn list(app: &AppHandle) -> Result<Vec<serde_json::Value>, String> {
    let Ok(m) = meetings(app) else {
        return Ok(Vec::new());
    };
    let events = m.inner.lock().unwrap().calendar.clone();
    let rows = m.gaps.lock().unwrap().rows(&events);
    rows
}

#[richos_command::command]
pub fn meeting_gap_private(app: AppHandle, start: u64) -> Result<(), String> {
    let m = meetings(&app)?;
    m.gaps.lock().unwrap().private(start)?;
    let mut inner = m.inner.lock().unwrap();
    inner.quiet_count.retain(|t| *t != start);
    if let PanelView::Missed { starts } = &mut inner.view {
        starts.retain(|t| *t != start);
        if starts.is_empty() {
            inner.view = PanelView::Hidden;
        }
        drop(inner);
        logged(
            "updating the count",
            m.app.emit_to(PANEL, EVENT_PANEL, m.panel_view()),
        );
    } else {
        drop(inner);
    }
    m.publish_state();
    drop(app.emit("meeting-agenda-changed", ()));
    Ok(())
}

// Only a real, displayed and unanswered prompt during an observed call
// can produce a count. Recheck the original occurrence before showing it.
pub(super) fn local_day(at: u64) -> Option<chrono::NaiveDate> {
    chrono::DateTime::from_timestamp_millis(i64::try_from(at).ok()?)
        .map(|time| time.with_timezone(&chrono::Local).date_naive())
}

fn eligible(
    rows: &[Gap],
    now: u64,
    since: u64,
    mut external: impl FnMut(&str) -> bool,
) -> Vec<u64> {
    let Some(today) = local_day(now) else {
        return Vec::new();
    };
    rows.iter()
        .filter_map(|gap| {
            let Outcome::Unanswered {
                occurrence: Some(key),
                ..
            } = &gap.outcome
            else {
                return None;
            };
            (gap.end > gap.start
                && gap.start > since
                && gap.end <= now
                && local_day(gap.end) == Some(today)
                && external(key))
            .then_some(gap.start)
        })
        .collect()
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

impl Meetings {
    fn missed_calls(&self, now: u64) -> Vec<u64> {
        let (calendar, since) = {
            let inner = self.inner.lock().unwrap();
            if inner.help.calendar_off
                || !inner.help.choice.unwrap_or_default().prepares()
                || inner.monitor.paused()
                || !inner.monitor.between_calls()
                || inner.audio_busy()
                || inner
                    .help
                    .count_shown
                    .is_some_and(|when| local_day(when) == local_day(now))
            {
                return vec![];
            }
            (inner.calendar.clone(), inner.help.count_after)
        };
        let candidates = {
            let gaps = self.gaps.lock().unwrap();
            if gaps.unreadable {
                return vec![];
            }
            eligible(&gaps.rows, now, since, |_| true)
        };
        if candidates.is_empty() {
            return vec![];
        }
        let Some(filing) = crate::call_filing_host::get(&self.app) else {
            return vec![];
        };
        let companies = filing.companies();
        let external: std::collections::BTreeSet<_> = calendar
            .iter()
            .filter(|e| local_day(e.starts_at) == local_day(now))
            .filter(|e| filing.external(&e.event_id, e.starts_at, &companies))
            .map(|e| occurrence(&e.event_id, e.starts_at))
            .collect();
        let gaps = self.gaps.lock().unwrap();
        eligible(&gaps.rows, now, since, |key| external.contains(key))
    }

    pub(super) fn offer_count(&self, now: u64) {
        {
            let mut inner = self.inner.lock().unwrap();
            if matches!(inner.view, PanelView::Missed { .. }) {
                if inner.monitor.between_calls()
                    && inner.help.choice.unwrap_or_default().prepares()
                    && !inner.help.calendar_off
                    && !inner.monitor.paused()
                    && inner.count_until.is_none_or(|end| Instant::now() < end)
                {
                    return;
                }
                inner.view = PanelView::Hidden;
                drop(inner);
                logged(
                    "retiring count",
                    self.app.emit_to(PANEL, EVENT_PANEL, self.panel_view()),
                );
                return;
            }
            if !inner.quiet_count.is_empty()
                && (inner.view != PanelView::Hidden
                    || inner.help.calendar_off
                    || !inner.monitor.between_calls()
                    || inner.monitor.paused()
                    || !inner.help.choice.unwrap_or_default().prepares()
                    || local_day(inner.quiet_count[0]) != local_day(now))
            {
                inner.quiet_count.clear();
                drop(inner);
                self.publish_state();
                return;
            }
            if inner.view != PanelView::Hidden
                || inner.comparison_pending
                || inner.processing.is_some()
                || inner.help.calendar_off
                || !inner.help.choice.unwrap_or_default().prepares()
                || inner
                    .help
                    .count_shown
                    .is_some_and(|when| local_day(when) == local_day(now))
                || inner
                    .count_check
                    .is_some_and(|last| last.elapsed() < Duration::from_secs(10))
            {
                return;
            }
            inner.count_check = Some(Instant::now());
        }
        if self
            .gaps
            .lock()
            .unwrap()
            .rows
            .last()
            .is_none_or(|g| local_day(g.end) != local_day(now))
        {
            return;
        }
        let state = self.app.state::<crate::AppState>();
        let quiet = state.config.lock().unwrap().assertiveness().as_str() != "balanced";
        let starts = self.missed_calls(now);
        if self.finding().is_some() || !in_use() {
            return;
        }
        if quiet {
            let mut inner = self.inner.lock().unwrap();
            if inner.quiet_count == starts
                || !inner.monitor.between_calls()
                || inner.view != PanelView::Hidden
                || !inner.help.choice.unwrap_or_default().prepares()
                || inner.help.calendar_off
            {
                return;
            }
            inner.quiet_count = starts;
            drop(inner);
            self.publish_state();
            return;
        }
        if starts.is_empty() {
            return;
        }
        self.show_count(starts);
    }

    fn show_count(&self, starts: Vec<u64>) {
        {
            let mut inner = self.inner.lock().unwrap();
            if inner.view != PanelView::Hidden
                || !inner.monitor.between_calls()
                || inner.monitor.paused()
                || inner.help.calendar_off
                || !inner.help.choice.unwrap_or_default().prepares()
                || starts.iter().any(|s| *s <= inner.help.count_after)
            {
                return;
            }
            inner.prompt_number += 1;
            inner.quiet_count.clear();
            inner.view = PanelView::Missed { starts };
            inner.count_until = Some(Instant::now() + Duration::from_secs(60));
        }
        self.ensure_panel();
        self.publish_state();
        logged(
            "showing count",
            self.app.emit_to(PANEL, EVENT_PANEL, self.panel_view()),
        );
    }
}

// Quiet and urgent-only put a neutral line on the shelf. Only clicking it
// opens the same panel and only its actual display consumes today's count.
#[richos_command::command]
pub fn meeting_show_count(app: AppHandle) -> Result<(), String> {
    let m = meetings(&app)?;
    let starts = m.missed_calls(now_millis());
    let same = m.inner.lock().unwrap().quiet_count == starts;
    if !starts.is_empty() && same {
        m.show_count(starts);
    }
    Ok(())
}

#[richos_command::command]
pub fn meeting_close_count(app: AppHandle, number: u64) -> Result<(), String> {
    let m = meetings(&app)?;
    {
        let mut inner = m.inner.lock().unwrap();
        if inner.prompt_number != number || !matches!(inner.view, PanelView::Missed { .. }) {
            return Ok(());
        }
        inner.view = PanelView::Hidden;
    }
    logged(
        "closing count",
        app.emit_to(PANEL, EVENT_PANEL, m.panel_view()),
    );
    Ok(())
}

#[cfg(test)]
mod count_tests {
    use super::*;

    #[test]
    fn only_answerable_external_intervals_today_after_the_choice() {
        let now = 1_789_733_500_000;
        let gap = |start, end, key: Option<&str>| Gap {
            start,
            end,
            outcome: Outcome::Unanswered {
                app: "App".into(),
                occurrence: key.map(str::to_owned),
            },
        };
        let rows = [
            gap(now - 100, now, Some("external")),
            gap(now - 200, now - 100, Some("internal")),
            gap(now - 400, now - 300, None),
            gap(now - 500, now - 500, Some("external")),
            gap(now - 95_000_000, now - 94_000_000, Some("external")),
            Gap {
                start: now - 200,
                end: now - 100,
                outcome: Outcome::Private,
            },
            Gap {
                start: now - 300,
                end: now - 200,
                outcome: Outcome::Unknown,
            },
            Gap {
                start: now - 400,
                end: now - 300,
                outcome: Outcome::Failed,
            },
        ];
        assert!(eligible(&[], now, 0, |_| true).is_empty());
        assert_eq!(eligible(&rows, now, 0, |k| k == "external"), [now - 100]);
        assert!(eligible(&rows, now, now, |_| true).is_empty());
        assert!(eligible(&rows, now, 0, |_| false).is_empty());
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    fn unanswered() -> Gap {
        Gap::from(CallInterval {
            start: 200,
            end: 300,
            outcome: Unrecorded::Unanswered {
                app: "zoom.us".into(),
                invitation: Some(("secret-invite".into(), 150)),
            },
        })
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
        let mut e = CalendarMeeting {
            event_id: "secret-invite".into(),
            starts_at: 150,
            ends_at: Some(500),
            title: "Secret".into(),
            app: None,
        };
        assert_eq!(
            log.rows(std::slice::from_ref(&e)).unwrap()[0]["calendarTitle"],
            "Secret"
        );
        e.starts_at += 1;
        assert!(log.rows(&[e]).unwrap()[0].get("calendarTitle").is_none());
        log.private(200).unwrap();
        assert!(log.private(200).is_err());
        let stored: serde_json::Value =
            serde_json::from_slice(&std::fs::read(&log.file).unwrap()).unwrap();
        assert_eq!(
            stored,
            serde_json::json!([{"start":200,"end":300,"kind":"private"}])
        );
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
        assert_eq!(std::fs::read_to_string(target).unwrap(), "broken");
    }

    #[test]
    fn unknown_and_failed_keep_time_and_outcome_only() {
        let root = tempfile::tempdir().unwrap();
        let mut log = Gaps::load(&root.path().join("marker"));
        log.rows.push(Gap {
            start: 20,
            end: 40,
            outcome: Outcome::Failed,
        });
        log.rows.push(Gap::from(CallInterval {
            start: 80,
            end: 100,
            outcome: Unrecorded::Unknown,
        }));
        log.save().unwrap();
        assert_eq!(
            Gaps::load(&log.file).rows(&[]).unwrap(),
            [
                serde_json::json!({"startsAt":20,"endsAt":40,"gap":"failed"}),
                serde_json::json!({"startsAt":80,"endsAt":100,"gap":"unknown"}),
            ]
        );
    }
}
