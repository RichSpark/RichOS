//! Managed calendar downloads are private application data. Slot zero is
//! the separate, user-managed Workspace integration and never comes here.
use super::*;
use serde_json::json;
use std::fs;
use std::io;
use std::os::unix::fs::DirBuilderExt;

pub(super) fn private_zone(marker: &Path, slot: u64) -> io::Result<PathBuf> {
    let root = marker
        .parent()
        .filter(|_| slot != 0)
        .ok_or(io::ErrorKind::InvalidInput)?;
    let mut path = root.to_path_buf();
    for name in ["richbrief-calendars", &slot.to_string()] {
        path.push(name);
        match fs::DirBuilder::new().mode(0o700).create(&path) {
            Ok(()) => (),
            Err(e) if e.kind() == io::ErrorKind::AlreadyExists => (),
            Err(e) => return Err(e),
        }
        if !path.symlink_metadata()?.is_dir() {
            return Err(io::ErrorKind::InvalidData.into());
        }
    }
    Ok(path)
}

// Keep only the account binding required for reconnect. Everything else
// here (including cursors and the ingest ledger) belongs to this sync.
pub(super) fn clear(marker: &Path, slot: u64) -> io::Result<()> {
    let zone = private_zone(marker, slot)?;
    for entry in fs::read_dir(&zone)? {
        let entry = entry?;
        let kind = entry.file_type()?;
        let path = entry.path();
        if kind.is_dir() {
            fs::remove_dir_all(path)?;
        } else if kind.is_file()
            && matches!(
                entry.file_name().to_str(),
                Some("_oauth_client.json" | "_oauth_client_microsoft.json")
            )
        {
            continue;
        } else if kind.is_file() && entry.file_name() == meeting_calendar::APPLE_SNAPSHOT {
            if let Some(old) = meeting_calendar::apple_snapshot(&zone) {
                let saved =
                    json!({"target":old["target"],"accountId":old["accountId"],"events":[]});
                meeting_calendar::replace_apple_snapshot(&zone, &saved)?;
            } else {
                fs::remove_file(path)?;
            }
        } else {
            fs::remove_file(path)?;
        }
    }
    Ok(())
}

// The legacy folder is never an active sync destination. Refuse redirects
// anywhere in the path, including the provider subdirectory.
fn existing_directory(path: &Path) -> io::Result<bool> {
    if !path.is_absolute() {
        return Err(io::ErrorKind::InvalidInput.into());
    }
    for dir in path.ancestors().collect::<Vec<_>>().into_iter().rev() {
        match fs::symlink_metadata(dir) {
            Ok(meta) if meta.is_dir() => (),
            Ok(_) => return Err(io::ErrorKind::InvalidData.into()),
            Err(e) if e.kind() == io::ErrorKind::NotFound => return Ok(false),
            Err(e) => return Err(e),
        }
    }
    Ok(true)
}

fn legacy(corpus: &Path, slot: u64) -> io::Result<PathBuf> {
    if slot == 0 {
        return Err(io::ErrorKind::InvalidInput.into());
    }
    Ok(corpus
        .join("ceo/evidence/unfiled/richbrief-calendar")
        .join(slot.to_string()))
}

// Only an explicit Disconnect or replacement may touch the old location. Leave account
// settings, unrelated files and every other slot alone.
fn clear_legacy(corpus: &Path, slot: u64) -> io::Result<()> {
    let zone = legacy(corpus, slot)?;
    // A normal installation may use a loro-root pointer. A new private
    // calendar has no legacy slot under it. Check for absence without
    // authorizing any deletion through a redirect or hiding other errors.
    match fs::symlink_metadata(&zone) {
        Err(e) if e.kind() == io::ErrorKind::NotFound => return Ok(()),
        Err(e) => return Err(e),
        Ok(_) => (),
    }
    if !existing_directory(&zone)? {
        return Ok(());
    }
    for vendor in ["google", "microsoft"] {
        let events = zone.join(vendor).join("calendar");
        if existing_directory(&events)? {
            fs::remove_dir_all(events)?;
        }
    }
    let apple = zone.join(meeting_calendar::APPLE_SNAPSHOT);
    match fs::symlink_metadata(&apple) {
        Ok(meta) if meta.is_file() => fs::remove_file(apple),
        Ok(_) => Err(io::ErrorKind::InvalidData.into()),
        Err(e) if e.kind() == io::ErrorKind::NotFound => Ok(()),
        Err(e) => Err(e),
    }
}

