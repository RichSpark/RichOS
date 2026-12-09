//! Persistent Desktop move deadlines. The catalog is the source of truth on wake and startup.
use super::{catalog, host, settings, EVENT};
use crate::{cleaner_native::Native, AppState};
use chrono::{DateTime, Duration, Local, Months};
use richos_core::cleaner::{self, Catalog, Entry, FilingChoice, MoveTime, ScheduledMove};
use serde_json::json;
use std::{path::Path, time::Duration as Wait};
use tauri::{AppHandle, Emitter, Manager};

pub(super) fn deadline(choice: MoveTime, finished_at: u64) -> Option<u64> {
    let at = DateTime::from_timestamp_millis(finished_at.try_into().ok()?)?.with_timezone(&Local);
    let due = match choice {
        MoveTime::Now | MoveTime::Never => return None,
        MoveTime::Hours => at + Duration::hours(3),
        MoveTime::Day => at + Duration::days(1),
        MoveTime::Week => at + Duration::weeks(1),
        MoveTime::Month => at.checked_add_months(Months::new(1)).unwrap_or_else(|| {
            // Local clock gaps can swallow the original time of day.
            (at + Duration::hours(1))
                .checked_add_months(Months::new(1))
                .unwrap_or(at + Duration::days(31))
        }),
    };
    due.timestamp_millis().try_into().ok()
}

pub(super) fn save_or_file(
    db: &mut Catalog,
    native: &Native,
    id: &str,
    root: &Path,
    destination: &FilingChoice,
    choice: MoveTime,
    finished_at: u64,
) -> Result<Entry, String> {
    if choice == MoveTime::Now {
        return cleaner::file(db, native, id, root, destination);
    }
    let entry = db.get(id)?;
    let scheduled = ScheduledMove {
        choice,
        due_at: deadline(choice, finished_at),
        root: root.to_owned(),
        destination: destination.clone(),
        failed: false,
        retry_at: None,
        note_prepared: false,
    };
    let entry = cleaner::schedule_note(db, native, entry, scheduled)?;
    crate::dictation::log::line(&format!(
        "RichCleaner schedule {}",
        json!({"outcome":"saved","choice":choice})
    ));
    Ok(entry)
}

pub(super) fn change(
    db: &mut Catalog,
    native: &Native,
    mut entry: Entry,
    choice: MoveTime,
) -> Result<Entry, String> {
    if choice == MoveTime::Now && entry.scheduled.is_none() && entry.phase == cleaner::Phase::Filed
    {
        return Ok(entry);
    }
    let scheduled = entry
        .scheduled
        .as_mut()
        .ok_or("This file has no scheduled move")?;
    if choice == MoveTime::Now {
        return move_file(db, native, entry, true);
    }
    if scheduled.choice != choice || scheduled.failed {
        scheduled.choice = choice;
        scheduled.due_at = deadline(choice, richos_core::util::now_millis());
        scheduled.failed = false;
        scheduled.retry_at = None;
        entry.problem = None;
        db.save(&entry)?;
        crate::dictation::log::line(&format!(
            "RichCleaner schedule {}",
            json!({"outcome":"changed","choice":choice})
        ));
    }
    Ok(entry)
}

const DIFFERENT_FILE: &str =
    "A different file has this name. The timer was canceled and your note is saved in RichOS.";

fn move_file(
    db: &mut Catalog,
    native: &Native,
    mut entry: Entry,
    immediately: bool,
) -> Result<Entry, String> {
    let mut scheduled = entry
        .scheduled
        .clone()
        .ok_or("This file has no scheduled move")?;
    let original = native.request(json!({
        "action":"scheduled-original", "path":entry.path, "identity":entry.identity
    }))?;
    if original["differentFile"] == true {
        entry.scheduled = None;
        entry.problem = Some(DIFFERENT_FILE.into());
        if entry.projection.mode == "embedded" {
            entry.projection.mode = "older".into();
        }
        db.save(&entry)?;
        return Err(DIFFERENT_FILE.into());
    }
    if original["download"] == true {
        let now = richos_core::util::now_millis();
        if immediately {
            scheduled.due_at = Some(now);
        }
        scheduled.failed = false;
        scheduled.retry_at = Some(now + 30_000);
        entry.scheduled = Some(scheduled);
        entry.problem = Some(
            "RichCleaner will move this file when it finishes downloading from iCloud.".into(),
        );
        db.save(&entry)?;
        return Ok(entry);
    }
    let current: cleaner::Identity =
        serde_json::from_value(original["identity"].clone()).map_err(|e| e.to_string())?;
    if !entry.identity.same_object(&current) && original["replacement"] != true {
        return Err("The original is no longer on your Desktop".into());
    }
    entry.path = original["path"]
        .as_str()
        .ok_or("Locate the original file")?
        .into();
    if !entry.identity.unchanged(&current) {
        scheduled.note_prepared = false;
        if entry.projection.mode == "embedded" {
            entry.projection.mode = "older".into();
        }
        entry.scheduled = Some(scheduled.clone());
    }
    entry.identity = current;
    native.request(json!({"action":"root","path":scheduled.root}))?;
    db.save(&entry)?;
    cleaner::file(
        db,
        native,
        &entry.id,
        &scheduled.root,
        &scheduled.destination,
    )
}

