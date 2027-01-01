//! A credit route is a lease identity, never a subscription. It shares its
//! owner's transcript directory, but has no subscription windows or probes.
use super::{atomic_write, Reading, Service, View};
use crate::claude_accounts::Account;
use serde::{Deserialize, Serialize};
use std::{collections::BTreeMap, io, path::Path, process::Command, sync::Mutex};
use uuid::Uuid;

#[derive(Clone, Copy, Debug, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub enum Failure {
    Keychain,
    InvalidKey,
    Balance,
    RateLimit,
}

#[derive(Clone, Debug, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct Connection {
    // Fresh UUID on replacement: a late result cannot revoke a replacement.
    pub route: String,
    #[serde(default)]
    pub connected_at: u64,
    pub enabled: bool,
    pub stopped: Option<Failure>,
    pub retry_at: Option<u64>,
    #[serde(default)]
    balance_minutes: u8,
}
impl Connection {
    fn available(&self, now: u64) -> bool {
        // A balance deadline permits only the out-of-conversation check.
        self.enabled && (self.stopped.is_none()
            || self.stopped == Some(Failure::RateLimit) && self.retry_at.is_some_and(|at| now >= at))
    }

    fn clear_stop(&mut self) {
        self.stopped = None;
        self.retry_at = None;
        self.balance_minutes = 0;
    }
}
#[derive(Clone, Debug, Default, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct Status {
    pub connections: BTreeMap<String, Connection>,
    pub selected: Option<String>,
    #[serde(default)]
    pub plans_out: bool,
    // Missing readings authorize neither a switch to credits nor a return
    // notice. Only a current plan window confirms recovery after a restart.
    #[serde(skip)]
    plan_ready: bool,
    /// Room for the leads after workers have paused. Never overrides team admission.
    #[serde(default)]
    pub remaining_plan: Option<String>,
    #[serde(default)]
    pub balance_pause: Option<BalancePause>,
    #[serde(default)]
    pub history: History,
}

#[derive(Clone, Copy, Debug, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct BalancePause {
    pub sign_in: bool,
    pub plan_at: Option<u64>,
}

#[derive(Default)]
pub(super) struct Store {
    history: Mutex<History>,
    totals: Mutex<Vec<(String, f64)>>,
    pub(super) connections: Mutex<BTreeMap<String, Connection>>,
    changes: Mutex<()>,
}
const TOTALS: &str = "claude-credit-totals.json";
const HISTORY: &str = "claude-credit-history.json";

#[derive(Clone, Debug, Default, Serialize, Deserialize)]
#[serde(rename_all = "camelCase", default)]
pub struct History {
    pub pause_first: bool,
    pub since: Option<u64>,
    pub cost_usd: f64,
    pub back_at: Option<u64>,
    active: Option<String>,
    pub changes: Vec<Change>,
}
#[derive(Clone, Debug, Serialize, Deserialize)]
pub struct Change {
    pub at: u64,
    pub event: String,
}
impl History {
    fn push(&mut self, event: &str, at: u64) {
        self.changes.insert(
            0,
            Change {
                at,
                event: event.to_owned(),
            },
        );
        self.changes.truncate(8);
    }
}
impl Service {
    // Claude Code reports the transcript's running total, including earlier
    // processes and subscription turns. Track each root independently, even
    // before the user connects. Never add a worker subtotal a second time.
    pub(crate) fn observe_cost(
        &self,
        id: &str,
        session: &str,
        resumed: bool,
        frame: &serde_json::Value,
    ) {
        use sha2::{Digest, Sha256};
        if frame["type"] != "result" || frame["parent_tool_use_id"].is_string() {
            return;
        }
        let Some(total) = frame["total_cost_usd"]
            .as_f64()
            .filter(|x| x.is_finite() && *x >= 0.)
        else {
            return;
        };
        let hash = format!("{:x}", Sha256::digest(session.as_bytes()));
        let mut totals = self.credits.totals.lock().unwrap();
        let previous = totals
            .iter()
            .position(|(s, _)| s == &hash)
            .map(|i| totals.remove(i).1);
        totals.insert(0, (hash, total));
        totals.truncate(128);
        if !is_api(id) && !self.credits.configured() {
            return;
        }
        if atomic_write(&self.cwd.join(TOTALS), &*totals).is_err() {
            eprintln!("[richos] API cost baseline unavailable");
        }
        drop(totals);
        if !is_api(id) {
            return;
        }
        // With no prior sample on an existing transcript, start measuring here.
        let delta = match previous {
            Some(old) if total >= old => total - old,
            None if resumed => 0.,
            _ => total,
        };
        if delta <= 0. {
            return;
        }
        let mut history = self.credits.history.lock().unwrap();
        if history.since.is_some() {
            history.cost_usd += delta;
            if atomic_write(&self.cwd.join(HISTORY), &*history).is_err() {
                eprintln!("[richos] API session cost unavailable");
            }
        }
    }
    fn record_credit_change(&self, event: &str) {
        let mut h = self.credits.history.lock().unwrap();
        h.push(event, crate::util::now_millis());
        if atomic_write(&self.cwd.join(HISTORY), &*h).is_err() {
            eprintln!("[richos] API credits history unavailable");
        }
    }
    pub fn credit_preferences(
        &self,
        pause_first: Option<bool>,
        dismiss: Option<u64>,
    ) -> io::Result<View> {
        {
            let mut history = self.credits.history.lock().unwrap();
            let mut next = history.clone();
            if let Some(pause) = pause_first {
                next.pause_first = pause;
            }
            if next.back_at == dismiss {
                next.back_at = None;
            }
            atomic_write(&self.cwd.join(HISTORY), &next)?;
            *history = next;
        }
        self.publish()?;
        Ok(self.view())
    }
    pub(super) fn track_credit_session(&self, status: &mut Status) -> io::Result<()> {
        let mut h = self.credits.history.lock().unwrap();
        let now = crate::util::now_millis();
        let mut updated = false;
        if let Some(plan) = &status.selected {
            if h.active.as_ref() != Some(plan) {
                h.active = Some(plan.clone());
                h.since = Some(now);
                h.back_at = None;
                h.cost_usd = 0.;
                h.push("started", now);
                updated = true;
            }
        } else if let Some(id) = h.active.as_ref() {
            let enabled = status.connections.get(id).is_some_and(|c| c.enabled);
            if !enabled || status.plan_ready {
                h.active = None;
                if enabled {
                    h.back_at = Some(now);
                    h.push("back", now);
                }
                updated = true;
            }
        }
        if updated {
            atomic_write(&self.cwd.join(HISTORY), &*h)?;
        }
        status.history = h.clone();
        Ok(())
    }
}
const FILE: &str = "claude-api-credits.json";
impl Store {
    pub(super) fn open(dir: &Path) -> Self {
        Self {
            totals: Mutex::new(super::gate::read_json(&dir.join(TOTALS)).unwrap_or_default()),
            history: Mutex::new(super::gate::read_json(&dir.join(HISTORY)).unwrap_or_default()),
            connections: Mutex::new(super::gate::read_json(&dir.join(FILE)).unwrap_or_default()),
            ..Self::default()
        }
    }
    pub(crate) fn configured(&self) -> bool {
        self.connections.lock().unwrap().values().any(|c| c.enabled)
    }
}