pub(super) fn retire(marker: &Path, corpus: &Path, slot: u64) -> io::Result<()> {
    // Attempt both locations even if one cannot be cleared.
    clear(marker, slot).and(clear_legacy(corpus, slot))
}

impl Meetings {
    // The first pass can run before the background engine update finishes.
    // Resolve the installed service again on each pass until transfer succeeds.
    pub(super) fn retry_upgrade(&self) -> bool {
        let help = self.inner.lock().unwrap().help;
        if help.calendar_slot == 0 || help.calendar_private || help.calendar_reselect_apple {
            return false;
        }
        let _gate = self.calendar_commit.lock().unwrap();
        let slot = help.calendar_slot;
        if self.inner.lock().unwrap().help.calendar_slot != slot {
            return false;
        }
        let module = service_cli()
            .and_then(|s| Some(s.parent()?.parent()?.join("lib/workspace/richbrief.js")));
        let Some(apple) = upgrade(&self.marker, &self.corpus_root(), slot, module.as_deref())
        else {
            return true;
        };
        let mut inner = self.inner.lock().unwrap();
        let updated = Help {
            calendar_private: !apple,
            calendar_reselect_apple: apple,
            ..inner.help
        };
        if save_preferences(
            &self.marker,
            inner.system_audio_seen,
            inner.monitor.paused(),
            updated,
        )
        .is_err()
        {
            return true;
        }
        inner.help = updated;
        drop(inner);
        self.publish_state();
        false
    }

    pub(super) fn clear_disconnected(&self) {
        let help = self.inner.lock().unwrap().help;
        let slot = help.calendar_slot;
        if slot != 0 && help.calendar_off {
            let _gate = self.calendar_commit.lock().unwrap();
            let _sync = self.calendar_sync.lock().unwrap();
            let inner = self.inner.lock().unwrap();
            if inner.help.calendar_slot == slot && inner.help.calendar_off {
                logged(
                    "removing disconnected calendar downloads",
                    clear(&self.marker, slot),
                );
            }
        }
    }

    pub(super) fn sync_active(&self, slot: u64) -> bool {
        let inner = self.inner.lock().unwrap();
        !inner.help.calendar_off && inner.help.calendar_slot == slot
    }
}

// Some(true) means Apple needs one new selection. Some(false) means a
// verified permission is ready. None means the next pass can try again.
fn upgrade(marker: &Path, corpus: &Path, slot: u64, module: Option<&Path>) -> Option<bool> {
    let zone = private_zone(marker, slot).ok()?;
    if !meeting_calendar::connected_vendors(&zone).is_empty() {
        return Some(false);
    }
    let old = legacy(corpus, slot).ok()?;
    if !existing_directory(&old).ok()? {
        return None;
    }
    if old
        .join(meeting_calendar::APPLE_SNAPSHOT)
        .symlink_metadata()
        .is_ok_and(|meta| meta.is_file())
    {
        return Some(true);
    }
    let module = module?;
    let mut cmd = Command::new(node_bin());
    installed_paths(&mut cmd);
    cmd.args([
        "--input-type=module",
        "-e",
        r#"
          import {pathToFileURL} from 'node:url';
          const {upgradeCalendar} = await import(pathToFileURL(process.argv[1]));
          if (!upgradeCalendar(process.argv[2],process.argv[3])) process.exitCode = 1;
        "#,
    ])
    .arg(module)
    .arg(old)
    .arg(zone)
    .stdin(Stdio::null())
    .stdout(Stdio::null())
    .stderr(Stdio::null());
    run_bounded_line(cmd, CALENDAR_SYNC_DEADLINE, |_| {})
        .ok()?
        .0
        .success()
        .then_some(false)
}

