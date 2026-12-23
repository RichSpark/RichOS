//! RichBrief owns a single selection, independently of Workspace mail and file accounts.
//! A candidate has its own Keychain namespace and evidence. Only a verified, synced
//! candidate can replace the selected slot in the same atomic preferences write as On.
use super::*;

// Only new browser consent needs a bundled registration. Keep saved grants,
// local permission reductions and Apple Calendar independent of these flags.
#[derive(Clone, Copy, Debug, Default, Serialize)]
#[serde(rename_all = "camelCase")]
pub struct Setup {
    google: bool,
    google_testing: bool,
    microsoft: bool,
}

fn client_path(resources: &Path, vendor: &str) -> PathBuf {
    if cfg!(debug_assertions) {
        if let Some(path) = std::env::var_os("RICHBRIEF_TEST_CLIENT") {
            return path.into();
        }
    }
    resources.join(if vendor == "microsoft" { "RichBriefMicrosoft.json" } else { "RichBriefGoogle.json" })
}

impl Setup {
    pub(super) fn load(app: &AppHandle) -> Self {
        let setup = app.path().resource_dir().map(|root| Self::read(
            &client_path(&root, "google"), &client_path(&root, "microsoft")
        )).unwrap_or_default();
        crate::launch_timing::keep(&format!("[richos] RichBrief calendar setup: {}", serde_json::json!(setup)));
        setup
    }

    fn read(google: &Path, microsoft: &Path) -> Self {
        fn json(file: &Path) -> serde_json::Value {
            std::fs::read(file).ok().and_then(|b| serde_json::from_slice(&b).ok()).unwrap_or_default()
        }
        let registration = json(google);
        let client = &registration["installed"];
        let google = client["client_id"].as_str().is_some_and(|id| id.ends_with(".apps.googleusercontent.com"))
            && client["client_secret"].as_str().is_some_and(|secret| !secret.trim().is_empty());
        let microsoft = json(microsoft)["clientId"].as_str().is_some_and(|id| !id.trim().is_empty());
        Self { google, google_testing: google && registration["testing"] == true, microsoft }
    }

    fn available(self, vendor: &str) -> bool {
        match vendor {
            "google" => self.google,
            "microsoft" => self.microsoft,
            "apple" => true,
            _ => false,
        }
    }
}

#[derive(Clone, Copy, Debug, PartialEq, Eq, Default, Serialize, Deserialize)]
#[serde(rename_all = "lowercase")]
enum Stage {
    #[default]
    Idle,
    Opening,
    Waiting,
    Checking,
    Denied,
    Admin,
    Nomailbox,
    Noread,
    Empty,
    Readonly,
    Wrongaccount,
    Timeout,
    Nobrowser,
    Failed,
    Expired,
    Unavailable,
    Ready,
    Staged,
}

// Only the choice survives, never an OS grant. A revoked calendar must still
// match its saved target. A replacement must sync into a separate slot.
#[derive(Clone, Copy, Debug, PartialEq, Eq, Serialize, Deserialize)]
pub(super) struct AppleResume {
    manage: bool,
    changing: bool,
    restore: bool,
}

#[derive(Clone, Debug, Default, Serialize, Deserialize)]
#[serde(default)]
pub struct Connection {
    #[serde(skip_serializing_if = "String::is_empty")]
    vendor: String,
    stage: Stage,
    changing: bool,
    #[serde(skip_serializing_if = "std::ops::Not::not")]
    reopened: bool,
    manage: bool,
    account: Option<String>,
    // Changing access on the selected calendar is distinct from switching
    // accounts. Keep this constraint on retry, even after a failed first pull.
    #[serde(skip)]
    expected: Option<String>,
    #[serde(skip)]
    granted: bool,
    #[serde(skip)]
    slot: u64,
    #[serde(skip)]
    staged: bool,
    #[serde(skip)]
    attempt: u64,
    #[serde(skip)]
    started: Option<Instant>,
}

impl Connection {
    fn restoring_apple(&self) -> bool {
        self.vendor == "apple" && self.staged && !self.changing && !self.busy()
    }

    fn pending_apple(&self) -> Option<AppleResume> {
        (self.vendor == "apple" && self.stage == Stage::Denied).then_some(AppleResume {
            manage: self.manage,
            changing: self.changing,
            restore: self.staged,
        })
    }