/// Only a still-selected credit route may read or use its key. A busy Stu
/// keeps his lease until his workers finish, but Pierce can already inspect
/// the next dispatch on the plan that came back.
#[cfg(unix)]
fn review_needs_key(state: &Path, route: &str, command: &mut Command) -> io::Result<bool> {
    let view: View = super::gate::read_json(&state.join("claude-quota.json"))?;
    let dir = state.parent().ok_or(io::ErrorKind::InvalidInput)?;
    let saved: BTreeMap<String, Connection> = super::gate::read_json(&dir.join(FILE))?;
    let now = crate::util::now_millis();
    let credits = view.api_credits;
    let changed = || io::Error::other("Claude billing changed");
    if !is_api(route) { return Err(changed()); }
    // Settings can retire the lease's key while its workers finish. Only
    // charge a live route, and refuse a change still being published.
    if let Some((owner, connection)) = credits.connections.iter().find(|(_, c)| c.route == route) {
        let stored = saved.get(owner).filter(|c| c.route == route).ok_or_else(changed)?;
        if credits.selected.as_ref() == Some(owner) && connection.available(now) && stored.available(now) {
            return Ok(true);
        }
    }
    match &credits.selected {
        // Pierce can inspect a handoff while the leads still have room.
        // The worker gate separately decides whether an Agent can start.
        None if command.get_args().next() == Some("--print".as_ref()) => {
            let accounts = crate::claude_accounts::Accounts::open(dir)?;
            let plan = match credits.remaining_plan {
                Some(id) => accounts.list().into_iter().find(|a| a.id == id).ok_or_else(changed)?,
                None if !credits.plans_out => accounts.in_use(),
                None => return Err(changed()),
            };
            command.env(super::gate::ACCOUNT_ENV, &plan.id);
            let original = || std::env::var_os("RICHOS_CLAUDE_ORIGINAL_CONFIG_DIR").map(Into::into);
            if let Some(folder) = plan.folder.or_else(original) {
                command.env("CLAUDE_CONFIG_DIR", folder);
            } else {
                command.env_remove("CLAUDE_CONFIG_DIR");
            }
            Ok(false)
        }
        _ => Err(changed()),
    }
}

#[cfg(unix)]
fn review_args(args: &[String], app: &Path, state: &Path) -> bool {
    use serde_json::{json, Value};
    // Accept only the engine's two review forms. In particular the caller
    // cannot inject settings, a remote endpoint, a log path or an MCP server.
    let args = args.iter().map(String::as_str).collect::<Vec<_>>();
    let json_arg = |s: &str| serde_json::from_str::<Value>(s).ok();
    match args.as_slice() {
        ["--print", "--safe-mode", "--restricted", "--model", "opus",
         "--system-prompt", prompt, "--tools", "Read,Glob,Grep", "--allowedTools", "Read,Glob,Grep",
         "--permission-mode", "dontAsk", "--strict-mcp-config", "--mcp-config", mcp,
         "--no-session-persistence", "--output-format", "json", "--json-schema", schema, roots @ ..] => {
            !prompt.starts_with('-') && schema.starts_with('{')
                && json_arg(mcp) == Some(json!({"mcpServers": {}}))
                && (roots.is_empty() || matches!(roots, ["--add-dir", dirs @ ..]
                    if dirs.iter().all(|path| Path::new(path).is_absolute())))
        }
        ["-p", "--mcp-config", mcp, "--model", "opus", "--effort", "high",
         "--setting-sources", "", "--strict-mcp-config", "--settings", settings,
         "--permission-mode", "bypassPermissions", "--disallowedTools", "Edit,Write,NotebookEdit",
         "--permission-prompts", "none", "--json-schema", schema, "--output-format", "json",
         "--no-session-persistence"] => {
            schema.starts_with('{')
                && json_arg(settings) == Some(json!({"sandbox": {"enabled": true,
                    "autoAllowBashIfSandboxed": true, "allowUnsandboxedCommands": false}}))
                && json_arg(mcp) == Some(json!({"mcpServers": {"richos_status":
                    {"command": app, "args": ["--resources-mcp", state]}}}))
        }
        _ => false,
    }
}

#[cfg(unix)]
fn review_environment(command: &mut Command, get: impl Fn(&str) -> Option<std::ffi::OsString>) {
    command.env_clear();
    for name in [
        "HOME", "PATH", "TMPDIR", "LANG", "USER", "LOGNAME", "SHELL",
        "CLAUDE_CONFIG_DIR", "RICHOS_PROCESS_SCOPE",
        "CARGO_BUILD_JOBS", "CMAKE_BUILD_PARALLEL_LEVEL", "MAKEFLAGS",
    ] {
        if let Some(value) = get(name) {
            command.env(name, value);
        }
    }
}

#[cfg(unix)]
pub fn run_credit_review() -> io::Result<()> {
    use std::os::unix::process::CommandExt;
    let invalid = || io::Error::other("Claude API review unavailable");
    let state = std::path::PathBuf::from(std::env::var_os("RICHOS_APP_STATE").ok_or_else(invalid)?);
    let dir = state.parent().ok_or_else(invalid)?;
    let route = std::env::var(super::gate::ACCOUNT_ENV).map_err(|_| invalid())?;
    let mut argv = std::env::args().skip(2);
    let cli = argv.next().ok_or_else(invalid)?;
    let args: Vec<_> = argv.collect();
    if !state.is_absolute()
        || !Path::new(&cli).is_absolute()
        || !review_args(&args, &std::env::current_exe()?, &state)
    {
        return Err(invalid());
    }
    let verified = crate::setup::verify_claude_signature(Path::new(&cli));
    if !verified.trusted {
        return Err(invalid());
    }
    let mut command = Command::new(verified.checked);
    command.args(args);
    review_environment(&mut command, |name| std::env::var_os(name));
    command.env(super::gate::ACCOUNT_ENV, &route);
    if review_needs_key(&state, &route, &mut command)? {
        let key = vault::get(dir, &route);
        // A Keychain prompt can outlast the switch back to a plan.
        if review_needs_key(&state, &route, &mut command)? {
            let key = key.ok().filter(|k| valid(k)).ok_or_else(invalid)?;
            configure_api(&mut command, &key)?;
        }
    }
    Err(command.exec())
}

pub fn is_api(id: &str) -> bool {
    id.starts_with("api-")
}

#[cfg(target_os = "macos")]
mod vault {
    use security_framework::passwords::*;
    use sha2::{Digest, Sha256};
    use std::path::Path;
    fn service(dir: &Path) -> String {
        format!(
            "com.richos.app.api-credits.{:x}",
            Sha256::digest(dir.as_os_str().as_encoded_bytes())
        )
    }
    pub(super) fn save(dir: &Path, id: &str, key: &str) -> Result<(), ()> {
        set_generic_password(&service(dir), id, key.as_bytes()).map_err(|_| ())
    }
    pub(super) fn get(dir: &Path, id: &str) -> Result<String, ()> {
        String::from_utf8(get_generic_password(&service(dir), id).map_err(|_| ())?).map_err(|_| ())
    }
    pub(super) fn delete(dir: &Path, id: &str) -> Result<(), ()> {
        match delete_generic_password(&service(dir), id) {
            Ok(()) => Ok(()),
            Err(e) if e.code() == -25300 => Ok(()),
            Err(_) => Err(()),
        }
    }
}
#[cfg(not(target_os = "macos"))]
mod vault {
    use std::path::Path;
    pub(super) fn save(_: &Path, _: &str, _: &str) -> Result<(), ()> {
        Err(())
    }
    pub(super) fn get(_: &Path, _: &str) -> Result<String, ()> {
        Err(())
    }
    pub(super) fn delete(_: &Path, _: &str) -> Result<(), ()> {
        Err(())
    }
}