#[cfg(test)]
mod tests {
    use super::*;
    #[test]
    fn disconnect_stops_a_running_sync_before_clear() {
        let tmp = tempfile::tempdir().unwrap();
        let marker = tmp.path().join("meeting-notes.json");
        let zone = private_zone(&marker, 33).unwrap();
        let mut cmd = Command::new("/bin/sh");
        cmd.current_dir(&zone)
            .args(["-c", "touch downloaded; sleep 30; touch late"]);
        assert_eq!(
            run_until(
                cmd,
                Duration::from_secs(5),
                || !zone.join("downloaded").exists(),
                |_| {}
            )
            .unwrap_err(),
            "canceled"
        );
        clear(&marker, 33).unwrap();
        assert_eq!(fs::read_dir(&zone).unwrap().count(), 0);
    }
    #[test]
    fn disconnect_clears_only_one_private_slot_and_never_follows_redirects() {
        let tmp = tempfile::tempdir().unwrap();
        let marker = tmp.path().join("meeting-notes.json");
        let zone = private_zone(&marker, 17).unwrap();
        let other = private_zone(&marker, 18).unwrap();
        assert!(private_zone(&marker, 0).is_err());
        assert!(!tmp.path().join("ceo").exists());
        fs::write(other.join("keep"), b"notes").unwrap();
        fs::write(zone.join("_oauth_client.json"), b"account").unwrap();
        fs::create_dir(zone.join("google")).unwrap();
        fs::write(zone.join("google/event"), b"event").unwrap();
        fs::write(zone.join("sync"), b"cursor").unwrap();
        std::os::unix::fs::symlink(&other, zone.join("redirect")).unwrap();
        clear(&marker, 17).unwrap();
        assert_eq!(fs::read_dir(&zone).unwrap().count(), 1);
        assert_eq!(
            fs::read(zone.join("_oauth_client.json")).unwrap(),
            b"account"
        );
        assert!(other.join("keep").exists());
        meeting_calendar::replace_apple_snapshot(
            &zone,
            &json!({"target":"id","accountId":"work","events":[{"title":"private"}]}),
        )
        .unwrap();
        clear(&marker, 17).unwrap();
        let saved = meeting_calendar::apple_snapshot(&zone).unwrap();
        assert_eq!(saved, json!({"target":"id","accountId":"work","events":[]}));
        std::os::unix::fs::symlink(&other, zone.parent().unwrap().join("19")).unwrap();
        assert!(clear(&marker, 19).is_err());
        assert!(other.join("keep").exists());
    }
    // A populated legacy slot rejects symlinks in every ancestor. macOS may
    // give the test runner a TMPDIR under /var, itself a symlink.
    fn legacy_fixture() -> tempfile::TempDir {
        tempfile::tempdir_in(std::env::temp_dir().canonicalize().unwrap()).unwrap()
    }

    #[test]
    fn retry_after_engine_install_in_the_same_launch() {
        let tmp = legacy_fixture();
        let marker = tmp.path().join("meeting-notes.json");
        let old = legacy(tmp.path(), 31).unwrap();
        fs::create_dir_all(&old).unwrap();
        let module = tmp.path().join("richbrief.mjs");
        fs::write(&module, "export const earlier = true").unwrap();
        assert_eq!(upgrade(&marker, tmp.path(), 31, None), None);
        assert_eq!(upgrade(&marker, tmp.path(), 31, Some(&module)), None);
        fs::write(
            &module,
            r#"import fs from 'node:fs';
            export function upgradeCalendar(old,zone) {
                fs.writeFileSync(zone+'/_oauth_client.json', '{}')
                return true
            }"#,
        )
        .unwrap();
        assert_eq!(upgrade(&marker, tmp.path(), 31, Some(&module)), Some(false));
        assert_eq!(upgrade(&marker, tmp.path(), 31, None), Some(false));
        let apple = legacy(tmp.path(), 32).unwrap();
        fs::create_dir_all(&apple).unwrap();
        fs::write(apple.join(meeting_calendar::APPLE_SNAPSHOT), "{}").unwrap();
        assert_eq!(upgrade(&marker, tmp.path(), 32, None), Some(true));
    }