pub(super) fn changed(app: &AppHandle) {
    if let Err(error) = app.emit(EVENT, json!({"stage":"library-changed"})) {
        eprintln!("[richos] RichCleaner library refresh: {error}");
    }
}

fn run_due(app: &AppHandle) -> Result<(), String> {
    if !settings(app)?.0
        || !app
            .state::<AppState>()
            .data_dir
            .join("RichCleaner/library.sqlite")
            .is_file()
    {
        return Ok(());
    }
    let h = host(app);
    let Ok(_mutation) = h.mutation.try_lock() else {
        return Ok(());
    };
    if h.active
        .lock()
        .map_err(|_| "Operation state unavailable")?
        .is_some()
    {
        return Ok(());
    }
    let mut db = catalog(app)?;
    let due = db.waiting(Some(richos_core::util::now_millis()))?;
    if due.is_empty() {
        return Ok(());
    }
    let native = Native::bundled()?;
    for entry in due {
        let result = cleaner::recover_entry(&mut db, &native, &entry.id)
            .and_then(|()| db.get(&entry.id))
            .and_then(|current| {
                if current.scheduled.is_some() {
                    move_file(&mut db, &native, current, false)
                        .map(|saved| saved.scheduled.is_some())
                } else {
                    Ok(false)
                }
            });
        if let Err(problem) = &result {
            cleaner::recover_entry(&mut db, &native, &entry.id)?;
            let mut current = db.get(&entry.id)?;
            if let Some(scheduled) = current.scheduled.as_mut() {
                let retry = problem.contains("downloading from iCloud")
                    || problem == "The selected file changed. Nothing was replaced"
                    || problem == "The file changed. Your saved note is still here";
                scheduled.failed = !retry;
                scheduled.retry_at = retry.then(|| richos_core::util::now_millis() + 30_000);
                current.problem = Some(problem.clone());
                db.save(&current)?;
            }
        }
        crate::dictation::log::line(&format!(
            "RichCleaner schedule {}",
            json!({
                "outcome": match &result {
                    Ok(false) => "moved",
                    Ok(true) => "waiting-for-download",
                    Err(problem) if problem == DIFFERENT_FILE => "canceled-different-file",
                    Err(_) => "needs-attention",
                },
                "late_ms": richos_core::util::now_millis().saturating_sub(entry.scheduled.and_then(|move_| move_.due_at).unwrap_or(0))
            })
        ));
        changed(app);
    }
    Ok(())
}

pub(super) fn start(app: AppHandle) {
    std::thread::spawn(move || {
        let mut reported = false;
        loop {
            let failed = run_due(&app).is_err();
            if failed && !reported {
                crate::dictation::log::line("RichCleaner schedule scan unavailable");
            }
            reported = failed;
            std::thread::sleep(Wait::from_secs(5));
        }
    });
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn deadlines_count_from_finish_and_month_clamps_to_the_last_day() {
        let at = chrono::NaiveDate::from_ymd_opt(2028, 1, 31)
            .unwrap()
            .and_hms_opt(14, 41, 0)
            .unwrap();
        let finish = at
            .and_local_timezone(Local)
            .single()
            .unwrap()
            .timestamp_millis() as u64;
        assert_eq!(
            deadline(MoveTime::Hours, finish),
            Some(finish + 3 * 60 * 60 * 1000)
        );
        assert_eq!(
            deadline(MoveTime::Day, finish),
            Some(finish + 24 * 60 * 60 * 1000)
        );
        assert_eq!(
            deadline(MoveTime::Week, finish),
            Some(finish + 7 * 24 * 60 * 60 * 1000)
        );
        let february =
            DateTime::from_timestamp_millis(deadline(MoveTime::Month, finish).unwrap() as i64)
                .unwrap()
                .with_timezone(&Local);
        assert_eq!(february.format("%F %R").to_string(), "2028-02-29 14:41");
        assert_eq!(deadline(MoveTime::Never, finish), None);
        assert_eq!(MoveTime::Now.step(true).step(false), MoveTime::Now);
    }
}