    fn accepts(&self, accounts: &[String]) -> bool {
        matches!(accounts, [account] if self.account.as_ref() == Some(account) &&
            self.expected.as_ref().is_none_or(|email| email.eq_ignore_ascii_case(account)))
    }

    fn busy(&self) -> bool {
        matches!(
            self.stage,
            Stage::Opening | Stage::Waiting | Stage::Checking
        )
    }
    fn cancelable(&self) -> bool {
        matches!(self.stage, Stage::Opening | Stage::Waiting)
    }
    fn live(&self, id: u64) -> bool {
        self.attempt == id && self.busy()
    }
}

pub(super) fn diagnostic(c: &Connection) {
    let event = serde_json::json!({"attempt": c.attempt, "stage": c.stage, "change": c.changing, "vendor": c.vendor,
        "elapsedMs": c.started.map(|t| t.elapsed().as_millis())});
    crate::launch_timing::keep(&format!("[richos] RichBrief calendar: {event}"));
}

fn zone_for(marker: &Path, slot: u64, corpus: impl FnOnce() -> PathBuf) -> Option<PathBuf> {
    if slot == 0 {
        Some(meeting_calendar::workspace_zone(&corpus()))
    } else {
        super::calendar_store::private_zone(marker, slot).ok()
    }
}

#[derive(Deserialize)]
struct Update {
    #[serde(rename = "canEdit")]
    can_edit: Option<bool>,
    stage: Stage,
    account: Option<String>,
}

pub(super) fn available(service: &Path) -> bool {
    service
        .parent()
        .and_then(Path::parent)
        .is_some_and(|p| p.join("lib/workspace/richbrief.js").is_file())
}

impl Meetings {
    pub(super) fn selected_zone(&self) -> Option<(u64, PathBuf)> {
        let slot = self.inner.lock().unwrap().help.calendar_slot;
        Some((slot, zone_for(&self.marker, slot, || self.corpus_root())?))
    }

    pub(super) fn select_service(command: &mut Command, slot: u64, zone: &Path) {
        if slot != 0 {
            command
                .arg("--richbrief")
                .env("RICHOS_WORKSPACE_ZONE", zone)
                .env_remove("RICHOS_WORKSPACE_CLIENT_CONFIG");
        }
    }

