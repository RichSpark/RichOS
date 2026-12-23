//! Retry from a call ID, including held calls with no conversation.
use super::*;

const UNAVAILABLE: &str = "This saved meeting can't be retried here.";

fn available(dir: &Path) -> bool {
    let regular = |path: &Path| path.symlink_metadata().is_ok_and(|m| m.is_file());
    regular(&dir.join(meeting_notes::TRANSCRIPT_FILE))
        || regular(&meeting_notes::recording_file(dir))
}

fn failed_session(
    call: &richos_core::call_history::RecordedCall,
    corpus: &Path,
    filed: Option<&call_filing::Call>,
) -> Result<PathBuf, String> {
    for name in &call.recordings {
        let dir = call
            .source_folder(corpus, filed, name)
            .map_err(|_| UNAVAILABLE)?;
        let state = meeting_notes::read_state(&dir);
        if state.failure_said && !state.filed && !state.delivered && available(&dir) {
            return Ok(dir);
        }
    }
    Err(UNAVAILABLE.into())
}

#[richos_command::command]
pub fn meeting_retry_call(
    app: AppHandle,
    call: String,
    company: Option<String>,
) -> Result<(), String> {
    let m = meetings(&app)?;
    let filing = crate::call_filing_host::get(&app).ok_or(UNAVAILABLE)?;
    // Do not block the toolbar or queue a duplicate behind an earlier click.
    let job = m.notes_jobs.clone();
    let (ready, started) = std::sync::mpsc::sync_channel(1);
    std::thread::Builder::new()
        .name("meeting-retry-call".into())
        .spawn(move || {
            let _job = job;
            let _marker = match filing.reserve_retry(&call) {
                Ok(marker) => marker,
                Err(e) => {
                    drop(ready.send(Err(e)));
                    return;
                }
            };
            let _one = match NOTES_RUN.try_lock() {
                Ok(lock) => lock,
                Err(std::sync::TryLockError::Poisoned(e)) => e.into_inner(),
                Err(std::sync::TryLockError::WouldBlock) => {
                    drop(ready.send(Err(
                        "Rich is writing another call’s notes. Try again in a moment.".into(),
                    )));
                    return;
                }
            };
            let result = filing.retry_history().and_then(|_| {
                filing.with_history(&call, company.as_deref(), |row, corpus, record| {
                    failed_session(row, corpus, record)
                })
            });
            let claim = result.and_then(|dir| {
                let zone = dir.parent().ok_or(UNAVAILABLE)?.to_path_buf();
                let facts = meeting_notes::read_facts(&dir).ok_or(UNAVAILABLE)?;
                let mut state = meeting_notes::read_state(&dir);
                let previous = state.retry.clone();
                if !state.begin_call_retry() {
                    return Err(UNAVAILABLE.into());
                }
                meeting_notes::write_state(&dir, &state).map_err(|_| UNAVAILABLE)?;
                if let Some(old) = previous {
                    m.inner.lock().unwrap().retry_turns.remove(&old.turn);
                }
                Ok((dir, zone, facts))
            });
            match claim {
                Err(why) => {
                    drop(ready.send(Err(why)));
                }
                Ok((dir, zone, facts)) => {
                    drop(ready.send(Ok(())));
                    filing.changed(&call);
                    m.run_claimed(&dir, &zone, facts, None, true);
                    drop(_one);
                    store_audio(&dir, &m.corpus_root());
                }
            }
        })
        .map_err(|_| UNAVAILABLE)?;
    started.recv().map_err(|_| UNAVAILABLE)?
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn filed_and_held_retries_require_an_existing_failed_segment_in_the_same_home() {
        let root = tempfile::tempdir().unwrap();
        let companies = [call_filing::Company {
            id: "one".into(),
            name: "Co".into(),
            domains: Default::default(),
        }];
        for company in [Some("one"), None] {
            let zone = meeting_zone(root.path(), company);
            let id = if company.is_some() { "one" } else { "held" };
            let folder = zone.join(id);
            std::fs::create_dir_all(&folder).unwrap();
            let facts = MeetingFacts {
                entity: company.map(str::to_string),
                started_at: 30,
                ended_at: 60,
                ..Default::default()
            };
            meeting_notes::write_facts(&folder, &facts).unwrap();
            let mut state = BriefState {
                failure_said: true,
                ..Default::default()
            };
            meeting_notes::write_state(&folder, &state).unwrap();
            let history =
                richos_core::call_history::History::read(root.path(), &companies).unwrap();
            let row = history.calls.iter().find(|row| row.id == id).unwrap();
            assert!(row.failed);
            let check = || failed_session(row, root.path(), None);
            assert!(check().is_err());
            std::fs::write(folder.join(meeting_notes::TRANSCRIPT_FILE), "Transcript").unwrap();
            assert_eq!(check().unwrap(), folder);
            assert!(state.begin_call_retry());
            meeting_notes::write_state(&folder, &state).unwrap();
            assert!(check().is_err());
            state.failure_said = true;
            meeting_notes::write_state(&folder, &state).unwrap();
            std::fs::rename(&folder, zone.join("moved")).unwrap();
            assert!(check().is_err());
        }
    }
}