impl Service {
    /// None for enabled removes the connection. A replacement key is stored
    /// before its reference becomes visible. Never hold the read lock during
    /// a Keychain dialog.
    pub fn set_api_credits(
        &self,
        id: &str,
        enabled: Option<bool>,
        key: Option<&str>,
    ) -> io::Result<View> {
        let _change = self.credits.changes.lock().unwrap();
        if !self.accounts.list().iter().any(|a| a.id == id) {
            return Err(io::Error::other("This Claude account no longer exists."));
        }
        let old = self.credits.connections.lock().unwrap().get(id).cloned();
        let unavailable = || io::Error::other("Could not update the API key in Keychain.");
        let mut saved = None;
        if let Some(secret) = key {
            if enabled.is_none() || !valid(secret) {
                return Err(io::Error::other("Enter a Claude Console API key."));
            }
            let route = format!("api-{}", Uuid::new_v4());
            vault::save(&self.cwd, &route, secret).map_err(|_| unavailable())?;
            saved = Some(route);
        }
        let mut entries = self.credits.connections.lock().unwrap();
        let mut next = entries.clone();
        if let Some(enabled) = enabled {
            let entry = if let Some(route) = saved.as_ref() {
                Connection {
                    connected_at: crate::util::now_millis(),
                    route: route.clone(),
                    enabled,
                    stopped: None,
                    retry_at: None,
                    balance_minutes: 0,
                }
            } else {
                let mut c = next
                    .remove(id)
                    .ok_or_else(|| io::Error::other("Connect a Console key first."))?;
                c.enabled = enabled;
                if enabled {
                    if c.stopped == Some(Failure::Balance) {
                        // Re-enabling asks for a check, not a retry of the user's input.
                        c.retry_at = Some(crate::util::now_millis());
                        c.balance_minutes = 0;
                    } else {
                        c.clear_stop();
                    }
                }
                c
            };
            next.insert(id.to_string(), entry);
        } else {
            next.remove(id);
        }
        if let Err(error) = atomic_write(&self.cwd.join(FILE), &next) {
            drop(entries);
            if let Some(route) = saved {
                if vault::delete(&self.cwd, &route).is_err() {
                    eprintln!("[richos] API key rollback failed in Keychain");
                }
            }
            return Err(error);
        }
        *entries = next;
        drop(entries);
        self.record_credit_change(match enabled {
            None => "removed",
            Some(false) => "disabled",
            Some(true) if saved.is_some() && old.is_some() => "replaced",
            Some(true) => "enabled",
        });
        let published = self.publish();
        if let Some(previous) = old.filter(|_| enabled.is_none() || saved.is_some()) {
            vault::delete(&self.cwd, &previous.route).map_err(|_| unavailable())?;
        }
        published?;
        Ok(self.view())
    }

    pub(super) fn credit_status(&self, readings: &BTreeMap<String, Reading>, now: u64) -> Status {
        let connections = self.credits.connections.lock().unwrap().clone();
        let mut status = Status {
            connections,
            selected: None,
            history: self.credits.history.lock().unwrap().clone(),
            plans_out: false,
            plan_ready: false,
            remaining_plan: None,
            balance_pause: None,
        };
        if status.connections.is_empty() {
            return status;
        }
        let plans = self.accounts.list();
        let policy = self.policy.lock().unwrap().clone();
        let early = !status.history.pause_first;
        // No prediction from missing data. Require a dated window or an
        // explicit refusal on EVERY plan, including the single-account case.
        let empty = status
            .connections
            .values()
            .any(|c| c.enabled && c.stopped == Some(Failure::Balance));
        let mut plan_at: Option<u64> = None;
        let current = self.accounts.in_use();
        let mut room = None;
        let mut unread = false;
        for a in &plans {
            // A top-up must keep an existing credit session on credits
            // while its owner is still signed out of the plan.
            if (empty || status.history.active.is_some()) && self.plan_signed_out(&a.id) {
                continue;
            }
            let mut back = self.accounts.limited_until(&a.id).filter(|t| *t > now);
            let mut handoff = false;
            let mut observed = false;
            if let Some(r) = readings.get(&a.id) {
                for w in &r.windows {
                    let Some(end) = w.resets_at.filter(|t| *t > now) else { continue };
                    if !matches!(w.id.as_str(), "five_hour" | "seven_day") { continue; }
                    observed = true;
                    if w.used_percent >= 100. {
                        back = back.max(Some(end));
                    } else if early {
                        handoff |= if w.id == "seven_day" {
                            (policy.enabled || plans.len() > 1) && r.reaches_weekly(w)
                        } else {
                            policy.enabled && r.reaches(w, policy.pause_percent.into())
                        };
                    }
                }
            }
            if let Some(end) = back {
                plan_at = Some(plan_at.map_or(end, |at| at.min(end)));
            } else if handoff {
                if room.is_none() || a.id == current.id { room = Some(a.id.clone()); }
            } else if observed {
                status.plan_ready = true;
                return status;
            } else {
                unread = true;
            }
        }
        if unread { return status; }
        status.selected = std::iter::once(&current)
            .chain(plans.iter())
            .find(|a| {
                status
                    .connections
                    .get(&a.id)
                    .is_some_and(|c| c.available(now))
            })
            .map(|a| a.id.clone());
        // Every plan has reached the worker line. The leads can use the
        // remaining room. A balance refusal is not a fresh plan window.
        status.plans_out = true;
        if empty && status.selected.is_none() {
            status.remaining_plan = room;
            if status.remaining_plan.is_some() { return status; }
            status.balance_pause = Some(BalancePause {
                sign_in: plan_at.is_none(),
                plan_at,
            });
        }
        status
    }

    fn plan_signed_out(&self, id: &str) -> bool {
        if id == crate::claude_accounts::ACCOUNT_ONE {
            self.snapshot.lock().unwrap().signed_in == Some(false)
        } else {
            self.extra
                .lock()
                .unwrap()
                .get(id)
                .is_some_and(|(_, s)| s.signed_in == Some(false))
        }
    }

    fn balance_stopped(&self) -> bool {
        self.credits
            .connections
            .lock()
            .unwrap()
            .values()
            .any(|c| c.enabled && c.stopped == Some(Failure::Balance))
    }

    pub(crate) fn balance_paused(&self) -> bool {
        self.balance_stopped()
            && self
                .credit_status(&self.readings(), crate::util::now_millis())
                .balance_pause
                .is_some()
    }

    pub(crate) fn wait_for_balance(&self, stopped: &dyn Fn() -> bool) -> bool {
        while self.balance_paused() {
            if self.is_shutdown() || stopped() {
                return false;
            }
            std::thread::sleep(crate::upstream::SystemRetryClock::POLL);
        }
        !stopped()
    }

    // The desktop quota monitor is the sole caller. No conversation, lease
    // or command receives the probe. Never hold a lock across provider I/O.
    pub fn check_credit_balance(&self, needed: impl FnOnce() -> bool, check: fn(&str) -> bool) {
        self.check_balance_at(crate::util::now_millis(), needed, |route| {
            vault::get(&self.cwd, route).ok().is_some_and(|key| valid(&key) && check(&key))
        });
    }

    pub(crate) fn check_balance_at(&self, now: u64, needed: impl FnOnce() -> bool, check: impl FnOnce(&str) -> bool) {
        if !self.balance_stopped() { return; }
        let status = self.credit_status(&self.readings(), now);
        if status.plan_ready { self.clear_balance(None); }
        if !status.plans_out || status.selected.is_some() { return; }
        let Some(c) = status.connections.values()
            .filter(|c| c.enabled && c.stopped == Some(Failure::Balance))
            .min_by_key(|c| c.retry_at)
            .filter(|c| c.retry_at.is_none_or(|at| at <= now)) else { return };
        if !needed() || self.is_shutdown() { return; }
        if check(&c.route) {
            self.clear_balance(Some(&c.route));
        } else {
            let mut entries = self.credits.connections.lock().unwrap();
            if let Some(current) = entries.values_mut().find(|v| v.route == c.route
                && v.stopped == Some(Failure::Balance) && v.retry_at == c.retry_at) {
                current.balance_minutes = current.balance_minutes.saturating_mul(2).clamp(1, 10);
                current.retry_at = Some(now + u64::from(current.balance_minutes) * 60_000);
                if atomic_write(&self.cwd.join(FILE), &*entries).is_err() {
                    eprintln!("[richos] API balance check time could not be saved");
                }
            }
        }
    }