    // A process holds no app lock while waiting for a browser or network. Cancel
    // invalidates the generation before returning to the UI. A late result loses.
    pub(super) fn connect_worker(&self, id: u64, slot: u64, consent: bool) {
        let zone = super::calendar_store::private_zone(&self.marker, slot).ok();
        let stage = zone.as_ref().and_then(|zone| self.run_connection(id, slot, zone, consent))
            .unwrap_or(Stage::Failed);
        let _gate = self.calendar_commit.lock().unwrap();
        let mut inner = self.inner.lock().unwrap();
        if !inner.connect.live(id) {
            return;
        }
        // Connect after Disconnect checks the saved permission once. If it
        // expired, continue the same click in the browser. A failed replacement
        // must instead leave the working account selected and offer Reconnect.
        if stage == Stage::Expired
            && !inner.connect.reopened
            && self.calendar_setup.available(&inner.connect.vendor)
            && !consent
            && inner.help.calendar_off
            && inner.help.calendar_slot == slot
        {
            if let Ok(next) = fresh_slot() {
                inner.connect = Connection {
                    stage: Stage::Opening,
                    vendor: inner.connect.vendor.clone(),
                    slot: next,
                    manage: inner.connect.manage,
                    attempt: id,
                    started: Some(Instant::now()),
                    ..Default::default()
                };
                diagnostic(&inner.connect);
                drop(inner);
                drop(_gate);
                self.publish_state();
                return self.connect_worker(id, next, true);
            }
        }
        let previous = inner.help.calendar_slot;
        let mut outcome = stage;
        if stage == Stage::Ready {
            let accounts = meeting_calendar::calendar_accounts(zone.as_deref().expect("ready connection"));
            let help = Help {
                calendar_off: false,
                calendar_slot: slot,
                calendar_private: true,
                calendar_reselect_apple: false,
                calendar_can_edit: inner.connect.manage && inner.connect.granted,
                calendar_edit_granted: inner.connect.granted,
                ..inner.help
            };
            if !inner.connect.accepts(&accounts) {
                outcome = if inner.connect.expected.is_some() && accounts.len() == 1 {
                    Stage::Wrongaccount
                } else {
                    Stage::Failed
                };
            } else if save_preferences(
                &self.marker,
                inner.system_audio_seen,
                inner.monitor.paused(),
                help,
            )
            .is_err()
            {
                outcome = Stage::Failed;
            } else {
                inner.help = help;
                inner.calendar_accounts = accounts;
                inner.calendar_vendor = Some(inner.connect.vendor.clone());
                inner.calendar_recovery.clear();
                inner.calendar_reconnect_failed = None;
            }
        }
        if outcome == Stage::Denied && inner.connect.vendor == "apple" && !inner.connect.reopened {
            inner.connect.stage = outcome;
            let pending = inner.connect.pending_apple();
            if set_resume(self, &mut inner, pending).is_err() {
                outcome = Stage::Failed;
            }
        }
        let mut actions = Vec::new();
        if outcome == Stage::Ready || (outcome == Stage::Expired && !inner.connect.changing) {
            inner.calendar.clear();
            actions = inner.monitor.disconnect_calendar();
        }
        inner.connect.stage = outcome;
        diagnostic(&inner.connect);
        if outcome == Stage::Ready {
            inner.connect = Connection::default();
        }
        let reopened = inner.connect.reopened;
        drop(inner);
        self.apply(actions);
        if outcome == Stage::Ready {
            if previous != 0 && previous != slot {
                let _sync = self.calendar_sync.lock().unwrap();
                logged("clearing replaced calendar downloads", super::calendar_store::retire(&self.marker, &self.corpus_root(), previous));
            }
            let zone = zone.expect("ready connection");
            // Publish the first pull immediately, even if the prior account is still polling.
            let rows = meeting_calendar::cached_meetings(&zone, &meeting_calendar::connected_vendors(&zone), &BTreeMap::new());
            if let Some(filing) = crate::call_filing_host::get(&self.app) {
                filing.refresh(&zone);
            }
            {
                let mut inner = self.inner.lock().unwrap();
                if !inner.help.calendar_off && inner.help.calendar_slot == slot {
                    inner.calendar = rows;
                }
            }
            let _wake = self.calendar_requests.send(None);
        }
        drop(_gate);
        self.invalidate_invites();
        self.reset_briefing();
        refresh_earlier(&self.app);
        self.publish_state();
        drop(self.app.emit("meeting-agenda-changed", ()));
        if !reopened && matches!(outcome, Stage::Denied | Stage::Admin | Stage::Nomailbox | Stage::Noread) {
            return_to_settings(&self.app);
        }
    }

