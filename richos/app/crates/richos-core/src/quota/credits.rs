//! A credit route is a lease identity, never a subscription. It shares its
//! owner's transcript directory, but has no subscription windows or probes.
use super::{atomic_write, Reading, Service, View};
use crate::claude_accounts::{Account, AtThreshold};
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
    pub enabled: bool,
    pub stopped: Option<Failure>,
    pub retry_at: Option<u64>,
}
impl Connection {
    fn available(&self, now: u64) -> bool {
        self.enabled && (self.stopped.is_none() || self.retry_at.is_some_and(|at| now >= at))
    }
}
#[derive(Clone, Debug, Default, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct Status {
    pub connections: BTreeMap<String, Connection>,
    pub selected: Option<String>,
}

#[derive(Default)]
pub(super) struct Store {
    pub(super) connections: Mutex<BTreeMap<String, Connection>>,
    changes: Mutex<()>,
}
const FILE: &str = "claude-api-credits.json";
impl Store {
    pub(super) fn open(dir: &Path) -> Self {
        Self {
            connections: Mutex::new(super::gate::read_json(&dir.join(FILE)).unwrap_or_default()),
            ..Self::default()
        }
    }
    pub(crate) fn configured(&self) -> bool {
        self.connections.lock().unwrap().values().any(|c| c.enabled)
    }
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
                    route: route.clone(),
                    enabled,
                    stopped: None,
                    retry_at: None,
                }
            } else {
                let mut c = next
                    .remove(id)
                    .ok_or_else(|| io::Error::other("Connect a Console key first."))?;
                c.enabled = enabled;
                if enabled {
                    c.stopped = None;
                    c.retry_at = None;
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
        };
        if status.connections.is_empty() {
            return status;
        }
        let plans = self.accounts.list();
        let policy = self.policy.lock().unwrap().clone();
        let threshold = self.accounts.at_threshold();
        // No prediction from missing data. Require a dated window or an
        // explicit refusal on EVERY plan, including the single-account case.
        let unavailable = |a: &Account| {
            if self.accounts.limited_until(&a.id).is_some_and(|t| t > now) {
                return true;
            }
            let Some(r) = readings.get(&a.id) else {
                return false;
            };
            r.windows.iter().any(|w| {
                w.resets_at.is_some_and(|t| t > now)
                    && (w.id == "seven_day"
                        && (w.used_percent >= 100.
                            || ((policy.enabled || plans.len() > 1) && r.reaches_weekly(w)))
                        || w.id == "five_hour"
                            && (w.used_percent >= 100.
                                || (threshold == AtThreshold::Switch
                                    && policy.enabled
                                    && r.reaches(w, policy.pause_percent.into()))))
            })
        };
        if plans.iter().all(unavailable) {
            let current = self.accounts.in_use();
            status.selected = std::iter::once(&current)
                .chain(plans.iter())
                .find(|a| {
                    status
                        .connections
                        .get(&a.id)
                        .is_some_and(|c| c.available(now))
                })
                .map(|a| a.id.clone());
        }
        status
    }

    pub(crate) fn credits_enabled(&self) -> bool {
        self.credits.configured()
    }

    pub fn billing_account(&self) -> Account {
        if self.credits.configured() {
            let status = self.credit_status(&self.readings(), crate::util::now_millis());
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
            Failure::Balance => Some(now + 3_600_000),
            _ => None,
        };
        eprintln!("[richos] Claude API fallback stopped: {why:?}");
        if atomic_write(&self.cwd.join(FILE), &*entries).is_err() {
            eprintln!("[richos] Claude API fallback stop could not be saved");
        }
        drop(entries);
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
        for name in std::env::vars_os()
            .map(|(k, _)| k)
            .chain(command.get_envs().map(|(k, _)| k.to_owned()))
            .collect::<Vec<_>>()
        {
            let n = name.to_string_lossy();
            if n.starts_with("ANTHROPIC_")
                || n.starts_with("CLAUDE_CODE_USE_")
                || n.starts_with("CLAUDE_CODE_OAUTH_")
                || matches!(
                    n.as_ref(),
                    "CLAUDE_CODE_API_KEY_FILE_DESCRIPTOR" | "CLAUDE_CODE_API_KEY_HELPER_TTL_MS"
                )
            {
                command.env_remove(name);
            }
        }
        command
            .env("ANTHROPIC_API_KEY", &key)
            .env("CLAUDE_CODE_SUBPROCESS_ENV_SCRUB", "1")
            .env("CLAUDE_CODE_PROVIDER_MANAGED_BY_HOST", "1");
        eprintln!("[richos] Claude API fallback selected for provider launch");
        Ok(Some(key))
    }
}
fn valid(key: &str) -> bool {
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
    pub(crate) fn observe_billing_frame(&self, id: &str, frame: &mut serde_json::Value) {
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
            route: route.clone(),
            enabled: true,
            stopped: None,
            retry_at: None,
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
        assert!(!gate::decide(&state, Some("1"), now + 2).0.allows_work());
        assert_eq!(s.before_turn(&key, Some((week(0.), now + 2))), key);
        assert_eq!(s.lease_account().id, home.id);
        assert_eq!(s.view_at(end).api_credits.selected, None);
        assert_eq!(s.before_turn("1", Some((week(1.), now + 3))), "1");
        assert_eq!(s.before_turn(&key, None), "1");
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
            assert!(crate::native::usage_limit_signal(&frame).is_none());
            assert_eq!(s.billing_account().id, "1");
            assert!(s.accounts.limited_until(&next).is_none());
        }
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
            .env("ANTHROPIC_BASE_URL", "https://invalid.invalid")
            .env("ANTHROPIC_AUTH_TOKEN", "conflict");
        let read = s.configure_billing(&route, &mut child).unwrap();
        assert!(read.as_ref() == Some(&key));
        assert_eq!(redact(key.clone(), read.as_deref()), "[redacted]");
        assert!(!format!("{:?}", child.get_args()).contains(&key));
        assert!(child.args(["-c",r#"test -n "$ANTHROPIC_API_KEY" && test -z "$ANTHROPIC_BASE_URL$ANTHROPIC_AUTH_TOKEN" && test "$CLAUDE_CODE_SUBPROCESS_ENV_SCRUB" = 1"#]).status().unwrap().success());
        s.set_api_credits("1", Some(false), None).unwrap();
        assert_eq!(s.billing_account().id, "1");
        s.set_api_credits("1", Some(true), None).unwrap();
        assert_eq!(s.billing_account().id, route);
        s.set_api_credits("1", None, None).unwrap();
        assert!(vault::get(root.path(), &route).is_err());
        assert_eq!(s.billing_account().id, "1");
    }
}