    // A paid success clears only its own route. When a plan returns below
    // the handoff point the credit session ends for all routes.
    fn clear_balance(&self, route: Option<&str>) {
        let mut entries = self.credits.connections.lock().unwrap();
        let mut changed = false;
        for c in entries.values_mut() {
            if c.stopped == Some(Failure::Balance) && route.is_none_or(|id| id == c.route) {
                c.clear_stop();
                changed = true;
            }
        }
        if !changed { return; }
        if atomic_write(&self.cwd.join(FILE), &*entries).is_err() {
            eprintln!("[richos] API balance recovery could not be saved");
        }
        drop(entries);
        if self.publish().is_err() {
            eprintln!("[richos] API balance recovery could not be published");
        }
    }

    pub(crate) fn credits_enabled(&self) -> bool {
        self.credits.configured()
    }

    pub fn billing_account(&self) -> Account {
        if self.credits.configured() {
            let status = self.credit_status(&self.readings(), crate::util::now_millis());
            if let Some(id) = status.remaining_plan {
                if let Some(plan) = self.accounts.list().into_iter().find(|a| a.id == id) {
                    return plan;
                }
            }
            if let Some(id) = status.selected {
                if let Some(mut a) = self.accounts.list().into_iter().find(|a| a.id == id) {
                    a.id = status.connections[&id].route.clone();
                    a.label = "Claude API credits".into();
                    return a;
                }
            }
        }
        self.accounts.in_use()
    }

    pub(crate) fn credit_failed(&self, route: &str, why: Failure) {
        let mut entries = self.credits.connections.lock().unwrap();
        let Some(c) = entries.values_mut().find(|c| c.route == route) else {
            return;
        };
        let now = crate::util::now_millis();
        if !c.available(now) {
            return;
        }
        c.stopped = Some(why);
        c.retry_at = match why {
            Failure::RateLimit => Some(now + 60_000),
            Failure::Balance => {
                c.balance_minutes = 1;
                Some(now + 60_000)
            }
            _ => None,
        };
        eprintln!("[richos] Claude API fallback stopped: {why:?}");
        if atomic_write(&self.cwd.join(FILE), &*entries).is_err() {
            eprintln!("[richos] Claude API fallback stop could not be saved");
        }
        drop(entries);
        self.record_credit_change(match why {
            Failure::Keychain => "keychain",
            Failure::InvalidKey => "invalidKey",
            Failure::RateLimit => "rateLimit",
            Failure::Balance => "balance",
        });
        if self.publish().is_err() {
            eprintln!("[richos] API credit failure could not be published");
        }
    }

    pub(crate) fn configure_billing(
        &self,
        id: &str,
        command: &mut Command,
    ) -> io::Result<Option<String>> {
        if !is_api(id) {
            if self.credits.configured() {
                command.env_remove("ANTHROPIC_API_KEY");
            }
            return Ok(None);
        }
        if self.billing_account().id != id {
            return Err(io::Error::other("Claude billing changed. Try again."));
        }
        let key = vault::get(&self.cwd, id)
            .ok()
            .filter(|k| valid(k))
            .ok_or_else(|| {
                self.credit_failed(id, Failure::Keychain);
                io::Error::other("Claude API key unavailable in Keychain.")
            })?;
        if self.billing_account().id != id {
            return Err(io::Error::other("Claude billing changed. Try again."));
        }
        configure_api(command, &key)?;
        eprintln!("[richos] Claude API fallback selected for provider launch");
        Ok(Some(key))
    }
}

// A local provider consumes the key once. Remote sessions can persist a
// descriptor credential for subprocesses. Environment scrubbing, meanwhile,
// forces the CLI out of bypassPermissions even with an explicit launch mode.
#[cfg(unix)]
fn configure_api(command: &mut Command, key: &str) -> io::Result<()> {
    use std::io::Write;
    use std::os::unix::{io::AsRawFd, process::CommandExt};

    for name in std::env::vars_os()
        .map(|(k, _)| k)
        .chain(command.get_envs().map(|(k, _)| k.to_owned()))
        .collect::<Vec<_>>()
    {
        let n = name.to_string_lossy();
        if n.starts_with("ANTHROPIC_")
            || n.starts_with("CLAUDE_CODE_USE_")
            || n.starts_with("CLAUDE_CODE_OAUTH_")
            || n == "CLAUDE_CODE_API_KEY_HELPER_TTL_MS"
        {
            command.env_remove(name);
        }
    }
    // The validated key fits in an empty pipe (at most 512 bytes).
    let (reader, mut writer) = io::pipe()?;
    writer.write_all(key.as_bytes())?;
    drop(writer);
    command
        .env_remove("CLAUDE_CODE_REMOTE")
        .env(
            "CLAUDE_CODE_API_KEY_FILE_DESCRIPTOR",
            reader.as_raw_fd().to_string(),
        )
        .env("CLAUDE_CODE_PROVIDER_MANAGED_BY_HOST", "1");
    // SAFETY: the closure owns the reader until spawn. Only the forked
    // supervisor clears close-on-exec, using async-signal-safe fcntl.
    unsafe {
        command.pre_exec(move || {
            if libc::fcntl(reader.as_raw_fd(), libc::F_SETFD, 0) == -1 {
                return Err(io::Error::last_os_error());
            }
            Ok(())
        });
    }
    Ok(())
}

#[cfg(not(unix))]
fn configure_api(_: &mut Command, _: &str) -> io::Result<()> {
    Err(io::Error::other(
        "Claude API key delivery requires a pipe descriptor.",
    ))
}

pub fn valid(key: &str) -> bool {
    key.starts_with("sk-ant-")
        && (24..=512).contains(&key.len())
        && key
            .bytes()
            .all(|b| b.is_ascii_alphanumeric() || matches!(b, b'-' | b'_'))
}

pub(crate) fn redact(line: String, key: Option<&str>) -> String {
    if let Some(key) = key {
        line.replace(key, "[redacted]")
    } else {
        line
    }
}