    fn run_connection(&self, id: u64, slot: u64, zone: &Path, consent: bool) -> Option<Stage> {
        let (vendor, manage, reopened) = {
            let inner = self.inner.lock().unwrap();
            if !inner.connect.live(id) { return None; }
            (inner.connect.vendor.clone(), inner.connect.manage, inner.connect.reopened)
        };
        if vendor == "apple" {
            let result = super::apple::refresh(zone, consent, manage, !reopened);
            let mut inner = self.inner.lock().unwrap();
            if !inner.connect.live(id) { return None; }
            inner.connect.account = result["accountId"].as_str().map(str::to_owned);
            inner.connect.granted = manage && result["writable"].as_bool().unwrap_or(false);
            return serde_json::from_value(result["stage"].clone()).ok();
        }
        let service = service_cli()?;
        if vendor == "microsoft" && !service.parent()?.parent()?.join("lib/workspace/richbrief-microsoft.js").is_file() {
            return Some(Stage::Unavailable);
        }
        // Never send new flags to a previous engine which would ignore them.
        if !available(&service) {
            return Some(Stage::Unavailable);
        }
        let mut command = self.calendar_command(&service);
        command.args([
            "workspace",
            if consent { "connect" } else { "sync" },
            &vendor,
            "--source",
            "calendar",
            "--desktop-calendar",
            "--check",
        ]);
        Self::select_service(&mut command, slot, zone);
        if consent {
            {
                let inner = self.inner.lock().unwrap();
                if inner.connect.manage {
                    command.arg("--manage-events");
                }
                if inner.connect.changing {
                    command.arg("--changing");
                    if inner.connect.expected.is_some() {
                        command.arg("--change-access");
                    }
                }
            }
            let resources = self.app.path().resource_dir().ok()?;
            let client = client_path(&resources, &vendor);
            if !client.is_file() {
                return Some(Stage::Unavailable);
            }
            command
                .arg("--client-file")
                .arg(client)
                .env("RICHBRIEF_ICON", resources.join("RichBrief.png"));
        }
        if !self.inner.lock().unwrap().connect.live(id) {
            return None;
        }
        let mut child = command
            .stdout(Stdio::piped())
            .process_group(0)
            .spawn()
            .ok()?;
        let pipe = child.stdout.take()?;
        let (tx, rx) = mpsc::channel();
        std::thread::spawn(move || {
            for line in BufReader::new(pipe.take(16 * 1024)).lines().take(8) {
                let Some(update) = line
                    .ok()
                    .and_then(|s| serde_json::from_str::<Update>(&s).ok())
                else {
                    break;
                };
                if tx.send(update).is_err() {
                    break;
                }
            }
        });
        let mut limit = Instant::now()
            + if consent {
                CALENDAR_RECONNECT_DEADLINE
            } else {
                CALENDAR_SYNC_DEADLINE
            };
        let mut terminal = None;
        let mut returned = false;
        let mut exited = None;
        let mut waiting = false;
        loop {
            if waiting && !self.inner.lock().unwrap().connect.live(id) {
                // The browser tab can still redirect after Cancel. Disable the grant
                // immediately and let the child answer only that stale tab.
                if unsafe { libc::kill(child.id() as i32, libc::SIGUSR2) } == 0 {
                    reap_late_page(child);
                    return None;
                }
            }
            if !self.inner.lock().unwrap().connect.live(id) || Instant::now() >= limit {
                break;
            }
            match rx.recv_timeout(Duration::from_millis(150)) {
                Ok(update) => {
                    let mut inner = self.inner.lock().unwrap();
                    let c = &mut inner.connect;
                    if !c.live(id) {
                        waiting = update.stage == Stage::Waiting;
                        continue;
                    }
                    if update.stage == Stage::Ready {
                        c.granted = update.can_edit.unwrap_or(false);
                    }
                    if let Some(a) = update.account {
                        c.account = Some(a);
                    }
                    waiting = update.stage == Stage::Waiting;
                    match update.stage {
                        Stage::Timeout => {
                            drop(inner);
                            reap_late_page(child);
                            return Some(Stage::Timeout);
                        }
                        Stage::Waiting if c.stage == Stage::Opening => c.stage = Stage::Waiting,
                        Stage::Checking => {
                            if c.cancelable() {
                                limit = Instant::now() + CALENDAR_SYNC_DEADLINE;
                            }
                            c.stage = Stage::Checking;
                        }
                        Stage::Staged => {
                            c.staged = true;
                            continue;
                        }
                        Stage::Waiting => continue,
                        Stage::Opening | Stage::Idle => break,
                        stage => {
                            terminal = Some(stage);
                            continue;
                        }
                    }
                    let bring_back = consent && !returned && c.stage == Stage::Checking;
                    diagnostic(c);
                    drop(inner);
                    self.publish_state();
                    if bring_back {
                        returned = true;
                        return_to_settings(&self.app);
                    }
                }
                Err(mpsc::RecvTimeoutError::Timeout) => {}
                Err(mpsc::RecvTimeoutError::Disconnected) => match child.try_wait() {
                    Ok(Some(status)) => {
                        exited = Some(status);
                        break;
                    }
                    Ok(None) => std::thread::sleep(Duration::from_millis(30)),
                    Err(_) => break,
                },
            }
        }
        if exited.is_none() {
            unsafe { libc::killpg(child.id() as i32, libc::SIGKILL) };
            logged("reaping calendar connection", child.wait());
            return None;
        }
        if terminal == Some(Stage::Ready) && !exited?.success() {
            return None;
        }
        terminal
    }
}

// The child only serves a static page for up to five minutes. Keep its
// ownership pipe open until exit. App shutdown closes it immediately.
fn reap_late_page(mut child: Child) {
    std::thread::spawn(move || {
        let _owner = child.stdin.take();
        logged("closing the calendar return page", child.wait());
    });
}

pub(super) fn return_to_settings(app: &AppHandle) {
    logged(
        "returning to RichBrief",
        open_call_window(
            app.clone(),
            "richbrief-calendar-return",
            serde_json::Value::Null,
        ),
    );
}

