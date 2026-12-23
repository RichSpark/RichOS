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

impl Meetings {
    pub(super) fn initialize_storage(&self) {
        let help = self.inner.lock().unwrap().help;
        let slot = help.calendar_slot;
        if slot == 0 {
            return;
        }
        if !help.calendar_private && self.upgrade_calendar(slot).is_some() {
            let mut inner = self.inner.lock().unwrap();
            if inner.help.calendar_slot != slot {
                return;
            }
            let updated = Help {
                calendar_private: true,
                ..inner.help
            };
            if save_preferences(
                &self.marker,
                inner.system_audio_seen,
                inner.monitor.paused(),
                updated,
            )
            .is_ok()
            {
                inner.help = updated;
            }
        }
        if help.calendar_off {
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

    // Existing versions bound Keychain records to the former slot path.
    // Transfer a verified grant only. No copying or scanning event files.
    pub(super) fn upgrade_calendar(&self, slot: u64) -> Option<()> {
        let zone = private_zone(&self.marker, slot).ok()?;
        if !meeting_calendar::connected_vendors(&zone).is_empty() {
            return Some(());
        }
        let service = service_cli()?;
        let module = service
            .parent()?
            .parent()?
            .join("lib/workspace/richbrief.js");
        let old = self
            .corpus_root()
            .join("ceo/evidence/unfiled/richbrief-calendar")
            .join(slot.to_string());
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
            .then_some(())
    }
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
}