impl Service {
    // Keep transport throttling out of the subscription backstop. Only a
    // provider rejection with a plan window or actual plan wording can move
    // a user from included usage to a potentially billable credential.
    pub fn observe_billing_frame(&self, id: &str, frame: &mut serde_json::Value) {
        use serde_json::json;
        let api = is_api(id);
        let result = frame["type"] == "result";
        let rejected =
            frame["type"] == "rate_limit_event" && frame["rate_limit_info"]["status"] == "rejected";
        let assistant = frame["type"] == "assistant" && frame["error"].is_string();
        if !result && !rejected && !assistant {
            return;
        }
        let status = frame["api_error_status"].as_u64();
        let rate = status == Some(429) || rejected || frame["error"] == "rate_limit";
        if !api {
            if (frame["error"] == "authentication_failed" || (result && frame["is_error"] == true))
                && self.balance_stopped()
                && crate::interruption::classify(&frame.to_string())
                    == crate::interruption::InterruptionCause::NotSignedIn
            {
                self.sign_in_known(id, &crate::provider_auth::AuthState::SignedOut);
                if self.balance_paused() || self.billing_account().id != id {
                    frame["richos_balance"] = json!(true);
                }
            }
            if rate && self.credits.configured() && !confirmed(frame) {
                if result {
                    frame["api_error_status"] = json!(null);
                    frame["is_error"] = json!(true);
                    frame["errors"] = json!(["Claude temporarily rate limited this request."]);
                }
                if rejected {
                    frame["rate_limit_info"]["status"] = json!("unknown");
                }
            }
            return;
        }
        if !rate && !assistant && frame["is_error"] != true && status.is_none() {
            if result && frame["subtype"] == "success" && frame["stop_reason"] == "end_turn" {
                self.clear_balance(Some(id));
            }
            return;
        }
        let text = if assistant {
            frame["message"]["content"].to_string()
        } else {
            format!("{} {}", frame["errors"], frame["result"])
        };
        let text = text.to_ascii_lowercase();
        let failure = if matches!(status, Some(401 | 403))
            || frame["error"] == "authentication_failed"
            || text.contains("invalid api key")
            || text.contains("invalid x-api-key")
            || text.contains("authentication_error")
        {
            Failure::InvalidKey
        } else if status == Some(402)
            || frame["error"] == "billing_error"
            || text.contains("credit balance")
            || text.contains("insufficient credits")
            || text.contains("billing_error")
        {
            Failure::Balance
        } else if rate {
            Failure::RateLimit
        } else {
            return;
        };
        self.credit_failed(id, failure);
        if failure == Failure::Balance {
            frame["richos_balance"] = json!(true);
        }
        if rejected {
            frame["rate_limit_info"]["status"] = json!("unknown");
        }
        if result {
            frame["api_error_status"] = json!(null);
            frame["is_error"] = json!(true);
            frame["errors"] = json!([match failure {
                Failure::RateLimit => "Claude API rate limited this request. Try again later.",
                Failure::Balance =>
                    "Claude API credits are unavailable. Check your Console balance.",
                _ => "Claude rejected the API key. Reconnect it in Settings.",
            }]);
        }
    }
}
pub(crate) fn confirmed(frame: &serde_json::Value) -> bool {
    let named = crate::native::worker_usage_limit_signal(frame).is_some_and(|l| {
        l.window != crate::claude_accounts::LimitWindow::Unknown || l.resets_at.is_some()
    });
    named
        || frame["errors"].as_array().is_some_and(|a| {
            a.iter().any(|v| {
                v.as_str()
                    .is_some_and(|s| s.trim_start().starts_with("You've hit your"))
            })
        })
        || (frame["error"] == "rate_limit"
            && frame["message"]["content"].as_array().is_some_and(|a| {
                a.iter().any(|p| {
                    p["text"]
                        .as_str()
                        .is_some_and(|s| s.trim_start().starts_with("You've hit your"))
                })
            }))
}