pub(super) fn busy(inner: &Inner) -> bool {
    inner.connect.busy()
}
pub(super) fn expired(inner: &Inner) -> bool {
    inner.connect.stage == Stage::Expired && !inner.connect.changing
}
pub(super) fn sync_health(inner: &mut Inner, expired: bool) {
    if !inner.connect.busy() && expired && inner.connect.vendor != "apple" {
        inner.connect = Connection {
            stage: Stage::Expired,
            account: inner.calendar_accounts.first().cloned(),
            ..Default::default()
        };
    }
}

fn fresh_slot() -> Result<u64, String> {
    let name = richos_core::util::new_id("calendar");
    u64::from_str_radix(&name[9..25], 16)
        .map(|value| value.max(1))
        .map_err(|_| "Couldn’t start the connection.".into())
}

// Google may allow more than the CEO currently wants Rich to use.
// A local switch never expands the underlying grant. Writes also verify
// the current Keychain token on every request.
fn covers(help: Help, manage: bool) -> bool {
    help.calendar_slot != 0 && (!manage || help.calendar_edit_granted || help.calendar_can_edit)
}

fn needs_consent(help: Help, manage: bool) -> bool {
    !help.calendar_off || !covers(help, manage)
}

fn connect_needs_consent(help: Help, selected: Option<&str>, accounts: usize, vendor: &str, manage: bool) -> bool {
    help.calendar_reselect_apple || selected != Some(vendor) || accounts != 1 || needs_consent(help, manage)
}

fn split_vendor(action: &str) -> (Option<&str>, &str) {
    match action.split_once(':') {
        Some((vendor @ ("google" | "microsoft" | "apple"), action)) => (Some(vendor), action),
        _ => (None, action),
    }
}

fn set_resume(m: &Meetings, inner: &mut Inner, pending: Option<AppleResume>) -> Result<(), String> {
    if inner.help.apple_resume == pending {
        return Ok(());
    }
    let help = Help { apple_resume: pending, ..inner.help };
    save_preferences(&m.marker, inner.system_audio_seen, inner.monitor.paused(), help)
        .map_err(|_| "The calendar setting couldn’t be saved. Try again.".to_string())?;
    inner.help = help;
    Ok(())
}

// macOS can make a restored grant effective immediately, even when its
// alert offered Quit & Reopen. A verified read settles only that recovery.
pub(super) fn apple_refreshed(m: &Meetings, inner: &mut Inner) {
    if inner.help.apple_resume.is_some_and(|pending| pending.restore) {
        logged("clearing the restored calendar choice", set_resume(m, inner, None));
    }
    if expired(inner) || inner.connect.restoring_apple() {
        inner.connect = Connection::default();
    }
}

impl AppleResume {
    fn connection(self, selected: u64) -> Result<Connection, String> {
        Ok(Connection {
            vendor: "apple".into(),
            stage: Stage::Checking,
            changing: self.changing,
            reopened: true,
            manage: self.manage,
            staged: self.restore,
            slot: if self.restore { selected } else { fresh_slot()? },
            // Attempt zero is reserved for launch. Interactive attempts start at one.
            started: Some(Instant::now()),
            ..Default::default()
        })
    }
}

pub(super) fn resume_apple(m: &Meetings) -> Option<(u64, bool)> {
    let mut inner = m.inner.lock().unwrap();
    let pending = inner.help.apple_resume?;
    // Consume before accessing EventKit. No later launch can silently retry a
    // failed or declined switch, even if the app quits during the first sync.
    inner.return_to_calendar = true;
    let mut c = pending.connection(inner.help.calendar_slot).ok()?;
    let slot = c.slot;
    if set_resume(m, &mut inner, None).is_err() {
        c.stage = Stage::Failed;
    }
    diagnostic(&c);
    inner.connect = c;
    inner.connect.busy().then_some((slot, !pending.restore))
}