    #[test]
    fn private_downloads_clear_when_the_corpus_pointer_has_no_legacy_slot() {
        let tmp = tempfile::tempdir().unwrap();
        let corpus = tmp.path().join("loro-root");
        let repo = tmp.path().join("repo");
        fs::create_dir(&repo).unwrap();
        std::os::unix::fs::symlink(&repo, &corpus).unwrap();
        let marker = tmp.path().join("meeting-notes.json");
        let zone = private_zone(&marker, 202).unwrap();
        let downloads = zone.join("google/calendar");
        fs::create_dir_all(&downloads).unwrap();
        fs::write(downloads.join("fixture.json"), "{}").unwrap();
        let result = retire(&marker, &corpus, 202);
        assert!(!downloads.exists());
        result.unwrap();
        // A pointer to a populated legacy tree must not grant deletion.
        let old = legacy(&repo, 202).unwrap().join("google/calendar");
        fs::create_dir_all(&old).unwrap();
        assert!(retire(&marker, &corpus, 202).is_err());
        assert!(old.is_dir());
    }

    #[test]
    fn replacement_and_disconnect_clear_only_their_own_slot() {
        let tmp = legacy_fixture();
        let marker = tmp.path().join("meeting-notes.json");
        let before = private_zone(&marker, 101).unwrap();
        let after = private_zone(&marker, 202).unwrap();
        let old = legacy(tmp.path(), 202).unwrap();
        let other = legacy(tmp.path(), 101).unwrap();
        for dir in [&before, &after, &old, &other] {
            for vendor in ["google", "microsoft"] {
                let events = dir.join(vendor).join("calendar");
                fs::create_dir_all(&events).unwrap();
                fs::write(events.join("item.json"), "event").unwrap();
            }
            fs::write(dir.join("_oauth_client.json"), "binding").unwrap();
        }
        fs::write(old.join("notes.txt"), "not downloaded").unwrap();
        retire(&marker, tmp.path(), 101).unwrap();
        assert!(!other.join("google/calendar/item.json").exists());
        assert!(!other.join("microsoft/calendar/item.json").exists());
        assert!(other.join("_oauth_client.json").exists());
        assert!(!before.join("google/calendar").exists());
        assert!(after.join("google/calendar").exists());
        assert!(old.join("google/calendar").exists());
        // Disconnecting 202 cannot remove any new data in the unselected slot.
        fs::create_dir_all(other.join("google/calendar")).unwrap();
        fs::write(other.join("google/calendar/item.json"), "unrelated").unwrap();
        retire(&marker, tmp.path(), 202).unwrap();
        assert!(!after.join("microsoft/calendar").exists());
        assert!(!old.join("google/calendar").exists());
        assert!(old.join("notes.txt").exists());
        assert!(old.join("_oauth_client.json").exists());
        assert!(other.join("google/calendar/item.json").exists());
        assert!(clear_legacy(tmp.path(), 0).is_err());
        std::os::unix::fs::symlink(&other, legacy(tmp.path(), 303).unwrap()).unwrap();
        assert!(clear_legacy(tmp.path(), 303).is_err());
        std::os::unix::fs::symlink(other.join("google/calendar"), old.join("google/calendar"))
            .unwrap();
        assert!(clear_legacy(tmp.path(), 202).is_err());
        assert!(other.join("google/calendar/item.json").exists());
    }
}