#[cfg(test)]
pub(crate) fn fixture(service: &Service, id: &str) -> String {
    let route = format!("api-{}", Uuid::new_v4());
    service.credits.connections.lock().unwrap().insert(
        id.into(),
        Connection {
            connected_at: crate::util::now_millis(),
            route: route.clone(),
            enabled: true,
            stopped: None,
            retry_at: None,
            balance_minutes: 0,
        },
    );
    route
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::quota::{gate, tests::Scratch, Window};
    use crate::util::now_millis;
    use serde_json::json;

    #[cfg(unix)]
    #[test]
    fn api_credits_review_keeps_cleanup_scope_without_credentials() {
        let mut command = Command::new("claude");
        command.env("ANTHROPIC_API_KEY", "stale");
        review_environment(&mut command, |name| match name {
            "RICHOS_PROCESS_SCOPE" => Some("review-scope".into()),
            "ANTHROPIC_API_KEY" => Some("inherited".into()),
            _ => None,
        });
        let mut env = command.get_envs();
        assert_eq!(env.next(), Some(("RICHOS_PROCESS_SCOPE".as_ref(), Some("review-scope".as_ref()))));
        assert_eq!(env.next(), None);
    }

    #[cfg(unix)]
    #[test]
    fn api_credits_review_accepts_the_engine_commands_only() {
        let app = std::env::current_exe().unwrap();
        let state = app.parent().unwrap();
        let lib = Path::new(env!("CARGO_MANIFEST_DIR")).join("../../../engine/scripts/lib");
        let out = Command::new("python3")
            .args(["-I", "-B", "-c", r#"import json, sys
sys.path.insert(0, sys.argv[1])
import pierce, second_review
print(json.dumps([pierce.claude_command("claude", "Inspect", ["/work"])[1:],
                  second_review.claude_argv("claude")[1:]]))"#])
            .arg(lib)
            .env("RICHOS_RESOURCE_READER", &app)
            .env("RICHOS_APP_STATE", state)
            .output().unwrap();
        assert!(out.status.success(), "{}", String::from_utf8_lossy(&out.stderr));
        let commands: Vec<Vec<String>> = serde_json::from_slice(&out.stdout).unwrap();
        for mut args in commands {
            assert!(review_args(&args, &app, state));
            args.extend(["--settings".into(), "other.json".into()]);
            assert!(!review_args(&args, &app, state));
        }
    }

    #[cfg(unix)]
    #[test]
    fn api_credits_review_restores_account_one_login_after_added_account_credits() {
        let root = Scratch::new();
        let s = Service::open(root.path()).unwrap();
        let work = s.accounts.add("Work").unwrap();
        let route = fixture(&s, &work.id);
        atomic_write(&root.path().join(FILE), &*s.credits.connections.lock().unwrap()).unwrap();
        s.publish().unwrap();
        let mut review = Command::new("claude");
        review.arg("--print").env("CLAUDE_CONFIG_DIR", work.folder.unwrap());
        assert!(!review_needs_key(&root.path().join("engine-state"), &route, &mut review).unwrap());
        let dir = review.get_envs().find(|(k, _)| *k == "CLAUDE_CONFIG_DIR").and_then(|(_, v)| v);
        let original = std::env::var_os("RICHOS_CLAUDE_ORIGINAL_CONFIG_DIR");
        assert_eq!(dir, original.as_deref(), "even an explicit ~/.claude selects a different login");
    }

    #[cfg(unix)]
    #[test]
    fn api_credits_review_of_a_running_dispatch_follows_the_returning_plan() {
        let root = Scratch::new();
        let s = Service::open(root.path()).unwrap();
        let state = root.path().join("engine-state");
        let route = fixture(&s, "1");
        let file = root.path().join(FILE);
        atomic_write(&file, &*s.credits.connections.lock().unwrap()).unwrap();
        let now = now_millis();
        let five = |used| vec![Window {
            id: "five_hour".into(), label: "Five".into(), used_percent: used,
            resets_at: Some(now + 3_600_000), duration_ms: 18_000_000,
        }];
        let mut review = Command::new("claude");
        review.arg("--print").env(gate::ACCOUNT_ENV, &route);
        assert_eq!(s.before_turn("1", Some((five(100.), now))), route);
        assert!(review_needs_key(&state, &route, &mut review).unwrap());

        assert_eq!(s.before_turn("1", Some((five(1.), now + 1))), "1");
        assert!(gate::decide(&state, Some(&route), now + 2).0.allows_work());
        assert!(!review_needs_key(&state, &route, &mut review).unwrap());
        let account = std::ffi::OsStr::new(gate::ACCOUNT_ENV);
        assert!(review.get_envs().any(|(k, v)| k == account && v == Some("1".as_ref())));

        let work = s.accounts.add("Work").unwrap();
        s.sign_in_known(&work.id, &crate::provider_auth::AuthState::Connected);
        s.accounts.use_first(&work.id).unwrap();
        assert_eq!(s.before_turn(&work.id, Some((five(1.), now + 3))), work.id);
        assert!(!review_needs_key(&state, &route, &mut review).unwrap());
        let env = review.get_envs().collect::<BTreeMap<_, _>>();
        assert_eq!(env[account], Some(work.id.as_ref()));
        assert_eq!(env[std::ffi::OsStr::new("CLAUDE_CONFIG_DIR")], work.folder.as_deref().map(Path::as_os_str));
        assert!(review_needs_key(&state, &route, Command::new("claude").arg("-p")).is_err());
        atomic_write(&file, &json!({})).unwrap();
        assert!(review_needs_key(&state, &route, &mut review).is_err());

        // Settings finished removing the key, then connected another one.
        // Stu still names the original route while his first worker finishes.
        s.credits.connections.lock().unwrap().clear();
        for replaced in [false, true] {
            if replaced { fixture(&s, "1"); }
            atomic_write(&file, &*s.credits.connections.lock().unwrap()).unwrap();
            s.publish().unwrap();
            let mut next = Command::new("claude");
            next.arg("--print").env(gate::ACCOUNT_ENV, &route);
            assert!(!review_needs_key(&state, &route, &mut next).unwrap());
            assert!(next.get_envs().any(|(k, v)| k == account && v == Some(work.id.as_ref())));
            assert!(review_needs_key(&state, &route, Command::new("claude").arg("-p")).is_err());
        }
    }

    #[cfg(unix)]
    #[test]
    fn api_credits_review_uses_a_returned_plan_after_credits_stop() {
        for disabled in [false, true] {
            let root = Scratch::new();
            let s = Service::open(root.path()).unwrap();
            let state = root.path().join("engine-state");
            let route = fixture(&s, "1");
            let now = now_millis();
            let five = |used| vec![Window {
                id: "five_hour".into(), label: "Five".into(), used_percent: used,
                resets_at: Some(now + 3_600_000), duration_ms: 18_000_000,
            }];
            assert_eq!(s.before_turn("1", Some((five(100.), now))), route);
            if disabled {
                s.set_api_credits("1", Some(false), None).unwrap();
            } else {
                s.credit_failed(&route, Failure::Balance);
            }
            let mut review = Command::new("claude");
            review.arg("--print");
            assert!(review_needs_key(&state, &route, &mut review).is_err());
            assert_eq!(s.before_turn("1", Some((five(1.), now + 1))), "1");
            assert!(!review_needs_key(&state, &route, &mut review).unwrap());
        }
    }

    #[test]
    fn api_credits_plan_first_gate_reset_and_probe_isolation() {
        let root = Scratch::new();
        let s = Service::open(root.path()).unwrap();
        let now = now_millis();
        let end = now + 3_600_000;
        let week = |used| {
            vec![Window {
                id: "seven_day".into(),
                label: "Weekly".into(),
                used_percent: used,
                resets_at: Some(end),
                duration_ms: 604_800_000,
            }]
        };
        let state = root.path().join("engine-state");
        let key = fixture(&s, "1");
        assert_eq!(s.billing_account().id, "1");
        let home = s.accounts.add("Home").unwrap();
        s.sign_in_known(&home.id, &crate::provider_auth::AuthState::Connected);
        s.before_turn(&home.id, Some((week(2.), now)));
        assert_eq!(s.before_turn("1", Some((week(100.), now))), home.id);
        assert_eq!(s.before_turn(&home.id, Some((week(100.), now + 1))), key);
        assert!(gate::decide(&state, Some(&key), now + 2).0.allows_work());
        assert_eq!(gate::admission(&state, now + 2), super::super::Admission::Ready);
        #[cfg(unix)]
        {
            let file = root.path().join(FILE);
            atomic_write(&file, &*s.credits.connections.lock().unwrap()).unwrap();
            let mut review = Command::new("claude");
            review.arg("--print");
            assert!(review_needs_key(&state, &key, &mut review).unwrap());
            assert!(review_needs_key(&state, "api-other", &mut review).is_err());
            atomic_write(&file, &json!({})).unwrap();
            assert!(review_needs_key(&state, &key, &mut review).is_err());
            assert_eq!(gate::decide(root.path(), Some(&key), now).0, super::super::Admission::Ready);
        }
        assert!(!gate::decide(&state, Some("1"), now + 2).0.allows_work());
        assert_eq!(s.before_turn(&key, Some((week(0.), now + 2))), key);
        assert_eq!(s.lease_account().id, home.id);
        assert_eq!(s.view_at(end).api_credits.selected, None);
        assert_eq!(s.before_turn("1", Some((week(1.), now + 3))), "1");
        assert_eq!(s.before_turn(&key, None), "1");
    }
    #[test]
    fn api_credits_early_hold_choice_and_cost() {
        let root = Scratch::new();
        let s = Service::open(root.path()).unwrap();
        let key = fixture(&s, "1");
        let now = now_millis();
        let five = |used| {
            vec![Window {
                id: "five_hour".into(),
                label: "Five".into(),
                used_percent: used,
                resets_at: Some(now + 3600000),
                duration_ms: 18000000,
            }]
        };
        s.credit_preferences(Some(true), None).unwrap();
        assert_eq!(s.before_turn("1", Some((five(95.), now))), "1");
        assert_eq!(
            s.credit_preferences(Some(false), None)
                .unwrap()
                .api_credits
                .selected
                .as_deref(),
            Some("1")
        );
        assert_eq!(s.before_turn("1", None), key);
        s.credit_preferences(Some(true), None).unwrap();
        assert_eq!(s.before_turn("1", Some((five(100.), now + 1))), key);
        assert_eq!(s.view().api_credits.history.cost_usd, 0.);
        let see = |id: &str, session: &str, total: f64| {
            s.observe_cost(
                id,
                session,
                false,
                &json!({"type":"result","total_cost_usd":total}),
            )
        };
        see("1", "rich", 50.);
        see(&key, "rich", 58.);
        see(&key, "rich", 60.);
        see(&key, "rich", 60.);
        see(&key, "stu", 4.);
        s.observe_cost(
            &key,
            "stu",
            false,
            &json!({"type":"result","parent_tool_use_id":"abc","total_cost_usd":4.}),
        );
        s.observe_cost(
            &key,
            "old",
            true,
            &json!({"type":"result","total_cost_usd":411.}),
        );
        assert_eq!(s.view().api_credits.history.cost_usd, 14.);
        assert_eq!(s.before_turn("1", Some((five(1.), now + 2))), "1");
        let back = s.view().api_credits.history.back_at;
        assert!(back.is_some());
        assert!(s
            .credit_preferences(None, back)
            .unwrap()
            .api_credits
            .history
            .back_at
            .is_none());
    }

    #[test]
    fn api_credits_single_plan_errors_and_key_replacement() {
        let root = Scratch::new();
        let s = Service::open(root.path()).unwrap();
        let mut throttled = json!({"type":"result","api_error_status":429});
        let key = fixture(&s, "1");
        s.observe_billing_frame("1", &mut throttled);
        assert!(crate::native::usage_limit_signal(&throttled).is_none());
        assert_eq!(s.billing_account().id, "1");
        assert_eq!(
            s.limit_reached("1", Some(now_millis() + 3_600_000)),
            crate::claude_accounts::AfterLimit::Continue
        );
        assert_eq!(s.billing_account().id, key);
        for (status, reason) in [
            (401, Failure::InvalidKey),
            (400, Failure::Balance),
            (429, Failure::RateLimit),
        ] {
            let next = fixture(&s, "1");
            s.credit_failed(&key, Failure::InvalidKey);
            assert_eq!(s.billing_account().id, next);
            let mut frame = json!({"type":"result","is_error":true,"api_error_status":status});
            if status == 400 {
                frame["result"] = json!("Credit balance is too low");
            }
            s.observe_billing_frame(&next, &mut frame);
            assert_eq!(s.view().api_credits.connections["1"].stopped, Some(reason));
            assert_eq!(
                crate::native::usage_limit_signal(&frame).map(|l| l.window),
                (reason == Failure::Balance)
                    .then_some(crate::claude_accounts::LimitWindow::Balance)
            );
            assert_eq!(s.billing_account().id, "1");
            assert!(s.accounts.limited_until(&next).is_none());
        }
    }

    #[test]
    fn api_credits_balance_notice_and_missing_login() {
        let root = Scratch::new();
        let s = Service::open(root.path()).unwrap();
        let key = fixture(&s, "1");
        let reset = now_millis() + 7_200_000;
        s.limit_reached("1", Some(reset));
        let mut frame = json!({"type":"assistant","error":"billing_error"});
        s.observe_billing_frame(&key, &mut frame);
        let pause = s.view().api_credits.balance_pause.unwrap();
        assert_eq!(pause.plan_at, Some(reset));
        assert!(!pause.sign_in);
        let success = json!({"type":"result","subtype":"success","stop_reason":"end_turn"});
        assert!(crate::native::turn_usage_limit(
            crate::native::usage_limit_signal(&frame),
            &success
        )
        .is_none());
        s.accounts.reset_used("1").unwrap();
        assert!(!s.balance_paused());
        let mut missing = json!({"type":"assistant","error":"authentication_failed",
            "message":{"content":[{"text":"Not logged in · Please run /login"}]}});
        s.observe_billing_frame("1", &mut missing);
        assert!(s.view().api_credits.balance_pause.unwrap().sign_in);
        assert_eq!(
            crate::native::usage_limit_signal(&missing).unwrap().window,
            crate::claude_accounts::LimitWindow::Balance
        );
        let due = s.view().api_credits.connections["1"].retry_at.unwrap();
        s.check_balance_at(due, || true, |_| true);
        assert_eq!(s.billing_account().id, key);
        s.sign_in_known("1", &crate::provider_auth::AuthState::Connected);
        assert!(!s.balance_paused());
        assert_eq!(s.billing_account().id, "1");
    }

    fn plan_window(used: f64) -> Vec<Window> {
        vec![Window { id: "five_hour".into(), label: "5h".into(), used_percent: used,
            resets_at: Some(now_millis() + 3_600_000), duration_ms: 18_000_000 }]
    }

    #[test]
    fn api_credits_parity_rich_and_team() {
        // Each pair is (Rich, Stu, Stan and Pierce / new and running workers).
        // Keep the other window well below its line.
        for (five, week, expected) in [
            // 5h   week   no credits        working credits         empty credits
            // Default five-hour pause at 93%.
            ( 90.,  10., [("plan", "plan"), ("plan", "plan"),       ("plan", "plan")]),
            ( 94.,  10., [("plan", "wait"), ("credits", "credits"), ("plan", "wait")]),
            ( 99.,  10., [("plan", "wait"), ("credits", "credits"), ("plan", "wait")]),
            (100.,  10., [("wait", "wait"), ("credits", "credits"), ("wait", "wait")]),
            // Weekly handoff at 99%.
            ( 10.,  94., [("plan", "plan"), ("plan", "plan"),       ("plan", "plan")]),
            ( 10.,  98., [("plan", "plan"), ("plan", "plan"),       ("plan", "plan")]),
            ( 10.,  99., [("plan", "wait"), ("credits", "credits"), ("plan", "wait")]),
            ( 10., 100., [("wait", "wait"), ("credits", "credits"), ("wait", "wait")]),
        ] {
            for (credits, (lead, worker)) in ["none", "working", "empty"].into_iter().zip(expected) {
                let root = Scratch::new();
                let s = std::sync::Arc::new(Service::open(root.path()).unwrap());
                let key = (credits != "none").then(|| fixture(&s, "1"));
                let now = now_millis();
                let mut windows = plan_window(five);
                windows.push(Window {
                    id: "seven_day".into(), label: "Weekly".into(), used_percent: week,
                    resets_at: Some(now + 86_400_000), duration_ms: 604_800_000,
                });
                let full = windows.iter().find(|w| w.used_percent == 100.).and_then(|w| w.resets_at);
                s.before_turn("1", Some((windows, now)));
                if credits == "empty" {
                    s.credit_failed(key.as_ref().unwrap(), Failure::Balance);
                }
                eprintln!("5h {five}% week {week}% {credits}: leads {lead}, workers {worker}");
                let state = root.path().join("engine-state");
                let account = s.billing_account().id;
                let view = s.view();
                let notice = view.api_credits.balance_pause;
                let held = worker == "wait";
                assert_eq!(notice.is_some(), credits == "empty" && full.is_some());
                if let Some(pause) = notice { assert_eq!(pause.plan_at, full); }
                assert_eq!(view.admission.allows_work(), !held);
                assert_eq!(gate::admission(&state, now + 1).allows_work(), !held);
                gate::check_worker_calls(&state, "1", held);
                if let Some(route) = key.as_deref() {
                    // A busy lease can still be on credits when the next
                    // dispatch and Pierce inspection need to use the plan.
                    gate::check_worker_calls(&state, route, held);
                    #[cfg(unix)]
                    {
                        atomic_write(&root.path().join(FILE), &view.api_credits.connections).unwrap();
                        let mut review = Command::new("claude");
                        let result = review_needs_key(&state, route, review.arg("--print"));
                        match lead {
                            "wait" => assert!(result.is_err()),
                            "credits" => assert!(result.unwrap()),
                            _ => {
                                assert!(!result.unwrap());
                                assert!(review.get_envs().any(|(k, v)| k == gate::ACCOUNT_ENV && v == Some("1".as_ref())));
                            }
                        }
                    }
                }
                // With no connection a full plan gets the ordinary provider refusal.
                let rich = if s.balance_paused() || (credits == "none" && full.is_some()
                    && s.limit_reached("1", full) == crate::claude_accounts::AfterLimit::NoRoom)
                { "wait" } else if is_api(&account) { "credits" } else { "plan" };
                assert_eq!(rich, lead);
                crate::work_host::tests::check_credit_handoff(s, lead, credits == "empty");
            }
        }
    }

    #[test]
    fn api_credits_parity_early_stop_is_not_a_fresh_plan() {
        let root = Scratch::new();
        let s = Service::open(root.path()).unwrap();
        let key = fixture(&s, "1");
        s.before_turn("1", Some((plan_window(94.), now_millis())));
        s.credit_failed(&key, Failure::Balance);
        let status = s.view().api_credits;
        assert!(status.plans_out && status.history.back_at.is_none());
        assert_eq!(status.history.changes[0].event, "balance");
        let due = status.connections["1"].retry_at.unwrap();
        s.check_balance_at(due, || true, |_| true);
        assert_eq!(s.billing_account().id, key);
    }

    #[test]
    fn api_credits_parity_toggle_checks_now() {
        let root = Scratch::new();
        let s = Service::open(root.path()).unwrap();
        let key = fixture(&s, "1");
        s.limit_reached("1", Some(now_millis() + 3_600_000));
        s.credit_failed(&key, Failure::Balance);
        s.set_api_credits("1", Some(false), None).unwrap();
        s.set_api_credits("1", Some(true), None).unwrap();
        assert!(s.balance_paused());
        s.check_balance_at(now_millis(), || true, |_| true);
        assert_eq!(s.billing_account().id, key);
    }

    #[test]
    fn api_credits_parity_relaunch_waits_for_reading() {
        let root = Scratch::new();
        let s = Service::open(root.path()).unwrap();
        let key = fixture(&s, "1");
        s.before_turn("1", Some((plan_window(100.), now_millis())));
        s.credit_failed(&key, Failure::Balance);
        drop(s);
        let s = Service::open(root.path()).unwrap();
        let now = now_millis();
        s.publish().unwrap();
        s.check_balance_at(now, || true, |_| panic!("no reading"));
        let saved = || Store::open(root.path()).connections.into_inner().unwrap()["1"].stopped;
        assert_eq!(saved(), Some(Failure::Balance));
        assert!(s.view().api_credits.history.back_at.is_none());
        s.before_turn("1", Some((plan_window(100.), now)));
        assert!(s.balance_paused());
        s.before_turn("1", Some((plan_window(90.), now + 1)));
        s.check_balance_at(now + 1, || true, |_| panic!("plan returned"));
        assert_eq!(saved(), None);
    }

    #[test]
    fn api_credits_balance_uses_room_after_early_handoff() {
        for (id, used) in [("five_hour", 94.), ("seven_day", 99.)] {
            let root = Scratch::new();
            let s = Service::open(root.path()).unwrap();
            let key = fixture(&s, "1");
            s.set_policy(crate::quota::Policy { enabled: true, pause_percent: 93 }).unwrap();
            let now = now_millis();
            let windows = |used| vec![Window {
                id: id.into(), label: id.into(), used_percent: used,
                resets_at: Some(now + 3_600_000), duration_ms: 18_000_000,
            }];
            assert_eq!(s.before_turn("1", Some((windows(used), now))), key);
            s.credit_failed(&key, Failure::Balance);
            s.check_balance_at(now, || true, |_| panic!("the plan has room"));
            assert!(!s.balance_paused());
            assert_eq!(s.billing_account().id, "1");
            assert!(!gate::admission(&root.path().join("engine-state"), now).allows_work());
            s.before_turn("1", Some((windows(100.), now + 1)));
            assert!(s.balance_paused());
            let home = s.accounts.add("Home").unwrap();
            assert_eq!(s.observe_for_test(&home.id, windows(used), now + 2), home.id);
            assert!(!s.balance_paused());
        }
    }

    #[test]
    fn api_credits_balance_deadline_does_not_release_input() {
        let root = Scratch::new();
        let s = Service::open(root.path()).unwrap();
        let key = fixture(&s, "1");
        s.limit_reached("1", Some(now_millis() + 3_600_000));
        s.credit_failed(&key, Failure::Balance);
        s.credits.connections.lock().unwrap().get_mut("1").unwrap().retry_at = Some(1);
        assert!(s.balance_paused(), "a deadline alone released the conversation");
    }

    #[test]
    fn api_credits_balance_one_history_row_per_stop() {
        let root = Scratch::new();
        let s = Service::open(root.path()).unwrap();
        let key = fixture(&s, "1");
        s.limit_reached("1", Some(now_millis() + 3_600_000));
        for _ in 0..6 {
            s.credit_failed(&key, Failure::Balance);
            s.credits.connections.lock().unwrap().get_mut("1").unwrap().retry_at = Some(1);
        }
        assert_eq!(s.view().api_credits.history.changes.iter().filter(|e| e.event == "balance").count(), 1);
    }

    #[test]
    fn api_credits_balance_probes_back_off_and_only_success_releases_work() {
        let root = Scratch::new();
        let s = Service::open(root.path()).unwrap();
        let key = fixture(&s, "1");
        s.limit_reached("1", Some(now_millis() + 24 * 3_600_000));
        s.credit_failed(&key, Failure::Balance);
        assert!(!s.wait_for_balance(&|| true));
        let saved = || Store::open(root.path()).connections.into_inner().unwrap()["1"].clone();
        let mut due = saved().retry_at.unwrap();
        s.check_balance_at(due, || false, |_| panic!("no pending work"));
        assert_eq!(saved().retry_at, Some(due));
        for minutes in [2, 4, 8, 10, 10] {
            s.check_balance_at(due - 1, || true, |_| panic!("early probe"));
            s.check_balance_at(due, || true, |route| {
                assert_eq!(route, key);
                assert!(s.balance_paused());
                false
            });
            assert!(s.balance_paused());
            due += minutes * 60_000;
            assert_eq!(saved().retry_at, Some(due));
        }
        s.check_balance_at(due, || true, |_| true);
        assert!(!s.balance_paused());
        assert_eq!(s.billing_account().id, key);
        assert_eq!(saved().stopped, None);
        assert_eq!(saved().retry_at, None);
        s.credit_failed(&key, Failure::Balance);
        assert_eq!(saved().balance_minutes, 1);
        assert_eq!(s.view().api_credits.history.changes.iter().filter(|e| e.event == "balance").count(), 2);
    }

    #[test]
    fn api_credits_balance_clears_on_success_or_returned_plan() {
        let root = Scratch::new();
        let s = Service::open(root.path()).unwrap();
        let key = fixture(&s, "1");
        s.limit_reached("1", Some(now_millis() + 3_600_000));
        for plan in [false, true] {
            s.credit_failed(&key, Failure::Balance);
            if plan {
                s.accounts.reset_used("1").unwrap();
                s.before_turn("1", Some((plan_window(1.), now_millis())));
                s.check_balance_at(now_millis(), || true, |_| panic!("plan returned"));
            } else {
                s.observe_billing_frame(&key, &mut json!({"type":"result","subtype":"success","stop_reason":"end_turn"}));
            }
            assert_eq!(s.view().api_credits.connections["1"].stopped, None);
            assert_eq!(Store::open(root.path()).connections.into_inner().unwrap()["1"].stopped, None);
        }
    }

    #[cfg(unix)]
    fn check_provider(mut command: Command, key: &str) {
        assert!(!format!("{command:?}").contains(key));
        let output = command
            .args([
                "-c",
                r#"
            test -z "$ANTHROPIC_API_KEY$ANTHROPIC_BASE_URL$ANTHROPIC_AUTH_TOKEN" &&
            test -z "$CLAUDE_CODE_SUBPROCESS_ENV_SCRUB$CLAUDE_CODE_REMOTE" &&
            test "$CLAUDE_CODE_PROVIDER_MANAGED_BY_HOST" = 1 &&
            cat "/dev/fd/$CLAUDE_CODE_API_KEY_FILE_DESCRIPTOR"
        "#,
            ])
            .output()
            .unwrap();
        assert!(output.status.success());
        assert!(output.stdout == key.as_bytes());
    }

    #[test]
    #[cfg(unix)]
    fn api_credits_deliver_the_key_without_changing_permission_mode() {
        let key = format!("sk-ant-{}", "x".repeat(505));
        assert!(valid(&key));
        let mut command = Command::new("/bin/sh");
        command
            .env_clear()
            .env("ANTHROPIC_API_KEY", "other")
            .env("CLAUDE_CODE_REMOTE", "1")
            .env("CLAUDE_CODE_API_KEY_FILE_DESCRIPTOR", "999");
        configure_api(&mut command, &key).unwrap();
        check_provider(command, &key);
    }

    #[test]
    #[cfg(target_os = "macos")]
    #[ignore = "Disposable signed VM only: writes a synthetic key to the guest Keychain"]
    fn api_credits_guest_keychain() {
        assert_eq!(std::env::var("RICHOS_CREDITS_GUEST").as_deref(), Ok("1"));
        let root = Scratch::new();
        let s = Service::open(root.path()).unwrap();
        let key = format!("sk-ant-{}", Uuid::new_v4());
        s.set_api_credits("1", Some(true), Some(&key)).unwrap();
        let s = Service::open(root.path()).unwrap();
        assert_eq!(s.billing_account().id, "1");
        s.limit_reached("1", Some(now_millis() + 3600000));
        let route = s.billing_account().id;
        assert!(is_api(&route));
        for path in [
            FILE,
            "engine-state/claude-quota.json",
            "claude-accounts.json",
        ] {
            assert!(!std::fs::read_to_string(root.path().join(path))
                .unwrap()
                .contains(&key));
        }
        let mut child = Command::new("/bin/sh");
        child
            .env_clear()
            .env("ANTHROPIC_BASE_URL", "https://invalid.invalid")
            .env("ANTHROPIC_AUTH_TOKEN", "conflict");
        let read = s.configure_billing(&route, &mut child).unwrap();
        assert!(read.as_ref() == Some(&key));
        assert_eq!(redact(key.clone(), read.as_deref()), "[redacted]");
        check_provider(child, &key);
        s.set_api_credits("1", Some(false), None).unwrap();
        assert_eq!(s.billing_account().id, "1");
        s.set_api_credits("1", Some(true), None).unwrap();
        assert_eq!(s.billing_account().id, route);
        s.set_api_credits("1", None, None).unwrap();
        assert!(vault::get(root.path(), &route).is_err());
        assert_eq!(s.billing_account().id, "1");
    }
}