pub(super) fn start(m: Arc<Meetings>, action: &str) -> Result<MeetingState, String> {
    // A reconnect must not start repopulating a slot while Disconnect clears it.
    let _gate = m.calendar_commit.lock().unwrap();
    if action == "apple-resume" {
        if m.inner.lock().unwrap().calendar_recovery.contains_key("apple") {
            let _wake = m.calendar_requests.send(None);
        }
        return Ok(m.state());
    }
    if action == "apple-privacy" {
        {
            let mut inner = m.inner.lock().unwrap();
            let pending = if let Some(choice) = inner.connect.pending_apple() {
                choice
            } else if inner.calendar_vendor.as_deref() == Some("apple")
                && !inner.help.calendar_off && !inner.connect.busy()
                && inner.calendar_recovery.contains_key("apple")
            {
                AppleResume { manage: inner.help.calendar_can_edit, changing: false, restore: true }
            } else {
                return Err("The calendar changed. Try again.".into());
            };
            set_resume(&m, &mut inner, Some(pending))?;
        }
        let ok = Command::new("/usr/bin/open")
            .arg("x-apple.systempreferences:com.apple.preference.security?Privacy_Calendars")
            .status().is_ok_and(|status| status.success());
        if !ok { return Err("System Settings didn’t open.".into()); }
        return Ok(m.state());
    }
    let mut inner = m.inner.lock().unwrap();
    if action == "cancel" {
        set_resume(&m, &mut inner, None)?;
        let c = &mut inner.connect;
        if c.cancelable() {
            c.stage = Stage::Idle;
            diagnostic(c);
            *c = Connection::default();
        }
        drop(inner);
        m.publish_state();
        return Ok(m.state());
    }
    if inner.connect.busy() || inner.calendar_reconnecting.is_some() {
        return Err("Finish signing in first.".into());
    }
    let change = !inner.help.calendar_off
        && !inner.calendar_accounts.is_empty()
        && !expired(&inner)
        && !inner.calendar_recovery.values().any(|v| !v.is_empty());
    let (requested, action) = split_vendor(action);
    let (action, explicit) = match action {
        "access-manage" => ("access", Some(true)),
        "access-read" => ("access", Some(false)),
        "connect-manage" => ("connect", Some(true)),
        "change-manage" => ("change", Some(true)),
        "reconnect-manage" => ("reconnect", Some(true)),
        "reconnect-read" => ("reconnect", Some(false)),
        "connect-read" => ("connect", Some(false)),
        "change-read" => ("change", Some(false)),
        _ => (action, None),
    };
    let selected = inner.calendar_vendor.as_deref().unwrap_or("google");
    if requested.is_some() && (!matches!(action, "connect" | "change") || explicit.is_none()) {
        return Err("Choose a calendar and access level.".into());
    }
    let vendor = if action == "retry" || (action == "reconnect" && inner.connect.changing) {
        inner.connect.vendor.clone()
    } else {
        requested.unwrap_or(selected).to_owned()
    };
    let manage = explicit.unwrap_or(if action == "retry" {
        inner.connect.manage
    } else {
        inner.help.calendar_can_edit
    });
    let consent = match action {
        "access"
            if change && inner.calendar_accounts.len() == 1 && inner.help.calendar_slot != 0 =>
        {
            true
        }
        "change" if change => true,
        "connect" if !change => connect_needs_consent(
            inner.help, inner.calendar_vendor.as_deref(), inner.calendar_accounts.len(), &vendor, manage,
        ),
        "retry" if inner.connect.stage == Stage::Failed => {
            inner.connect.account.is_none() && !inner.connect.staged
        }
        "reconnect" if !change || inner.connect.changing => true,
        _ => return Err("The calendar changed. Try again.".into()),
    };
    let local_change = action == "access" && covers(inner.help, manage);
    static NEXT: std::sync::atomic::AtomicU64 = std::sync::atomic::AtomicU64::new(1);
    if consent && !local_change && !m.calendar_setup.available(&vendor) {
        diagnostic(&Connection {
            vendor, stage: Stage::Unavailable, changing: change,
            attempt: NEXT.fetch_add(1, std::sync::atomic::Ordering::Relaxed),
            started: Some(Instant::now()), ..Connection::default()
        });
        return Err("Choose another calendar in RichBrief settings.".into());
    }
    set_resume(&m, &mut inner, None)?;
    if local_change {
        let help = Help {
            calendar_can_edit: manage,
            calendar_edit_granted: inner.help.calendar_edit_granted || inner.help.calendar_can_edit,
            ..inner.help
        };
        save_preferences(
            &m.marker,
            inner.system_audio_seen,
            inner.monitor.paused(),
            help,
        )
        .map_err(|_| "The setting couldn’t be saved. Try again.".to_string())?;
        inner.help = help;
        inner.connect = Connection::default();
        drop(inner);
        m.publish_state();
        return Ok(m.state());
    }
    let slot = if consent {
        fresh_slot()?
    } else if action == "retry" {
        inner.connect.slot
    } else {
        inner.help.calendar_slot
    };
    let id = NEXT.fetch_add(1, std::sync::atomic::Ordering::Relaxed);
    inner.connect = Connection {
        vendor,
        stage: if consent {
            Stage::Opening
        } else {
            Stage::Checking
        },
        changing: change,
        reopened: false,
        granted: false,
        expected: match action {
            "access" => inner.calendar_accounts.first().cloned(),
            "retry" => inner.connect.expected.clone(),
            _ => None,
        },
        manage,
        staged: !consent,
        account: if consent {
            None
        } else {
            inner.connect.account.clone()
        },
        slot,
        attempt: id,
        started: Some(Instant::now()),
    };
    diagnostic(&inner.connect);
    drop(inner);
    m.publish_state();
    let worker = m.clone();
    std::thread::spawn(move || worker.connect_worker(id, slot, consent));
    Ok(m.state())
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn setup_advertises_only_bundled_clients_and_never_serializes_credentials() {
        let temp = tempfile::tempdir().unwrap();
        let g = temp.path().join("google");
        let m = temp.path().join("microsoft");
        let empty = Setup::read(&g, &m);
        assert!(empty.available("apple") && !empty.google && !empty.microsoft);
        std::fs::write(&m, r#"{"clientId":"12345678-1234-4234-8234-123456789abc"}"#).unwrap();
        std::fs::write(&g, r#"{"installed":{},"testing":true}"#).unwrap();
        let stable = Setup::read(&g, &m);
        assert!(stable.available("microsoft") && !stable.google && !stable.google_testing);
        std::fs::write(&g, r#"{"installed":{"client_id":"123-x.apps.googleusercontent.com","client_secret":"fixture"},"testing":true}"#).unwrap();
        assert_eq!(serde_json::json!(Setup::read(&g, &m)),
            serde_json::json!({"google":true, "googleTesting":true, "microsoft":true}));
    }

    #[test]
    fn apple_reopen_preserves_the_choice_but_never_borrows_the_selected_slot_or_grant() {
        for manage in [false, true] {
            for changing in [false, true] {
                let mut c = Connection {
                    vendor: "apple".into(), stage: Stage::Denied, manage, changing,
                    ..Default::default()
                };
                let choice = c.pending_apple().unwrap();
                let saved = Help { calendar_slot: 71, apple_resume: Some(choice), ..Default::default() };
                let mut loaded: Help = serde_json::from_value(serde_json::to_value(saved).unwrap()).unwrap();
                let check = loaded.apple_resume.take().unwrap().connection(loaded.calendar_slot).unwrap();
                assert!(check.live(0) && check.reopened && !check.granted);
                assert_ne!(check.slot, 71);
                assert_eq!((check.manage, check.changing), (manage, changing));
                assert!(serde_json::to_value(loaded).unwrap().get("appleResume").is_none());
                c.vendor = "microsoft".into();
                assert!(c.pending_apple().is_none());
            }
        }
        let restore = AppleResume { manage: false, changing: false, restore: true };
        let c = restore.connection(71).unwrap();
        assert!(c.staged && c.slot == 71 && !c.manage);
        assert!(!c.restoring_apple(), "a poll must not interrupt an in-flight check");
        let mut failed = Connection { stage: Stage::Expired, ..c };
        assert!(failed.restoring_apple());
        failed.changing = true;
        assert!(!failed.restoring_apple(), "a refresh must not cancel a replacement");
    }

    #[test]
    fn explicit_calendar_provider_only_accepts_known_sources() {
        assert_eq!(split_vendor("microsoft:change-read"), (Some("microsoft"), "change-read"));
        assert_eq!(split_vendor("apple:connect-manage"), (Some("apple"), "connect-manage"));
        assert_eq!(split_vendor("connect-read"), (None, "connect-read"));
        assert_eq!(split_vendor("other:connect-read"), (None, "other:connect-read"));
    }

    #[test]
    fn a_saved_connection_is_reused_only_when_it_covers_the_choice() {
        assert!(needs_consent(Help::default(), false));
        for edit in [false, true] {
            let help = Help {
                calendar_slot: 1,
                calendar_off: true,
                calendar_can_edit: edit,
                ..Default::default()
            };
            assert!(!needs_consent(help, edit));
            assert_eq!(needs_consent(help, !edit), !edit);
            let narrowed = Help {
                calendar_can_edit: false,
                calendar_edit_granted: true,
                ..help
            };
            assert!(!needs_consent(narrowed, false));
            assert!(!needs_consent(narrowed, true));
            assert!(needs_consent(
                Help {
                    calendar_slot: 0,
                    ..help
                },
                edit
            ));
            assert!(needs_consent(
                Help {
                    calendar_off: false,
                    ..help
                },
                edit
            ));
        }
    }

    #[test]
    fn a_slot_without_a_binding_never_reuses_a_permission() {
        let saved = Help { calendar_slot: 101, calendar_off: true, calendar_edit_granted: true, ..Default::default() };
        let apple = Help { calendar_reselect_apple: true, ..saved };
        assert!(!apple.show_apple_reselection());
        assert!(Help { calendar_off: false, ..apple }.show_apple_reselection());
        for vendor in ["google", "microsoft"] {
            for manage in [false, true] {
                assert!(connect_needs_consent(apple, None, 0, vendor, manage));
                assert!(connect_needs_consent(saved, None, 0, vendor, manage));
                assert!(connect_needs_consent(saved, Some(vendor), 0, vendor, manage));
                assert!(connect_needs_consent(apple, Some(vendor), 1, vendor, manage));
                assert!(connect_needs_consent(saved, Some("apple"), 1, vendor, manage));
                assert!(!connect_needs_consent(saved, Some(vendor), 1, vendor, manage));
            }
        }
    }

    #[test]
    fn changing_access_cannot_replace_the_account() {
        let selected = "first@example.test".to_owned();
        let other = "second@example.test".to_owned();
        let mut c = Connection {
            expected: Some(selected.clone()),
            account: Some(other.clone()),
            ..Default::default()
        };
        assert!(!c.accepts(std::slice::from_ref(&other)));
        assert!(!c.accepts(std::slice::from_ref(&selected)));
        c.account = Some(selected.clone());
        assert!(c.accepts(std::slice::from_ref(&selected)));
        assert!(!c.accepts(&[selected, other.clone()]));
        c.expected = None;
        c.account = Some(other.clone());
        assert!(c.accepts(&[other]));
    }

    #[test]
    fn the_browser_can_be_canceled_but_an_old_reply_cannot_change_the_next_attempt() {
        let mut c = Connection {
            attempt: 8,
            stage: Stage::Opening,
            ..Default::default()
        };
        assert!(c.cancelable() && c.live(8));
        c.stage = Stage::Waiting;
        assert!(c.cancelable());
        c.stage = Stage::Idle;
        assert!(!c.live(8));
        c.attempt = 9;
        c.stage = Stage::Checking;
        assert!(c.live(9) && !c.live(8) && !c.cancelable());
        c.stage = Stage::Expired;
        assert!(!c.live(9));
        assert_eq!(serde_json::to_value(c).unwrap()["stage"], "expired");
    }

    #[test]
    fn selection_is_private_persistent_and_isolated_from_workspace() {
        let next = fresh_slot().unwrap();
        assert_ne!(next, 0);
        assert_ne!(fresh_slot().unwrap(), next);
        let corpus = Path::new("/example");
        let help = Help {
            calendar_slot: 123,
            calendar_can_edit: true,
            choice: Some(HelpLevel::OnDemand),
            ..Default::default()
        };
        let read: Help = serde_json::from_value(serde_json::to_value(help).unwrap()).unwrap();
        assert_eq!(read, help);
        let legacy: Help = serde_json::from_str(r#"{"calendarSlot":123}"#).unwrap();
        assert!(!legacy.calendar_can_edit);
        assert_eq!(serde_json::to_value(read).unwrap()["calendarCanEdit"], true);
        assert_eq!(
            zone_for(corpus, 0, || corpus.to_owned()).unwrap(),
            meeting_calendar::workspace_zone(corpus)
        );
        let data = tempfile::tempdir().unwrap();
        let slot = |n| zone_for(&data.path().join("meeting-notes.json"), n, || panic!("managed slot read the corpus")).unwrap();
        assert_ne!(slot(123), slot(124));
        assert!(slot(123).starts_with(data.path()));
        let c = Connection {
            slot: 123,
            attempt: 9,
            stage: Stage::Waiting,
            ..Default::default()
        };
        assert_eq!(
            serde_json::to_value(c).unwrap(),
            serde_json::json!({"stage":"waiting","changing":false,"manage":false,"account":null})
        );
    }
}
