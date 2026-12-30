//! Claude subscription windows and an opt-in background-turn admission policy.
//! Only normalized quota data leaves the reader. No account identity or billing data is retained.
use serde::{Deserialize, Serialize};
use serde_json::Value;
use std::{
    collections::BTreeMap,
    fs, io,
    path::{Path, PathBuf},
    sync::Mutex,
};

pub mod fable;
pub mod gate;
pub mod credits;
pub mod holds;
pub mod probe;
pub mod resets;
pub mod terminal;
pub mod tokens;
pub mod reset_transport;
pub mod reset_tools;
mod shared_usage;
pub mod stagger;

pub const REFRESH_INTERVAL_MS: u64 = 5 * 60_000;

/// **When usage speeds up a lot, or a big rise is expected, the quota is checked every MINUTE
/// instead of 5** (ruling §108: "every 2 minutes"; plan §15 answer 10: "use every minute
/// instead if that causes no problems", after measuring what one reading costs).
///
/// **The measurement, 2026-10-04, this Mac, Claude Code 2.1.288**, with
/// `cargo run -p richos-core --example claude_quota -- --measure <claude> N GAP`: a cold read
/// (spawn, initialize, `get_usage`) took 2.49-2.92 s; a warm read on the kept connection
/// 2.02-2.22 s; the child's CPU time grew 2.03-2.04 s per read with reads 6 s apart and
/// 2.29 s per read with reads 30 s apart — so the cost is the READ, not an idle child: about
/// 2.2 s of one core per read. The resident child is 390-430 MB. At one read a minute that is
/// about 3.7% of one core per account being read fast (2.2 / 60); at 2 minutes it would be 1.8%. Every
/// minute lets the act point sit closer to the normal one at the same speed (4 points a minute
/// projects 4 points ahead instead of 8), so it is the choice. The cost no measurement here can
/// show is Anthropic's side. The shared reader uses this interval only during measured fast
/// usage above 80%. A failed read uses the regular interval or the provider's retry time.
pub const FAST_REFRESH_INTERVAL_MS: u64 = 60_000;

/// **An EXPECTED rise** (plan §15 answer 10): this many leases started, or agents dispatched,
/// within `EXPECTED_RISE_WINDOW_MS` marks an expected rise for `EXPECTED_RISE_MS`.
/// The provider interval depends on measured usage.
pub const EXPECTED_RISE_STARTS: usize = 3;
pub const EXPECTED_RISE_WINDOW_MS: u64 = 60_000;
pub const EXPECTED_RISE_MS: u64 = 10 * 60_000;

/// **"Speeds up a lot", as a number:** a window gaining 5 percentage points or more per
/// five-minute check, i.e. 1 point a minute. That is 3x the even pace of a five-hour window
/// (100 points / 300 minutes = 0.33 a minute) and it is the speed at which one ordinary check
/// interval eats most of the 7 points between the 93% rule and the wall. The episode §108
/// names went 93 -> 100 inside one check: at least 7 points in 5 minutes = 1.4 a minute.
pub const FAST_POINTS_PER_CHECK: f64 = 5.0;

/// The shortest gap two readings of one window must have before a speed is taken from them.
/// Turn-by-turn streamed readings can be seconds apart, and a speed from a 2-second gap is noise.
const SPEED_MIN_GAP_MS: u64 = 30_000;

/// One account's freshest reading: its windows and each window's measured speed.
#[derive(Clone, Debug, Default, PartialEq)]
pub struct Reading {
    pub windows: Vec<Window>,
    /// Window id -> percentage points per millisecond, from the last two readings of that
    /// same window (same reset time). Absent until two readings far enough apart exist.
    pub speeds: BTreeMap<String, f64>,
    /// A big rise is expected (many leases or agents started at once): check fast already.
    pub expected: bool,
    /// Window id -> the rise each speed above was measured over (round 16's "from 40% to 71%
    /// in 12 minutes", said with the app's own two readings).
    pub rises: BTreeMap<String, Rise>,
    /// **The test cut-off** for this account (`RICHOS_TEST_WEEKLY_CUTOFF`, weekly-switch plan
    /// §4): it replaces 99 as the weekly point at normal speed. `None` everywhere but the one
    /// account the variable names.
    pub weekly_cutoff: Option<f64>,
    /// Time from each window's latest observation to the next eligible provider request.
    pub provider_wait_ms: BTreeMap<String, u64>,
    pub(crate) weekly_pause_points: BTreeMap<String, f64>,
    pub(crate) fable_estimated_used: Option<f64>,
    pub(crate) fable_observation: Option<fable::Observation>,
    /// The terminal allows a shared answer to cover one in-flight provider read.
    pub(crate) fable_fresh_for_ms: Option<u64>,
}

/// **H, the work the weekly point leaves room for after it: 5 minutes at the measured speed.**
/// Since the CEO's §153 (2026-10-31) nobody is told to stop or hand off at a weekly switch:
/// what runs on the account being left carries on and Stu moves once nothing of his runs
/// (`quota::gate` `decide_call`), so the room is for that work's next Claude calls. The name is
/// kept from the weekly handoff it was first measured for, so the gate's mirror in the engine
/// (`quota_watch.py`, rule for rule) keeps the same constant.
pub const HANDOFF_DEFAULT_MS: u64 = 5 * 60_000;

/// `RICHOS_TEST_WEEKLY_CUTOFF=<account id>:<percent>` (weekly-switch plan §4): the weekly
/// point of that one account is `<percent>` instead of 99. No UI; read once at launch. Only
/// one account, because a cut-off on every account would leave nowhere to switch to.
///
/// It acts only inside the app's own quota service (its published `leaving` and its switch).
/// It never reaches the separate-process gate's own recomputation: `configure` removes every
/// inherited `RICHOS_*` from the provider and so from its hooks (`engine_profile.rs`), and the
/// gate reads the published `leaving` instead (Frank's review of the plan, minor 4).
pub const TEST_WEEKLY_CUTOFF_ENV: &str = "RICHOS_TEST_WEEKLY_CUTOFF";

/// `<account id>:<percent>`, the percent from 0 to 100. Anything else is no cut-off.
pub fn parse_weekly_cutoff(text: &str) -> Option<(String, f64)> {
    let (id, percent) = text.trim().rsplit_once(':')?;
    let (id, percent) = (id.trim(), percent.trim().parse::<f64>().ok()?);
    (!id.is_empty() && percent.is_finite() && (0. ..=100.).contains(&percent)).then(|| (id.to_string(), percent))
}

/// The test cut-off this process was launched with, read once.
pub fn test_weekly_cutoff() -> Option<(String, f64)> {
    static CUTOFF: std::sync::OnceLock<Option<(String, f64)>> = std::sync::OnceLock::new();
    CUTOFF.get_or_init(|| std::env::var(TEST_WEEKLY_CUTOFF_ENV).ok().and_then(|t| parse_weekly_cutoff(&t))).clone()
}
/// The two readings a window's speed was measured from: used percent then and now, and the
/// time between them.
#[derive(Clone, Copy, Debug, PartialEq, Serialize, Deserialize)]
pub struct Rise { pub from: f64, pub to: f64, pub ms: u64 }

fn projected_pause_point(speed: f64, wait_ms: u64, resolution: f64) -> f64 {
    (100. - speed * wait_ms as f64 - resolution).clamp(0., 100.)
}

impl Reading {
    /// Is usage measured fast enough to check every minute (§108)?
    pub fn fast(&self) -> bool {
        self.speeds.values().any(|s| s * REFRESH_INTERVAL_MS as f64 >= FAST_POINTS_PER_CHECK)
    }
    /// The local monitoring interval used to describe a fast or expected rise.
    pub fn interval(&self) -> u64 {
        if self.fast() || self.expected { FAST_REFRESH_INTERVAL_MS } else { REFRESH_INTERVAL_MS }
    }
    fn projection_interval(&self, window: &Window) -> u64 {
        self.provider_wait_ms.get(&window.id).copied().unwrap_or_else(|| self.interval())
    }
    /// What this window will read at the next check, at its measured speed.
    pub fn projected(&self, window: &Window) -> f64 {
        window.used_percent + self.speeds.get(&window.id).copied().unwrap_or(0.) * self.projection_interval(window) as f64
    }
    /// Protect the caller's chosen line if the current pace would fill the window first.
    /// The five-hour setting remains numeric. The separate Fable switch supplies its own line.
    pub fn act_point(&self, window: &Window, threshold: f64) -> f64 {
        let speed = self.speeds.get(&window.id).copied().unwrap_or(0.);
        threshold.min(projected_pause_point(speed, self.projection_interval(window), 0.)).clamp(0., 100.)
    }
    /// **Act now?** At the check point (§108: never at 100%).
    pub fn reaches(&self, window: &Window, threshold: f64) -> bool {
        window.used_percent >= self.act_point(window, threshold)
    }
    /// Use the measured weekly point when the next provider reading is predictable.
    /// Keep the previous conservative rule for old, missing or refused data and test cut-offs.
    pub fn weekly_point(&self, window: &Window) -> f64 {
        if self.weekly_cutoff.is_none() {
            if let Some(point) = self.weekly_pause_points.get(&window.id) { return *point; }
        }
        let base = self.weekly_cutoff.unwrap_or(resets::WEEKLY_THRESHOLD);
        let speed = self.speeds.get(&window.id).copied().unwrap_or(0.);
        let points = speed * self.projection_interval(window).saturating_add(HANDOFF_DEFAULT_MS) as f64;
        let earlier = (points.ceil() - 1.).max(0.);
        (base - earlier).clamp(0., 100.)
    }
    /// Has this weekly window reached its handoff point?
    pub fn reaches_weekly(&self, window: &Window) -> bool {
        window.used_percent >= self.weekly_point(window)
    }
    /// **Is this account being left for its week?** (`View::leaving`.) One of its weekly windows
    /// ([`is_weekly`]: its own week or one model's) has reached its point, and that window has
    /// not reset since: a reset that has passed is a fresh week, exactly as
    /// `claude_accounts::gone` reads it.
    pub fn leaving(&self, now: u64) -> bool {
        self.windows.iter().any(|w| is_weekly(&w.id) && self.reaches_weekly(w)
            && w.resets_at.is_none_or(|t| t > now))
    }
}
pub(crate) fn apply_fable_capacity(readings: &mut BTreeMap<String, Reading>, enabled: bool) {
    if enabled {
        for reading in readings.values_mut() {
            if fable::has_general_window(&reading.windows) {
                reading.windows.retain(|w| !fable::is_window(&w.id));
            }
        }
    }
}

/// **A weekly window**: the account's own week (`seven_day`) or one model's week
/// (`model:<name>`, and the older `seven_day_opus` and `seven_day_sonnet`). A model's week at its
/// point leaves the account as its own week does (richos-hq
/// `docs/plans/2026-10-04-multi-subscription-fill-first.md`, "When an account counts as gone":
/// the agents run on fixed models, so a model's week used up is the account's). Before, only
/// `seven_day` decided `leaving`, the switch and the weekly hold, and a model's week ran to its
/// usage-limit refusal (follow-ups of 2026-10-29, `model:Fable`).
pub fn is_weekly(id: &str) -> bool {
    id.starts_with("seven_day") || id.starts_with("model:")
}
/// **The 93% rule's window before a five-hour reset** (his §87/§108). Inside it a held team is
/// released staggered, judged on the speed measured before the hold, and only while the account
/// stays under 100% at the reset (`stagger`, Rich's decision of 2026-10-29); before it, the
/// hold holds.
pub const RESET_EXEMPTION_MS: u64 = 20 * 60_000;


/// **One window read two ways is one window**: reset times that agree within a minute. The
/// probe reports an ISO time and the stream whole seconds, so exact equality would make one
/// window two (`Snapshot::measure`), and would start the staggered release's count over in
/// the middle of a window (`stagger::admit`, review of 2026-10-29, finding 2). Two five-hour
/// windows are five hours apart.
fn same_reset(a: u64, b: u64) -> bool {
    a.abs_diff(b) < 60_000
}

/// A span as Rich says it: "41 min", "1 h 41 min", "2 d 3 h" (round 16's way of writing one).
pub fn words(ms: u64) -> String {
    let minutes = ms.div_ceil(60_000).max(1);
    let (hours, rest) = (minutes / 60, minutes % 60);
    match (hours, rest) {
        (0, m) => format!("{m} min"),
        (h, 0) if h < 24 => format!("{h} h"),
        (h, m) if h < 24 => format!("{h} h {m} min"),
        (h, _) if h % 24 == 0 => format!("{} d", h / 24),
        (h, _) => format!("{} d {} h", h / 24, h % 24),
    }
}
/// A moment as Rich says it, at the webview's offset: "2:17 AM" today, "Wed 12:20 AM" on any
/// other day (round 16's `fmtWhen`). Rounded to the nearest minute, as the panel rounds it.
pub fn clock(at_ms: u64, utc_offset_minutes: i32, now_ms: u64) -> String {
    let local = |ms: u64| {
        let minute = (ms + 30_000) / 60_000 * 60;
        let offset = time::UtcOffset::from_whole_seconds(utc_offset_minutes.clamp(-1439, 1439) * 60)
            .unwrap_or(time::UtcOffset::UTC);
        time::OffsetDateTime::from_unix_timestamp(i64::try_from(minute).unwrap_or(i64::MAX))
            .unwrap_or(time::OffsetDateTime::UNIX_EPOCH).to_offset(offset)
    };
    let (at, now) = (local(at_ms), local(now_ms));
    let hour = match at.hour() % 12 { 0 => 12, h => h };
    let time = format!("{hour}:{:02} {}", at.minute(), if at.hour() < 12 { "AM" } else { "PM" });
    if at.date() == now.date() { time } else {
        let day = at.weekday().to_string();
        format!("{} {time}", &day[..3])
    }
}
/// A moment as round 18's lines say it: "today at 2:10 PM", "tomorrow at 9:00 AM", "on
/// Thursday at 9:00 AM" (the mockup's `whenLong`), at the webview's offset. Before the webview
/// has said its offset, the span: "in 2 d 3 h".
pub fn when_long(at_ms: u64, utc_offset_minutes: Option<i32>, now_ms: u64) -> String {
    let Some(offset) = utc_offset_minutes else { return format!("in {}", words(at_ms.saturating_sub(now_ms))) };
    let offset = time::UtcOffset::from_whole_seconds(offset.clamp(-1439, 1439) * 60).unwrap_or(time::UtcOffset::UTC);
    let local = |ms: u64| time::OffsetDateTime::from_unix_timestamp(i64::try_from((ms + 30_000) / 60_000 * 60).unwrap_or(i64::MAX))
        .unwrap_or(time::OffsetDateTime::UNIX_EPOCH).to_offset(offset);
    let (at, now) = (local(at_ms), local(now_ms));
    let hour = match at.hour() % 12 { 0 => 12, h => h };
    let time = format!("{hour}:{:02} {}", at.minute(), if at.hour() < 12 { "AM" } else { "PM" });
    if at.date() == now.date() { format!("today at {time}") }
    else if now.date().next_day() == Some(at.date()) { format!("tomorrow at {time}") }
    else { format!("on {} at {time}", at.weekday()) }
}
pub const BACKOFF_MS: u64 = REFRESH_INTERVAL_MS;

#[derive(Clone, Debug, PartialEq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct Window {
    pub id: String,
    pub label: String,
    pub used_percent: f64,
    pub resets_at: Option<u64>,
    pub duration_ms: u64,
}

#[derive(Clone, Debug, PartialEq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct Policy {
    pub enabled: bool,
    pub pause_percent: u8,
}
impl Default for Policy {
    fn default() -> Self {
        Self {
            enabled: false,
            pause_percent: 93,
        }
    }
}
impl Policy {
    /// The five-hour line while the automatic pause-or-switch is on; `None` while it is off
    /// (`claude_accounts::gone`: off, nothing happens at the line).
    pub fn line(&self) -> Option<u8> {
        self.enabled.then_some(self.pause_percent)
    }
    pub fn validate(&self) -> Result<(), &'static str> {
        if !(1..=99).contains(&self.pause_percent) {
            return Err("Choose a pause threshold from 1% to 99% used.");
        }
        Ok(())
    }
}

#[derive(Clone, Debug, PartialEq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub enum State {
    Fresh,
    Stale,
    Unavailable,
}

#[derive(Clone, Debug, PartialEq, Serialize, Deserialize)]
#[serde(
    rename_all = "camelCase",
    rename_all_fields = "camelCase",
    tag = "state"
)]
pub enum Admission {
    Disabled,
    Ready,
    Held { resets_at: u64 },
    Unknown,
    /// **The last check came back with no figures** (`View::empty_at`): Claude Code answered
    /// `rate_limits: null`, or the read failed, or its answer was unreadable or unsupported,
    /// and no reading has arrived since. The pause acts on a number, and there is none, so it
    /// does not hold work on it (walk of nightly 36, D1: Claude Code 2.1.289 answers null some
    /// of the time, and the old `Unknown` held every new background step until a reading came,
    /// for as long as Claude Code kept answering null). A reading that proves a hold still
    /// holds: `Held` is decided before this, from the last figures, until their window resets.
    NoReading,
}
impl Admission {
    pub fn allows_work(&self) -> bool {
        // Missing telemetry is not evidence that an account reached its limit.
        // The provider still enforces actual limits; only an observed hold waits.
        !matches!(self, Self::Held { .. })
    }
}

#[derive(Clone, Debug, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct View {
    #[serde(default)]
    pub api_credits: credits::Status,
    #[serde(default)]
    pub resets: resets::View,
    #[serde(default)]
    pub fable_switch: fable::View,
    pub state: State,
    pub windows: Vec<Window>,
    pub checked_at: Option<u64>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub provider_checked_at: Option<u64>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub provider_interval_ms: Option<u64>,
    pub retry_at: Option<u64>,
    pub next_check_at: Option<u64>,
    pub refresh_interval_ms: u64,
    pub message: Option<String>,
    /// **Is this account signed in on this Mac?** `Some(false)` when Claude Code's own
    /// `auth status` says nobody is ([`ReadError::SignedOut`]), `Some(true)` once a reading has
    /// arrived (only a signed-in account reports one) or `auth status` says it is signed in
    /// ([`ReadError::SignedInNoLimits`]), `None` while nothing says either. The
    /// account card draws "Not signed in" with the sign-in from `Some(false)`, never "No
    /// reading yet" (`ui/accounts.js`).
    #[serde(default)]
    pub signed_in: Option<bool>,
    pub policy: Policy,
    pub admission: Admission,
    /// **Fill-first** (`claude_accounts.rs`). Every field below is additive and defaulted, so
    /// this file stays readable by its existing readers (`quota/gate.rs`, the desktop shell,
    /// `scripts/claude-quota.test.sh`), and every field above describes the account IN USE.
    /// One row per account; empty while there is only Account 1.
    #[serde(default)]
    pub accounts: Vec<crate::claude_accounts::AccountView>,
    /// No confirmed room. Hold until a reading gives us room or the first known reset.
    /// The gate honors it (`gate.rs`). `None` with one account.
    #[serde(default)]
    pub held_until: Option<u64>,
    /// The setting for the five-hour threshold: Pause (default) or Switch.
    #[serde(default)]
    pub at_threshold: crate::claude_accounts::AtThreshold,
    /// Each window's measured speed in percentage points per millisecond (§108).
    #[serde(default)]
    pub speeds: BTreeMap<String, f64>,
    /// The effective five-hour and overall weekly points shown in the panel.
    #[serde(default)]
    pub act_at: BTreeMap<String, f64>,
    /// Measured weekly points used by the separate-process command and review gates.
    #[serde(default, skip_serializing_if = "BTreeMap::is_empty")]
    pub weekly_pause_points: BTreeMap<String, f64>,
    /// Estimated Fable usage while the provider's actual percentage stays in `windows`.
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub fable_estimated_used: Option<f64>,
    /// The rise each speed above was measured over, so the sheet's fast card says round 16's
    /// "took Home's five-hour window from 40% to 71% in 12 minutes" with the same two readings
    /// the account settings view shows.
    #[serde(default)]
    pub rises: BTreeMap<String, Rise>,
    /// The agents working at the shell's last count (`set_agents_working`), for the same
    /// card's "15 agents reading at once". 0 when none is counted; the card then says the
    /// rise alone.
    #[serde(default)]
    pub agents_working: usize,
    /// The last switch between accounts (round 16's card after a switch). `None` with one
    /// account.
    #[serde(default)]
    pub last_switch: Option<crate::claude_accounts::LastSwitch>,
    /// When the last check came back with no figures (`Admission::NoReading`); `None` once a
    /// reading has arrived since. The sheet says "no reading this time" from it, and the next
    /// check is counted from it (`next_check_at`), so an empty answer is asked again on the
    /// normal schedule, never in a loop and never after the failure backoff.
    #[serde(default)]
    pub empty_at: Option<u64>,
    /// **Round 18, for everyone** (`ui/accounts.js`): Recent changes, oldest first.
    #[serde(default)]
    pub changes: Vec<crate::claude_accounts::Change>,
    /// Rich's one-time suggestion of a second account, once said, with its answer.
    #[serde(default)]
    pub nudge: Option<crate::claude_accounts::Said>,
    /// Rich's lines in the conversation that are about accounts, by turn.
    #[serde(default)]
    pub notes: Vec<crate::claude_accounts::NoteTurn>,
    /// The one account's name, when there is only one and it has been named (round 18 shows
    /// "Your Claude account" until it is). `None` with two or more: `accounts` names them.
    #[serde(default)]
    pub first_label: Option<String>,
    /// **Every account being left for its week** (weekly-switch plan §1): its weekly window
    /// has reached its point (`Reading::weekly_point`). Published with one account too, unless
    /// that one account has automatic pause off. With another account to move to, a helper still
    /// running on one of these carries on, the weekly hold not judging its calls (the CEO's §153;
    /// `gate.rs` `decide_call`); nobody is told to stop or hand off.
    #[serde(default)]
    pub leaving: Vec<String>,
    /// **The speed measured before the hold**, points per ms, by window: the last rise that
    /// started under the pause line (`Snapshot::pre_hold`). Published so the separate-process
    /// gate judges a release inside the window on it, never on the 0 a held team reads.
    #[serde(default, skip_serializing_if = "BTreeMap::is_empty")]
    pub pre_hold: BTreeMap<String, f64>,
    /// **Held by the five-hour window with its reset less than 20 minutes away**: what the
    /// staggered release is judged on (`stagger`). `None` everywhere else.
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub release: Option<stagger::Release>,
    /// **A move to the account in use that has not happened yet** (Rich, 2026-10-29): work
    /// still runs on `from`, so `accounts` marks `from` in use and `to` as the one being
    /// switched to. `None` once everything runs on the account in use.
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub moving: Option<crate::claude_accounts::Moving>,
    /// **The account every figure above describes** (richos-hq follow-ups.md, 7fed0bef): the
    /// account the work runs on, named, with one account too, so a reader of this file never
    /// has to guess whose numbers it holds. That is the account in use once everything has
    /// moved to it, and during a move (`moving`) the account the work is still on, the same
    /// account the `accounts` row marked in use names. `None` only in a file an older app wrote.
    #[serde(default)]
    pub in_use: Option<InUse>,
}

impl View {
    /// Only a possible alternative needs a reading. A refusal already establishes a limit.
    pub(crate) fn unread_accounts(&self) -> impl Iterator<Item = &crate::claude_accounts::AccountView> {
        self.accounts.iter().filter(|a| a.signed_in != Some(false) && a.checked_at.is_none() && a.exhausted_until.is_none())
    }
}

/// [`View::in_use`]: the account the top-level figures describe, by its id and the user's own
/// label.
#[derive(Clone, Debug, PartialEq, Serialize, Deserialize)]
pub struct InUse {
    pub id: String,
    pub label: String,
}

#[derive(Clone, Copy, Debug, PartialEq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub enum ReadError {
    Unsupported,
    Failed,
    Malformed,
    /// Claude Code answered, with `rate_limits_available: true` and `rate_limits: null`: no
    /// figures this time (Claude Code 2.1.289, walk of nightly 36, `qa/usage-shape.sh`). Not a
    /// failure and not unreadable data: nothing is reported as broken, no backoff starts, and
    /// the next check comes on the normal schedule.
    NoReading,
    /// Claude Code reported no limits AND its own `claude auth status` says nobody is signed in
    /// to this account's folder (`probe.rs`). Permanent until somebody signs in, so the card
    /// says so and offers the sign-in, never "No reading yet".
    SignedOut,
    /// Claude Code reported no limits AND its own `claude auth status` says this account IS
    /// signed in (`probe.rs`): an account without subscription limits. The sign-in verdict
    /// stands on its own, so the card never offers "Sign in" to it.
    SignedInNoLimits,
}
impl ReadError {
    fn ceo_message(self) -> &'static str {
        match self {
            Self::Unsupported => "Claude Code did not report subscription limits for this account.",
            Self::SignedOut => "This Claude account is not signed in on this Mac.",
            Self::SignedInNoLimits => "This account is signed in on this Mac. Claude Code does not report usage limits for it, so there are none to show.",
            // Round 16's words for a refresh that got no answer (quota.html, `refresh-failed`).
            Self::Failed => "Claude Code did not answer just now.",
            Self::Malformed => "Claude Code returned quota data this version of RichOS could not read.",
            Self::NoReading => "Claude Code answered without its usage figures just now.",
        }
    }
}

fn reset(value: &Value) -> Option<u64> {
    let text = value.as_str()?;
    let parsed =
        time::OffsetDateTime::parse(text, &time::format_description::well_known::Rfc3339).ok()?;
    u64::try_from(parsed.unix_timestamp_nanos() / 1_000_000).ok()
}

/// Recognized account-wide windows plus provider-named model weeklies. Unknown
/// billing/experimental buckets are deliberately not guessed into quota rows.
pub fn normalize(response: &Value) -> Result<Vec<Window>, ReadError> {
    match response
        .get("rate_limits_available")
        .and_then(Value::as_bool)
    {
        Some(false) => return Err(ReadError::Unsupported),
        Some(true) => {}
        None => return Err(ReadError::Malformed),
    }
    // An explicit null is Claude Code saying it has no figures this time; anything else that
    // is not an object (absent, a string, a number) is still data this reader cannot read.
    if response.get("rate_limits").is_some_and(Value::is_null) {
        return Err(ReadError::NoReading);
    }
    let limits = response
        .get("rate_limits")
        .and_then(Value::as_object)
        .ok_or(ReadError::Malformed)?;
    let mut windows = Vec::new();
    let mut append = |id: String, label: String, duration_ms: u64, value: &Value| {
        if let Some(used) = value
            .get("utilization")
            .and_then(Value::as_f64)
            .filter(|v| v.is_finite() && *v >= 0.0 && *v <= 100.0)
        {
            windows.push(Window {
                id,
                label,
                used_percent: used,
                resets_at: value.get("resets_at").and_then(reset),
                duration_ms,
            });
        }
    };
    for (id, label, hours) in [("five_hour", "Five-hour", 5), ("seven_day", "Weekly", 168)] {
        if let Some(value) = limits.get(id) {
            append(id.into(), label.into(), hours * 3_600_000, value);
        }
    }
    if let Some(models) = limits.get("model_scoped").and_then(Value::as_array) {
        for model in models.iter().take(32) {
            if let Some(name) = model
                .get("display_name")
                .and_then(Value::as_str)
                .filter(|s| !s.trim().is_empty())
            {
                let name: String = name.chars().filter(|c| !c.is_control()).take(80).collect();
                append(
                    format!("model:{name}"),
                    format!("Weekly · {name}"),
                    168 * 3_600_000,
                    model,
                );
            }
        }
    }
    // Older Claude versions name model windows directly.
    if !windows.iter().any(|w| w.id.starts_with("model:")) {
        for (key, label) in [
            ("seven_day_opus", "Weekly · Opus"),
            ("seven_day_sonnet", "Weekly · Sonnet"),
            ("seven_day_fable", "Weekly · Fable"),
        ] {
            if let Some(value) = limits.get(key) {
                if let Some(used) = value
                    .get("utilization")
                    .and_then(Value::as_f64)
                    .filter(|v| v.is_finite() && (0.0..=100.0).contains(v))
                {
                    windows.push(Window {
                        id: key.into(),
                        label: label.into(),
                        used_percent: used,
                        resets_at: value.get("resets_at").and_then(reset),
                        duration_ms: 168 * 3_600_000,
                    });
                }
            }
        }
    }
    if windows.is_empty() {
        Err(ReadError::Malformed)
    } else {
        Ok(windows)
    }
}

pub trait Source: Send {
    fn read(&mut self, bin: &Path, cwd: &Path) -> Result<Vec<Window>, ReadError>;
    /// Technical evidence for the last failed read. Never used as the card's message.
    fn diagnostic(&self) -> Option<&str> { None }
    fn disconnect(&mut self) {}
}

#[derive(Debug)]
pub enum AccountEmailError { MissingAccount }
impl AccountEmailError {
    pub fn ceo_message(&self) -> &'static str {
        match self { Self::MissingAccount => "That account is no longer on this Mac." }
    }
}

#[derive(Default)]
struct Snapshot {
    windows: Vec<Window>,
    checked_at: Option<u64>,
    retry_at: Option<u64>,
    error: Option<ReadError>,
    /// Each window's measured speed (§108), kept across readings of the same window.
    speeds: BTreeMap<String, f64>,
    /// Each window's speed base: the reading the next speed is measured from.
    bases: BTreeMap<String, SpeedBase>,
    /// The rise each speed was measured over (`Reading::rises`).
    rises: BTreeMap<String, Rise>,
    /// A big rise is expected until this moment (plan §15 answer 10). It ends by itself.
    rise_until: Option<u64>,
    /// The last check came back with no figures at this moment (`View::empty_at`). A reading
    /// (`accept`) clears it.
    empty_at: Option<u64>,
    /// The weekly speed from the last minute's token use, points per millisecond
    /// (`tokens::Track::speed`), set at every token scan (`Service::track_tokens`).
    token_speed: Option<f64>,
    /// Weekly points the counted tokens spent since `checked_at` (`tokens::Track::points_since`),
    /// set at every token scan. Used only while the reading is older than the normal check
    /// (`reading_with`).
    since_reading: f64,
    fable_estimate: Option<tokens::Estimate>,
    /// **What the last answer ABOUT the sign-in said** ([`View::signed_in`]), kept apart from
    /// the last check's error (mid-job review rv-20261021T233844Z-10df0b1f-1846, finding 1):
    /// while it lived only in that error, one check where Claude Code did not answer replaced
    /// "signed out" or "signed in without limits" with `Failed`, and the card offered Sign in
    /// to a signed-in account. Set by a reading (`Some(true)`), `SignedOut` (`Some(false)`)
    /// and `SignedInNoLimits` (`Some(true)`); every other outcome leaves it as it was. A
    /// changed account connection starts a new `Snapshot` and so forgets it (`disconnect`).
    signed_in: Option<bool>,
    /// Each window's last measured rises in this window (same reset), oldest first: the used
    /// percent each started from and the speed measured over it. A reading that gained nothing
    /// adds none, so a held team's flat readings never replace the speed before the hold
    /// (`pre_hold`).
    rise_log: BTreeMap<String, Vec<(f64, f64)>>,
    window_observed_at: BTreeMap<String, u64>,
    /// The last shared provider answer applied here. Stream frames can be fresher
    /// for the windows they carry and have a separate timestamp.
    shared_checked_at: Option<u64>,
    shared_next_at: Option<u64>,
    shared_interval_ms: Option<u64>,
    published_weekly_points: BTreeMap<String, f64>,
}

/// One window's reading as a speed base: used percent, its reset time, when it was first read
/// (`at`) and last read (`last`) at that value, and whether its rise into that value was seen
/// (`rose`: a lower reading came just before it).
#[derive(Clone, Copy, Debug, PartialEq)]
struct SpeedBase { used: f64, resets_at: Option<u64>, at: u64, last: u64, rose: bool }

/// A value Claude reports in whole points.
fn whole(used: f64) -> bool { used.fract() == 0. }

impl Snapshot {
    /// Measure each window's speed against its base, a reading of the SAME window (same reset
    /// time) at least `SPEED_MIN_GAP_MS` earlier. A new window starts again with no speed.
    ///
    /// **The base is the FIRST reading of its value** (nightly 65, 2026-10-18): a reading that
    /// shows the same value again leaves it where it is. Claude reports the week in whole
    /// points, so measuring from the last reading of 95% to the first of 96% timed one point by
    /// the gap between two readings, a minute or two, and an ordinary pace read as abnormal
    /// speed (Work was left at 96% instead of his 99%). And when the rise into the base value
    /// was not seen (the first reading of a window), a whole-point value may already have been
    /// nearly a point higher, so that one point is not counted as speed.
    ///
    /// **A burst after a long unchanged stretch is still a burst** (review
    /// rv-20261019T005929Z-e3d9ad03-3e7b, finding 1): timed from the first reading alone, two
    /// hours at 90% and then 98% five minutes later averaged 8 points over 125 minutes, a normal
    /// speed, and the week reached 100% before the switch. So the rise is also timed from the
    /// LAST reading of the base value, counting only what it certainly gained since then: with
    /// whole points, a value read as 90 was under 91, so 90 -> 98 is at least 7 points in those
    /// 5 minutes. The larger of the two speeds is the speed. One whole point after a steady
    /// reading certainly gained nothing, so it is still no speed.
    fn measure(&mut self, windows: &[Window], observed: u64) {
        for window in windows {
            self.window_observed_at.insert(window.id.clone(), observed);
            let fresh = SpeedBase { used: window.used_percent, resets_at: window.resets_at, at: observed, last: observed, rose: false };
            // The SAME window when the reset times agree within a minute (`same_reset`).
            let same = |a: Option<u64>, b: Option<u64>| match (a, b) {
                (Some(a), Some(b)) => same_reset(a, b),
                (a, b) => a == b,
            };
            match self.bases.get(&window.id).copied() {
                Some(base) if same(base.resets_at, window.resets_at) => {
                    if observed >= base.at + SPEED_MIN_GAP_MS {
                        let gained = (window.used_percent - base.used).max(0.);
                        let points = whole(base.used) && whole(window.used_percent);
                        let unseen = if !base.rose && points { 1. } else { 0. };
                        let mut speed = (gained - unseen).max(0.) / (observed - base.at) as f64;
                        let mut rise = Rise { from: base.used, to: window.used_percent, ms: observed - base.at };
                        // Since the last reading of the base value, at least `certain` points.
                        let certain = (gained - if points { 1. } else { 0. }).max(0.);
                        let since_last = observed.saturating_sub(base.last).max(SPEED_MIN_GAP_MS);
                        if certain / since_last as f64 > speed {
                            speed = certain / since_last as f64;
                            rise.ms = since_last;
                        }
                        self.speeds.insert(window.id.clone(), speed);
                        self.rises.insert(window.id.clone(), rise);
                        if speed > 0. {
                            // One rise per whole point it started from, the latest: a window's
                            // climb from 0 to 100% keeps at most 101, so the last rise that began
                            // under the pause line is never pushed out by the rises above it
                            // (second review of 2026-10-29, finding 2: eight kept, and the rise
                            // into the hold was evicted by eight readings above the line).
                            let log = self.rise_log.entry(window.id.clone()).or_default();
                            log.retain(|(from, _)| from.floor() != base.used.floor());
                            log.push((base.used, speed));
                        }
                        if window.used_percent != base.used {
                            self.bases.insert(window.id.clone(), SpeedBase { rose: gained > 0., ..fresh });
                        }
                    }
                    if window.used_percent == base.used {
                        if let Some(base) = self.bases.get_mut(&window.id) { base.last = base.last.max(observed); }
                    }
                }
                _ => {
                    self.speeds.remove(&window.id);
                    self.rises.remove(&window.id);
                    self.rise_log.remove(&window.id);
                    self.bases.insert(window.id.clone(), fresh);
                }
            }
        }
    }
    /// The reading with no test cut-off, for the tests; the service reads each account with
    /// its own (`Service::readings`).
    #[cfg(test)]
    fn reading(&self) -> Reading {
        self.reading_with(None, crate::util::now_millis())
    }
    /// This account's reading, with its test cut-off (`Reading::weekly_cutoff`).
    ///
    /// **The weekly speed is the larger of the percentage speed and the token speed** (the CEO,
    /// 2026-10-07): live tokens move it before the percentage does, and the percentage speed
    /// stays its floor, for a model with no tokens-per-point figure yet and for use this Mac's
    /// transcripts cannot see.
    ///
    /// **An old figure is never treated as current** (handoff round 2, run 10: a null answer
    /// kept Work's 0.0% for 27 minutes while its use rose). While the last good reading is
    /// older than the normal check, the weekly figure the decisions read is moved forward by
    /// the points the counted tokens spent since it (`since_reading`). The figure shown stays
    /// the one read, with its age (`View::checked_at`, `State::Stale`).
    fn reading_with(&self, weekly_cutoff: Option<f64>, now: u64) -> Reading {
        let mut speeds = self.speeds.clone();
        if let Some(tokens) = self.token_speed.filter(|s| *s > 0.) {
            let speed = speeds.entry("seven_day".to_string()).or_insert(0.);
            *speed = speed.max(tokens);
        }
        // Expired windows remain in the published telemetry, but cannot drive
        // admission, an account switch or a worker handoff in the next window.
        let mut windows: Vec<_> = self.windows.iter().filter(|w|w.resets_at.is_none_or(|t|t>now)).cloned().collect();
        let week_estimated = self.checked_at.is_some_and(|t| now.saturating_sub(t) >= REFRESH_INTERVAL_MS)
            && self.since_reading > 0.;
        if week_estimated {
            for window in windows.iter_mut().filter(|w| w.id == "seven_day") {
                window.used_percent = (window.used_percent + self.since_reading).min(100.);
            }
        }
        for window in windows.iter().filter(|w| fable::is_window(&w.id)) {
            let observed = self.window_observed_at.get(&window.id).copied();
            if observed.is_some_and(|at| now.saturating_sub(at) > REFRESH_INTERVAL_MS
                || self.empty_at.is_some_and(|empty| empty >= at)) {
                // A refused or overdue reader cannot justify projecting its old pace for hours.
                speeds.remove(&window.id);
            }
        }
        let provider_wait_ms = windows.iter().filter_map(|window| {
            let at_now = week_estimated && window.id == "seven_day";
            let observed = if at_now { Some(now) }
                else { self.window_observed_at.get(&window.id).copied() };
            self.provider_wait_ms(observed).map(|wait| (window.id.clone(), wait))
        }).collect();
        let mut reading = Reading { windows, speeds,
            expected: self.rise_until.is_some_and(|t| t > now), rises: self.rises.clone(),
            weekly_cutoff, provider_wait_ms, ..Reading::default() };
        reading.fable_observation = fable::fable_window(&reading).and_then(|window| {
            // A streamed update of another window must not refresh Fable.
            let at = *self.window_observed_at.get(&window.id)?;
            let due = self.shared_next_at.filter(|_| self.shared_checked_at == Some(at))
                .unwrap_or_else(|| at.saturating_add(reading.interval()));
            let fresh = now < due && self.empty_at.is_none_or(|empty| empty < at)
                && (self.error.is_none() || self.empty_at.is_some());
            Some(fable::observation(&reading, window, at, fresh))
        });
        for window in reading.windows.iter_mut().filter(|window| fable::is_window(&window.id)) {
            let observed = self.window_observed_at.get(&window.id).copied();
            let Some(estimate) = self.fable_estimate.filter(|estimate| Some(estimate.observed_at) == observed) else {
                continue;
            };
            if estimate.points > 0. {
                window.used_percent = (window.used_percent + estimate.points).min(100.);
                reading.fable_estimated_used = Some(window.used_percent);
                if let Some(wait) = self.provider_wait_ms(Some(now)) {
                    reading.provider_wait_ms.insert(window.id.clone(), wait);
                }
            }
            if estimate.speed > 0. {
                let speed = reading.speeds.entry(window.id.clone()).or_insert(0.);
                *speed = speed.max(estimate.speed);
            }
        }
        reading.weekly_pause_points = reading.windows.iter().filter(|window| is_weekly(&window.id))
            .filter_map(|window| {
                let point = self.published_weekly_points.get(&window.id).copied()
                    .or_else(|| self.measured_weekly_point(window, &reading, now))?;
                Some((window.id.clone(), point))
            }).collect();
        reading
    }

    fn measured_weekly_point(&self, window: &Window, reading: &Reading, now: u64) -> Option<f64> {
        let reset = window.resets_at?;
        let observed = *self.window_observed_at.get(&window.id)?;
        let next = self.shared_next_at?;
        let rise = reading.rises.get(&window.id)?;
        // A whole tick may be almost no change in use. Retain the existing
        // weekly rule and its measured fast-use correction for that source.
        if whole(window.used_percent) || reset <= now || observed > now || now >= next || now - observed > REFRESH_INTERVAL_MS
            || rise.ms > 2 * REFRESH_INTERVAL_MS || rise.to <= rise.from || self.error.is_some()
            || self.empty_at.is_some_and(|empty| empty >= observed) {
            return None;
        }
        let wait = reading.projection_interval(window)
            .saturating_add(probe::DEADLINE.as_millis() as u64)
            .saturating_add(HANDOFF_DEFAULT_MS);
        let speed = *reading.speeds.get(&window.id)?;
        let point = projected_pause_point(speed, wait, 0.1);
        Some(if reading.expected { point.min(resets::WEEKLY_THRESHOLD) } else { point })
    }
    fn provider_wait_ms(&self, observed: Option<u64>) -> Option<u64> {
        let interval = self.shared_interval_ms?;
        // An idle account uses the active schedule once a move selects it.
        if interval > REFRESH_INTERVAL_MS { return Some(REFRESH_INTERVAL_MS); }
        // A due request may still be in flight when a lease streams a reading.
        Some(self.shared_next_at.zip(observed.or(self.shared_checked_at).or(self.checked_at))
            .filter(|(next, checked)| next > checked)
            .map_or(interval, |(next, checked)| next - checked))
    }
    fn accept(&mut self, mut windows: Vec<Window>, observed: u64) {
        self.measure(&windows, observed);
        // Missing weekly data is not evidence that a known weekly hold ended.
        let missing_held_weekly = (!windows.iter().any(|w| w.id == "seven_day"))
            .then(|| self.windows.iter().find(|w| w.id == "seven_day"
                && w.used_percent >= resets::WEEKLY_THRESHOLD).cloned()).flatten();
        let error = missing_held_weekly.as_ref().map(|_| ReadError::Malformed);
        if let Some(previous) = missing_held_weekly { windows.push(previous); }
        let mut speeds = std::mem::take(&mut self.speeds);
        let mut bases = std::mem::take(&mut self.bases);
        let mut rises = std::mem::take(&mut self.rises);
        let mut rise_log = std::mem::take(&mut self.rise_log);
        let mut window_observed_at = std::mem::take(&mut self.window_observed_at);
        // A window the reading no longer carries takes its speed with it (the CEO, 2026-10-31:
        // an account whose five-hour window disappears stops handling it from that reading on).
        // Kept, a fast five-hour speed went on shortening the check interval to a minute and
        // published a five-hour pre-hold for a window that was gone.
        let present = |id: &String| windows.iter().any(|w| &w.id == id);
        speeds.retain(|id, _| present(id));
        bases.retain(|id, _| present(id));
        rises.retain(|id, _| present(id));
        rise_log.retain(|id, _| present(id));
        window_observed_at.retain(|id, _| present(id));
        let (rise_until, token_speed) = (self.rise_until, self.token_speed);
        // Only a signed-in account reports a reading.
        *self = Self { windows, checked_at: Some(observed), retry_at: None, error, speeds, bases, rises, rise_until, empty_at: None, token_speed,
            since_reading: 0., fable_estimate: None, signed_in: Some(true), rise_log, window_observed_at,
            shared_checked_at: self.shared_checked_at, shared_next_at: self.shared_next_at,
            shared_interval_ms: self.shared_interval_ms, published_weekly_points: BTreeMap::new() };
    }

    fn apply_shared(&mut self, saved: shared_usage::Saved, interval_ms: u64) -> bool {
        let now = crate::util::now_millis();
        let next = saved.requested_at.map(|_| saved.next_request_at(now, interval_ms));
        let interval = saved.requested_at.map(|_| saved.interval(now, interval_ms));
        let mut changed = self.shared_next_at != next || self.shared_interval_ms != interval;
        self.shared_next_at = next;
        self.shared_interval_ms = interval;
        if let Some(answer) = saved.answer.filter(|a| self.shared_checked_at.is_none_or(|at| a.checked_at > at)) {
            changed = true;
            self.shared_checked_at = Some(answer.checked_at);
            if self.checked_at.is_none() {
                if let Some(previous) = saved.previous_answer.filter(|previous| previous.checked_at < answer.checked_at) {
                    self.measure(&previous.windows, previous.checked_at);
                }
            }
            if self.checked_at.is_none_or(|at| at <= answer.checked_at) {
                self.accept(answer.windows, answer.checked_at);
            } else {
                // Keep newer streamed figures and import the model-specific cache where current.
                let is_general = |w: &Window| matches!(w.id.as_str(), "five_hour" | "seven_day");
                let is_newer = |w: &Window| self.window_observed_at.get(&w.id).is_some_and(|at| *at > answer.checked_at);
                let models: Vec<_> = answer.windows.into_iter()
                    .filter(|w| !is_general(w) && !is_newer(w)).collect();
                self.windows.retain(|w| is_general(w) || is_newer(w));
                self.measure(&models, answer.checked_at);
                self.windows.extend(models);
                self.window_observed_at.retain(|id, _| self.windows.iter().any(|w| &w.id == id));
                self.empty_at = None;
                self.error = None;
                self.retry_at = None;
            }
        }
        if let Some(failure) = saved.refusal.filter(|failure| self.empty_at.is_none_or(|at| failure.at > at)) {
            self.empty(failure.error, failure.at);
            changed = true;
        }
        if self.error.is_some() && self.empty_at.is_some() {
            self.retry_at = self.shared_next_at;
        }
        changed
    }
    /// **A check that came back with no figures.** Every kind records when, so the pause stops
    /// waiting on it (`Admission::NoReading`). A null answer (`ReadError::NoReading`) is not a
    /// failure: it clears any earlier failure and its backoff, keeps the last figures as they
    /// were, and leaves the next check to the normal schedule, counted from now
    /// (`next_check_at`). A failure, an unreadable answer or an unsupported account is reported
    /// as before, with its `BACKOFF_MS` wait for the automatic check.
    fn empty(&mut self, error: ReadError, observed: u64) {
        self.empty_at = Some(observed);
        if error == ReadError::NoReading {
            self.error = None;
            self.retry_at = None;
            return;
        }
        match error {
            ReadError::SignedOut => self.signed_in = Some(false),
            ReadError::SignedInNoLimits => self.signed_in = Some(true),
            _ => {}
        }
        if matches!(error, ReadError::Unsupported | ReadError::SignedOut | ReadError::SignedInNoLimits) {
            self.windows.clear();
            self.checked_at = None;
        }
        self.error = Some(error);
        self.retry_at = Some(observed + BACKOFF_MS);
    }
    /// **A reading the lease itself streamed** (`rate_limit_event`), merged window by window
    /// over the probe's. It keeps probe errors except a sign-out disproved by this reading.
    fn observe(&mut self, windows: &[Window], observed: u64) {
        if self.checked_at.is_some_and(|t| observed <= t) { return; }
        self.measure(windows, observed);
        for window in windows {
            match self.windows.iter_mut().find(|w| w.id == window.id) {
                Some(existing) => *existing = window.clone(),
                None => self.windows.push(window.clone()),
            }
        }
        self.checked_at = Some(observed);
        self.auth_known(true, observed);
    }
    /// An auth answer must update the whole visible fact, not leave a contradictory message.
    fn auth_known(&mut self, signed_in: bool, observed: u64) {
        if !signed_in {
            self.empty(ReadError::SignedOut, observed);
        } else {
            self.signed_in = Some(true);
            if self.error == Some(ReadError::SignedOut) {
                self.error = None;
                self.retry_at = None;
            }
        }
    }
    fn view(&self, policy: Policy, now: u64) -> View {
        self.view_with(policy, None, now, false)
    }
    /// **The speed measured before the hold** (Rich, 2026-10-29: *"a rate of 0 while everyone
    /// is held is no measurement"*): the speed of the last rise of window `id` that started
    /// under `line`, the pause line. Rises from the hold onwards started at or over it, and a
    /// held team's flat readings add no rise at all, so neither replaces it. 0 when no rise into
    /// the hold was seen in this window.
    ///
    /// **A hold the speed brought on early is held at its own point** (review
    /// rv-20261029T150133Z-2f57a3fd-6d74, finding 1): 80% -> 92% in a minute holds at 92%,
    /// under 93%, because at 11 points a minute the point is 100 - 11 = 89%. A rise that
    /// starts at or over the point in force when it starts (Stu's own turns, a released
    /// worker) is a rise during that hold, so it never replaces the rise into it. The rises
    /// are read in the order they came (`measure` appends), each moving the point by its
    /// speed and provider schedule, as [`Reading::act_point`] does.
    fn pre_hold(&self, id: &str, line: f64) -> f64 {
        let point = |speed: f64| {
            let interval = self.provider_wait_ms(self.window_observed_at.get(id).copied()).unwrap_or({
                if speed * REFRESH_INTERVAL_MS as f64 >= FAST_POINTS_PER_CHECK {
                    FAST_REFRESH_INTERVAL_MS
                } else {
                    REFRESH_INTERVAL_MS
                }
            });
            line.min(100. - speed * interval as f64).clamp(0., 100.)
        };
        self.rise_log.get(id).map_or(0., |log| log.iter()
            .fold(0., |found, &(from, speed)| if from < point(found) { speed } else { found }))
    }
    /// [`View::signed_in`]: what the last answer about the sign-in established, and nothing
    /// more; a check that said nothing about it leaves it standing (`Snapshot::signed_in`).
    fn signed_in(&self) -> Option<bool> {
        self.signed_in
    }
    /// The view of this account, with its test cut-off (`Reading::weekly_cutoff`).
    fn view_with(&self, policy: Policy, weekly_cutoff: Option<f64>, now: u64, fable_fallback_enabled: bool) -> View {
        let reading = self.reading_with(weekly_cutoff, now);
        let separate_fable = fable_fallback_enabled && fable::has_general_window(&reading.windows);
        let interval = reading.interval();
        // Show the user's five-hour line with its fast-use protection and the actual weekly switch point.
        let act_at: BTreeMap<String, f64> = self.windows.iter().filter_map(|w| match w.id.as_str() {
            "five_hour" => Some((w.id.clone(), reading.act_point(w, f64::from(policy.pause_percent)))),
            "seven_day" => Some((w.id.clone(), reading.weekly_point(w))),
            _ => None,
        }).collect();
        let expired = self
            .windows
            .iter()
            .any(|w| w.resets_at.is_some_and(|t| t <= now));
        let provider_refused = self.empty_at.zip(self.shared_checked_at).is_some_and(|(empty, checked)| empty >= checked);
        let fresh = self.checked_at.is_some_and(|checked|
            now >= checked && now < self.shared_next_at.unwrap_or(checked.saturating_add(interval)))
            && !provider_refused
            && self.error.is_none()
            && !expired;
        let state = if self.checked_at.is_none() {
            State::Unavailable
        } else if fresh {
            State::Fresh
        } else {
            State::Stale
        };
        // Unknown and missing readings remain visible as such, but do not hold work.
        // An observed above-threshold window still holds until its actual reset.
        let answered_empty = self.empty_at.is_some_and(|e| self.checked_at.is_none_or(|c| e >= c));
        let line = f64::from(policy.pause_percent);
        let pre_hold: BTreeMap<String, f64> = [("five_hour", self.pre_hold("five_hour", line))].into_iter()
            .filter(|(_, s)| *s > 0.).map(|(id, s)| (id.to_string(), s)).collect();
        let mut release = None;
        let admission = if !policy.enabled {
            Admission::Disabled
        } else if self.checked_at.is_some_and(|t| t > now) {
            Admission::Unknown
        } else if self.checked_at.is_none() {
            if answered_empty { Admission::NoReading } else { Admission::Unknown }
        } else if let Some(until) = reading.windows.iter() // moved forward while old (`reading_with`)
            .filter(|w| is_weekly(&w.id) && (!separate_fable || !fable::is_window(&w.id)) && reading.reaches_weekly(w))
            .filter_map(|w| w.resets_at.filter(|t| *t > now)).max() {
            // Weekly exhaustion never inherits the five-hour 20-minute exception.
            // An approval is not allowance: hold until a fresh post-reset reading.
            Admission::Held { resets_at: until }
        } else {
            // §108: at normal speed the 93% rule exactly as before; at a measured fast speed
            // the pause comes EARLIER, when the next check would already find 100%.
            //
            // **Inside the 20-minute window the hold is released staggered** (Rich, 2026-10-29),
            // never all at once: the view still says Held, and carries what each release is
            // judged on (`release`). The separate-process gate releases one held call at a time
            // while the speed before the hold projects the account under 100% at the reset
            // (`stagger::admit`); the rest wait for the reset. Before, the window admitted every
            // call whenever the measured speed was 0, and with the whole team held it always was.
            let speed = |w: &Window| reading.speeds.get(&w.id).copied().unwrap_or(0.);
            // **The hold is judged on the speed before it too** (review
            // rv-20261029T150133Z-2f57a3fd-6d74, finding 1; Rich: *"a rate of 0 while everyone
            // is held is no measurement"*): 80% -> 92% in a minute holds at 92% (point 89%), and
            // the held team's next, flat reading measures 0. Judged on that 0 alone the point was
            // 93% again, 92% was under it, and all ten went at once past the stagger. The point
            // is set by the larger of the speed measured now and the one before the hold.
            let mut judged = reading.clone();
            if let Some(&before) = pre_hold.get("five_hour") {
                let now_speed = judged.speeds.entry("five_hour".to_string()).or_insert(0.);
                *now_speed = now_speed.max(before);
            }
            match self.windows.iter().find(|w| w.id == "five_hour") {
                // Within the same window, a stale above-threshold value still proves a hold.
                Some(w)
                    if judged.reaches(w, line)
                        && w.resets_at.is_some_and(|t| t > now) =>
                {
                    let resets_at = w.resets_at.unwrap();
                    if resets_at - now < RESET_EXEMPTION_MS {
                        release = Some(stagger::Release {
                            used: w.used_percent,
                            checked_at: self.checked_at.map_or(now, |c| c.min(now)),
                            resets_at,
                            speed: speed(w),
                            pre_hold: pre_hold.get("five_hour").copied().unwrap_or(0.),
                        });
                    }
                    Admission::Held { resets_at }
                }
                Some(w) if fresh && w.resets_at.is_some_and(|t| t > now) => Admission::Ready,
                // **No five-hour window, no five-hour rule** (the CEO, 2026-10-31: "If no
                // 5-hour-limit data, then don't show/don't handle it"; Anthropic removed the
                // limit for verified accounts while newer ones keep it). A current reading that
                // carries only the week is complete: the weekly rule above judged it, and it is
                // never Unknown for want of a five-hour figure.
                None if fresh => Admission::Ready,
                _ if answered_empty => Admission::NoReading,
                _ => Admission::Unknown,
            }
        };
        View {
            api_credits: credits::Status::default(),
            resets: resets::View::default(),
            fable_switch: fable::View::default(),
            state,
            windows: self.windows.clone(),
            checked_at: self.checked_at,
            provider_checked_at: self.shared_checked_at,
            provider_interval_ms: self.shared_interval_ms,
            next_check_at: self.shared_next_at.or_else(|| {
                [self.checked_at, self.empty_at].into_iter().flatten().max()
                    .map(|at| at.saturating_add(REFRESH_INTERVAL_MS))
            }),
            refresh_interval_ms: interval,
            retry_at: self.retry_at.filter(|t| *t > now),
            message: self.error.map(|e| e.ceo_message().into()),
            signed_in: self.signed_in(),
            policy,
            admission,
            accounts: Vec::new(),
            held_until: None,
            at_threshold: Default::default(),
            // The speeds the check points were computed from, token speed included, so the
            // separate-process gate decides from the same figures.
            speeds: reading.speeds.clone(),
            act_at,
            weekly_pause_points: reading.weekly_pause_points,
            fable_estimated_used: reading.fable_estimated_used,
            rises: self.rises.clone(),
            agents_working: 0,
            last_switch: None,
            empty_at: self.empty_at.filter(|_| answered_empty),
            changes: Vec::new(),
            nudge: None,
            notes: Vec::new(),
            first_label: None,
            leaving: Vec::new(),
            pre_hold,
            release,
            moving: None,
            in_use: None,
        }
    }
}

/// Probe I/O and published state have separate locks: a slow control reply cannot
/// freeze a scheduler, a settings paint or shutdown. Concurrent refreshes coalesce.
pub struct Service {
    credits: credits::Store,
    pub resets: resets::Service,
    last_reset_marker: Mutex<Option<String>>,
    published_reset_view: Mutex<Option<resets::View>>,
    fable_switch: Mutex<fable::State>,
    source: Mutex<Box<dyn Source>>,
    snapshot: Mutex<Snapshot>,
    limit_probe: Option<LimitProbe>,
    usage_root: PathBuf,
    usage_stores: Mutex<BTreeMap<String, (PathBuf, shared_usage::Store, u64)>>,
    policy: Mutex<Policy>,
    policy_path: PathBuf,
    cwd: PathBuf,
    control: std::sync::Arc<probe::Control>,
    publication: Mutex<()>,
    connecting: std::sync::atomic::AtomicBool,
    refresh_requested: Mutex<bool>,
    refresh_wake: std::sync::Condvar,
    account_refreshes: Mutex<std::collections::BTreeSet<String>>,
    /// The account list and the switch decision (fill-first). `source` and `snapshot` above
    /// are Account 1's, exactly as before; every added account has its own pair here.
    pub accounts: std::sync::Arc<crate::claude_accounts::Accounts>,
    extra: Mutex<BTreeMap<String, AccountReader>>,
    /// Notices about work actually being held, delivered once in the conversation.
    notes: Mutex<std::collections::VecDeque<String>>,
    /// Rich's lines about ACCOUNTS (round 18): the one-time suggestion of a second account
    /// (`nudge`) and every account close to its week (`bothNear`), each with its kind, so the
    /// conversation can draw the buttons round 18 puts under them (`note_accounts`).
    account_notes: Mutex<std::collections::VecDeque<(String, String)>>,
    was_held: std::sync::atomic::AtomicBool,
    /// When leases and agent dispatches started, for the EXPECTED rise (answer 10).
    starts: Mutex<std::collections::VecDeque<u64>>,
    /// How many of Rich's agents were working at the last count (`set_agents_working`, the
    /// desktop shell's count of the provider's own launch rows): round 16's "15 agents
    /// reading at once" and "3 agents are holding their place".
    agents_working: std::sync::atomic::AtomicUsize,
    /// The webview's offset from UTC in minutes (`set_utc_offset`), so a line can say a clock
    /// time ("until 2:17 AM", round 16). The webview is the only layer that knows what local
    /// means; until it has said, a line says the span instead.
    utc_offset_minutes: Mutex<Option<i32>>,
    /// The test cut-off this app was launched with (`test_weekly_cutoff`, weekly-switch plan
    /// §4): one account and its weekly point. `None` in every ordinary launch.
    weekly_cutoff: Option<(String, f64)>,
    /// Each account's token reader and its learned episodes (`tokens::Track`).
    tokens: Mutex<BTreeMap<String, tokens::Track>>,
    /// Account 1's Claude Code folder, whose transcripts are its token use: the app's own
    /// (`CLAUDE_CONFIG_DIR`, else `~/.claude`), set only by the desktop entrypoint so tests and
    /// simulations never read the developer's transcripts. Added accounts use their folder.
    transcripts_one: Option<PathBuf>,
    /// When the transcripts were last read (`track_tokens`).
    scanned_at: std::sync::atomic::AtomicU64,
    /// The token use every lease of the app streamed, by account (`tokens::Sink`), taken into
    /// each account's track at every token scan. The shell gives it to each lease it starts.
    sink: std::sync::Arc<tokens::Sink>,
    /// **The API-equivalent token spend** (§118, `crate::spend`): every request on every
    /// account's transcripts and every lease's stream, counted once and priced. The leases'
    /// requests reach it from `sink` at every token scan; the transcripts are read when the
    /// screen asks (`spend_view`, `spend_live`) and once after launch.
    spend: std::sync::Arc<crate::spend::ledger::Ledger>,
}

/// The shortest gap between two transcript reads from the monitor's one-second tick.
pub const TOKEN_SCAN_MS: u64 = 10_000;

/// Every account's learned weekly episodes (`tokens::Episode`), kept across launches so the
/// token speed does not start from nothing at every launch.
pub const TOKEN_POINTS_FILE: &str = "claude-token-points.json";
const FABLE_TOKEN_POINTS_FILE: &str = "claude-fable-token-points.json";

/// The gate appends one line per agent dispatch here (`gate.rs`); the service counts them.
pub const DISPATCH_LOG: &str = "agent-dispatches.log";

/// Every usage reading the app takes, one JSON line each, oldest first (`Service::record_reading`).
pub const READINGS_LOG: &str = "engine-state/claude-quota-readings.jsonl";
/// About 30,000 readings; the file then moves to `.1` and a new one starts.
const READINGS_MAX_BYTES: u64 = 8 << 20;

/// An added account's own probe and its last reading. The probe has its own lock, as
/// Account 1's `source` does, so a read holds it and never the map (hunt part 1 v3,
/// finding 48: it used to be swapped out of the map for the read, and an overlapping
/// refresh read that account with the placeholder, which is Account 1's reader).
type AccountReader = (std::sync::Arc<Mutex<Box<dyn Source>>>, Snapshot);
type LimitProgress = dyn Fn(&str, Option<&str>) + Send + Sync;

/// Show progress only while waiting. A saved chat line could follow the replayed answer.
struct LimitProbe {
    bin: std::sync::Arc<Mutex<PathBuf>>,
    progress: Box<LimitProgress>,
}

/// Windows a lease streamed, and when they were observed (epoch ms).
pub type StreamedReading = (Vec<Window>, u64);

impl Service {
    /// A headless diagnostic shares the provider budget without opening the
    /// desktop's state, approval ledger or transcript readers.
    pub fn open_shared_reader(data_dir: &Path) -> io::Result<Self> {
        let mut service = Self::open(data_dir)?;
        service.usage_root = terminal::data_dir().map_err(io::Error::other)?;
        Ok(service)
    }

    /// The same executable as the monitor, including a first-run installation.
    pub fn with_limit_probe(
        mut self, bin: std::sync::Arc<Mutex<PathBuf>>,
        progress: impl Fn(&str, Option<&str>) + Send + Sync + 'static,
    ) -> Self {
        self.limit_probe = Some(LimitProbe { bin, progress: Box::new(progress) });
        self
    }

    /// Production desktop entrypoint. Tests and simulations keep `open` isolated.
    pub fn open_account_wide(data_dir: &Path) -> io::Result<Self> {
        let reset_dir = terminal::data_dir().map_err(io::Error::other)?;
        let mut service = Self::open_with_reset_dir(data_dir, &reset_dir)?;
        let nonempty = |k: &str| std::env::var_os(k).filter(|v| !v.is_empty()).map(PathBuf::from);
        service.transcripts_one = nonempty("CLAUDE_CONFIG_DIR").or_else(|| nonempty("HOME").map(|h| h.join(".claude")));
        // Every account's chats in Account 1's records folder (`Accounts::share_records`): an
        // account that could not be linked keeps its records where they are, and the app starts.
        if let Some(home) = &service.transcripts_one {
            if let Err(error) = service.accounts.share_records(home) {
                eprintln!("[richos] claude accounts: an account's chats could not be moved to the shared records folder ({error})");
            }
        }
        Ok(service)
    }
    fn open_with_reset_dir(data_dir: &Path, reset_dir: &Path) -> io::Result<Self> {
        let mut service = Self::open(data_dir)?;
        service.resets = resets::Service::new(reset_dir);
        service.usage_root = reset_dir.to_path_buf();
        service.resets.import_legacy(data_dir).map_err(io::Error::other)?;
        service.publish()?;
        Ok(service)
    }
    pub fn open(data_dir: &Path) -> io::Result<Self> {
        let policy_path = data_dir.join("claude-quota-policy.json");
        let policy = match fs::read(&policy_path) {
            Ok(bytes) => {
                let p: Policy = serde_json::from_slice(&bytes).map_err(io::Error::other)?;
                p.validate().map_err(io::Error::other)?;
                p
            }
            // A fresh install: round 18 calls Pause "The default. Never longer than 5 hours.",
            // so the pause is on until the person releases it (walk of nightly 41, D13).
            Err(e) if e.kind() == io::ErrorKind::NotFound => Policy { enabled: true, ..Policy::default() },
            Err(e) => return Err(e),
        };
        let control = std::sync::Arc::new(probe::Control::default());
        // A missing or unreadable file is no episodes yet: the figures are learned again.
        let learned: BTreeMap<String, Vec<tokens::Episode>> = fs::read(data_dir.join(TOKEN_POINTS_FILE)).ok()
            .and_then(|bytes| serde_json::from_slice(&bytes).ok()).unwrap_or_default();
        let fable_learned: BTreeMap<String, Vec<tokens::Episode>> = fs::read(data_dir.join(FABLE_TOKEN_POINTS_FILE)).ok()
            .and_then(|bytes| serde_json::from_slice(&bytes).ok()).unwrap_or_default();
        let mut token_tracks: BTreeMap<_, _> = learned.into_iter().map(|(id, entries)| (id, tokens::Track::with_episodes(entries))).collect();
        for (id, episodes) in fable_learned {
            token_tracks.entry(id).or_default().fable.entries = episodes;
        }
        let service = Self {
            credits: credits::Store::open(data_dir),
            resets: resets::Service::new(data_dir),
            last_reset_marker: Mutex::new(None),
            published_reset_view: Mutex::new(None),
            fable_switch: Mutex::new(gate::read_json(&data_dir.join("claude-fable-switch.json")).unwrap_or_default()),
            source: Mutex::new(Box::new(probe::ClaudeSource::controlled(control.clone()))),
            snapshot: Mutex::new(Snapshot::default()),
            limit_probe: None,
            usage_root: data_dir.to_path_buf(),
            usage_stores: Mutex::new(BTreeMap::new()),
            policy: Mutex::new(policy),
            policy_path,
            cwd: data_dir.to_path_buf(),
            control,
            publication: Mutex::new(()),
            connecting: std::sync::atomic::AtomicBool::new(false),
            refresh_requested: Mutex::new(true),
            refresh_wake: std::sync::Condvar::new(),
            account_refreshes: Mutex::new(std::collections::BTreeSet::new()),
            accounts: std::sync::Arc::new(crate::claude_accounts::Accounts::open(data_dir)?),
            extra: Mutex::new(BTreeMap::new()),
            notes: Mutex::new(std::collections::VecDeque::new()),
            account_notes: Mutex::new(std::collections::VecDeque::new()),
            was_held: std::sync::atomic::AtomicBool::new(false),
            starts: Mutex::new(std::collections::VecDeque::new()),
            agents_working: std::sync::atomic::AtomicUsize::new(0),
            utc_offset_minutes: Mutex::new(None),
            weekly_cutoff: test_weekly_cutoff(),
            tokens: Mutex::new(token_tracks),
            transcripts_one: None,
            scanned_at: std::sync::atomic::AtomicU64::new(0),
            sink: std::sync::Arc::new(tokens::Sink::default()),
            spend: std::sync::Arc::new(crate::spend::ledger::Ledger::open(&data_dir.join("spend"))),
        };
        service.publish()?;
        Ok(service)
    }
    fn publish(&self) -> io::Result<()> {
        let _serial = self.publication.lock().unwrap();
        let mut view = self.view();
        self.track_credit_session(&mut view.api_credits)?;
        atomic_write(&self.cwd.join("engine-state/claude-quota.json"), &view)?;
        *self.published_reset_view.lock().unwrap() = Some(view.resets);
        Ok(())
    }
    fn publish_reset_view(&self) {
        let mut view = self.resets.view();
        view.weekly_used = None;
        view.weekly_resets_at = None;
        let changed = self.published_reset_view.lock().unwrap().as_ref() != Some(&view);
        if changed {
            if let Err(error) = self.publish() {
                eprintln!("[richos] quota snapshot: {error}");
            }
        }
    }
    /// **Every reading, kept** (Otto's trace of 2026-10-29 09:50Z): `claude-quota.json` holds
    /// only the latest reading, so the readings of 09:30-09:48Z could not be recovered. Each
    /// reading is appended here as one JSON line, at the three places readings are made and
    /// nowhere else: Account 1's probe (`refresh_windows`), each added account's
    /// (`refresh_accounts`) and each reading a lease streamed (`before_turn`). A line is never
    /// rewritten. At `READINGS_MAX_BYTES` the file moves to `<file>.1`, replacing the one
    /// before, so it cannot grow without end on a user's disk. Best effort: a reading is used
    /// whether or not it could be written down.
    fn record_reading(&self, account: &str, source: &str, reading: Result<&[Window], ReadError>, observed: u64) {
        use std::io::Write;
        let mut line = serde_json::json!({ "at": observed, "account": account, "source": source });
        match reading {
            Ok(windows) => line["windows"] = serde_json::json!(windows),
            Err(error) => line["error"] = serde_json::json!(format!("{error:?}")),
        }
        let path = self.cwd.join(READINGS_LOG);
        // The same lock as the published reading: one writer at a time, so a move to `.1`
        // never races another reading's append.
        let _serial = self.publication.lock().unwrap();
        let written = (|| -> io::Result<()> {
            if let Some(parent) = path.parent() { fs::create_dir_all(parent)?; }
            if fs::metadata(&path).is_ok_and(|m| m.len() >= READINGS_MAX_BYTES) {
                fs::rename(&path, path.with_extension("jsonl.1"))?;
            }
            let mut file = fs::OpenOptions::new().create(true).append(true).open(&path)?;
            file.write_all(format!("{line}\n").as_bytes())
        })();
        if let Err(error) = written {
            eprintln!("[richos] quota reading history: {error}");
        }
    }
    pub fn view(&self) -> View {
        self.view_at(crate::util::now_millis())
    }
    /// An empty New Chat is speculative. Use only a current reading for the subscription
    /// a lease would actually use. Never probe sign-in, refresh or spend API credits here.
    /// Someone who is `writing` is about to send, so the rule is the one Send has: only a hold,
    /// a reached limit or a signed-out account stops it. A missing, old or expired reading
    /// must not leave the whole start of Claude Code for after Send.
    pub fn can_prepare_draft(&self, writing: bool) -> bool {
        let now = crate::util::now_millis();
        let view = self.view_at(now);
        let account = self.lease_account();
        let current = view.signed_in == Some(true) && view.state == State::Fresh && !view.windows.is_empty()
            && view.windows.iter().all(|w| w.used_percent < 100. && w.resets_at.is_none_or(|at| at > now));
        (current || writing && view.signed_in != Some(false))
            && view.in_use.is_some_and(|shown| shown.id == account.id)
            && view.moving.is_none() && view.api_credits.selected.is_none()
            && view.admission.allows_work() && view.held_until.is_none()
            && self.accounts.limited_until(&account.id).is_none_or(|until| until <= now)
            && view.accounts.iter().all(|a| !a.in_use || a.exhausted_until.is_none())
    }

    /// Wake the desktop reader at a new-session boundary without blocking the
    /// session's launch or Stop controls on provider I/O. Bursts coalesce.
    pub fn request_refresh(&self) {
        *self.refresh_requested.lock().unwrap() = true;
        self.refresh_wake.notify_one();
    }
    fn request_account_refresh(&self, id: &str) {
        if id != crate::claude_accounts::ACCOUNT_ONE {
            self.account_refreshes.lock().unwrap().insert(id.into());
        }
        self.request_refresh();
    }
    /// The desktop monitor consumes this signal before applying the normal TTL.
    /// Startup begins signaled, even when automatic pausing is disabled.
    pub fn wait_for_refresh(&self, timeout: std::time::Duration) -> bool {
        let (mut requested, _) = self.refresh_wake.wait_timeout_while(
            self.refresh_requested.lock().unwrap(), timeout, |requested| !*requested,
        ).unwrap();
        std::mem::take(&mut *requested)
    }
    /// The test cut-off of `account`, if the app was launched with one for it.
    fn cutoff(&self, account: &str) -> Option<f64> {
        self.weekly_cutoff.as_ref().filter(|(id, _)| id == account).map(|(_, percent)| *percent)
    }
    /// [`Self::view`] as at `now`, which may be later than the clock: what ends by then has ended.
    pub(crate) fn view_at(&self, now: u64) -> View {
        let policy = self.policy.lock().unwrap().clone();
        let in_use = self.accounts.in_use();
        // **The account the work actually runs on** (Rich, 2026-10-29): the account in use
        // once everything has moved to it, and until then the account the work is still on
        // (`Accounts::running_on`). The CEO saw "Switching to Home" with Home listed first
        // while every worker still spent Work, and switched by hand.
        let moving = self.accounts.moving();
        let shown = self.accounts.running_on();
        let cutoff = self.cutoff(&shown.id);
        let fable_enabled = self.fable_switch.lock().unwrap().enabled;
        // The top-level reading is that account, so every existing reader keeps describing the
        // subscription the work is actually running on. The gate judges each call on its own
        // account's row (`gate::decide`), never on this one alone.
        let mut view = if shown.id == crate::claude_accounts::ACCOUNT_ONE {
            self.snapshot.lock().unwrap().view_with(policy.clone(), cutoff, now, fable_enabled)
        } else {
            match self.extra.lock().unwrap().get(&shown.id) {
                Some((_, snapshot)) => snapshot.view_with(policy.clone(), cutoff, now, fable_enabled),
                None => Snapshot::default().view(policy.clone(), now),
            }
        };
        let mut readings = self.observed_readings();
        view.fable_switch = self.fable_view_for(shown.id.clone(), readings.get(&shown.id), now);
        apply_fable_capacity(&mut readings, fable_enabled);
        // Every account being left for its week (plan §1), with one account too, unless that
        // one account has automatic pause off: then nothing acts before 100%, as the fast-use
        // alert says. With two or more the weekly switch acts
        // whatever the pause setting says.
        view.leaving = if self.accounts.count() <= 1 && !policy.enabled { Vec::new() } else {
            self.accounts.list().into_iter()
                .filter(|account| readings.get(&account.id).is_some_and(|r| r.leaving(now)))
                .map(|account| account.id).collect()
        };
        view.resets = self.resets.view_at(now);
        // **The reset record's weekly figure is not the account in use's** (richos-hq
        // follow-ups.md, 7fed0bef). The record is shared by every app and terminal on this Mac
        // and refreshed under Account 1's sign-in (`resets.rs` `update`), so on 2026-10-28 this
        // file said `resets.weeklyUsed: 99` (Home) beside a top level of 10 (Work, in use), and a
        // lead deferred work on the 99. The weekly figures are the top-level windows' alone; the
        // record keeps its own copy for the prepared reset action (`prepared_action_due`).
        view.resets.weekly_used = None;
        view.resets.weekly_resets_at = None;
        // The account the figures above are, which during a move is the one the work is still
        // on (`shown`), not the one it is moving to: naming `in_use` there would put Home's name
        // beside Work's figures, the wrong-account reading this field exists to end.
        view.in_use = Some(InUse { id: shown.id.clone(), label: shown.label.clone() });
        view.at_threshold = self.accounts.at_threshold();
        if self.accounts.count() > 1 {
            view.accounts = self.accounts.list().into_iter().map(|account| {
                let account_view = if account.id == crate::claude_accounts::ACCOUNT_ONE {
                    self.snapshot.lock().unwrap().view(policy.clone(), now)
                } else {
                    self.extra.lock().unwrap().get(&account.id).map(|(_, s)| s.view(policy.clone(), now))
                        .unwrap_or_else(|| Snapshot::default().view(policy.clone(), now))
                };
                let reading = readings.get(&account.id);
                let exhausted = crate::claude_accounts::gone(
                    reading.unwrap_or(&Reading::default()), view.at_threshold,
                    policy.line(), self.accounts.limited_until(&account.id), now);
                let weekly_point = reading.and_then(|r| r.windows.iter().find(|w| w.id == "seven_day")
                    .map(|w| r.weekly_point(w)));
                crate::claude_accounts::AccountView {
                    in_use: account.id == shown.id,
                    working: self.accounts.working_on(&account.id),
                    id: account.id,
                    label: account.label,
                    windows: account_view.windows,
                    checked_at: account_view.checked_at,
                    provider_checked_at: account_view.provider_checked_at,
                    exhausted_until: exhausted.map(|(_, until)| until),
                    message: account_view.message,
                    signed_in: account_view.signed_in,
                    weekly_point,
                    speeds: account_view.speeds,
                    weekly_pause_points: account_view.weekly_pause_points,
                    fable_estimated_used: account_view.fable_estimated_used,
                    pre_hold: account_view.pre_hold,
                    empty_at: account_view.empty_at,
                }
            }).collect();
            view.moving = moving;
            view.held_until = self.accounts.held_until(&readings, policy.line(), now);
            // The card after a switch, only once the switch has happened for every session
            // (`Accounts::switch_pending`): nightly 65 showed "Rich switched to Home ... the
            // team carried on" while Stu's job still ran on Work.
            let pending = self.accounts.switch_pending();
            view.last_switch = self.accounts.last_switch().filter(|_| !pending);
            if let Some(until) = view.held_until {
                view.admission = Admission::Held { resets_at: until };
                // Keep work held until room is confirmed.
                view.release = None;
            }
        }
        view.agents_working = self.agents_working.load(std::sync::atomic::Ordering::SeqCst);
        view.changes = self.accounts.changes();
        // Recent changes' "Rich switched to ..." row waits for the same moment.
        if self.accounts.switch_pending() {
            if let Some(at) = view.changes.iter().rposition(|change| change.kind == "switched") {
                view.changes.remove(at);
            }
        }
        view.nudge = self.accounts.nudge();
        view.notes = self.accounts.notes();
        if self.accounts.count() == 1 && in_use.label != "Account 1" {
            view.first_label = Some(in_use.label);
        }
        view.api_credits = self.credit_status(&readings, now);
        if view.api_credits.selected.is_some() || view.api_credits.remaining_plan.is_some() {
            view.held_until = None;
            view.admission = Admission::Ready;
            view.release = None;
        }
        view
    }

    /// Every account's freshest reading (probe and streamed, merged in its snapshot), with
    /// each window's measured speed. Only accounts that have been read appear.
    fn readings(&self) -> BTreeMap<String, Reading> {
        let mut readings = self.observed_readings();
        apply_fable_capacity(&mut readings, self.fable_switch.lock().unwrap().enabled);
        readings
    }

    fn observed_readings(&self) -> BTreeMap<String, Reading> {
        let mut readings = BTreeMap::new();
        {
            let one = self.snapshot.lock().unwrap();
            if one.checked_at.is_some() {
                readings.insert(crate::claude_accounts::ACCOUNT_ONE.to_string(),
                    one.reading_with(self.cutoff(crate::claude_accounts::ACCOUNT_ONE), crate::util::now_millis()));
            }
        }
        for (id, (_, snapshot)) in self.extra.lock().unwrap().iter() {
            if snapshot.checked_at.is_some() {
                readings.insert(id.clone(), snapshot.reading_with(self.cutoff(id), crate::util::now_millis()));
            }
        }
        readings
    }

    /// **Before EVERY turn** (the CEO's correction, 2026-10-04): merge the reading the lease
    /// on `account` streamed, if any (it is fresher than the five-minute probe), decide on the
    /// freshest readings whether the account in use must be left, and return the account that
    /// is in use now. The caller rotates its lease when that is not `account`; this is a turn
    /// boundary, so rotating is legal.
    pub fn before_turn(&self, account: &str, streamed: Option<StreamedReading>) -> String {
        if let Some((windows, observed)) = streamed.filter(|_| !credits::is_api(account)) {
            self.record_reading(account, "streamed", Ok(&windows), observed);
            if account == crate::claude_accounts::ACCOUNT_ONE {
                self.snapshot.lock().unwrap().observe(&windows, observed);
            } else if let Some((_, snapshot)) = self.extra.lock().unwrap().get_mut(account) {
                snapshot.observe(&windows, observed);
            }
        }
        self.track_tokens();
        self.decide();
        self.note_held();
        self.note_accounts();
        let _best_effort = self.publish();
        self.billing_account().id
    }

    /// [`Self::before_turn`] with `windows` read on `account` at `at`, for an added account too:
    /// its record is made first, as `refresh_accounts` makes it (no probe runs). For tests
    /// outside this module, which cannot reach the records.
    #[cfg(test)]
    pub(crate) fn observe_for_test(&self, account: &str, windows: Vec<Window>, at: u64) -> String {
        if let Some(folder) = self.accounts.list().into_iter().find(|a| a.id == account).and_then(|a| a.folder) {
            self.extra.lock().unwrap().entry(account.to_string()).or_insert_with(|| self.reader(folder));
        }
        self.before_turn(account, Some((windows, at)))
    }

    #[cfg(test)]
    fn age_shared_request_for_test(&self, bin: &Path, account: &str, folder: Option<&Path>) {
        self.usage_store(bin, account, folder).backdate_request(crate::util::now_millis());
    }

    /// A fixture has changed the provider's answer after the scheduled interval.
    #[cfg(test)]
    pub(crate) fn refresh_fixture(&self, bin: &Path) -> View {
        for account in self.accounts.list() {
            self.age_shared_request_for_test(bin, &account.id, account.folder.as_deref());
        }
        self.refresh(bin, true)
    }

    /// **Token use, before every decision** (`tokens`): take what the app's own leases streamed
    /// on each account (`tokens::Sink`) and what its transcripts gained (Claude Code used
    /// outside the app), give its freshest weekly reading to its track (an episode may close:
    /// tokens per point are learned from it), and set its token speed from the last minute.
    /// True when a token speed changed.
    fn track_tokens(&self) -> bool {
        let now = crate::util::now_millis();
        self.scanned_at.store(now, std::sync::atomic::Ordering::SeqCst);
        let streamed = self.sink.take();
        // The leases' requests into the spend ledger too: nothing else holds them (§118).
        self.spend.add(self.sink.take_for_spend(), now);
        self.spend.save(now, false);
        let (mut learned_weekly, mut learned_fable, mut moved) = (false, false, false);
        // What a lease streamed is its account's, wherever its transcript is (every account's
        // chats share one records folder, `claude_accounts::RECORDS`): taken first, and out of
        // any other account's track that read it from that folder before the stream arrived.
        {
            let mut tracks = self.tokens.lock().unwrap();
            for (account, found) in &streamed {
                for (id, track) in tracks.iter_mut() {
                    if id != account { track.forget(&found.id); }
                }
                tracks.entry(account.clone()).or_default().add_use(found);
            }
        }
        let readers = self.record_readers();
        for account in self.accounts.list() {
            let one = account.id == crate::claude_accounts::ACCOUNT_ONE;
            let weeks = |s: &Snapshot| {
                let weekly = s.windows.iter().find(|w| w.id == "seven_day").cloned().zip(s.checked_at);
                let fable = s.windows.iter().find(|w| fable::is_window(&w.id) && w.resets_at.is_some_and(|at| at > now))
                    .and_then(|w| s.window_observed_at.get(&w.id).map(|at| (w.clone(), *at)));
                (weekly, fable)
            };
            let (weekly, fable) = if one { weeks(&self.snapshot.lock().unwrap()) }
                else { self.extra.lock().unwrap().get(&account.id).map(|(_, s)| weeks(s)).unwrap_or_default() };
            let (speed, since, estimate) = {
                let mut tracks = self.tokens.lock().unwrap();
                // A records folder is read once, by its first account (Account 1's: Claude Code
                // used outside the app is the terminal's, on its sign-in), and a message another
                // account's lease streamed stays that account's.
                if let Some(folder) = readers.get(&account.id) {
                    let others: std::collections::HashSet<String> = tracks.iter()
                        .filter(|(id, _)| **id != account.id).flat_map(|(_, t)| t.ids()).collect();
                    let observed = fable.as_ref().map(|(_, at)| *at);
                    tracks.entry(account.id.clone()).or_default().scan_except(folder, now, observed, &others);
                }
                let track = tracks.entry(account.id.clone()).or_default();
                let since = weekly.as_ref().map_or(0., |(_, at)| track.points_since(*at, now));
                let estimate = if let Some((window, at)) = fable {
                    learned_fable |= track.reading(&window, at, now);
                    track.fable_estimate(at, now)
                } else {
                    track.clear_fable_observation();
                    None
                };
                if let Some((window, at)) = weekly { learned_weekly |= track.reading(&window, at, now); }
                (track.speed(now), since, estimate)
            };
            let mut set = |s: &mut Snapshot| {
                moved |= s.token_speed != Some(speed) || s.since_reading != since || s.fable_estimate != estimate;
                s.token_speed = Some(speed);
                s.since_reading = since;
                s.fable_estimate = estimate;
            };
            if one { set(&mut self.snapshot.lock().unwrap()); }
            else if let Some((_, snapshot)) = self.extra.lock().unwrap().get_mut(&account.id) { set(snapshot); }
        }
        for (learned, file) in [(learned_weekly, TOKEN_POINTS_FILE), (learned_fable, FABLE_TOKEN_POINTS_FILE)] {
            if !learned { continue; }
            let episodes: BTreeMap<String, Vec<tokens::Episode>> = self.tokens.lock().unwrap().iter()
                .map(|(id, track)| {
                    let series = if file == FABLE_TOKEN_POINTS_FILE { &track.fable } else { &track.weekly };
                    (id.clone(), series.entries.clone())
                }).collect();
            if let Err(error) = atomic_write(&self.cwd.join(file), &episodes) {
                eprintln!("[richos] quota: the tokens per point could not be kept ({error})");
            }
        }
        moved
    }

    /// **Every account used up** (round 16): said once when the hold begins, naming the account
    /// that comes back first, why, and in how long. Said again only after the hold has ended.
    fn note_held(&self) {
        let pause = self.policy.lock().unwrap().line();
        let now = crate::util::now_millis();
        let readings = self.readings();
        let held = self.accounts.held(&readings, pause, now)
            .filter(|_| self.view().unread_accounts().next().is_none())
            .filter(|_| !credits::is_api(&self.billing_account().id));
        let was = self.was_held.swap(held.is_some(), std::sync::atomic::Ordering::SeqCst);
        let Some((label, why, until)) = held else { return };
        if was { return; }
        // Round 16: "Every account is used up. 3 agents are holding their place until 2:17 AM,
        // when Home's window resets, the soonest." The clock time needs the webview's offset;
        // before it has said one, the span is said instead.
        let back = match why {
            crate::claude_accounts::Gone::Limit => "usage limit lifts",
            crate::claude_accounts::Gone::Weekly(_) | crate::claude_accounts::Gone::FiveHour(_)
            | crate::claude_accounts::Gone::Fable { .. } => "window resets",
        };
        let who = match self.agents_working.load(std::sync::atomic::Ordering::SeqCst) {
            0 => "Agents hold their place".to_string(),
            1 => "1 agent is holding its place".to_string(),
            n => format!("{n} agents are holding their place"),
        };
        let offset = *self.utc_offset_minutes.lock().unwrap();
        self.notes.lock().unwrap().push_back(match offset {
            Some(offset) => format!("Every account is used up. {who} until {}, when {label}'s {back}, the soonest.",
                clock(until, offset, now)),
            None => format!("Every account is used up. {who} until {label}'s {back} in {}, the soonest.",
                words(until.saturating_sub(now))),
        });
    }

    /// **How many of Rich's agents are working**, as the desktop shell last counted them (the
    /// provider's own native task frames). Said in the
    /// settings view and the every-account-used-up line; 0 leaves the count out.
    pub fn set_agents_working(&self, count: usize) {
        self.agents_working.store(count, std::sync::atomic::Ordering::SeqCst);
    }

    /// **The webview's offset from UTC**, minutes east positive (`-getTimezoneOffset()`), so
    /// Rich's lines can say a clock time. The caller's, never read from a timezone here.
    pub fn set_utc_offset(&self, minutes: i32) {
        *self.utc_offset_minutes.lock().unwrap() = Some(minutes);
        self.accounts.set_utc_offset(minutes);
    }

    /// **Rich's lines about accounts, for someone who is not technical** (round 18, richos-hq
    /// `design/mockups/rounds/round-18/`; the CEO 2026-10-06, feedback item 9: "Non-technical
    /// users should also be able to take advantage of the multi-account setup").
    /// - **The suggestion, once ever** (`one-nudge`): one account, at
    ///   [`crate::claude_accounts::NUDGE_WEEKLY_PERCENT`] of its week. Most people will
    ///   discover a second account here; the buttons are drawn under it by the conversation.
    /// - **Every account close to its week** (`both-near-chat`): each at
    ///   [`crate::claude_accounts::NEAR_WEEKLY_PERCENT`] or more. Said once while that lasts.
    ///
    /// Round 18's "At today's pace, both run out in about 7 hours" is a fixture in the mockup
    /// (its NOTES.md, "Limits"); nothing here measures a pace across accounts, so the line says
    /// what happens when they run out and not when.
    fn note_accounts(&self) {
        use crate::claude_accounts::{NEAR_WEEKLY_PERCENT, NUDGE_WEEKLY_PERCENT};
        let now = crate::util::now_millis();
        let readings = self.readings();
        let offset = *self.utc_offset_minutes.lock().unwrap();
        let week = |id: &str| readings.get(id)
            .and_then(|r| r.windows.iter().find(|w| w.id == "seven_day").cloned());
        let list = self.accounts.list();
        if list.len() == 1 {
            let Some(w) = week(&list[0].id) else { return };
            if w.used_percent < NUDGE_WEEKLY_PERCENT { return; }
            match self.accounts.say_once("nudge", now) {
                Ok(true) => {}
                Ok(false) => return,
                Err(error) => { eprintln!("[richos] claude accounts: the suggestion could not be recorded ({error})"); return; }
            }
            let fresh = w.resets_at.filter(|t| *t > now)
                .map(|t| format!(" It is fresh again {}. If it runs out before then, the team pauses until it is.", when_long(t, offset, now)))
                .unwrap_or_default();
            self.account_notes.lock().unwrap().push_back(("nudge".into(), format!(
                "Your Claude account has used **{}%** of this week's limit.{fresh}\n\n\
                 If you have a second Claude account, for example one for work, I can switch to it \
                 when this one is nearly full, so the team keeps working.", w.used_percent.floor())));
            return;
        }
        // Every account has a reading and is close to its week. Ordered as the sheet orders
        // them: the one in use first, then by when its week is fresh again.
        let in_use = self.accounts.in_use().id;
        let mut near: Vec<(String, Window)> = Vec::new();
        for account in &list {
            match week(&account.id) {
                Some(w) if w.used_percent >= NEAR_WEEKLY_PERCENT => near.push((account.label.clone(), w)),
                _ => {
                    if let Err(error) = self.accounts.clear_both_near() { eprintln!("[richos] claude accounts: {error}"); }
                    return;
                }
            }
        }
        match self.accounts.say_once("bothNear", now) {
            Ok(true) => {}
            Ok(false) => return,
            Err(error) => { eprintln!("[richos] claude accounts: the line could not be recorded ({error})"); return; }
        }
        let first = list.iter().position(|a| a.id == in_use).unwrap_or(0);
        let lead = near.remove(first);
        near.sort_by_key(|(_, w)| w.resets_at.unwrap_or(u64::MAX));
        near.insert(0, lead);
        let all = if near.len() == 2 { "both of your Claude accounts are".to_string() } else { format!("all {} of your Claude accounts are", near.len()) };
        let figures: Vec<String> = near.iter().enumerate()
            .map(|(i, (label, w))| if i == 0 { format!("{label} has used {}%", w.used_percent.floor()) } else { format!("{label} {}%", w.used_percent.floor()) })
            .collect();
        let figures = match figures.split_last() {
            Some((last, rest)) if !rest.is_empty() => format!("{} and {last}", rest.join(", ")),
            _ => figures.join(""),
        };
        let back = near.iter().filter_map(|(label, w)| w.resets_at.filter(|t| *t > now).map(|t| (label, t))).min_by_key(|(_, t)| *t);
        let then = match back {
            Some((label, t)) => format!("When they run out, the team pauses until {label} is fresh again {}. Nothing is lost.", when_long(t, offset, now)),
            None => "When they run out, the team pauses until one of them is fresh again. Nothing is lost.".to_string(),
        };
        self.account_notes.lock().unwrap().push_back(("bothNear".into(), format!(
            "Heads up: {all} close to their weekly limit. {figures}.\n\n{then} \
             If you have another Claude account, add it and the team keeps going.")));
    }

    /// Rich's lines about accounts (`note_accounts`), each `(kind, text)`, taken once by whoever
    /// says them in the conversation; the caller records the turn with
    /// [`crate::claude_accounts::Accounts::noted`].
    pub fn take_account_notes(&self) -> Vec<(String, String)> {
        self.account_notes.lock().unwrap().drain(..).collect()
    }

    /// Rich's other quota lines, each taken once by whoever says it in the conversation.
    pub fn take_notes(&self) -> Vec<String> {
        self.notes.lock().unwrap().drain(..).collect()
    }

    /// **A lease was started** (the shell's lease factory, conversation or work). Several
    /// within a minute is an EXPECTED rise (plan §15 answer 10): checking goes to the fast
    /// interval now, before any jump is measured.
    pub fn lease_started(&self) {
        self.started(&[crate::util::now_millis()]);
    }

    fn started(&self, at: &[u64]) {
        let now = crate::util::now_millis();
        let expected = {
            let mut starts = self.starts.lock().unwrap();
            starts.extend(at.iter().copied());
            while starts.front().is_some_and(|t| *t + EXPECTED_RISE_WINDOW_MS < now) { starts.pop_front(); }
            starts.len() >= EXPECTED_RISE_STARTS
        };
        if expected {
            self.starts.lock().unwrap().clear();
            let until = Some(now + EXPECTED_RISE_MS);
            let in_use = self.accounts.in_use().id;
            if in_use == crate::claude_accounts::ACCOUNT_ONE {
                self.snapshot.lock().unwrap().rise_until = until;
            } else if let Some((_, snapshot)) = self.extra.lock().unwrap().get_mut(&in_use) {
                snapshot.rise_until = until;
            }
            self.request_refresh();
            let _best_effort = self.publish();
        }
    }

    /// The agent dispatches the gate wrote since the last look (a large parallel job is an
    /// expected rise too). The file is emptied after each look, so it stays small.
    fn take_dispatches(&self) {
        let path = self.cwd.join("engine-state").join(DISPATCH_LOG);
        let Ok(text) = fs::read_to_string(&path) else { return };
        if text.is_empty() { return; }
        let _best_effort = fs::write(&path, b"");
        let at: Vec<u64> = text.lines().filter_map(|l| l.trim().parse().ok()).collect();
        self.started(&at);
    }

    fn update_fable<R>(&self, change: impl FnOnce(&mut fable::State) -> R) -> io::Result<(R, bool)> {
        let mut saved = self.fable_switch.lock().unwrap();
        let mut next = saved.clone();
        let result = change(&mut next);
        if *saved == next {
            return Ok((result, false));
        }
        atomic_write(&self.cwd.join("claude-fable-switch.json"), &next)?;
        *saved = next;
        Ok((result, true))
    }

    pub fn set_fable_switch(&self, enabled: bool) -> io::Result<View> {
        self.set_fable_settings(enabled, None)
    }

    pub fn set_fable_settings(&self, enabled: bool, mode: Option<fable::Mode>) -> io::Result<View> {
        self.update_fable(|state| {
            if let Some(mode) = mode { state.mode = mode; }
            state.set_enabled(enabled, crate::util::now_millis());
        })?;
        self.decide();
        self.publish()?;
        Ok(self.view())
    }

    pub fn mark_fable_conversation(&self, thread: &str) {
        let moved = match self.accounts.last_fable_switch() {
            Some((_, true)) => return,
            Some((moved, false)) => {
                let label = self.accounts.in_use().label;
                Some((moved, label))
            }
            None => None,
        };
        match self.update_fable(|state| {
            if let Some((moved, label)) = moved {
                state.mark_account_move(&moved, &label, crate::util::now_millis());
            }
            state.mark_conversation(thread);
        }) {
            Ok(((), true)) => {
                if let Err(error) = self.publish() { eprintln!("[richos] quota snapshot: {error}"); }
            }
            Ok(_) => {}
            Err(error) => eprintln!("[richos] quota: could not save the conversation marker ({error})"),
        }
    }

    pub fn fable_view(&self) -> fable::View {
        let account = self.accounts.running_on().id;
        let readings = self.observed_readings();
        self.fable_view_for(account.clone(), readings.get(&account), crate::util::now_millis())
    }

    fn fable_view_for(&self, account: String, reading: Option<&Reading>, now: u64) -> fable::View {
        let mut view = self.fable_switch.lock().unwrap().view(Some(account), reading, now);
        if self.accounts.count() >= 2 {
            let first = self.snapshot.lock().unwrap().signed_in == Some(true);
            let others = self.extra.lock().unwrap().values()
                .filter(|(_, snapshot)| snapshot.signed_in == Some(true)).count();
            view.can_use_other_account = usize::from(first) + others >= 2;
            view.account_label = self.accounts.list().into_iter()
                .find(|account| Some(&account.id) == view.account.as_ref()).map(|account| account.label);
        }
        view
    }

    pub fn fable_period(&self, account: &str) -> Option<fable::Period> {
        self.fable_switch.lock().unwrap().period(account, crate::util::now_millis())
    }

    pub fn using_opus_for_fable(&self, account: &str) -> bool {
        self.fable_switch.lock().unwrap().on_opus(account, crate::util::now_millis())
    }

    /// Automatic edits may use Fable only when this account has room in its
    /// included window. Use the same observations and forecast as RichOS.
    pub fn included_fable_available(&self, account: &str) -> bool {
        let readings = self.observed_readings();
        let Some(reading) = readings.get(account) else { return false };
        let now = crate::util::now_millis();
        self.fable_switch.lock().unwrap().week(account, reading, now)
            .is_some_and(|week| week.has_room)
    }

    pub(crate) fn fable_refusal_until(&self, account: &str, now: u64) -> Option<u64> {
        self.fable_switch.lock().unwrap().fable_refusal_until(account, now)
    }

    pub fn fable_limit_reached(
        &self, account: &str, model: Option<crate::config::ModelChoice>, limit: crate::claude_accounts::UsageLimit,
    ) -> bool {
        if credits::is_api(account) || model != Some(crate::config::ModelChoice::Fable) {
            return false;
        }
        let now = crate::util::now_millis();
        let readings = self.observed_readings();
        let reading = readings.get(account);
        if reading.is_none() && self.accounts.limited_until(account).is_some_and(|until| until > now) {
            return false;
        }
        if self.accounts.count() >= 2 && self.update_fable(|state| {
            state.mode == fable::Mode::OtherAccountFirst
                && reading.is_some_and(|r| state.refuse_before_account_choice(account, r, limit, now))
        }).is_ok_and(|(refused, _)| refused) {
            self.decide();
            if let Err(error) = self.publish() { eprintln!("[richos] quota snapshot: {error}"); }
            return self.accounts.in_use().id != account || self.using_opus_for_fable(account);
        }
        let Ok((retry, changed)) = self.update_fable(|state| {
            // Register the refusal before considering a cached low reading.
            // Otherwise this turn could announce both a recovery and a switch.
            state.settle(account, None, now);
            let retry = match reading {
                Some(reading) => state.refused(account, reading, limit, now),
                None => state.refused_before_reading(account, limit, now),
            };
            state.observe(account, reading, now);
            retry
        }) else { return false };
        if changed {
            eprintln!("[richos] quota: Fable usage refusal, trying the model fallback");
            if let Err(error) = self.publish() { eprintln!("[richos] quota snapshot: {error}"); }
        }
        retry
    }

    fn decide(&self) {
        let pause = self.policy.lock().unwrap().line();
        let now = crate::util::now_millis();
        let mut readings = self.observed_readings();
        let (enabled, mode) = {
            let state = self.fable_switch.lock().unwrap();
            (state.enabled, state.mode)
        };
        let mut fable_departure = None;
        let mut settled = false;
        let choose_account = enabled && mode == fable::Mode::OtherAccountFirst && self.accounts.count() >= 2;
        if choose_account {
            let selected = self.update_fable(|state| {
                readings.iter().filter_map(|(id, reading)| {
                    let corrected = state.settle(id, Some(reading), now);
                    let mut week = state.week(id, reading, now)?;
                    week.has_room |= corrected;
                    Some((id.clone(), week))
                }).collect()
            }).and_then(|(weeks, changed)| {
                settled = changed;
                let mut general_capacity = readings.clone();
                apply_fable_capacity(&mut general_capacity, enabled);
                self.accounts.move_for_fable(&general_capacity, &weeks, pause, now, |to| self.request_account_refresh(to))
            });
            match selected {
                Ok(departure) => fable_departure = departure,
                Err(error) => eprintln!("[richos] quota: could not choose the next Fable account ({error})"),
            }
        }
        let account = self.accounts.in_use();
        let changed = match self.update_fable(|state| {
            if enabled && !choose_account {
                // A lease can still be running on an account we have left.
                for (id, reading) in &readings {
                    if id != &account.id { state.settle(id, Some(reading), now); }
                }
            }
            if let Some(leaving) = &fable_departure {
                state.observe_departure(leaving, readings.get(leaving), now);
            }
            state.observe(&account.id, readings.get(&account.id), now);
        }) {
            Ok(((), changed)) => changed,
            Err(error) => {
                eprintln!("[richos] quota: Fable switch state could not be saved ({error})");
                false
            }
        };
        apply_fable_capacity(&mut readings, enabled);
        match self.accounts.evaluate_before_move(&readings, pause, now, |to| self.request_account_refresh(to)) {
            Ok(moved) if moved || fable_departure.is_some() || settled || changed => {
                if let Err(error) = self.publish() { eprintln!("[richos] quota snapshot: {error}"); }
            }
            Ok(_) => {}
            Err(error) => eprintln!("[richos] claude accounts: the switch could not be saved ({error})"),
        }
    }

    /// **The backstop**: a turn on `account` was refused by a usage limit anyway.
    pub fn limit_reached(&self, account: &str, resets_at: Option<u64>) -> crate::claude_accounts::AfterLimit {
        let pause = self.policy.lock().unwrap().line();
        self.request_refresh();
        if credits::is_api(account) { return crate::claude_accounts::AfterLimit::NoRoom; }
        let outcome = self.accounts.limit_reached_before_move(account, resets_at, &self.readings(), pause,
            crate::util::now_millis(), |to| self.request_account_refresh(to))
            .unwrap_or(crate::claude_accounts::AfterLimit::NoRoom);
        if let Err(error) = self.publish() { eprintln!("[richos] quota snapshot: {error}"); }
        if self.billing_account().id != account {
            crate::claude_accounts::AfterLimit::Continue
        } else { outcome }
    }

    /// A refused turn can still move when another account has not reported yet.
    /// Join its reader off the turn thread. Identity lookup, an in-flight request
    /// and all alternatives share one deadline. A late answer still feeds the monitor.
    pub(crate) fn recover_limit(
        self: &std::sync::Arc<Self>, thread: &str, account: &str, resets_at: Option<u64>, mut say: impl FnMut(&str),
    ) -> crate::claude_accounts::AfterLimit {
        use crate::claude_accounts::{AfterLimit, ACCOUNT_ONE};
        use std::time::Instant;
        let outcome = self.limit_reached(account, resets_at);
        if outcome == AfterLimit::Continue || credits::is_api(account) { return outcome; }
        let Some(probe) = &self.limit_probe else { return outcome };
        let deadline = Instant::now() + probe::DEADLINE;
        let view = self.view();
        // A monitor read may have completed since the refusal was recorded.
        if view.held_until.is_none() && !view.accounts.is_empty() { self.decide(); }
        for other in view.unread_accounts() {
            if self.is_shutdown() || Instant::now() >= deadline || self.billing_account().id != account { break; }
            if other.id == account { continue; }
            (probe.progress)(thread, Some(&other.label));
            let (done, wait) = std::sync::mpsc::channel();
            let service = self.clone();
            let id = other.id.clone();
            let bin = probe.bin.clone();
            std::thread::spawn(move || {
                let bin = bin.lock().unwrap().clone();
                // Retry an inconclusive sign-in lookup now. Only a verified identity
                // can claim a slot, still subject to the shared provider backoff.
                service.usage_stores.lock().unwrap().retain(|key, (_, store, _)| key != &id || store.verified());
                if id == ACCOUNT_ONE {
                    service.refresh_windows(&bin, true);
                } else {
                    service.read_added_accounts(&bin, true, Some(&id));
                }
                let _turn_still_waiting = done.send(());
            });
            let received = wait.recv_timeout(deadline.saturating_duration_since(Instant::now())).is_ok();
            (probe.progress)(thread, None);
            self.decide();
            let unread = self.view().unread_accounts().any(|a| a.id == other.id);
            eprintln!("[richos] quota limit check: account={} received={received} unread={unread}", other.id);
            if unread { say(&format!("RichOS couldn’t check usage for {}.", other.label)); }
        }
        if self.billing_account().id != account { AfterLimit::Continue } else { outcome }
    }

    /// The folder a lease on the account in use runs under, and that account's id.
    pub fn lease_account(&self) -> crate::claude_accounts::Account {
        self.accounts.in_use()
    }

    /// Where a lease puts the tokens it streams (`EngineProfile::token_sink`), counted under
    /// the account it runs on.
    pub fn token_sink(&self) -> std::sync::Arc<tokens::Sink> {
        self.sink.clone()
    }

    /// Every account folder whose transcripts are spend: Account 1's only when the desktop
    /// entrypoint set it (`transcripts_one`), as for the token speed, so tests and simulations
    /// never read the developer's history.
    fn spend_folders(&self) -> Vec<PathBuf> {
        self.record_readers().into_values().collect()
    }

    /// **Which account reads each records folder**: every account's folder (Account 1's only
    /// when the desktop entrypoint set it), with a records folder several accounts share
    /// (`claude_accounts::Accounts::share_records`) read once, by the first of them, Account 1
    /// first. Read twice, the shared folder would count every chat on every account.
    fn record_readers(&self) -> BTreeMap<String, PathBuf> {
        let mut accounts = self.accounts.list();
        accounts.sort_by_key(|a| a.id != crate::claude_accounts::ACCOUNT_ONE);
        let (mut seen, mut readers) = (Vec::new(), BTreeMap::new());
        for account in accounts {
            let folder = if account.id == crate::claude_accounts::ACCOUNT_ONE { self.transcripts_one.clone() } else { account.folder };
            let Some(folder) = folder else { continue };
            let records = folder.join(crate::claude_accounts::RECORDS);
            let real = fs::canonicalize(&records).unwrap_or(records);
            if seen.contains(&real) { continue; }
            seen.push(real);
            readers.insert(account.id, folder);
        }
        readers
    }

    /// **Bring the spend up to date** (§118): the leases' requests, then what every account's
    /// transcripts gained (the whole history on the first read). `false` without reading while
    /// another read is under way: the first one reads gigabytes once.
    pub fn spend_update(&self) -> bool {
        let now = crate::util::now_millis();
        self.spend.add(self.sink.take_for_spend(), now);
        self.spend.update(&self.spend_folders(), now)
    }

    /// **The first read never holds a screen** (9.28 GB took 15.97 s on the CEO's Mac): until the
    /// whole history has been read once, a call starts that read on its own thread and answers at
    /// once with `ready: false`, so the screen says it is counting instead of waiting blank. A read
    /// already under way makes this one return at once (`Ledger::update`'s own lock).
    fn spend_catch_up(&self) {
        if self.spend.ready() {
            self.spend_update();
            return;
        }
        let (ledger, sink, folders) = (self.spend.clone(), self.sink.clone(), self.spend_folders());
        std::thread::spawn(move || {
            let now = crate::util::now_millis();
            ledger.add(sink.take_for_spend(), now);
            ledger.update(&folders, now);
        });
    }

    /// The spend screen's snapshot of everything at or after `from` (Unix ms: the webview's local
    /// midnight, Monday or first of the month; 0 for all time).
    pub fn spend_view(&self, from: u64) -> crate::spend::ledger::SpendView {
        // Ready as it was when asked: a first read started now is never reported as done.
        let ready = self.spend.ready();
        self.spend_catch_up();
        crate::spend::ledger::SpendView {
            ready,
            as_of: crate::util::now_millis(),
            price_date: crate::spend::PRICE_DATE,
            totals: self.spend.totals(from),
        }
    }

    /// Dollars of AI power harnessed, all time, AS ALREADY COUNTED: `None` until the whole
    /// history has been read once. It starts no read and waits for none, so the quit may ask
    /// (the openings a user has earned, `src-tauri/src/openings.rs`).
    pub fn spend_all_time_counted(&self) -> Option<f64> {
        self.spend.ready().then(|| self.spend.totals(0).cost)
    }

    /// The spend screen's live line: the agents working at the shell's last count, the latest
    /// request, and how many have been counted ever (more than the snapshot's: Refresh's dot).
    pub fn spend_live(&self) -> crate::spend::ledger::SpendLive {
        let ready = self.spend.ready();
        self.spend_catch_up();
        crate::spend::ledger::SpendLive {
            ready,
            counted: self.spend.counted(),
            agents_working: self.agents_working.load(std::sync::atomic::Ordering::SeqCst),
            last: self.spend.last().as_ref().map(crate::spend::ledger::LastRequest::of),
        }
    }

    /// Add an account. `current` names the account already signed in when this is the second
    /// (round 16: going from one account to two names both); empty keeps its label.
    pub fn add_account(&self, label: &str, current: Option<&str>) -> io::Result<View> {
        if self.accounts.count() == 1 {
            if let Some(current) = current { self.accounts.rename(crate::claude_accounts::ACCOUNT_ONE, current)?; }
        }
        self.accounts.add(label)?;
        self.request_refresh();
        let _best_effort = self.publish();
        Ok(self.view())
    }

    /// **Claude Code's own `auth status` answered for `id`: its record says so** (reviews
    /// rv-20261022T035101Z-dd8cd796-0c4b and rv-20261022T045201Z-01ee03b2-84d0, finding 1).
    /// The one way the app's sign-in checks write the verdict the card reads
    /// (`Snapshot::signed_in`): the startup check (`provider_auth_status`), Account 1's browser
    /// sign-in (`provider_auth_poll`) and an added account's (`claude_account_sign_in_poll`).
    /// `Connected` is signed in and `SignedOut` is signed out; any other answer (`Connecting`,
    /// `Cancelled`, `Failed`, `Unavailable`) says nothing and leaves the record as it was. The
    /// usage reads write the same field themselves (`Snapshot::accept`, `observe`, `empty`).
    /// A changed connection retires usage figures, not the last auth verdict; an added
    /// account's record is made here if no read has made it yet.
    pub fn sign_in_known(&self, id: &str, auth: &crate::provider_auth::AuthState) {
        use crate::provider_auth::AuthState;
        let known = match auth { AuthState::Connected => true, AuthState::SignedOut => false, _ => return };
        let observed = crate::util::now_millis();
        if id == crate::claude_accounts::ACCOUNT_ONE {
            self.snapshot.lock().unwrap().auth_known(known, observed);
        } else if let Some(folder) = self.accounts.folder(id) {
            let mut extra = self.extra.lock().unwrap();
            let (_, snapshot) = extra.entry(id.to_string()).or_insert_with(|| self.reader(folder));
            snapshot.auth_known(known, observed);
        }
        if let Err(error) = self.publish() {
            eprintln!("[richos] quota snapshot: {error}");
        }
    }
    /// Show email reads an auth verdict too. Keep its boolean, never its address or account ID.
    pub fn account_email(&self, bin: &Path, id: &str) -> Result<crate::provider_auth::SignedInAs, AccountEmailError> {
        use crate::provider_auth::{AuthState, SignedInAs};
        let folder = self.accounts.sign_in_folder(id).ok_or(AccountEmailError::MissingAccount)?;
        let answer = crate::provider_auth::signed_in_as(bin, folder.as_deref());
        match &answer {
            SignedInAs::Email { .. } => self.sign_in_known(id, &AuthState::Connected),
            SignedInAs::SignedOut => self.sign_in_known(id, &AuthState::SignedOut),
            SignedInAs::Unknown => {}
        }
        Ok(answer)
    }
    pub fn added_account_connection_changed(&self, id: &str) {
        self.usage_stores.lock().unwrap().remove(id);
        self.extra.lock().unwrap().remove(id);
    }
    /// A used weekly reset ends Account 1's READING (`refresh`), not its sign-in: the account
    /// is still signed in as it was, so the verdict is kept with the new, empty record.
    fn forget_reading(&self) {
        self.source.lock().unwrap().disconnect();
        let mut snapshot = self.snapshot.lock().unwrap();
        *snapshot = Snapshot { signed_in: snapshot.signed_in, ..Snapshot::default() };
    }
    /// An added account's own probe and an empty record, made on first use.
    fn reader(&self, folder: std::path::PathBuf) -> AccountReader {
        (std::sync::Arc::new(Mutex::new(Box::new(probe::ClaudeSource::for_folder(self.control.clone(), folder)) as Box<dyn Source>)),
            Snapshot::default())
    }
    pub fn remove_account(&self, id: &str) -> io::Result<View> {
        if self.credits.connections.lock().unwrap().contains_key(id) && self.accounts.folder(id).is_some() {
            self.set_api_credits(id, None, None)?;
        }
        self.accounts.remove(id)?;
        self.extra.lock().unwrap().remove(id);
        self.usage_stores.lock().unwrap().remove(id);
        self.account_refreshes.lock().unwrap().remove(id);
        let _best_effort = self.publish();
        Ok(self.view())
    }

    /// **He picks the account that drains first** (the CEO 2026-10-06, feedback item 8). Only an
    /// account with a reading and room can be picked: one never read may not be signed in, and
    /// one with no room would be left again before its first turn. The automatic switch at 99%
    /// of the week then works from the account he picked, as from any other (`decide`).
    pub fn use_account_first(&self, id: &str) -> io::Result<View> {
        let account = self.accounts.list().into_iter().find(|a| a.id == id)
            .ok_or_else(|| io::Error::other("That account is no longer on this Mac."))?;
        let readings = self.readings();
        let Some(reading) = readings.get(id) else {
            return Err(io::Error::other(format!("{} has no reading yet. Sign it in, then refresh.", account.label)));
        };
        let pause = self.policy.lock().unwrap().line();
        let now = crate::util::now_millis();
        if crate::claude_accounts::gone(reading, self.accounts.at_threshold(), pause, self.accounts.limited_until(id), now).is_some() {
            return Err(io::Error::other(format!("{} has no room right now, so Rich would switch away from it at once.", account.label)));
        }
        self.request_account_refresh(id);
        self.accounts.use_first(id)?;
        self.decide();
        let _best_effort = self.publish();
        Ok(self.view())
    }

    pub fn set_at_threshold(&self, value: crate::claude_accounts::AtThreshold) -> io::Result<View> {
        self.accounts.set_at_threshold(value)?;
        self.decide();
        let _best_effort = self.publish();
        Ok(self.view())
    }

    fn usage_store(&self, bin: &Path, id: &str, folder: Option<&Path>) -> shared_usage::Store {
        let now = crate::util::now_millis();
        if let Some((_, store, _)) = self.usage_stores.lock().unwrap().get(id)
            .filter(|(path, _, expires)| path == bin && now < *expires) {
            return store.clone();
        }
        let store = shared_usage::Store::for_account(&self.usage_root, bin, folder);
        let expires = if store.verified() { u64::MAX } else { now.saturating_add(FAST_REFRESH_INTERVAL_MS) };
        #[cfg(test)]
        let store = store.fixture();
        self.usage_stores.lock().unwrap().insert(id.to_string(),
            (bin.to_path_buf(), store.clone(), expires));
        store
    }

    fn read_shared_usage(
        &self, bin: &Path, id: &str, folder: Option<&Path>, source: &mut dyn Source, interval: u64,
    ) -> shared_usage::Saved {
        let store = self.usage_store(bin, id, folder);
        let requested_at = crate::util::now_millis();
        if store.claim(requested_at, interval, "app").unwrap_or(false) {
            let result = source.read(bin, &self.cwd);
            if let Some(detail) = source.diagnostic().filter(|_| result.is_err()) {
                eprintln!("[richos] quota reader {id}: {detail}");
            }
            let observed = crate::util::now_millis();
            self.record_reading(id, "probe", result.as_deref().map_err(|e| *e), observed);
            let result = result.map(Some).map_err(|error| shared_usage::Refusal {
                at: observed, error, explicit_refusal: false, headers: BTreeMap::new(), retry_at: None,
            });
            if let Err(error) = store.finish(requested_at, observed, result) {
                eprintln!("[richos] shared quota answer: {error}");
            }
        }
        store.saved()
    }

    /// An idle added account uses the thirty-minute schedule. A move or a manual
    /// refresh can use its next normal slot without changing the read budget.
    fn refresh_accounts(&self, bin: &Path, force: bool) {
        self.read_added_accounts(bin, force, None);
    }

    fn read_added_accounts(&self, bin: &Path, force: bool, target: Option<&str>) {
        let in_use = self.accounts.in_use().id;
        for account in self.accounts.list() {
            if account.id == crate::claude_accounts::ACCOUNT_ONE || self.is_shutdown() { continue; }
            if target.is_some_and(|id| id != account.id) { continue; }
            let Some(folder) = account.folder.clone() else { continue };
            let reader = {
                let mut extra = self.extra.lock().unwrap();
                let (reader, _) = extra.entry(account.id.clone()).or_insert_with(|| self.reader(folder.clone()));
                reader.clone()
            };
            let source = if target.is_some() { reader.lock().ok() } else { reader.try_lock().ok() };
            let Some(mut source) = source else { continue };
            if self.connecting.load(std::sync::atomic::Ordering::SeqCst) || self.is_shutdown() { return; }
            // A move can be replaced before the monitor wakes. The selected account
            // still gets one check without waiting for the decision or skipping its slot.
            let requested = self.account_refreshes.lock().unwrap().remove(&account.id);
            let interval = if force || requested || account.id == in_use {
                REFRESH_INTERVAL_MS
            } else {
                shared_usage::IDLE_INTERVAL_MS
            };
            let saved = self.read_shared_usage(bin, &account.id, Some(&folder), source.as_mut(), interval);
            let mut extra = self.extra.lock().unwrap();
            let Some((current, snapshot)) = extra.get_mut(&account.id) else { continue };
            if !std::sync::Arc::ptr_eq(current, &reader) { continue; }
            snapshot.apply_shared(saved, interval);
            let unknown = snapshot.signed_in.is_none();
            drop(extra);
            drop(source);
            // **AN ADDED ACCOUNT'S VERDICT AFTER A RELAUNCH** (review
            // rv-20261022T055257Z-a2ab9fcf-8231, finding 1). Account 1's comes from the startup
            // check (`provider_auth_status`); an added account starts each launch with an empty
            // record, so when its read did not say, Claude Code's own `auth status` for its
            // folder is asked, here on the monitor's thread, never the window's, and only while
            // the verdict is unknown.
            if unknown && target.is_none() {
                if let Some(folder) = account.folder.as_deref() {
                    self.sign_in_known(&account.id, &crate::provider_auth::status_in(bin, Some(folder)).state);
                }
            }
        }
    }
    pub fn set_policy(&self, policy: Policy) -> io::Result<View> {
        policy.validate().map_err(io::Error::other)?;
        let mut current = self.policy.lock().unwrap();
        atomic_write(&self.policy_path, &policy)?;
        *current = policy;
        drop(current);
        // Turning the automatic switch on with Switch chosen past the line moves now, as the
        // setting itself does (`set_at_threshold`).
        self.decide();
        if let Err(error) = self.publish() {
            eprintln!("[richos] quota snapshot: {error}");
        }
        Ok(self.view())
    }
    pub fn refresh(&self, bin: &Path, force: bool) -> View {
        if self.is_shutdown() || self.connecting.load(std::sync::atomic::Ordering::SeqCst) { return self.view(); }
        self.take_dispatches();
        let marker = self.resets.marker();
        let changed = {
            let mut last = self.last_reset_marker.lock().unwrap();
            if marker != *last { *last = marker; true } else { false }
        };
        if changed {
            self.forget_reading();
            // The reset was used on Account 1's sign-in (the reset reader's), so its
            // usage-limit hold goes with its old reading (hunt part 1 v3, finding 49).
            if let Err(error) = self.accounts.reset_used(crate::claude_accounts::ACCOUNT_ONE) {
                eprintln!("[richos] claude accounts: the reset could not be recorded ({error})");
            }
        }
        self.refresh_windows(bin, false);
        if self.accounts.count() > 1 { self.refresh_accounts(bin, force); }
        // The monitor ticks every second; transcripts are read at most every `TOKEN_SCAN_MS`
        // here (every turn reads them anyway, `before_turn`).
        let now = crate::util::now_millis();
        let moved = now >= self.scanned_at.load(std::sync::atomic::Ordering::SeqCst) + TOKEN_SCAN_MS
            && self.track_tokens();
        self.decide();
        if self.accounts.count() > 1 || moved {
            if let Err(error) = self.publish() { eprintln!("[richos] quota snapshot: {error}"); }
        }
        self.note_held();
        self.note_accounts();
        self.view()
    }
    /// A startup or lease wake runs the same cached background path as a timer tick.
    pub fn refresh_in_background(&self, bin: &Path) {
        if self.is_shutdown() || self.connecting.load(std::sync::atomic::Ordering::SeqCst) { return; }
        // Only Account 1 owns the reset record. A confirmed limit on another account
        // must never initiate a preflight against Account 1.
        #[cfg(not(test))]
        {
            let now = crate::util::now_millis();
            let weekly_used = self.snapshot.lock().unwrap().windows.iter().find(|w|
                w.id == "seven_day" && w.resets_at.is_some_and(|until| until > now))
                .map(|w| w.used_percent);
            let at_limit = weekly_used.is_some_and(|used| used >= resets::WEEKLY_THRESHOLD)
                || self.resets.prepared_action_due(now);
            let store = self.usage_store(bin, crate::claude_accounts::ACCOUNT_ONE, None);
            self.resets.tick_with_shared_usage(bin, at_limit, weekly_used, Some(&store), || !self.is_shutdown()
                && !self.connecting.load(std::sync::atomic::Ordering::SeqCst));
        }
        self.publish_reset_view();
        self.refresh(bin, false);
    }
    fn refresh_windows(&self, bin: &Path, wait: bool) -> View {
        if self.is_shutdown() {
            return self.view();
        }
        let source = if wait { self.source.lock().ok() } else { self.source.try_lock().ok() };
        let Some(mut source) = source else { return self.view() };
        if self.connecting.load(std::sync::atomic::Ordering::SeqCst) {
            return self.view();
        }
        let saved = self.read_shared_usage(bin, crate::claude_accounts::ACCOUNT_ONE, None, source.as_mut(), REFRESH_INTERVAL_MS);
        let changed = self.snapshot.lock().unwrap().apply_shared(saved, REFRESH_INTERVAL_MS);
        if changed {
            if let Err(error) = self.publish() {
                eprintln!("[richos] quota snapshot: {error}");
            }
        }
        self.view()
    }
    pub fn set_connecting(&self, connecting: bool) {
        if self
            .connecting
            .swap(connecting, std::sync::atomic::Ordering::SeqCst)
            != connecting
        {
            // Starting or canceling browser login says nothing about the existing sign-in.
            // Forget its usage figures and probe, but keep the last actual auth verdict.
            self.clear_connection(true);
        }
    }
    /// Called when the account connection changes. Old account readings cannot survive it.
    pub fn disconnect(&self) {
        self.clear_connection(false);
    }
    fn clear_connection(&self, keep_sign_in: bool) {
        self.source.lock().unwrap().disconnect();
        self.usage_stores.lock().unwrap().remove(crate::claude_accounts::ACCOUNT_ONE);
        self.resets.clear_connection();
        let mut snapshot = self.snapshot.lock().unwrap();
        let signed_in = if keep_sign_in { snapshot.signed_in } else { None };
        *snapshot = Snapshot { signed_in, ..Snapshot::default() };
        drop(snapshot);
        let _best_effort = self.publish();
        self.request_refresh();
    }
    pub fn is_shutdown(&self) -> bool {
        self.control.stopped()
    }
    pub fn shutdown(&self) {
        self.control.stop();
        self.source.lock().unwrap().disconnect();
        // The spend's last requests, written now (§118; the review of 2dd1375d7): a lease's
        // requests are in no transcript, and a token scan saves the ledger at most every 30 s, so
        // whatever came in since the last save is drained into it and saved before the app goes.
        let now = crate::util::now_millis();
        self.spend.add(self.sink.take_for_spend(), now);
        self.spend.save(now, true);
        // Approval survives app restarts; a fresh authenticated account check fences use.
        self.request_refresh();
    }
}

pub(crate) fn atomic_write(path: &Path, value: &impl Serialize) -> io::Result<()> {
    use io::Write;
    fs::create_dir_all(
        path.parent()
            .ok_or_else(|| io::Error::other("missing parent"))?,
    )?;
    let temporary = path.with_extension(format!("{}.tmp", uuid::Uuid::new_v4()));
    let result = (|| {
        let mut options = fs::OpenOptions::new();
        options.write(true).create_new(true);
        #[cfg(unix)]
        {
            use std::os::unix::fs::OpenOptionsExt;
            options.mode(0o600);
        }
        let mut file = options.open(&temporary)?;
        file.write_all(&serde_json::to_vec(value).map_err(io::Error::other)?)?;
        file.sync_all()?;
        fs::rename(&temporary, path)
    })();
    if result.is_err() {
        let _best_effort = fs::remove_file(temporary);
    }
    result
}

#[cfg(test)]
pub(crate) mod tests {
    use super::*;
    #[test]
    fn desktop_boot_keeps_app_data_isolated_but_reads_the_shared_reset_store() {
        let root = Scratch::new();
        let shared = root.path().join("account");
        let nightly = root.path().join("nightly");
        fs::create_dir_all(&shared).unwrap();
        atomic_write(&shared.join("claude-reset-offers.json"), &serde_json::json!({
            "account":"fixture", "view":resets::View::default(), "attempts":[]
        })).unwrap();
        atomic_write(&shared.join("claude-reset-refresh.json"), &"shared-marker").unwrap();
        let app = Service::open_with_reset_dir(&nightly, &shared).unwrap();
        assert_eq!(app.resets.marker(), resets::Service::new(&shared).marker());
        assert!(nightly.join("engine-state/claude-quota.json").exists());
        assert!(!shared.join("engine-state").exists());
        assert!(!nightly.join("claude-reset-offers.json").exists());
    }

    use serde_json::json;
    pub(crate) struct Scratch(pub PathBuf);
    impl Scratch {
        pub fn new() -> Self {
            let path = std::env::temp_dir().join(format!("richos-quota-{}", uuid::Uuid::new_v4()));
            fs::create_dir_all(&path).unwrap();
            Self(path)
        }
        pub fn path(&self) -> &Path {
            &self.0
        }
    }
    impl Drop for Scratch {
        fn drop(&mut self) {
            let _best_effort = fs::remove_dir_all(&self.0);
        }
    }
    const NOW: u64 = 1_000_000_000;
    fn snapshot(used: f64, left: u64) -> Snapshot {
        Snapshot {
            windows: vec![Window {
                id: "five_hour".into(),
                label: "Five-hour".into(),
                used_percent: used,
                resets_at: Some(NOW + left),
                duration_ms: 18_000_000,
            }],
            checked_at: Some(NOW),
            ..Default::default()
        }
    }
    fn policy() -> Policy {
        Policy {
            enabled: true,
            ..Default::default()
        }
    }

    #[test]
    fn draft_preparation_needs_current_sign_in_and_quota_even_with_pausing_off() {
        let root = Scratch::new();
        let service = Service::open(root.path()).unwrap();
        assert!(!service.can_prepare_draft(false));
        assert!(service.can_prepare_draft(true), "a message being written waits for no reading");
        let now = crate::util::now_millis();
        let check = |signed_in, used, checked_at, resets_at| {
            let mut reading = snapshot(used, 60_000);
            reading.windows[0].resets_at = Some(resets_at);
            reading.signed_in = signed_in;
            reading.checked_at = Some(checked_at);
            *service.snapshot.lock().unwrap() = reading;
            (service.can_prepare_draft(false), service.can_prepare_draft(true))
        };
        service.policy.lock().unwrap().enabled = false;
        // (an empty New Chat, a message being written)
        let later = now + 60_000;
        assert_eq!(check(None, 20., now, later), (false, true));
        assert_eq!(check(Some(false), 20., now, later), (false, false));
        assert_eq!(check(Some(true), 20., now - 86_400_000, later), (false, true));
        assert_eq!(check(Some(true), 20., now, now - 1), (false, true), "an expired reading holds no message either");
        assert_eq!(check(Some(true), 20., now, later), (true, true));
        // Send goes out at 100 % too while pausing is off. A hold stops both.
        assert_eq!(check(Some(true), 100., now, now + 7_200_000), (false, true));
        service.policy.lock().unwrap().enabled = true;
        assert_eq!(check(Some(true), 100., now, now + 7_200_000), (false, false));
    }

    #[test]
    fn automatic_fable_needs_an_unexpired_included_window_with_room() {
        let root = Scratch::new();
        let service = Service::open(root.path()).unwrap();
        let account = crate::claude_accounts::ACCOUNT_ONE;
        let now = crate::util::now_millis();
        let window = |id: &str, used_percent: f64, reset: u64| Window {
            id: id.into(), label: id.into(), used_percent,
            resets_at: Some(reset), duration_ms: 604_800_000,
        };
        let check = |observed, windows: Vec<Window>| {
            service.snapshot.lock().unwrap().observe(&windows, observed);
            service.included_fable_available(account)
        };
        assert!(!service.included_fable_available(account));
        assert!(!check(now - 4, vec![window("seven_day", 12., now + 60_000)]));
        assert!(!check(now - 3, vec![window("seven_day_fable", 100., now + 60_000)]));
        assert!(!check(now - 2, vec![window("seven_day_fable", 10., now - 1)]));
        assert!(check(now - 1, vec![window("seven_day_fable", 65., now + 90_000)]));
    }

    #[test]
    fn fable_week_learns_its_own_tokens_and_switches_during_a_provider_refusal() {
        let root = Scratch::new();
        fs::write(root.path().join(TOKEN_POINTS_FILE), json!({"1":[{
            "points":1., "tokens":{"claude-fable-5-2":100_000_000}
        }]}).to_string()).unwrap();
        let service = Service::open(root.path()).unwrap();
        let hour = 3_600_000;
        let now = crate::util::now_millis();
        let reset = now + 48 * hour;
        let one = crate::claude_accounts::ACCOUNT_ONE;
        let windows = |used| vec![
            Window { id: "seven_day".into(), label: "Weekly".into(), used_percent: 30.,
                resets_at: Some(reset + hour), duration_ms: 168 * hour },
            Window { id: "model:Fable".into(), label: "Weekly · Fable".into(), used_percent: used,
                resets_at: Some(reset), duration_ms: 168 * hour },
        ];
        let add = |id, model, amount, at| {
            let row = json!({"type": "assistant", "message": {"id": id, "model": model, "usage": {
                "input_tokens": amount, "output_tokens": 0}}});
            service.sink.push(one, tokens::message_use(&row["message"], &row, at).unwrap());
        };
        let fable_used = || service.observed_readings()[one].windows.iter()
            .find(|window| fable::is_window(&window.id)).unwrap().used_percent;

        service.before_turn(one, Some((windows(40.), now - 4 * hour)));
        add("before-episode", "claude-fable-5-2", 1_000_000, now - 3 * hour - 60_000);
        service.before_turn(one, None);
        assert_eq!(fable_used(), 40., "a price card supplies no Fable-week conversion");
        service.before_turn(one, Some((windows(41.), now - 3 * hour)));
        add("fable-episode", "claude-fable-5-2", 2_000_000, now - 2 * hour - 60_000);
        add("opus-episode", "claude-opus-5-5", 10_000_000, now - 2 * hour - 60_000);
        service.before_turn(one, Some((windows(43.), now - 2 * hour)));
        assert_eq!(fable_used(), 43., "the latest answer starts a new estimate");

        {
            let mut snapshot = service.snapshot.lock().unwrap();
            snapshot.empty(ReadError::NoReading, now - 60_000);
            snapshot.shared_interval_ms = Some(REFRESH_INTERVAL_MS);
            snapshot.shared_next_at = Some(now + REFRESH_INTERVAL_MS);
        }
        assert!(service.included_fable_available(one));
        assert!(!service.included_fable_available("unknown"));
        add("opus-after", "claude-opus-5-5", 100_000_000, now - 71_000);
        service.before_turn(one, None);
        assert_eq!(fable_used(), 43., "Opus does not spend the Fable allowance");
        assert!(!service.fable_switch.lock().unwrap().on_opus(one, now));
        add("fable-after", "claude-fable-5-2", 56_920_000, now - 70_000);
        service.before_turn(one, None);
        assert!((fable_used() - 99.92).abs() < 1e-8, "use the Fable window's own episode");
        assert!(service.fable_switch.lock().unwrap().on_opus(one, now + 10), "switch before the first refused turn");
        assert!(!service.included_fable_available(one));
        let view = service.view();
        assert!((view.fable_estimated_used.unwrap() - 99.92).abs() < 1e-8);
        assert_eq!(view.windows.iter().find(|w| fable::is_window(&w.id)).unwrap().used_percent,
            43., "keep the observed figure separate from the estimate");

        service.before_turn(one, Some((windows(64.), now - 1_000)));
        assert_eq!(fable_used(), 64., "an actual answer replaces the estimate");
        assert!(service.view().fable_estimated_used.is_none());
        assert!(!service.using_opus_for_fable(one), "return to Fable in the same week when an actual answer shows room");
        assert_eq!(service.fable_view().changes.iter().map(|change| change.on_opus).collect::<Vec<_>>(),
            [true, false], "publish both model changes");
        assert_eq!(service.fable_view().changes[1].reason, Some(fable::ChangeReason::FableRoomConfirmed));

        let reopened = Service::open(root.path()).unwrap();
        let tracks = reopened.tokens.lock().unwrap();
        let original = &tracks[one];
        assert_eq!(original.weekly.entries[0].tokens["claude-fable-5-2"], 100_000_000);
        assert_eq!(original.fable.entries[0].tokens["model:Fable"], 2_000_000);
    }

    #[test]
    fn other_account_first_uses_fable_on_both_then_opus_where_fable_resets_first() {
        let root = Scratch::new();
        fs::write(root.path().join("claude-fable-switch.json"), r#"{"mode":"otherAccountFirst"}"#).unwrap();
        let service = Service::open(root.path()).unwrap();
        let work = service.accounts.add("Work").unwrap();
        let wall = crate::util::now_millis();
        let hour = 3_600_000;
        let home_reset = wall + hour;
        let work_reset = wall + 2 * hour;
        let one = crate::claude_accounts::ACCOUNT_ONE;
        let windows = |fable_pc, fable_reset, week_pc, week_reset| vec![
            Window { id: "seven_day".into(), label: "Weekly".into(), used_percent: week_pc,
                resets_at: Some(week_reset), duration_ms: 168 * hour },
            Window { id: "model:Fable".into(), label: "Weekly · Fable".into(), used_percent: fable_pc,
                resets_at: Some(fable_reset), duration_ms: 168 * hour },
        ];
        service.accounts.signed_in(&work.id, wall - hour).unwrap();
        let provider = FakeSource {
            calls: Default::default(), result: Err(ReadError::NoReading),
        };
        service.extra.lock().unwrap().insert(work.id.clone(), (
            std::sync::Arc::new(Mutex::new(Box::new(provider))), Snapshot::default()));
        service.before_turn(&work.id, Some((windows(20., work_reset, 30., wall + 3 * hour), wall - 5_000)));
        service.accounts.back_end_on("chat", Some(one));
        service.before_turn(one, Some((windows(99.95, home_reset, 30., wall + 5 * hour), wall - 4_000)));
        assert_eq!(service.lease_account().id, work.id, "first move spends Work's Fable allowance");
        assert!(service.using_opus_for_fable(one), "a lease still on Home can use Opus until it can move");
        assert!(!service.using_opus_for_fable(&work.id), "both leases keep their Fable settings");
        assert!(service.view().held_until.is_none());
        assert!(service.fable_view().can_use_other_account);
        service.mark_fable_conversation("chat");
        assert!(service.fable_view().changes.is_empty(), "hold the marker until a lease runs on Work");
        service.accounts.back_end_on("chat", Some(&work.id));
        service.accounts.ran_on("work-turn", &work.id);
        service.mark_fable_conversation("chat");
        assert!(service.accounts.take_notice().is_none(), "the marker replaces the account message");
        assert_eq!(service.fable_view().changes[0].reason, Some(fable::ChangeReason::OtherAccountWithFable));
        service.accounts.turn_ended("work-turn");

        service.before_turn(&work.id, Some((windows(99.95, work_reset, 30., wall + 3 * hour), wall - 3_000)));
        assert_eq!(service.lease_account().id, one, "the Fable reset order wins over the weekly order");
        assert!(service.using_opus_for_fable(one));
        assert!(service.using_opus_for_fable(&work.id), "the remaining Work lease can finish on Opus");
        assert!(service.view().held_until.is_none(), "only the model changes when the general week has room");
        service.accounts.ran_on("home-turn", one);
        service.mark_fable_conversation("chat");
        assert!(service.fable_view().changes.last().unwrap().thread_id.is_none());
        service.accounts.back_end_on("chat", Some(one));
        service.mark_fable_conversation("chat");
        service.accounts.turn_ended("home-turn");
        let changes = service.fable_view().changes;
        assert_eq!(changes.len(), 2, "one marker for the move and Opus together");
        assert_eq!(changes[1].reason, Some(fable::ChangeReason::OtherAccountWithOpus));
        assert_eq!(changes[1].resets_at, home_reset);

        service.before_turn(one, Some((windows(2., home_reset + 168 * hour, 30., wall + 5 * hour), wall - 2_000)));
        assert_eq!(service.lease_account().id, one);
        assert!(!service.using_opus_for_fable(one), "the new Fable week recovers on the same account");

        service.before_turn(&work.id, Some((windows(99.95, work_reset, 100., wall + 3 * hour), wall - 1_000)));
        service.before_turn(one, Some((windows(99.95, home_reset + 168 * hour, 100., wall + 5 * hour), wall)));
        assert!(!service.using_opus_for_fable(one));
        assert!(service.view().held_until.is_some(), "the existing hold applies when both general weeks are gone");
    }

    #[test]
    fn used_reset_restores_fable_for_messages_and_workers_in_the_same_week() {
        use crate::claude_accounts::{LimitWindow, UsageLimit, ACCOUNT_ONE};
        use crate::config::{EffortChoices, LeaseModels, ModelChoice};
        let one = ACCOUNT_ONE;
        let root = Scratch::new();
        let now = crate::util::now_millis();
        let end = now + 6 * 86_400_000;
        let windows = |used| vec![
            Window { id: "seven_day".into(), label: "Weekly".into(), used_percent: 40.,
                resets_at: Some(end), duration_ms: 604_800_000 },
            Window { id: "model:Fable".into(), label: "Fable".into(), used_percent: used,
                resets_at: Some(end), duration_ms: 604_800_000 },
        ];
        let service = Service::open(root.path()).unwrap();
        let mut snapshot = Snapshot::default();
        snapshot.accept(windows(100.), now - 62_000);
        let full = snapshot.reading_with(None, now - 62_000);
        service.update_fable(|state| {
            state.observe(one, Some(&full), now - 62_000);
            assert!(state.refused(one, &full, UsageLimit {
                window: LimitWindow::Fable, resets_at: Some(end),
            }, now - 61_000));
        }).unwrap();
        service.mark_fable_conversation("chat");
        let service = Service::open(root.path()).unwrap();
        let models = |saved| fable::lease_choices(service.using_opus_for_fable(one),
            saved, EffortChoices::default()).0;
        let saved = LeaseModels::default();
        assert_eq!(models(saved).rich, ModelChoice::Opus);
        assert_eq!(models(saved).stu, ModelChoice::Opus);
        assert_eq!(service.view().fable_switch.active[one].resets_at, end);

        for (used, at) in [(0., now - 2_000), (13., now)] {
            service.before_turn(one, Some((windows(used), at)));
            service.mark_fable_conversation("chat");
            let view = service.view().fable_switch;
            assert!(!view.active.contains_key(one), "the composer still shows the Opus deadline");
            assert!(service.included_fable_available(one));
            assert_eq!(models(saved), saved);
            let manual = LeaseModels { rich: ModelChoice::Opus, ..saved };
            assert_eq!(models(manual), manual);
            assert_eq!(view.changes.len(), 2);
            assert_eq!(view.changes[1].reason, Some(fable::ChangeReason::FableRoomConfirmed));
            assert_eq!(view.changes[1].thread_id.as_deref(), Some("chat"));
        }
        let published: View = gate::read_json(&root.path().join("engine-state/claude-quota.json")).unwrap();
        assert_eq!(published.fable_switch, service.fable_view());
        let reopened = Service::open(root.path()).unwrap();
        assert!(!reopened.using_opus_for_fable(one));
        reopened.set_fable_switch(false).unwrap();
        for (used, at) in [(100., now - 1), (0., now)] {
            reopened.before_turn(one, Some((windows(used), at)));
            assert!(!reopened.fable_view().enabled);
            assert!(!reopened.using_opus_for_fable(one));
            assert_eq!(reopened.fable_view().changes.len(), 2);
        }
    }

    #[test]
    fn a_named_fable_refusal_before_the_first_reading_switches_only_that_model() {
        use crate::claude_accounts::{LimitWindow, UsageLimit, ACCOUNT_ONE};
        use crate::config::ModelChoice::{Fable, Opus};
        let root = Scratch::new();
        let service = Service::open(root.path()).unwrap();
        let now = crate::util::now_millis();
        let reset = now + 3_600_000;
        let refusal = UsageLimit { window: LimitWindow::Fable, resets_at: Some(reset) };
        let retry = |model, limit| service.fable_limit_reached(ACCOUNT_ONE, Some(model), limit);
        assert!(!retry(Opus, refusal));
        assert!(!retry(Fable, UsageLimit { window: LimitWindow::Unknown, ..refusal }));
        assert!(!retry(Fable, UsageLimit { window: LimitWindow::Other, ..refusal }));
        assert!(!retry(Fable, UsageLimit { resets_at: None, ..refusal }));
        assert!(!retry(Fable, UsageLimit { resets_at: Some(now), ..refusal }));
        service.set_fable_switch(false).unwrap();
        assert!(!retry(Fable, refusal));
        service.set_fable_switch(true).unwrap();
        assert!(!service.using_opus_for_fable(ACCOUNT_ONE));

        assert!(retry(Fable, refusal));
        assert_eq!(service.fable_period(ACCOUNT_ONE).unwrap().resets_at, reset);
        assert!(service.accounts.limited_until(ACCOUNT_ONE).is_none());
        assert!(!retry(Opus, refusal), "an Opus refusal cannot retry on Opus again");
    }

    #[test]
    fn other_account_first_recovers_a_named_fable_refusal_without_holding_the_general_week() {
        let root = Scratch::new();
        fs::write(root.path().join("claude-fable-switch.json"), r#"{"mode":"otherAccountFirst"}"#).unwrap();
        let service = Service::open(root.path()).unwrap();
        let work = service.accounts.add("Work").unwrap();
        let now = crate::util::now_millis();
        let home_reset = now + 3_600_000;
        let one = crate::claude_accounts::ACCOUNT_ONE;
        let windows = |fable_reset| vec![
            Window { id: "seven_day".into(), label: "Weekly".into(), used_percent: 42.,
                resets_at: Some(now + 12_000_000), duration_ms: 604_800_000 },
            Window { id: "model:Fable".into(), label: "Weekly · Fable".into(), used_percent: 80.,
                resets_at: Some(fable_reset), duration_ms: 604_800_000 },
        ];
        let provider = FakeSource { calls: Default::default(), result: Err(ReadError::NoReading) };
        service.extra.lock().unwrap().insert(work.id.clone(), (
            std::sync::Arc::new(Mutex::new(Box::new(provider))), Snapshot::default()));
        service.before_turn(one, Some((windows(home_reset), now - 1_000)));
        service.before_turn(&work.id, Some((windows(home_reset + 3_600_000), now - 1_000)));
        let refusal = crate::claude_accounts::UsageLimit {
            window: crate::claude_accounts::LimitWindow::Fable, resets_at: Some(home_reset),
        };
        assert!(service.fable_limit_reached(one, Some(crate::config::ModelChoice::Fable), refusal));
        assert_eq!(service.lease_account().id, work.id);
        assert!(!service.using_opus_for_fable(&work.id));
        assert_eq!(service.fable_refusal_until(one, now), Some(home_reset));
        assert!(service.accounts.limited_until(one).is_none());
        assert!(service.view().held_until.is_none());
    }

    /// **The CEO, 2026-10-07**: the weekly switch point reacts to live token use before the
    /// weekly percentage moves. The app learns Opus's tokens per point from its own readings
    /// (51% to 52% took 1,000,000 Opus tokens), then 2,000,000 Opus tokens in the last minute
    /// are 2 points a minute while the window still reads 52%.
    #[test]
    fn a_burst_of_opus_tokens_moves_the_weekly_switch_point_before_the_percentage_moves() {
        let root = Scratch::new();
        let mut service = Service::open(&root.path().join("app")).unwrap();
        let folder = root.path().join("claude");
        service.transcripts_one = Some(folder.clone());
        let transcript = folder.join("projects").join("p").join("session.jsonl");
        fs::create_dir_all(transcript.parent().unwrap()).unwrap();
        let now = crate::util::now_millis();
        let (minute, hour) = (60_000, 3_600_000);
        let append = |id: &str, at: u64, tokens: u64| {
            use io::Write;
            let t = time::OffsetDateTime::from_unix_timestamp_nanos(i128::from(at) * 1_000_000).unwrap();
            let stamp = format!("{:04}-{:02}-{:02}T{:02}:{:02}:{:02}.{:03}Z", t.year(), u8::from(t.month()), t.day(),
                t.hour(), t.minute(), t.second(), t.millisecond());
            let line = json!({"type": "assistant", "timestamp": stamp, "message": {"id": id, "model": "claude-opus-5-5",
                "usage": {"input_tokens": 0, "output_tokens": 1_000, "cache_creation_input_tokens": 0,
                    "cache_read_input_tokens": tokens - 1_000}}});
            // Claude Code writes one message several times; it counts once.
            let mut file = fs::OpenOptions::new().create(true).append(true).open(&transcript).unwrap();
            writeln!(file, "{line}\n{line}").unwrap();
        };
        let week = |used: f64, at: u64| (vec![Window { id: "seven_day".into(), label: "Weekly".into(), used_percent: used,
            resets_at: Some(now + 72 * hour), duration_ms: 168 * hour }], at);
        let one = crate::claude_accounts::ACCOUNT_ONE;
        service.before_turn(one, Some(week(50., now - 3 * hour)));
        service.before_turn(one, Some(week(51., now - 2 * hour)));
        append("msg_1", now - 90 * minute, 1_000_000);
        service.before_turn(one, Some(week(52., now - hour)));
        let before = service.view();
        assert_eq!(before.act_at["seven_day"], 99., "a point an hour switches at 99%");
        assert!(root.path().join("app").join(TOKEN_POINTS_FILE).exists(), "the tokens per point are kept");
        // The burst: still 52%.
        append("msg_2", now - 20_000, 2_000_000);
        service.before_turn(one, Some(week(52., now - 1_000)));
        let after = service.view();
        assert_eq!(after.windows[0].used_percent, 52.);
        let per_minute = after.speeds["seven_day"] * minute as f64;
        assert!((per_minute - 2.).abs() < 1e-9, "2,000,000 / 1,000,000 tokens a point = 2 points a minute, got {per_minute}");
        assert!(after.act_at["seven_day"] < 99., "the switch point moved: {}", after.act_at["seven_day"]);
    }

    /// **The shared records folder is read once, and a lease's message stays its account's**
    /// (`claude_accounts::Accounts::share_records`): Work's folder links to Account 1's records,
    /// so reading it again would count every chat on both accounts. A message Claude Code used
    /// in the terminal wrote is Account 1's; one a lease on Work streamed is Work's, though its
    /// transcript is in the same folder; and the spend reads the folder once.
    #[test]
    fn the_shared_records_folder_is_read_once_and_a_leases_message_stays_on_its_account() {
        let root = Scratch::new();
        let mut service = Service::open(&root.path().join("app")).unwrap();
        let home = root.path().join("claude");
        service.transcripts_one = Some(home.clone());
        service.accounts.share_records(&home).unwrap();
        let work = service.accounts.add("Work").unwrap();
        let now = crate::util::now_millis();
        let t = time::OffsetDateTime::from_unix_timestamp_nanos(i128::from(now - 5_000) * 1_000_000).unwrap();
        let stamp = format!("{:04}-{:02}-{:02}T{:02}:{:02}:{:02}.{:03}Z", t.year(), u8::from(t.month()), t.day(),
            t.hour(), t.minute(), t.second(), t.millisecond());
        let row = |id: &str| json!({"type": "assistant", "timestamp": stamp, "message": {"id": id, "model": "claude-opus-5-5",
            "usage": {"input_tokens": 10, "output_tokens": 10, "cache_creation_input_tokens": 0, "cache_read_input_tokens": 0}}});
        let write = |path: PathBuf, id: &str| { fs::create_dir_all(path.parent().unwrap()).unwrap(); fs::write(path, format!("{}\n", row(id))).unwrap(); };
        write(home.join("projects/p/terminal.jsonl"), "msg_terminal");
        write(work.folder.clone().unwrap().join("projects/p/lease.jsonl"), "msg_work");
        let lease = row("msg_work");
        service.sink.push(&work.id, tokens::message_use(&lease["message"], &lease, now - 5_000).unwrap());
        service.track_tokens();
        let held = |id: &str| { let tracks = service.tokens.lock().unwrap(); let mut ids: Vec<String> = tracks.get(id).map(|t| t.ids().collect()).unwrap_or_default(); ids.sort(); ids };
        assert_eq!(held("1"), vec!["msg_terminal".to_string()], "the terminal's message is Account 1's, and Work's lease message is not");
        assert_eq!(held(&work.id), vec!["msg_work".to_string()], "Work's lease message is Work's, the terminal's is not");
        // A transcript row read before its lease's stream arrived moves to the lease's account then.
        write(work.folder.clone().unwrap().join("projects/p/late.jsonl"), "msg_late");
        service.track_tokens();
        assert!(held("1").contains(&"msg_late".to_string()));
        let late = row("msg_late");
        service.sink.push(&work.id, tokens::message_use(&late["message"], &late, now - 5_000).unwrap());
        service.track_tokens();
        assert_eq!(held("1"), vec!["msg_terminal".to_string()]);
        assert_eq!(held(&work.id), vec!["msg_late".to_string(), "msg_work".to_string()]);
        assert_eq!(service.spend_folders(), vec![home], "the spend reads the shared folder once");
    }

    /// Home (Account 1) at 99% of its week and Work (Account 2) in use at `weekly`% of its week
    /// and 28% of its five hours, read just now; Work's learned episodes are `episodes`, kept in
    /// `TOKEN_POINTS_FILE` as the app keeps them across launches.
    fn home_spent_work_in_use(dir: &Path, episodes: serde_json::Value, weekly: f64) -> (Service, String) {
        fs::create_dir_all(dir).unwrap();
        fs::write(dir.join(TOKEN_POINTS_FILE), json!({ "2": episodes }).to_string()).unwrap();
        let service = Service::open(dir).unwrap();
        let work = service.accounts.add("Work").unwrap();
        assert_eq!(work.id, "2");
        *service.snapshot.lock().unwrap() = live(99.);
        let mut reading = live(weekly);
        reading.windows[0].used_percent = 28.;
        let calls = std::sync::Arc::new(std::sync::atomic::AtomicUsize::new(0));
        service.extra.lock().unwrap().insert(work.id.clone(), (
            std::sync::Arc::new(Mutex::new(Box::new(FakeSource { calls, result: Err(ReadError::Failed) }) as Box<dyn Source>)),
            reading));
        service.accounts.use_first(&work.id).unwrap();
        (service, work.id)
    }

    /// Frames of one lease on `account`, through its own `tokens::Tally` into the service's
    /// sink, exactly as `native.rs` passes a lease's stream on.
    fn lease_frames(service: &Service, account: &str, frames: &[(serde_json::Value, u64)]) {
        let mut tally = tokens::Tally::default();
        for (frame, at) in frames {
            for found in tally.frame(frame, *at) { service.token_sink().push(account, found); }
        }
    }

    /// An `assistant` frame of `model` whose usage is `input`, 1 output token and `read` cache reads.
    fn model_frame(model: &str, id: &str, input: u64, read: u64, parent: Option<&str>) -> serde_json::Value {
        json!({"type": "assistant", "parent_tool_use_id": parent, "message": {"id": id, "model": model,
            "usage": {"input_tokens": input, "output_tokens": 1, "cache_read_input_tokens": read, "cache_creation_input_tokens": 0,
                "cache_creation": {"ephemeral_5m_input_tokens": 0, "ephemeral_1h_input_tokens": 0}}}})
    }

    /// **One lease's late result frame does not hand off an account with room** (2026-10-28
    /// 13:05Z: Work at 3% of its week, Ray and Zach ordered to hand off). Work's two learned
    /// episodes as the app kept them then (`claude-token-points.json`), and the fit exactly as on
    /// main it gave Haiku 3,953 tokens a point (Sonnet and Haiku fit both episodes exactly;
    /// Opus got no figure); with the card prior (`tokens::figures`) Haiku is read near its card,
    /// 1.99 billion a point, and Opus has a figure. A lease's Opus turn whose `result` also reports 83,446 Haiku tokens
    /// (76,707 input, 6,739 output), in two shapes: (a) no Haiku frame was streamed, so the
    /// remainder is a correction stamped at the result; (b) one Haiku helper message was
    /// streamed (1,000 input, 1 output, 20 s ago), so the remainder is that message at its final
    /// size, and only its first 1,001 tokens were live.
    ///
    /// On main the late tokens are 83,446 / 3,953 = 21.1 points in the live minute: fast, so I =
    /// 1 minute and H the default 5, and the point is 99 - (ceil(21.1 x 6 = 126.7) - 1) = -27,
    /// clamped to 0: Work at 3% is `leaving` (then the gate's handoff order) and held. With the late
    /// tokens counted at most `tokens::LATE_POINTS_MAX` (1 point) the speed is (a) 1 point a
    /// minute and (b) 1,001 / 3,953 + 1 = 1.25: the point is (a) 99 - (ceil(1 x 6) - 1) = 94,
    /// or 93 when f64 puts 1/60,000 x 60,000 a hair over 1; (b) 99 - (ceil(1.25 x 6 = 7.5) - 1) = 92.
    /// With the card prior the late Haiku is 0.00004 points and the lead's Opus about 0.005, so
    /// the cap does not bind here and the point is 99 (`tokens.rs`
    /// `a_late_lump_counts_at_most_late_points_max_in_the_live_minute` is where it binds).
    /// Either way it stays at or above 89 (the most one late lump can move it at either interval: 99 -
    /// (ceil(1 x (5 + 5)) - 1) = 90, 89 with that same hair) and Work at 3% is not left. Home, at
    /// 99%, is being left all along.
    #[test]
    fn one_leases_late_result_frame_does_not_collapse_the_handoff_point() {
        let root = Scratch::new();
        let episodes = json!([
            {"points": 1.0, "tokens": {"claude-haiku-5-5": 1029, "claude-opus-5-5": 40634401, "claude-sonnet-5-5": 18154910}},
            {"points": 1.0, "tokens": {"claude-haiku-5-5": 3151, "claude-opus-5-5": 17401885, "claude-sonnet-5-5": 4980038}}]);
        let learned: Vec<tokens::Episode> = serde_json::from_value(episodes.clone()).unwrap();
        let fit = tokens::figures(&learned);
        let (opus, haiku) = (fit["claude-opus-5-5"], fit["claude-haiku-5-5"]);
        assert!(haiku > 1e9, "Haiku is read near its card (1.99 billion tokens a point), not at main's 3,953: {haiku}");
        // Each message: what the frames streamed in full, what only the result showed at most
        // `tokens::LATE_POINTS_MAX`. The lead's result adds 399 output and 1 cache read (late).
        let lump = |late: f64, figure: f64| (late / figure).min(tokens::LATE_POINTS_MAX);
        let lead = 180_002. / opus + lump(400., opus);
        let result = json!({"type": "result", "session_id": "lead", "modelUsage": {
            "claude-opus-5-5": {"inputTokens": 2, "outputTokens": 400, "cacheReadInputTokens": 180_000, "cacheCreationInputTokens": 0},
            "claude-haiku-5-5": {"inputTokens": 76_707, "outputTokens": 6_739, "cacheReadInputTokens": 0, "cacheCreationInputTokens": 0}}});
        for streamed_helper in [false, true] {
            let app = root.path().join(format!("app-{streamed_helper}"));
            let (service, work) = home_spent_work_in_use(&app, episodes.clone(), 3.);
            let now = crate::util::now_millis();
            let mut frames = vec![(model_frame("claude-opus-5-5", "msg_lead", 2, 179_999, None), now - 30_000)];
            if streamed_helper {
                frames.push((model_frame("claude-haiku-5-5", "msg_helper", 1_000, 0, Some("toolu_1")), now - 20_000));
            }
            frames.push((result.clone(), now - 1_000));
            lease_frames(&service, &work, &frames);
            service.before_turn(&work, None);
            let state = app.join("engine-state");
            let published: View = gate::read_json(&state.join("claude-quota.json")).unwrap();
            let point = published.act_at["seven_day"];
            let per_minute = published.speeds.get("seven_day").copied().unwrap_or(0.) * 60_000.;
            assert!(point >= 89., "helper streamed: {streamed_helper}; one late result frame moved Work's point to {point} \
                (its weekly speed {per_minute} points a minute)");
            let capped = lead + if streamed_helper { 1_001. / haiku + lump(82_445., haiku) } else { lump(83_446., haiku) };
            assert!((per_minute - capped).abs() < 1e-9, "helper streamed: {streamed_helper}; {per_minute} points a minute, \
                by hand {capped}");
            assert_eq!(published.leaving, vec!["1".to_string()], "helper streamed: {streamed_helper}; only Home, at 99%, \
                is being left; Work at 3% is not (its point {point}, its speed {per_minute} points a minute)");
            assert!(gate::admission(&state, crate::util::now_millis()).allows_work(), "{:?}", published.admission);
        }
    }

    /// **A real sustained speed still hands off at the point it did on main** (the CEO's
    /// weekly-switch rule, unchanged). Work learned Opus at 30M tokens a point from two Opus
    /// episodes. Then 52 Opus requests of 1M tokens each streamed, one a second through the last
    /// minute, and the lease's `result` adding 52,000 output tokens no frame showed (a
    /// correction: 52 messages were open), 52,000 / 30M = 0.0017 points, under the late cap, so
    /// counted in full exactly as on main. 52,052,000 / 30M = 1.735 points a minute, fast
    /// (1.735 x 5 >= 5), so I is 1 minute and H the default 5: 99 - (ceil(1.735 x 6 = 10.41) -
    /// 1) = 89. At 89% Work is leaving; at 88% it is not.
    #[test]
    fn a_real_sustained_speed_still_hands_off_at_the_same_point() {
        let root = Scratch::new();
        let episodes = json!([{"points": 1.0, "tokens": {"claude-opus-5-5": 30_000_000}},
            {"points": 1.0, "tokens": {"claude-opus-5-5": 30_000_000}}]);
        for (weekly, leaving) in [(89., true), (88., false)] {
            let app = root.path().join(format!("app-{weekly}"));
            let (service, work) = home_spent_work_in_use(&app, episodes.clone(), weekly);
            let now = crate::util::now_millis();
            let mut frames: Vec<(serde_json::Value, u64)> = (0..52u64)
                .map(|i| (model_frame("claude-opus-5-5", &format!("msg_{i}"), 2, 1_000_000 - 3, None), now - 52_000 + i * 1_000))
                .collect();
            frames.push((json!({"type": "result", "session_id": "lead", "modelUsage": {"claude-opus-5-5": {
                "inputTokens": 104, "outputTokens": 52 + 52_000, "cacheReadInputTokens": 52 * (1_000_000 - 3),
                "cacheCreationInputTokens": 0}}}), now - 500));
            lease_frames(&service, &work, &frames);
            service.before_turn(&work, None);
            let published: View = gate::read_json(&app.join("engine-state/claude-quota.json")).unwrap();
            let per_minute = published.speeds["seven_day"] * 60_000.;
            assert!((per_minute - 52_052_000. / 30_000_000.).abs() < 1e-9, "{per_minute} points a minute");
            assert_eq!(published.act_at["seven_day"], 89., "{per_minute} points a minute");
            assert_eq!(published.leaving.contains(&work), leaving, "Work at {weekly}%: {:?}", published.leaving);
        }
    }

    /// **A minority model's real burst still hands off as on main** (Fable included). Work's
    /// six learned episodes as `claude-token-points.json` kept them on 2026-10-28: Fable is in
    /// three, 8,760,602 tokens in all, and the fit (as on main) gives it a figure. Then a Fable
    /// burst through a lease: 20 requests of 1M tokens in the last minute, every token streamed.
    /// Nothing here is late, so the speed and the point are main's exactly: 20M / Fable's figure
    /// points a minute, fast, I = 1 minute, H the default 5, point = 99 - (ceil(speed x 6) - 1),
    /// recomputed below from `tokens::figures` and asserted equal. Work at 93% is being left.
    #[test]
    fn a_minority_models_burst_still_hands_off() {
        let root = Scratch::new();
        let episodes = json!([
            {"points": 1.0, "tokens": {"claude-haiku-5-5": 1029, "claude-opus-5-5": 40634401, "claude-sonnet-5-5": 18154910}},
            {"points": 1.0, "tokens": {"claude-haiku-5-5": 3151, "claude-opus-5-5": 17401885, "claude-sonnet-5-5": 4980038}},
            {"points": 1.0, "tokens": {"claude-fable-5-1": 2939271, "claude-haiku-5-5": 83446, "claude-opus-5-5": 27210374, "claude-sonnet-5-5": 3477888}},
            {"points": 1.0, "tokens": {"claude-fable-5-1": 1667801, "claude-opus-5-5": 13890036, "claude-sonnet-5-5": 2311295}},
            {"points": 1.0, "tokens": {"claude-fable-5-1": 4153530, "claude-opus-5-5": 36103747, "claude-sonnet-5-5": 5854694}},
            {"points": 1.0, "tokens": {"claude-opus-5-5": 54593932, "claude-sonnet-5-5": 291147}}]);
        let learned: Vec<tokens::Episode> = serde_json::from_value(episodes.clone()).unwrap();
        let fable = tokens::figures(&learned)["claude-fable-5-1"];
        let speed = 20_000_000. / fable;
        assert!(speed * 5. >= FAST_POINTS_PER_CHECK, "Fable at {fable} tokens a point: {speed} points a minute is not fast");
        let expected = 99. - ((speed * 6.).ceil() - 1.);
        let app = root.path().join("app");
        let (service, work) = home_spent_work_in_use(&app, episodes, 93.);
        let now = crate::util::now_millis();
        let frames: Vec<(serde_json::Value, u64)> = (0..20u64)
            .map(|i| (model_frame("claude-fable-5-1", &format!("msg_{i}"), 2, 1_000_000 - 3, None), now - 57_000 + i * 3_000))
            .collect();
        lease_frames(&service, &work, &frames);
        service.before_turn(&work, None);
        let published: View = gate::read_json(&app.join("engine-state/claude-quota.json")).unwrap();
        let point = published.act_at["seven_day"];
        let per_minute = published.speeds.get("seven_day").copied().unwrap_or(0.) * 60_000.;
        assert!((per_minute - speed).abs() < 1e-9, "Fable read at {per_minute} points a minute, as on main {speed}");
        assert_eq!(point, expected, "Fable at {fable} tokens a point, {per_minute} points a minute");
        assert!(point <= 93., "a Fable burst left the week's point at {point}");
        assert!(published.leaving.contains(&work), "Work at 93% during a Fable burst is not being left: {:?}", published.leaving);
    }

    /// **The spend counts both sources once** (§118): a request in Account 1's transcripts and a
    /// request a lease streamed (no transcript holds it), each priced at its own model's rates;
    /// the quota's own reader still gets the lease's tokens, from its own queue.
    #[test]
    fn the_spend_counts_the_transcripts_and_the_leases_requests() {
        let root = Scratch::new();
        let mut service = Service::open(&root.path().join("app")).unwrap();
        let folder = root.path().join("claude");
        service.transcripts_one = Some(folder.clone());
        let transcript = folder.join("projects").join("p").join("session.jsonl");
        fs::create_dir_all(transcript.parent().unwrap()).unwrap();
        // report.md's worked example: Opus 5.5, $0.0944854.
        let row = json!({"type": "assistant", "timestamp": "2026-10-10T04:46:13.800Z", "effort": "high",
            "message": {"id": "msg_t", "model": "claude-opus-5-5", "usage": {"input_tokens": 2, "output_tokens": 51,
                "cache_read_input_tokens": 447_967, "cache_creation_input_tokens": 483,
                "cache_creation": {"ephemeral_5m_input_tokens": 0, "ephemeral_1h_input_tokens": 483}}}});
        fs::write(&transcript, format!("{row}\n{row}\n")).unwrap();
        // A lease's Sonnet 5.5 frame: 1,000 x $2 + 2,000 x $10 + 50,000 x $0.10 + 4,000 x $2.50 = $0.037.
        service.token_sink().frame("1", &json!({"type": "assistant", "message": {"id": "msg_l", "model": "claude-sonnet-5-5",
            "usage": {"input_tokens": 1_000, "output_tokens": 2_000, "cache_read_input_tokens": 50_000,
                "cache_creation_input_tokens": 4_000}}}), crate::util::now_millis());
        // The first call answers at once, counting, and reads on its own thread.
        let first = service.spend_view(0);
        let waited = std::time::Instant::now();
        while !service.spend.ready() {
            assert!(waited.elapsed() < std::time::Duration::from_secs(30), "the first read never finished");
            std::thread::sleep(std::time::Duration::from_millis(10));
        }
        assert!(!first.ready, "the first call answers at once, counting, while the history is read");
        let view = service.spend_view(0);
        assert!(view.ready);
        assert_eq!(view.totals.requests, 2);
        assert!((view.totals.cost - (0.0944854 + 0.037)).abs() < 1e-12, "{}", view.totals.cost);
        assert_eq!(service.sink.take().len(), 1, "the quota's reader keeps its own copy of the lease's tokens");
        let live = service.spend_live();
        assert_eq!(live.counted, 2);
        let last = live.last.unwrap();
        assert_eq!((last.name.as_str(), last.tokens), ("Sonnet 5.5", 57_000));
        assert!((last.cost.unwrap() - 0.037).abs() < 1e-12);
    }

    /// **A normal quit keeps every request** (the review of 2dd1375d7, rv-20261011T085659Z: "CLEAN
    /// QUIT: before=$0.1889708/2 requests, reopen=$0.0944854/1"). A lease's requests are in no
    /// transcript, so the ledger is the only place they live, and a token scan saves it at most
    /// every 30 seconds. Two Opus 5.5 lease requests (report.md's worked example, $0.0944854 each),
    /// a scan after each, the second within 30 seconds of the first save; then the app quits
    /// (the service's own quit path, as main.rs calls it on exit) and opens again. By hand:
    /// 2 requests, 2 x $0.0944854 = $0.1889708.
    #[test]
    fn a_normal_quit_keeps_the_leases_requests_the_last_scan_did_not_save() {
        let root = Scratch::new();
        let app = root.path().join("app");
        let frame = |id: &str| json!({"type": "assistant", "message": {"id": id, "model": "claude-opus-5-5",
            "usage": {"input_tokens": 2, "output_tokens": 51, "cache_read_input_tokens": 447_967, "cache_creation_input_tokens": 483,
                "cache_creation": {"ephemeral_5m_input_tokens": 0, "ephemeral_1h_input_tokens": 483}}}});
        {
            let service = Service::open(&app).unwrap();
            service.token_sink().frame("1", &frame("msg_a"), crate::util::now_millis());
            service.track_tokens();
            service.token_sink().frame("1", &frame("msg_b"), crate::util::now_millis());
            service.track_tokens(); // within 30 seconds of the first save: not written
            assert_eq!(service.spend.totals(0).requests, 2, "both are counted while the app runs");
            service.shutdown();
        }
        let again = Service::open(&app).unwrap();
        again.spend_view(0);
        let waited = std::time::Instant::now();
        while !again.spend.ready() {
            assert!(waited.elapsed() < std::time::Duration::from_secs(30), "the first read never finished");
            std::thread::sleep(std::time::Duration::from_millis(10));
        }
        let t = again.spend_view(0).totals;
        assert_eq!(t.requests, 2, "reopened with {} request(s), ${:.7}; by hand 2, $0.1889708", t.requests, t.cost);
        assert!((t.cost - 0.1889708).abs() < 1e-12, "reopened at ${:.7}, by hand $0.1889708", t.cost);
    }

    /// **An old figure is never current** (handoff round 2, run 10: Work read 0.0% weekly for
    /// 27 minutes while its use rose, every check since answering null). Opus at 1,000,000
    /// tokens a point is learned from the app's own readings, the last good reading says 52%
    /// 20 minutes ago, and 3,000,000 Opus tokens were spent 10 minutes ago (outside the live
    /// minute, so no speed sees them). While the reading is older than the normal check, the
    /// decision reads 52 + 3 = 55%: past the test cut-off 54, so the account is being left. The
    /// figure shown stays 52%, with its age (`checked_at`) and as stale. A fresh reading of 53%
    /// is current again and moves nowhere: 53 is under 54.
    #[test]
    fn an_old_weekly_figure_is_moved_forward_by_the_tokens_since_it_and_shown_with_its_age() {
        let root = Scratch::new();
        let mut service = Service::open(&root.path().join("app")).unwrap();
        service.weekly_cutoff = parse_weekly_cutoff("1:54");
        let folder = root.path().join("claude");
        service.transcripts_one = Some(folder.clone());
        let transcript = folder.join("projects").join("p").join("session.jsonl");
        fs::create_dir_all(transcript.parent().unwrap()).unwrap();
        let now = crate::util::now_millis();
        let (minute, hour) = (60_000, 3_600_000);
        let append = |id: &str, at: u64, tokens: u64| {
            use io::Write;
            let t = time::OffsetDateTime::from_unix_timestamp_nanos(i128::from(at) * 1_000_000).unwrap();
            let stamp = format!("{:04}-{:02}-{:02}T{:02}:{:02}:{:02}.{:03}Z", t.year(), u8::from(t.month()), t.day(),
                t.hour(), t.minute(), t.second(), t.millisecond());
            let line = json!({"type": "assistant", "timestamp": stamp, "message": {"id": id, "model": "claude-opus-5-5",
                "usage": {"input_tokens": 0, "output_tokens": 1_000, "cache_creation_input_tokens": 0,
                    "cache_read_input_tokens": tokens - 1_000}}});
            let mut file = fs::OpenOptions::new().create(true).append(true).open(&transcript).unwrap();
            writeln!(file, "{line}").unwrap();
        };
        let week = |used: f64, at: u64| (vec![Window { id: "seven_day".into(), label: "Weekly".into(), used_percent: used,
            resets_at: Some(now + 72 * hour), duration_ms: 168 * hour }], at);
        let one = crate::claude_accounts::ACCOUNT_ONE;
        service.before_turn(one, Some(week(50., now - 3 * hour)));
        service.before_turn(one, Some(week(51., now - 2 * hour)));
        append("msg_1", now - 90 * minute, 1_000_000);
        service.before_turn(one, Some(week(52., now - hour)));
        service.before_turn(one, Some(week(52., now - 20 * minute)));
        append("msg_2", now - 10 * minute, 3_000_000);
        // Every check since came back null: no reading reaches the service.
        service.before_turn(one, None);
        let view = service.view();
        assert_eq!(view.windows[0].used_percent, 52., "the figure shown is the one read");
        assert_eq!(view.checked_at, Some(now - 20 * minute), "and it carries its age");
        assert_eq!(view.state, State::Stale);
        assert_eq!(view.leaving, vec![one.to_string()], "52% read 20 minutes ago + 3 points spent since = 55%, past 54");
        service.before_turn(one, Some(week(53., now)));
        assert!(service.view().leaving.is_empty(), "a fresh 53% is current and is not moved");
    }

    /// **One lease's result does not hand off an account with room** (2026-10-28 13:05-13:06Z:
    /// Work at 3% of its week and 28% of its five hours, Ray and Zach ordered to hand off, and
    /// an agent dispatch held 16 s). Work's two learned episodes exactly as the app kept them
    /// (`claude-token-points.json`); a lease's Opus turn whose `result` also reports 83,446 Haiku
    /// tokens no assistant frame showed (the 13:00 slot of the spend ledger: Haiku, 0 requests,
    /// 76,707 input and 6,739 output, all of it result remainder). Before the fix the fit gave
    /// Haiku 3,953 tokens a point, so the remainder was 21.1 points in the live minute; at the
    /// fast interval the point was 99 - (ceil(21.1 x (1 + 5)) - 1) = 99 - 126, clamped to 0, and
    /// Work at 3% was `leaving` (then the gate's handoff order) and held (the
    /// gate's `admission`) until the minute passed. Home at 99% is leaving all along. Again with
    /// 1,500 Haiku tokens in the second episode (the second review of d73436c94: a fix that
    /// still let Haiku be fitted alone read 59.5 points a minute there).
    #[test]
    fn a_leases_haiku_remainder_does_not_hand_off_an_account_with_room() {
        let root = Scratch::new();
        for haiku in [3_151, 1_500] {
            let episodes = json!([
                {"points": 1.0, "tokens": {"claude-haiku-5-5": 1029, "claude-opus-5-5": 40634401, "claude-sonnet-5-5": 18154910}},
                {"points": 1.0, "tokens": {"claude-haiku-5-5": haiku, "claude-opus-5-5": 17401885, "claude-sonnet-5-5": 4980038}}]);
            let app = root.path().join(format!("app-{haiku}"));
            let (service, work) = home_spent_work_in_use(&app, episodes, 3.);
            let now = crate::util::now_millis();
            let result = json!({"type": "result", "session_id": "lead", "modelUsage": {
                "claude-opus-5-5": {"inputTokens": 2, "outputTokens": 400, "cacheReadInputTokens": 180_000, "cacheCreationInputTokens": 0},
                "claude-haiku-5-5": {"inputTokens": 76_707, "outputTokens": 6_739, "cacheReadInputTokens": 0, "cacheCreationInputTokens": 0}}});
            lease_frames(&service, &work, &[(model_frame("claude-opus-5-5", "msg_lead", 2, 180_000, None), now - 20_000), (result, now - 1_000)]);
            service.before_turn(&work, None);
            let state = app.join("engine-state");
            let published: View = gate::read_json(&state.join("claude-quota.json")).unwrap();
            assert_eq!(published.leaving, vec!["1".to_string()], "only Home, at 99%, is being left; Work at 3% is not \
                (its point read {}, its weekly speed {} points a minute)", published.act_at["seven_day"],
                published.speeds.get("seven_day").copied().unwrap_or(0.) * 60_000.);
            assert_eq!(published.act_at["seven_day"], 99.);
            assert!(gate::admission(&state, crate::util::now_millis()).allows_work(), "{:?}", published.admission);
        }
    }

    /// **One model's whole-point readings keep their total over total** (the second review of
    /// dc6918a1d, its fixture through the service). Opus alone, 10M tokens for one point and 50M
    /// for the next: 30M a point, as main measures it. Then 59M Opus tokens in the last minute
    /// (the review's 60M is exactly 2 a minute, and f64 puts it a hair over: ceil(12.00...02) =
    /// 13): 1.967 points a minute, fast, I = 1 minute: 99 - (ceil(1.967 x 6 = 11.8) - 1) = 88, so
    /// Work at 89% is left. dc6918a1d pulled Opus toward its card at the dearest point (41.4M:
    /// 1.43 a minute, point 91, Work at 89% kept running).
    #[test]
    fn a_single_models_burst_hands_off_at_its_total_over_total() {
        let root = Scratch::new();
        let episodes = json!([{"points": 1.0, "tokens": {"claude-opus-5-5": 10_000_000}},
            {"points": 1.0, "tokens": {"claude-opus-5-5": 50_000_000}}]);
        let app = root.path().join("app");
        let (service, work) = home_spent_work_in_use(&app, episodes, 89.);
        let now = crate::util::now_millis();
        let frames: Vec<(Value, u64)> = (0..59u64).map(|i| (model_frame("claude-opus-5-5", &format!("msg_{i}"), 2, 1_000_000 - 3, None), now - 59_000 + i * 1_000)).collect();
        lease_frames(&service, &work, &frames);
        service.before_turn(&work, None);
        let published: View = gate::read_json(&app.join("engine-state/claude-quota.json")).unwrap();
        let point = published.act_at["seven_day"];
        assert_eq!(point, 88., "a 59M-token Opus minute put the week's point at {point} (weekly speed {} points a minute)",
            published.speeds.get("seven_day").copied().unwrap_or(0.) * 60_000.);
        assert!(published.leaving.contains(&work), "Work at 89% during an Opus burst is not being left: {:?}", published.leaving);
    }

    /// **A model with an episode of its own hands off at what it measured** (the second review of
    /// 0e2a10356, its fixture through the service). 40M Opus cache reads for one point, then 4M
    /// Sonnet input for the next ($8 of card each): Sonnet is 4M a point, as on main (its episode
    /// measures it). Then 7.6M Sonnet tokens in the last minute: 1.9 points a minute, fast,
    /// I = 1 minute: 99 - (ceil(1.9 x 6 = 11.4) - 1) = 88; Work at 89% is left. 0e2a10356 let the
    /// card pull Sonnet to 5.97M (1.27 a minute, point 92: Work at 89% kept running). (7.6M, not
    /// the review's 8M: 2.0 a minute exactly would put main's point on f64's rounding.)
    #[test]
    fn a_model_with_an_episode_of_its_own_hands_off_at_what_it_measured() {
        let root = Scratch::new();
        let episodes = json!([{"points": 1.0, "tokens": {"claude-opus-5-5": 40_000_000}},
            {"points": 1.0, "tokens": {"claude-sonnet-5-5": 4_000_000}}]);
        let app = root.path().join("app");
        let (service, work) = home_spent_work_in_use(&app, episodes, 89.);
        let now = crate::util::now_millis();
        let frames: Vec<(Value, u64)> = (0..19u64)
            .map(|i| (model_frame("claude-sonnet-5-5", &format!("msg_{i}"), 2, 400_000 - 3, None), now - 57_000 + i * 3_000)).collect();
        lease_frames(&service, &work, &frames);
        service.before_turn(&work, None);
        let published: View = gate::read_json(&app.join("engine-state/claude-quota.json")).unwrap();
        let point = published.act_at["seven_day"];
        assert!(point <= 89., "a 7.6M-token Sonnet minute left the week's point at {point} (weekly speed {} points a minute); \
            at Sonnet's measured 4M a point it is 88", published.speeds.get("seven_day").copied().unwrap_or(0.) * 60_000.);
        assert!(published.leaving.contains(&work), "Work at 89% during a Sonnet burst is not being left: {:?}", published.leaving);
    }

    /// **A model the episodes measure still hands off at its own speed** (the second review of
    /// d22fc43f8, its fixture through the service). Two one-point episodes where Opus and Fable
    /// always come in the same ratio and Sonnet apart, Sonnet at 4M tokens a point; then 8M Sonnet
    /// tokens in the last minute: 2 points a minute, fast, I = 1 minute:
    /// 99 - (ceil(2 x 6 = 12) - 1) = 88, so Work at 90% is left, as on main. d22fc43f8 read Sonnet
    /// with the pair at 7.04M (1.14 a minute, point 93: Work at 90% kept running).
    #[test]
    fn a_measured_models_burst_hands_off_beside_a_pair_the_episodes_cannot_separate() {
        let root = Scratch::new();
        let episodes = json!([
            {"points": 1.0, "tokens": {"claude-opus-5-5": 800_000, "claude-fable-5-1": 8_000, "claude-sonnet-5-5": 3_720_000}},
            {"points": 1.0, "tokens": {"claude-opus-5-5": 8_400_000, "claude-fable-5-1": 84_000, "claude-sonnet-5-5": 1_060_000}}]);
        let app = root.path().join("app");
        let (service, work) = home_spent_work_in_use(&app, episodes, 90.);
        let now = crate::util::now_millis();
        let frames: Vec<(Value, u64)> = (0..8u64)
            .map(|i| (model_frame("claude-sonnet-5-5", &format!("msg_{i}"), 2, 1_000_000 - 3, None), now - 56_000 + i * 7_000)).collect();
        lease_frames(&service, &work, &frames);
        service.before_turn(&work, None);
        let published: View = gate::read_json(&app.join("engine-state/claude-quota.json")).unwrap();
        let point = published.act_at["seven_day"];
        assert!(point <= 90., "an 8M-token Sonnet minute left the week's point at {point} (weekly speed {} points a minute); \
            at Sonnet's measured 4M a point it is 88", published.speeds.get("seven_day").copied().unwrap_or(0.) * 60_000.);
        assert!(published.leaving.contains(&work), "Work at 90% during a Sonnet burst is not being left: {:?}", published.leaving);
    }

    /// **A late Fable `result` does not hand off an account with room** (the third review of the
    /// late-frame fix, rv-20261029T115538Z, finding 1, its fixture through the service). Work's
    /// first two episodes with Fable 5.1 in Haiku's place (1,029 and 3,151 tokens), then a lease
    /// whose `result` reports 3M Fable tokens no frame showed. At Fable's list price (16M a point
    /// against Opus 5.5's 40M) that is 0.1875 a minute, not fast, so I = 5 minutes and H 5:
    /// 99 - (ceil(0.1875 x 10 = 1.875) - 1) = 98, and Work at 3% is not left. Main fitted Fable
    /// at a few thousand tokens a point (point 0); d22fc43f8 held it at its worst-case bound,
    /// 147,761 (20.3 a minute, point 0). Read from its card at Work's dearest point (19.89M; two
    /// episodes cannot measure three models): 0.151 a minute, ceil(1.51) - 1 = 1, point 98.
    #[test]
    fn a_late_minority_result_does_not_hand_off_an_account_with_room() {
        let root = Scratch::new();
        let episodes = json!([
            {"points": 1.0, "tokens": {"claude-fable-5-1": 1029, "claude-opus-5-5": 40634401, "claude-sonnet-5-5": 18154910}},
            {"points": 1.0, "tokens": {"claude-fable-5-1": 3151, "claude-opus-5-5": 17401885, "claude-sonnet-5-5": 4980038}}]);
        let app = root.path().join("app");
        let (service, work) = home_spent_work_in_use(&app, episodes, 3.);
        let now = crate::util::now_millis();
        let result = json!({"type": "result", "session_id": "lead", "modelUsage": {
            "claude-fable-5-1": {"inputTokens": 3_000_000, "outputTokens": 0, "cacheReadInputTokens": 0, "cacheCreationInputTokens": 0}}});
        lease_frames(&service, &work, &[(result, now - 1_000)]);
        service.before_turn(&work, None);
        let published: View = gate::read_json(&app.join("engine-state/claude-quota.json")).unwrap();
        let point = published.act_at["seven_day"];
        assert!(point >= 98., "a late 3M-token Fable result moved the week's point to {point} (weekly speed {} points a minute); \
            at Fable's list price it is 98", published.speeds.get("seven_day").copied().unwrap_or(0.) * 60_000.);
        assert_eq!(published.leaving, vec!["1".to_string()], "only Home, at 99%, is being left; Work at 3% is not");
    }

    /// **A dear minority's burst hands off when its spend requires it** (the third review,
    /// finding 2, its fixture through the service). Four one-point mixes of Opus 5.5, Sonnet 5.5,
    /// Fable 5.1 and Haiku 5.5 at their list ratios (40M, 80M, 16M, 1,600M tokens a point), then
    /// 20 Fable requests of 1M tokens in the last minute: at 16M a point, 1.25 a minute, fast, so
    /// I = 1 minute: 99 - (ceil(1.25 x 6 = 7.5) - 1) = 92. Main's fit gives Fable 9.34M (87);
    /// d22fc43f8 read Fable with Opus at 111.8M (0.18 a minute, point 98: Work at 93% kept
    /// running). Any figure under 33.3M is more than 0.6 a minute, at or under 93.
    #[test]
    fn a_dear_minoritys_burst_hands_off_when_its_spend_requires() {
        let root = Scratch::new();
        let mix = |o: u64, s: u64, f: u64, h: u64| json!({"points": 1.0, "tokens": {"claude-opus-5-5": o,
            "claude-sonnet-5-5": s, "claude-fable-5-1": f, "claude-haiku-5-5": h}});
        let episodes = json!([mix(34_000_000, 14_500_000, 700_000, 100_000), mix(40_000_000, 21_500_000, 2_200_000, 90_000),
            mix(18_000_000, 19_500_000, 1_900_000, 110_000), mix(18_500_000, 22_500_000, 1_000_000, 160_000)]);
        let app = root.path().join("app");
        let (service, work) = home_spent_work_in_use(&app, episodes, 93.);
        let now = crate::util::now_millis();
        let frames: Vec<(Value, u64)> = (0..20u64)
            .map(|i| (model_frame("claude-fable-5-1", &format!("msg_{i}"), 2, 1_000_000 - 3, None), now - 57_000 + i * 3_000)).collect();
        lease_frames(&service, &work, &frames);
        service.before_turn(&work, None);
        let published: View = gate::read_json(&app.join("engine-state/claude-quota.json")).unwrap();
        let point = published.act_at["seven_day"];
        assert!(point <= 93., "a 20M-token Fable burst left the week's point at {point} (weekly speed {} points a minute); \
            at Fable's list price it is 92", published.speeds.get("seven_day").copied().unwrap_or(0.) * 60_000.);
        assert!(published.leaving.contains(&work), "Work at 93% during a Fable burst is not being left: {:?}", published.leaving);
    }

    #[test]
    fn a_null_answer_before_the_first_reading_uses_the_normal_interval() {
        let mut s = Snapshot::default();
        let mut at = NOW;
        for _ in 0..5 {
            s.empty(ReadError::NoReading, at);
            let next = s.view(policy(), at).next_check_at.expect("a next check");
            assert_eq!(next - at, REFRESH_INTERVAL_MS);
            at = next;
        }
        s.accept(snapshot(20., 3_600_000).windows, at);
        s.empty(ReadError::NoReading, at + 1_000);
        assert_eq!(s.view(policy(), at + 1_000).next_check_at, Some(at + 1_000 + REFRESH_INTERVAL_MS),
            "with a reading in hand, the normal schedule");
    }

    /// **The view says whether the account is signed in, and only what was established**: not
    /// known before the first check, signed out from Claude Code's own `auth status`
    /// (`probe.rs`), signed in once a reading has arrived. The account card draws its verdict
    /// from this, never "No reading yet" (`ui/accounts.js`).
    #[test]
    fn the_view_carries_the_sign_in_the_last_check_established() {
        let mut s = Snapshot::default();
        assert_eq!(s.view(policy(), NOW).signed_in, None, "nothing checked yet");
        s.empty(ReadError::SignedOut, NOW);
        let view = s.view(policy(), NOW);
        assert_eq!(view.signed_in, Some(false));
        assert_eq!(view.message.as_deref(), Some("This Claude account is not signed in on this Mac."));
        s.empty(ReadError::Unsupported, NOW + 1);
        assert_eq!(s.view(policy(), NOW + 1).signed_in, Some(false),
            "no limits alone says nothing new about the sign-in, so the last verdict stands");
        s.empty(ReadError::SignedInNoLimits, NOW + 1);
        let view = s.view(policy(), NOW + 1);
        assert_eq!(view.signed_in, Some(true), "a signed-in verdict stands without a usage reading");
        assert!(view.windows.is_empty());
        s.accept(snapshot(20., 3_600_000).windows, NOW + 2);
        assert_eq!(s.view(policy(), NOW + 2).signed_in, Some(true));
    }

    /// **A sign-in verdict is never lost because one later check failed** (mid-job review
    /// rv-20261021T233844Z-10df0b1f-1846, finding 1): when the verdict lived only in the last
    /// check's error, one check where Claude Code did not answer replaced it with `Failed`, the
    /// verdict dropped to unknown and the card offered Sign in to a signed-in account. Only an
    /// answer about the sign-in (signed out, signed in without limits, a reading) changes it.
    #[test]
    fn a_failed_check_never_erases_what_the_last_answer_said_about_the_sign_in() {
        for (verdict, want) in [(ReadError::SignedOut, Some(false)), (ReadError::SignedInNoLimits, Some(true))] {
            let mut s = Snapshot::default();
            s.empty(verdict, NOW);
            for (i, later) in [ReadError::Failed, ReadError::Malformed, ReadError::NoReading, ReadError::Unsupported].into_iter().enumerate() {
                let at = NOW + 1 + i as u64;
                s.empty(later, at);
                assert_eq!(s.view(policy(), at).signed_in, want, "{verdict:?} then {later:?}");
            }
        }
        let mut s = Snapshot::default();
        s.accept(snapshot(20., 3_600_000).windows, NOW);
        s.empty(ReadError::Failed, NOW + 1);
        assert_eq!(s.view(policy(), NOW + 1).signed_in, Some(true), "a reading, then a failed check");
        s.empty(ReadError::SignedOut, NOW + 2);
        assert_eq!(s.view(policy(), NOW + 2).signed_in, Some(false), "a signed-out answer still changes it");
    }

    #[test]
    fn weekly_hold_ends_with_its_window_and_does_not_mask_the_five_hour_decision() {
        let mut state = snapshot(100., RESET_EXEMPTION_MS - 1);
        state.windows.push(Window { id: "seven_day".into(), label: "Weekly".into(),
            used_percent: 99., resets_at: Some(NOW + 600_000), duration_ms: 604_800_000 });
        assert_eq!(state.view(policy(), NOW).admission, Admission::Held { resets_at: NOW + 600_000 });
        // An old high reading also holds; time passing alone cannot invent allowance.
        assert!(matches!(state.view(policy(), NOW + 300_000).admission, Admission::Held { .. }));
        // Past the weekly reset only the five-hour window holds, inside its 20 minutes. Until
        // 2026-10-29 that admitted work at once; now it is the staggered release, and at 100%
        // nothing is released: it waits for the five-hour reset.
        let five_hour_only = |view: View| (view.admission, view.release.map(|r| r.allows(1, 0, 1)));
        assert_eq!(five_hour_only(state.view(policy(), NOW + 600_000)),
            (Admission::Held { resets_at: NOW + RESET_EXEMPTION_MS - 1 }, Some(false)));
        state.windows[1].resets_at = None;
        assert_eq!(five_hour_only(state.view(policy(), NOW)),
            (Admission::Held { resets_at: NOW + RESET_EXEMPTION_MS - 1 }, Some(false)));
        let fresh_five = snapshot(10., 3_600_000).windows;
        state.accept(fresh_five, NOW);
        assert!(state.view(policy(), NOW).admission.allows_work());
        assert_eq!(state.view(policy(), NOW).state, State::Stale);
        // A current weekly reading still applies independently of the five-hour rule.
        state.windows[1].resets_at = Some(NOW + 600_000);
        state.windows[0] = snapshot(100., RESET_EXEMPTION_MS - 1).windows.remove(0);
        state.error = None;
        state.windows[1].used_percent = 98.99;
        // Inside the 20-minute window the five-hour hold is released staggered, by the gate
        // (`stagger`), never all at once: the view holds and carries what a release is judged on.
        let view = state.view(policy(), NOW);
        assert_eq!(view.admission, Admission::Held { resets_at: NOW + RESET_EXEMPTION_MS - 1 });
        assert!(view.release.is_some(), "the weekly window does not hold, so the window's release applies");
        state.windows[0].resets_at = Some(NOW + 3_600_000);
        assert!(matches!(state.view(policy(), NOW).admission, Admission::Held { .. }));
    }

    #[test]
    fn threshold_and_twenty_minute_boundaries() {
        assert_eq!(
            snapshot(92.99, RESET_EXEMPTION_MS)
                .view(policy(), NOW)
                .admission,
            Admission::Ready
        );
        assert!(matches!(
            snapshot(93., RESET_EXEMPTION_MS)
                .view(policy(), NOW)
                .admission,
            Admission::Held { .. }
        ));
        // **Changed 2026-10-29 (Rich's decision after Work's 09:50Z limit).** This read Ready:
        // 100% with 19:59 left released every held call at once. Inside the window the view now
        // holds, with the release the gate staggers (`stagger::admit`); outside it, none.
        let near = snapshot(100., RESET_EXEMPTION_MS - 1).view(policy(), NOW);
        assert_eq!(near.admission, Admission::Held { resets_at: NOW + RESET_EXEMPTION_MS - 1 });
        assert_eq!(near.release.map(|r| (r.used, r.resets_at)), Some((100., NOW + RESET_EXEMPTION_MS - 1)));
        assert!(!near.release.unwrap().allows(1, 0, 1), "at 100% nothing is released: it waits for the reset");
        assert_eq!(snapshot(93., RESET_EXEMPTION_MS).view(policy(), NOW).release, None, "the window has not begun");
        assert_eq!(
            snapshot(93., 0).view(policy(), NOW).admission,
            Admission::Unknown
        );
        assert_eq!(
            snapshot(100., 0).view(Policy::default(), NOW).admission,
            Admission::Disabled
        );
        assert_eq!(
            snapshot(100., 1).view(policy(), NOW - 1).admission,
            Admission::Unknown
        );
    }
    #[test]
    fn five_minute_polling_at_every_usage_level_and_across_a_reset() {
        for used in [0., 69.99, 70., 93., 100.] {
            let interval = 300_000;
            let s = snapshot(used, 18_000_000);
            assert_eq!(s.view(policy(), NOW).next_check_at, Some(NOW + interval));
            assert_eq!(s.view(policy(), NOW + interval - 1).state, State::Fresh);
            assert_eq!(
                s.view(policy(), NOW + interval).state,
                State::Stale
            );
        }
        assert_eq!(
            snapshot(20., 60_000).view(policy(), NOW).next_check_at,
            Some(NOW + REFRESH_INTERVAL_MS)
        );
    }
    #[test]
    fn stale_high_reading_holds_then_exempts_without_inventing_a_reset() {
        let mut s = snapshot(94., 3_600_000);
        s.error = Some(ReadError::Failed);
        assert!(matches!(
            s.view(policy(), NOW).admission,
            Admission::Held { .. }
        ));
        // Inside the window: still held, released staggered by the gate (`stagger`).
        let near = s.view(policy(), NOW + 2_400_001);
        assert_eq!(near.admission, Admission::Held { resets_at: NOW + 3_600_000 });
        // No speed measured before the hold or since: no measurement, so nobody goes before the
        // reset (second review of 2026-10-29, finding 2).
        assert!(near.release.is_some_and(|r| !r.allows(1, 0, 1)), "94% with no speed measured: it waits");
        // The climb into the hold measured: projected from the stale reading itself (taken an
        // hour before the reset), 0.1 points a minute reaches 94 + 0.1 x 60 = 100 and waits,
        // 0.05 reaches 94 + 0.05 x 60 = 97 and one may go.
        s.rise_log.insert("five_hour".into(), vec![(90., 0.1 / 60_000.)]);
        let measured = s.view(policy(), NOW + 2_400_001);
        assert!(measured.release.is_some_and(|r| !r.allows(1, 0, 1)), "94% at 0.1 a minute for 60: 100%");
        s.rise_log.insert("five_hour".into(), vec![(90., 0.05 / 60_000.)]);
        let measured = s.view(policy(), NOW + 2_400_001);
        assert!(measured.release.is_some_and(|r| r.allows(1, 0, 1)), "94% at 0.05 a minute: one may go");
        assert_eq!(
            s.view(policy(), NOW + 3_600_000).admission,
            Admission::Unknown
        );
        s.windows[0].resets_at = None;
        assert_eq!(s.view(policy(), NOW).admission, Admission::Unknown);
    }
    #[test]
    fn normalization_ignores_billing_and_rejects_invalid_percentages() {
        let response = json!({"rate_limits_available":true,"session":{"secret":"never retained"},"rate_limits":{
            "five_hour":{"utilization":93,"resets_at":"2026-09-25T12:00:00Z"},
            "seven_day":{"utilization":101}, "extra_usage":{"utilization":45,"spend":100},
            "model_scoped":[{"display_name":"Fable","utilization":25,"resets_at":"bad"}]}});
        let windows = normalize(&response).unwrap();
        assert_eq!(windows.len(), 2);
        assert!(windows[0].resets_at.is_some());
        assert_eq!(windows[1].resets_at, None);
        assert_eq!(windows[1].label, "Weekly · Fable");
        assert!(!serde_json::to_string(&windows).unwrap().contains("secret"));
        assert_eq!(
            normalize(&json!({"rate_limits_available":false})),
            Err(ReadError::Unsupported)
        );
        assert_eq!(
            normalize(&json!({"rate_limits_available":true,"rate_limits":{}})),
            Err(ReadError::Malformed)
        );
    }
    // ---- §108 and plan §15 answers 10-11: the speed of use --------------------------------

    fn five_hour_at(used: f64) -> Vec<Window> {
        snapshot(used, 3 * 3_600_000).windows
    }
    /// Both windows: five-hour at `five`%, weekly at `weekly`% (reset in two days).
    fn both_at(five: f64, weekly: f64) -> Vec<Window> {
        let mut windows = five_hour_at(five);
        windows.push(Window { id: "seven_day".into(), label: "Weekly".into(), used_percent: weekly,
            resets_at: Some(NOW + 48 * 3_600_000), duration_ms: 168 * 3_600_000 });
        windows
    }

    #[test]
    fn a_fast_rise_below_eighty_uses_the_real_provider_deadline() {
        let at = NOW + REFRESH_INTERVAL_MS;
        let windows = |used, weekly| {
            let mut windows = both_at(used, weekly);
            windows.push(Window { id: "model:Fable".into(), label: "Weekly · Fable".into(),
                used_percent: used, resets_at: Some(NOW + 48 * 3_600_000), duration_ms: 168 * 3_600_000 });
            windows
        };
        let mut snapshot = Snapshot::default();
        snapshot.accept(windows(55., 64.), NOW);
        snapshot.accept(windows(78., 77.), at);
        snapshot.shared_checked_at = Some(at);
        snapshot.shared_interval_ms = Some(REFRESH_INTERVAL_MS);
        snapshot.shared_next_at = Some(at + REFRESH_INTERVAL_MS);
        let reading = snapshot.reading_with(None, at + 90_000);
        assert_eq!(reading.interval(), FAST_REFRESH_INTERVAL_MS);
        assert!(reading.reaches(&reading.windows[0], 93.), "the five-hour window can fill before the next provider reading");
        assert!(reading.reaches_weekly(&reading.windows[1]), "the general week uses the same real wait");
        assert!(reading.reaches(&reading.windows[2], 99.9), "the Fable switch uses the same real wait");
        assert_eq!(snapshot.view(policy(), at + 90_000).state, State::Fresh);
        assert_eq!(snapshot.view(policy(), at + REFRESH_INTERVAL_MS).state, State::Stale);
        snapshot.empty(ReadError::NoReading, at + REFRESH_INTERVAL_MS);
        snapshot.shared_next_at = Some(at + 2 * REFRESH_INTERVAL_MS);
        assert_eq!(snapshot.view(policy(), at + REFRESH_INTERVAL_MS).state, State::Stale);
    }

    #[test]
    fn a_failed_provider_check_does_not_age_a_newer_streamed_window() {
        let minute = 60_000;
        let fable = |used| Window { id: "model:Fable".into(), label: "Weekly · Fable".into(), used_percent: used,
            resets_at: Some(NOW + 48 * 3_600_000), duration_ms: 168 * 3_600_000 };
        let provider_reading = |used| {
            let mut windows = both_at(used, used);
            windows.push(fable(used));
            windows
        };
        let mut snapshot = Snapshot::default();
        snapshot.accept(provider_reading(70.), NOW);
        snapshot.accept(provider_reading(73.1), NOW + 5 * minute);
        snapshot.shared_checked_at = Some(NOW + 5 * minute);
        snapshot.shared_interval_ms = Some(5 * minute);
        let recent = NOW + 34 * minute;
        snapshot.shared_next_at = Some(recent + 5 * minute);
        snapshot.empty(ReadError::NoReading, recent - minute);
        snapshot.observe(&both_at(84.4, 84.4), recent - minute);
        snapshot.observe(&both_at(85., 85.), recent);
        let reading = snapshot.reading_with(None, recent);
        assert!(!reading.reaches(&reading.windows[0], 93.), "the five-hour figure is fresh from the stream");
        assert!(!reading.reaches_weekly(&reading.windows[1]), "the weekly figure is fresh from the stream");
        assert_eq!(reading.windows[2].used_percent, 73.1, "the older provider figure remains available");
        assert!(!reading.speeds.contains_key("model:Fable"), "a refused stale sample cannot forecast Fable use without tokens");

        snapshot.observe(&[fable(85.6)], recent + minute);
        let provider_at = recent + 10_000;
        snapshot.apply_shared(shared_usage::Saved {
            requested_at: Some(provider_at), finished_at: Some(provider_at),
            answer: Some(shared_usage::Answer { checked_at: provider_at, windows: vec![fable(78.)] }),
            ..shared_usage::Saved::default()
        }, REFRESH_INTERVAL_MS);
        let reading = snapshot.reading_with(None, recent + minute);
        assert_eq!(reading.windows.iter().find(|w| fable::is_window(&w.id)).unwrap().used_percent, 85.6,
            "the provider cache preserves a newer Fable stream frame");
    }

    #[test]
    fn an_overdue_provider_reply_keeps_a_forecast_for_the_next_stream_frame() {
        let mut snapshot = Snapshot::default();
        let checked = NOW + 60_000;
        let due = checked + REFRESH_INTERVAL_MS;
        snapshot.accept(five_hour_at(70.), NOW);
        snapshot.accept(five_hour_at(73.1), checked);
        snapshot.shared_checked_at = Some(checked);
        snapshot.shared_interval_ms = Some(REFRESH_INTERVAL_MS);
        snapshot.shared_next_at = Some(due);
        snapshot.observe(&five_hour_at(90.3), due + 5_000);
        let view = snapshot.view(policy(), due + 5_000);
        assert!(matches!(view.admission, Admission::Held { .. }),
            "an outstanding provider reply must leave room for continued use");
    }

    #[test]
    fn measured_weekly_pause_uses_the_available_room_and_releases_on_reset() {
        let gap = REFRESH_INTERVAL_MS;
        let at = NOW + gap;
        let mut state = Snapshot::default();
        state.accept(both_at(95., 98.8), NOW);
        state.shared_interval_ms = Some(gap);
        state.shared_next_at = Some(at + gap);
        state.accept(both_at(95., 99.1), at);
        let view = state.view(policy(), at);
        assert!((99.1..100.).contains(&view.act_at["seven_day"]));
        assert_eq!(view.act_at["five_hour"], 93., "the desktop's numeric setting is the user's");
        assert!(!state.reading_with(None, at).leaving(at));
        state.shared_next_at = Some(at + 2 * gap);
        state.accept(both_at(30., 99.6), at + gap);
        assert!(state.reading_with(None, at + gap).leaving(at + gap), "a slow week pauses before 100%");

        let check = at + gap;
        state.shared_interval_ms = Some(FAST_REFRESH_INTERVAL_MS);
        state.shared_next_at = Some(check + FAST_REFRESH_INTERVAL_MS);
        // A fresh cycle with a fast rise leaves before either old fallback or 100%.
        let fast_end = NOW + 50 * 3_600_000;
        let fast = |used| Window { id: "seven_day".into(), label: "Weekly".into(),
            used_percent: used, resets_at: Some(fast_end), duration_ms: 168 * 3_600_000 };
        state.accept(vec![fast(82.)], at);
        state.accept(vec![fast(94.)], check);
        assert!(state.reading_with(None, check).leaving(check));
        state.accept(vec![fast(94.)], check + gap);
        assert!(!state.reading_with(None, check + gap).leaving(check + gap), "a settled pace restores usable headroom");
        assert!(!state.reading_with(None, fast_end).leaving(fast_end));
    }

    #[test]
    fn flat_weekly_readings_do_not_assume_the_account_will_stay_idle() {
        let mut state = Snapshot::default();
        let at = NOW + REFRESH_INTERVAL_MS;
        state.shared_interval_ms = Some(REFRESH_INTERVAL_MS);
        state.shared_next_at = Some(at + REFRESH_INTERVAL_MS);
        state.accept(both_at(20., 99.4), NOW);
        state.accept(both_at(20., 99.4), at);
        assert_eq!(state.view(policy(), at).act_at["seven_day"], 99.);
    }

    #[test]
    fn whole_weekly_ticks_keep_the_existing_fast_use_and_release_rules() {
        let mut state = Snapshot::default();
        let gap = REFRESH_INTERVAL_MS;
        for (i, used) in [95., 96., 97., 97.].into_iter().enumerate() {
            let at = NOW + i as u64 * gap;
            state.shared_interval_ms = Some(gap);
            state.shared_next_at = Some(at + gap);
            state.accept(both_at(20., used), at);
            let view = state.view(policy(), at);
            assert!(view.weekly_pause_points.is_empty(), "whole ticks use the existing rule");
            assert_eq!(view.admission, Admission::Ready);
        }
    }

    /// **§108: when usage speeds up a lot, the quota is checked every minute instead of 5**
    /// (answer 10 allows a minute; `FAST_REFRESH_INTERVAL_MS` carries the read-cost
    /// measurement). "A lot" is 5 points or more per five-minute check (1 point a minute, 3x a
    /// five-hour window's even pace). The 2026-09-29 run measured 3.7 to 4 a minute: 7% -> 11%
    /// in one minute here. Ordinary use measured about 0.33 a minute: 50% -> 50.33% is not fast.
    #[test]
    fn fast_usage_is_projected_without_accelerating_the_provider_read() {
        let mut fast = Snapshot::default();
        fast.accept(five_hour_at(7.), NOW);
        fast.accept(five_hour_at(11.), NOW + 60_000);
        let view = fast.view(policy(), NOW + 60_000);
        assert_eq!(view.refresh_interval_ms, FAST_REFRESH_INTERVAL_MS);
        assert_eq!(view.next_check_at, Some(NOW + 60_000 + REFRESH_INTERVAL_MS));
        assert_eq!(view.state, State::Fresh);

        let mut normal = Snapshot::default();
        normal.accept(five_hour_at(50.), NOW);
        normal.accept(five_hour_at(50.33), NOW + 60_000);
        let view = normal.view(policy(), NOW + 60_000);
        assert_eq!(view.refresh_interval_ms, REFRESH_INTERVAL_MS);
        assert_eq!(view.next_check_at, Some(NOW + 60_000 + 5 * 60_000));
        // A reading of a NEW window (another reset time) starts again with no speed.
        normal.accept(snapshot(1., 5 * 3_600_000).windows, NOW + 120_000);
        assert!(normal.speeds.is_empty());
    }

    /// **§108's case, at its MEASURED speed: 15 parallel Fable workers.** Reed's reading of the
    /// 2026-09-29 run (richos-hq `docs/research/2026-10-04-fifteen-fable-workers-quota-burn.md`):
    /// the five-hour window went 7% -> 100% in about 25 minutes, 3.7 to 4 points a minute,
    /// about 11x ordinary use (0.33 a minute); 93% was crossed between two five-minute checks
    /// and the first alarm came at 98%. At 4 a minute, checked every minute, the 93% point
    /// already lands before the wall: the last check under it (92.9%) is followed one minute
    /// later by one that reads at most 96.9% and holds. At twice that speed (8 a minute) the
    /// point moves to 100 - 8 = 92%, so the hold comes at 92.5%, before 93% — and the
    /// separate-process gate, reading the published file, agrees.
    #[test]
    fn a_fast_five_hour_burn_holds_before_100_and_before_93_when_the_speed_demands_it() {
        let mut s = Snapshot::default();
        s.accept(five_hour_at(88.9), NOW);
        s.accept(five_hour_at(92.9), NOW + 60_000);
        assert!(s.reading().fast());
        assert_eq!(s.view(policy(), NOW + 60_000).act_at["five_hour"], 93.);
        assert_eq!(s.view(policy(), NOW + 60_000).admission, Admission::Ready);
        assert!(s.reading().projected(&s.windows[0]) < 100., "the next check comes before the wall");
        s.accept(five_hour_at(96.9), NOW + 120_000);
        assert!(matches!(s.view(policy(), NOW + 120_000).admission, Admission::Held { .. }), "held at 96.9%, never at 100%");

        let mut double = Snapshot::default();
        double.accept(five_hour_at(84.5), NOW);
        double.accept(five_hour_at(92.5), NOW + 60_000);
        let view = double.view(policy(), NOW + 60_000);
        assert!((view.act_at["five_hour"] - 92.).abs() < 1e-9, "{:?}", view.act_at);
        assert!(matches!(view.admission, Admission::Held { .. }), "held at 92.5%, before 93%");
        let dir = Scratch::new();
        let state = dir.path().join("engine-state");
        atomic_write(&state.join("claude-quota.json"), &view).unwrap();
        atomic_write(&dir.path().join("claude-quota-policy.json"), &policy()).unwrap();
        assert!(matches!(gate::admission(&state, NOW + 60_000), Admission::Held { .. }));
    }

    /// D14: a jump from 20% to 95% between two quick readings must not print a negative line.
    #[test]
    fn a_huge_jump_between_two_readings_never_puts_the_line_below_zero() {
        let mut s = Snapshot::default();
        s.accept(five_hour_at(20.), NOW);
        s.accept(five_hour_at(95.), NOW + 30_000);
        let view = s.view(policy(), NOW + 30_000);
        let at = view.act_at["five_hour"];
        assert!((0. ..=100.).contains(&at), "line was {at}");
        assert!(matches!(view.admission, Admission::Held { .. }), "it still holds at once");
    }

    /// **One window read two ways is still one window.** The probe's reset time is an ISO
    /// string and the stream's whole seconds, so the same window can differ by a fraction of
    /// a second; a speed must still be measured across them (it was never measured across a
    /// probe and a streamed reading before this tolerance, found on the guest walk).
    #[test]
    fn a_probe_reading_and_a_streamed_reading_of_one_window_measure_a_speed() {
        let mut s = Snapshot::default();
        s.accept(five_hour_at(50.), NOW);
        let mut streamed = five_hour_at(54.);
        streamed[0].resets_at = streamed[0].resets_at.map(|t| t + 400);
        s.observe(&streamed, NOW + 60_000);
        assert!(s.reading().fast(), "4 points in a minute across probe and stream: {:?}", s.speeds);
        // A genuinely new window (an hour later) is not the same one.
        let mut next = five_hour_at(1.);
        next[0].resets_at = next[0].resets_at.map(|t| t + 3_600_000);
        s.observe(&next, NOW + 120_000);
        assert!(s.speeds.is_empty());
    }

    /// **The rise into the hold outlives the rises above the line** (second review of
    /// 2026-10-29, finding 2). With the pause line at 85%: 80% to 86% in five minutes is the
    /// rise into the hold, 1 point a minute (whole points, the first unseen: 5 / 5). Twelve
    /// readings above the line follow, 0.7 points a minute. Eight rises were kept, so the twelve
    /// evicted the one from 80% and the speed before the hold read 0. Now one rise per whole
    /// point is kept, and the speed before the hold is still the 1 point a minute.
    #[test]
    fn the_speed_before_the_hold_survives_many_rises_above_the_line() {
        let mut s = Snapshot::default();
        s.accept(five_hour_at(80.), NOW);
        s.accept(five_hour_at(86.), NOW + 5 * 60_000);
        for k in 1..=12u64 {
            s.accept(five_hour_at(86. + 0.7 * k as f64), NOW + (5 + k) * 60_000);
        }
        assert!(s.rise_log["five_hour"].len() <= 101, "bounded: one rise per whole point");
        let per_minute = s.pre_hold("five_hour", 85.) * 60_000.;
        assert!((per_minute - 1.).abs() < 1e-9, "the rise from 80%: {per_minute} points a minute");
    }

    /// **A hold the speed brought on under 93% outlives the held team's flat reading** (review
    /// rv-20261029T150133Z-2f57a3fd-6d74, finding 1, its probe `early-hold.py`). 80% -> 92% in
    /// one minute, 19 minutes before the reset: whole points, the first unseen, so 11 points a
    /// minute; checked every minute, the point is 100 - 11 = 89%, and 92% holds. One of ten is
    /// judged at 92 + 1.1 x 19 = 112.9: nobody goes. The held team's next reading is 92% again,
    /// a speed of 0. Before, the point went back to 93%, 92% was under it, the view said Ready
    /// and all ten went at once. Now it holds at 89% on the speed before the hold, in the
    /// service's view and in the gate's own recomputation. Then Stu's own turn (never held)
    /// moves it to 92.4% a minute on, at least 0.4 points a minute: that rise started at 92%,
    /// over the 89% point, so it is a rise during the hold and never replaces the one into it.
    #[test]
    fn a_speed_hold_under_93_holds_through_the_held_teams_flat_and_slow_readings() {
        const MINUTE: u64 = 60_000;
        let at = |used: f64| snapshot(used, 19 * MINUTE).windows;
        let mut s = Snapshot::default();
        s.accept(at(80.), NOW - MINUTE);
        s.accept(at(92.), NOW);
        let pre = s.pre_hold("five_hour", 93.) * MINUTE as f64;
        assert!((pre - 11.).abs() < 1e-9, "{pre} points a minute");
        let held = s.view(policy(), NOW);
        assert_eq!(held.admission, Admission::Held { resets_at: NOW + 19 * MINUTE });
        assert!(held.release.is_some_and(|r| !r.allows(1, 0, 10)), "92 + 1.1 x 19 = 112.9");

        let dir = Scratch::new();
        let state = dir.path().join("engine-state");
        atomic_write(&dir.path().join("claude-quota-policy.json"), &policy()).unwrap();
        let check = |s: &Snapshot, at: u64, what: &str| {
            let view = s.view(policy(), at);
            assert_eq!(view.admission, Admission::Held { resets_at: NOW + 19 * MINUTE }, "{what}: the service");
            assert!(view.release.is_some_and(|r| !r.allows(1, 0, 10)), "{what}: nobody is released early");
            atomic_write(&state.join("claude-quota.json"), &view).unwrap();
            let (gate, release) = gate::decide(&state, None, at);
            assert!(matches!(gate, Admission::Held { .. }), "{what}: the gate, {gate:?}");
            assert!(release.is_some_and(|r| !r.allows(1, 0, 10)), "{what}: the gate releases nobody early");
        };
        s.accept(at(92.), NOW + MINUTE);
        assert_eq!(s.speeds["five_hour"], 0., "the held team's flat reading measures 0");
        check(&s, NOW + MINUTE, "flat at 92%");
        s.accept(at(92.4), NOW + 2 * MINUTE);
        assert!(s.speeds["five_hour"] > 0., "Stu's own turn is measured");
        assert!((s.pre_hold("five_hour", 93.) * MINUTE as f64 - 11.).abs() < 1e-9, "the rise into the hold is kept");
        check(&s, NOW + 2 * MINUTE, "92.4% after Stu's turn");
    }

    /// **Plan §15 answer 10, point 3: a measured jump moves BOTH check points at once**, and the
    /// published view (the panel's) carries them. Five-hour gaining 8 a minute: 100 - 8 = 92
    /// (from 93). Weekly gaining 2 a minute, checked every minute: the next check and a
    /// 5-minute handoff (the default until one is measured) use 2 x (1 + 5) = 12 points, so the
    /// weekly handoff point is 99 - (12 - 1) = 88, and 88 + 12 = 100 (weekly-switch plan §1;
    /// 78 while the guessed handoff was 10 minutes). Both windows' rise into 40% and 60% was
    /// seen a minute before, so their whole points are measured as they are.
    #[test]
    fn a_measured_jump_moves_both_check_points_and_the_view_shows_them() {
        let mut s = Snapshot::default();
        s.accept(both_at(39., 59.), NOW - 60_000);
        s.accept(both_at(40., 60.), NOW);
        assert_eq!(s.view(policy(), NOW).act_at, [("five_hour".to_string(), 93.), ("seven_day".to_string(), 99.)].into());
        s.accept(both_at(48., 62.), NOW + 60_000);
        let act = s.view(policy(), NOW + 60_000).act_at;
        assert!((act["five_hour"] - 92.).abs() < 1e-9 && (act["seven_day"] - 88.).abs() < 1e-9, "{act:?}");
    }

    // ---- the weekly switch handoff (richos-hq docs/plans/2026-10-07-weekly-switch-handoff.md) --

    /// **Plan §1, the weekly handoff point moves as early as the measured speed requires**
    /// (his words, 2026-10-07: *"the percentage for the switch needs to be adjusted dynamically
    /// so that this doesn't happen"*, "this" being 100% before the switch). With the 5-minute
    /// handoff used until one is measured, `s x (I + H)` is the speed times 10 minutes when
    /// checked every 5, and times 6 when the speed is fast enough to check every minute:
    /// - 0.05 a minute: 0.05 x 10 = 0.5 points, 1 or less, so 99;
    /// - 0.15 a minute: 0.15 x 10 = 1.5 points, so 98;
    /// - 0.25 a minute: 0.25 x 10 = 2.5 points, so 97;
    /// - 1 point in 3 minutes, its rise into 60% seen a minute earlier: (1 / 3) x 10 = 3.3
    ///   points, so 96 (`one_whole_point_after_a_steady_reading_is_not_an_abnormal_speed` is
    ///   the same point timed from the last of many equal readings, which is no speed);
    /// - 4 a minute (fast, checked every minute): 4 x 6 = 24 points, so 76.
    ///
    /// At every speed the point plus `s x (I + H)` is at or under 100: the next check and the
    /// handoff end by 100%. The published point and the weekly hold agree: at the point the
    /// view holds, a tenth under it the view admits.
    #[test]
    fn the_weekly_handoff_point_moves_as_early_as_the_measured_speed_requires() {
        for (gain, minutes, interval, point) in [
            (0.05, 1, REFRESH_INTERVAL_MS, 99.),
            (0.15, 1, REFRESH_INTERVAL_MS, 98.),
            (0.25, 1, REFRESH_INTERVAL_MS, 97.),
            (1., 3, REFRESH_INTERVAL_MS, 96.),
            (4., 1, FAST_REFRESH_INTERVAL_MS, 76.),
        ] {
            let mut s = Snapshot::default();
            s.accept(both_at(39., 59.), NOW - 60_000);
            s.accept(both_at(40., 60.), NOW);
            let at = NOW + minutes * 60_000;
            s.accept(both_at(40., 60. + gain), at);
            let view = s.view(policy(), at);
            assert_eq!(view.refresh_interval_ms, interval, "{gain} in {minutes} min");
            assert!((view.act_at["seven_day"] - point).abs() < 1e-9, "{gain} in {minutes} min: {:?}", view.act_at);
            assert_eq!(view.act_at["five_hour"], 93., "the five-hour point is untouched");
            let reading = s.reading();
            let wait_and_handoff = reading.speeds["seven_day"] * (reading.interval() + HANDOFF_DEFAULT_MS) as f64;
            assert!(point + wait_and_handoff <= 100. + 1e-9, "{gain} in {minutes} min: {point} + {wait_and_handoff} passes 100");
            for (used, held) in [(point - 0.1, false), (point, true)] {
                s.windows[1].used_percent = used;
                let admission = s.view(policy(), at).admission;
                assert_eq!(matches!(admission, Admission::Held { .. }), held, "{gain} in {minutes} min at {used}%: {admission:?}");
            }
        }
    }

    /// **One whole point is not a speed** (nightly 65, 2026-10-18: Work was left at 96% of its
    /// week, not at his 99%). Claude reports the week in whole points. Work read 95% for many
    /// minutes and 96% at 22:48:39Z; the speed was taken from the last 95% reading to the first
    /// 96% one, a minute or two apart, so one point looked like abnormal speed and the point
    /// moved to 96. The real pace was 96% -> 97% in about 74 minutes. A speed is measured from
    /// the first reading of a value; a value whose rise was not seen (the first reading after
    /// launch) may already have been nearly a point higher, so that point is not counted.
    #[test]
    fn one_whole_point_after_a_steady_reading_is_not_an_abnormal_speed() {
        let mut s = Snapshot::default();
        s.accept(both_at(6., 95.), NOW);
        for minute in [4, 8, 12, 16] {
            s.observe(&both_at(6., 95.), NOW + minute * 60_000);
        }
        let at = NOW + 17 * 60_000;
        s.observe(&both_at(6., 96.), at);
        let view = s.view(policy(), at);
        assert_eq!(view.act_at["seven_day"], 99., "{:?} {:?}", view.act_at, s.speeds);
        assert_eq!(view.refresh_interval_ms, REFRESH_INTERVAL_MS);
        // The next point, 74 minutes later, is measured edge to edge: normal speed, still 99.
        s.observe(&both_at(6., 97.), at + 74 * 60_000);
        assert_eq!(s.view(policy(), at + 74 * 60_000).act_at["seven_day"], 99.);
        // A real burn in whole points is still caught once one rise has been seen.
        let mut burn = Snapshot::default();
        burn.accept(both_at(6., 93.), NOW);
        burn.observe(&both_at(6., 94.), NOW + 60_000);
        burn.observe(&both_at(6., 97.), NOW + 120_000);
        let view = burn.view(policy(), NOW + 120_000);
        assert_eq!(view.refresh_interval_ms, FAST_REFRESH_INTERVAL_MS);
        assert!(view.act_at["seven_day"] <= 97., "{:?}", view.act_at);
    }

    /// **A burst after a long unchanged stretch still switches before 100%** (review
    /// rv-20261019T005929Z-e3d9ad03-3e7b, finding 1; its fixture's numbers), through the
    /// switch decision every turn makes (`Service::before_turn`, the lease's streamed reading).
    /// Account 1 reads 90% of its week every five minutes for two hours, then 98% five minutes
    /// later. Timed from the first 90% reading only, that was 8 points in 125 minutes, a normal
    /// speed, so the point stayed 99 and the next reading was 100%. From the last 90% reading it
    /// is at least 7 points in 5 minutes = 1.4 a minute: fast, checked every minute, and the
    /// point is 99 - (ceil(1.4 x 1 + 1.4 x 5) - 1) = 99 - (ceil(8.4) - 1) = 91, so 98 switches.
    #[test]
    #[cfg(unix)]
    fn a_burst_after_two_unchanged_hours_switches_before_the_week_runs_out() {
        let root = Scratch::new();
        let bin = fake_claude(root.path());
        let service = Service::open(root.path()).unwrap();
        let work = service.accounts.add("Work").unwrap();
        usage(&root.path().join("usage-1.json"), 10., 90., "2099-01-05T00:00:00Z");
        usage(&work.folder.clone().unwrap().join("usage.json"), 0., 10., "2099-01-06T00:00:00Z");
        service.set_policy(policy()).unwrap();
        service.refresh(&bin, true);
        assert_eq!(service.accounts.in_use().id, "1");
        let week = |used: f64| vec![Window { id: "seven_day".into(), label: "Weekly".into(), used_percent: used,
            resets_at: Some(4_102_444_800_000), duration_ms: 168 * 3_600_000 }];
        let start = crate::util::now_millis() + 60_000;
        for minute in (0..=120).step_by(5) {
            assert_eq!(service.before_turn("1", Some((week(90.), start + minute * 60_000))), "1", "unchanged at minute {minute}");
        }
        assert_eq!(service.before_turn("1", Some((week(98.), start + 125 * 60_000))), work.id,
            "98% after the burst: {:?}", service.view().act_at);
    }

    /// **EVERY PLACE THE APP LEARNS WHETHER AN ACCOUNT IS SIGNED IN WRITES IT, AND A FAILED READ
    /// AFTER IT NEVER ERASES IT** (Andreas issues 1-2; reviews rv-20261021T233844Z-10df0b1f-1846,
    /// rv-20261022T035101Z-dd8cd796-0c4b and rv-20261022T045201Z-01ee03b2-84d0 found the places
    /// one at a time). One row per place, run for Account 1 and for an added account (Work)
    /// where it applies, each on a fresh service whose record first says `prior`. After the
    /// place's event the card's verdict is `want`, and it is still `want` after a usage read
    /// that got no answer. Every failing row is named, not only the first.
    #[test]
    fn every_place_the_sign_in_becomes_known_writes_it_and_a_failed_read_never_erases_it() {
        use crate::provider_auth::AuthState;
        #[derive(Clone, Copy, PartialEq)]
        enum Who { Both, AccountOne, Added }
        fn record(s: &Service, id: &str, f: impl FnOnce(&mut Snapshot)) {
            if id == crate::claude_accounts::ACCOUNT_ONE {
                f(&mut s.snapshot.lock().unwrap());
            } else {
                let folder = s.accounts.folder(id).unwrap();
                let mut extra = s.extra.lock().unwrap();
                f(&mut extra.entry(id.to_string()).or_insert_with(|| s.reader(folder)).1);
            }
        }
        fn verdict(s: &Service, id: &str) -> Option<bool> {
            s.view().accounts.into_iter().find(|a| a.id == id).and_then(|a| a.signed_in)
        }
        fn other(s: &Service, id: &str) -> String {
            s.accounts.list().into_iter().find(|a| a.id != id).unwrap().id
        }
        fn read_as(error: ReadError) -> impl Fn(&Service, &str, u64) {
            move |s, id, at| record(s, id, |r| r.empty(error, at))
        }
        // A relaunch: a fresh service whose added account's first usage read gets no answer,
        // and whose Claude Code says, when asked, that the account is signed in (or not).
        fn relaunch(logged_in: bool) -> impl Fn(&Service, &str, u64) {
            move |s, _, _| {
                use std::os::unix::fs::PermissionsExt;
                let root = Scratch::new();
                let bin = root.path().join("claude-fixture");
                let flag = if logged_in { "True" } else { "False" };
                fs::write(&bin, format!("#!/usr/bin/env python3\nimport json, sys\nif sys.argv[1:4] == ['auth', 'status', '--json']:\n    print(json.dumps({{'loggedIn': {flag}}}))\n    sys.exit(0 if {flag} else 1)\nsys.exit(1)\n")).unwrap();
                fs::set_permissions(&bin, fs::Permissions::from_mode(0o700)).unwrap();
                s.refresh_accounts(&bin, true);
            }
        }
        type Event = Box<dyn Fn(&Service, &str, u64)>;
        // (place, whose record, the record before, the place's event, the record after)
        type Row = (&'static str, Who, Option<bool>, Event, Option<bool>);
        let rows: Vec<Row> = vec![
            ("startup check: signed in", Who::Both, Some(false), Box::new(|s, id, _| s.sign_in_known(id, &AuthState::Connected)), Some(true)),
            ("startup check: signed out", Who::Both, Some(true), Box::new(|s, id, _| s.sign_in_known(id, &AuthState::SignedOut)), Some(false)),
            ("auth check: signed out after a usage reading", Who::Both, Some(true),
                Box::new(|s, id, at| { record(s, id, |r| r.accept(live(10.).windows, at)); s.sign_in_known(id, &AuthState::SignedOut); }), Some(false)),
            ("startup check: no answer", Who::Both, Some(true), Box::new(|s, id, _| s.sign_in_known(id, &AuthState::Failed)), Some(true)),
            ("startup check: Claude Code missing", Who::Both, Some(false), Box::new(|s, id, _| s.sign_in_known(id, &AuthState::Unavailable)), Some(false)),
            ("browser sign-in: the connection changes, then Connected", Who::AccountOne, Some(false),
                Box::new(|s, id, _| { s.set_connecting(true); s.set_connecting(false); s.sign_in_known(id, &AuthState::Connected) }), Some(true)),
            ("browser sign-in: Connected, no record yet", Who::Added, None, Box::new(|s, id, _| s.sign_in_known(id, &AuthState::Connected)), Some(true)),
            ("browser sign-in: Connected after signed out", Who::Added, Some(false), Box::new(|s, id, _| s.sign_in_known(id, &AuthState::Connected)), Some(true)),
            ("browser sign-in: stopped before it finished", Who::Both, Some(false), Box::new(|s, id, _| s.sign_in_known(id, &AuthState::Cancelled)), Some(false)),
            ("browser sign-in: Account 1 canceled after the connection changes", Who::AccountOne, Some(false),
                Box::new(|s, id, _| { s.set_connecting(true); s.set_connecting(false); s.sign_in_known(id, &AuthState::Cancelled); }), Some(false)),
            ("browser sign-in: Account 1 failed after the connection changes", Who::AccountOne, Some(true),
                Box::new(|s, id, _| { s.set_connecting(true); s.set_connecting(false); s.sign_in_known(id, &AuthState::Failed); }), Some(true)),
            ("usage read: a reading", Who::Both, Some(false), Box::new(|s, id, at| record(s, id, |r| r.accept(live(10.).windows, at))), Some(true)),
            ("usage read: streamed by the lease", Who::Both, Some(false), Box::new(|s, id, at| record(s, id, |r| r.observe(&live(10.).windows, at))), Some(true)),
            ("usage read: signed out", Who::Both, Some(true), Box::new(read_as(ReadError::SignedOut)), Some(false)),
            ("usage read: signed in without limits", Who::Both, Some(false), Box::new(read_as(ReadError::SignedInNoLimits)), Some(true)),
            ("usage read: no answer", Who::Both, Some(true), Box::new(read_as(ReadError::Failed)), Some(true)),
            ("usage read: unreadable", Who::Both, Some(true), Box::new(read_as(ReadError::Malformed)), Some(true)),
            ("usage read: no figures", Who::Both, Some(false), Box::new(read_as(ReadError::NoReading)), Some(false)),
            ("usage read: no limits, auth status silent", Who::Both, Some(true), Box::new(read_as(ReadError::Unsupported)), Some(true)),
            ("account switch: the other account is put in use", Who::Both, Some(true),
                Box::new(|s, id, at| { let o = other(s, id); record(s, &o, |r| r.accept(live(10.).windows, at)); s.use_account_first(&o).unwrap(); }), Some(true)),
            ("weekly reset used: the reading is forgotten", Who::AccountOne, Some(true), Box::new(|s, _, _| s.forget_reading()), Some(true)),
            ("sign-out: Remove", Who::Added, Some(true), Box::new(|s, id, _| { s.remove_account(id).unwrap(); }), None),
            ("relaunch: no answer from the first read, auth status says signed in", Who::Added, None, Box::new(relaunch(true)), Some(true)),
            ("relaunch: no answer from the first read, auth status says signed out", Who::Added, None, Box::new(relaunch(false)), Some(false)),
        ];
        let mut failures = Vec::new();
        for (place, who, prior, event, want) in &rows {
            for one in [true, false] {
                if (*who == Who::AccountOne && !one) || (*who == Who::Added && one) { continue; }
                let root = Scratch::new();
                let service = Service::open(root.path()).unwrap();
                let work = service.accounts.add("Work").unwrap();
                let id = if one { crate::claude_accounts::ACCOUNT_ONE.to_string() } else { work.id.clone() };
                let now = crate::util::now_millis();
                match prior {
                    Some(false) => record(&service, &id, |r| r.empty(ReadError::SignedOut, now)),
                    Some(true) => record(&service, &id, |r| r.empty(ReadError::SignedInNoLimits, now)),
                    None => {}
                }
                event(&service, &id, now + 1);
                let after = verdict(&service, &id);
                let account = service.view().accounts.into_iter().find(|a| a.id == id);
                let message = account.as_ref().and_then(|a| a.message.clone()).unwrap_or_default();
                if *want == Some(false) && account.is_some_and(|a| !a.windows.is_empty()) {
                    failures.push(format!("{place} (account {id}): signed out but still carrying usage figures"));
                }
                if (*want == Some(true) && message.contains("not signed in"))
                    || (*want == Some(false) && message.contains("is signed in")) {
                    failures.push(format!("{place} (account {id}): {want:?} contradicts its message: {message}"));
                }
                let after_failed = if service.accounts.folder(&id).is_some() || one {
                    record(&service, &id, |r| r.empty(ReadError::Failed, now + 2));
                    verdict(&service, &id)
                } else { after };
                if after != *want || after_failed != *want {
                    failures.push(format!("{place} (account {id}): from {prior:?}, want {want:?}, got {after:?}, then {after_failed:?} after a failed read"));
                }
            }
        }
        assert!(failures.is_empty(), "{} place(s) do not keep the sign-in:\n{}", failures.len(), failures.join("\n"));
    }

    #[test]
    fn revealing_an_email_keeps_only_its_auth_verdict_and_never_a_contradictory_message() {
        use std::os::unix::fs::PermissionsExt;
        use crate::provider_auth::{AuthState, SignedInAs};
        let root = Scratch::new();
        let service = Service::open(root.path()).unwrap();
        let work = service.accounts.add("Work").unwrap();
        let bin = root.path().join("claude-fixture");
        fs::write(&bin, "#!/usr/bin/env python3\nfrom pathlib import Path\nprint(Path(__file__).with_suffix('.json').read_text())\n").unwrap();
        fs::set_permissions(&bin, fs::Permissions::from_mode(0o700)).unwrap();
        for id in ["1", work.id.as_str()] {
            service.sign_in_known(id, &AuthState::SignedOut);
            fs::write(bin.with_extension("json"), r#"{"loggedIn":true,"email":"reader@fixture.invalid","orgId":"private-fixture-org"}"#).unwrap();
            assert!(matches!(service.account_email(&bin, id).unwrap(), SignedInAs::Email { .. }));
            let view = service.view();
            let account = view.accounts.iter().find(|a| a.id == id).unwrap();
            assert_eq!(account.signed_in, Some(true));
            assert!(!account.message.as_deref().unwrap_or("").contains("not signed in"));
            let serialized = serde_json::to_string(&view).unwrap();
            assert!(!serialized.contains("reader@fixture.invalid") && !serialized.contains("private-fixture-org"));
            fs::write(bin.with_extension("json"), r#"{"loggedIn":false}"#).unwrap();
            assert_eq!(service.account_email(&bin, id).unwrap(), SignedInAs::SignedOut);
            let view = service.view();
            let account = view.accounts.iter().find(|a| a.id == id).unwrap();
            assert_eq!(account.signed_in, Some(false));
            assert!(account.windows.is_empty());
            assert!(account.message.as_deref().unwrap().contains("not signed in"));
            fs::write(bin.with_extension("json"), "{}").unwrap();
            assert_eq!(service.account_email(&bin, id).unwrap(), SignedInAs::Unknown);
            assert_eq!(service.view().accounts.iter().find(|a| a.id == id).unwrap().signed_in, Some(false));
        }
        assert!(service.account_email(&bin, "missing").is_err());
    }

    #[test]
    fn the_test_cut_off_is_one_account_and_one_percent() {
        assert_eq!(parse_weekly_cutoff("2:51"), Some(("2".to_string(), 51.)));
        assert_eq!(parse_weekly_cutoff(" 1 : 37.5 "), Some(("1".to_string(), 37.5)));
        for wrong in ["", "51", ":51", "2:", "2:abc", "2:101", "2:-1", "2:NaN"] {
            assert_eq!(parse_weekly_cutoff(wrong), None, "{wrong:?}");
        }
    }

    /// A weekly-and-five-hour reading taken now, its windows resetting in the future.
    fn live(weekly: f64) -> Snapshot {
        let now = crate::util::now_millis();
        Snapshot {
            windows: vec![
                Window { id: "five_hour".into(), label: "Five-hour".into(), used_percent: 10.,
                    resets_at: Some(now + 3_600_000), duration_ms: 18_000_000 },
                Window { id: "seven_day".into(), label: "Weekly".into(), used_percent: weekly,
                    resets_at: Some(now + 48 * 3_600_000), duration_ms: 168 * 3_600_000 },
            ],
            checked_at: Some(now),
            ..Default::default()
        }
    }

    /// **Plan §1 and §4: `leaving` lists only the account past its point, and the test cut-off
    /// applies to one account only.** Two accounts, both at 51% of the week; the app launched
    /// with `RICHOS_TEST_WEEKLY_CUTOFF=2:51`. Only Work (2) is leaving: Account 1 at the same
    /// 51% is not. With Work in use, the switch leaves it for Account 1 at once. Account 1
    /// then at 99% is leaving too, at the ordinary point. One account with automatic pause on
    /// is published as well: leaving at 99%, not at 98.9%.
    #[test]
    fn leaving_lists_only_the_account_past_its_point_and_the_cut_off_is_one_account() {
        let dir = Scratch::new();
        let mut service = Service::open(dir.path()).unwrap();
        service.weekly_cutoff = parse_weekly_cutoff("2:51");
        let work = service.accounts.add("Work").unwrap();
        *service.snapshot.lock().unwrap() = live(51.);
        let calls = std::sync::Arc::new(std::sync::atomic::AtomicUsize::new(0));
        service.extra.lock().unwrap().insert(work.id.clone(), (
            std::sync::Arc::new(Mutex::new(Box::new(FakeSource { calls, result: Err(ReadError::Failed) }) as Box<dyn Source>)),
            live(51.)));
        assert_eq!(service.view().leaving, vec![work.id.clone()], "only the cut-off account is past its point");
        assert_eq!(service.view().act_at["seven_day"], 99., "Account 1, in use, keeps 99");
        service.accounts.use_first(&work.id).unwrap();
        assert_eq!(service.view().act_at["seven_day"], 51., "Work, in use, has the cut-off as its point");
        service.decide();
        assert_eq!(service.accounts.in_use().id, crate::claude_accounts::ACCOUNT_ONE, "the switch fires at the same point");
        *service.snapshot.lock().unwrap() = live(99.);
        assert_eq!(service.view().leaving, vec!["1".to_string(), work.id.clone()]);

        let dir = Scratch::new();
        let service = Service::open(dir.path()).unwrap();
        service.set_policy(Policy { enabled: true, pause_percent: 93 }).unwrap();
        *service.snapshot.lock().unwrap() = live(98.9);
        assert!(service.view().leaving.is_empty());
        *service.snapshot.lock().unwrap() = live(99.);
        assert_eq!(service.view().leaving, vec!["1".to_string()], "published with one account too");
    }

    #[test]
    fn faster_weekly_checks_keep_the_cutoff_and_do_not_queue_conversation_updates() {
        let dir = Scratch::new();
        let mut service = Service::open(dir.path()).unwrap();
        service.weekly_cutoff = parse_weekly_cutoff("1:51");
        let mut fast = live(30.);
        fast.speeds.insert("seven_day".into(), 3. / 60_000.);
        *service.snapshot.lock().unwrap() = fast;
        assert_eq!(service.view().act_at["seven_day"], 34.);
        assert_eq!(service.view().refresh_interval_ms, FAST_REFRESH_INTERVAL_MS);
        assert!(service.take_notes().is_empty());
        service.snapshot.lock().unwrap().speeds.clear();
        assert_eq!(service.view().act_at["seven_day"], 51.);
        assert_eq!(service.view().refresh_interval_ms, REFRESH_INTERVAL_MS);
        assert!(service.take_notes().is_empty());
    }

    /// **Plan §15 answer 11: when the speed comes back down, everything resets.** After the
    /// burn above, a reading a minute later that gained 0.3 points: checking is every 5 minutes
    /// again and both check points are 93% and 99% again. A way in needs its way out.
    #[test]
    fn a_return_to_normal_speed_restores_the_five_minute_interval_and_both_normal_check_points() {
        let mut s = Snapshot::default();
        s.accept(both_at(40., 60.), NOW);
        s.accept(both_at(48., 62.), NOW + 60_000);
        assert_eq!(s.view(policy(), NOW + 60_000).refresh_interval_ms, FAST_REFRESH_INTERVAL_MS);
        s.accept(both_at(48.3, 62.02), NOW + 120_000);
        let view = s.view(policy(), NOW + 120_000);
        assert_eq!(view.refresh_interval_ms, REFRESH_INTERVAL_MS);
        assert_eq!(view.next_check_at, Some(NOW + 120_000 + REFRESH_INTERVAL_MS));
        let act = view.act_at;
        assert_eq!((act["five_hour"], act["seven_day"]), (93., 99.), "{act:?}");
    }

    /// **Plan §15 answer 10, point 2: an EXPECTED rise.** Three leases started within a minute
    /// switch checking to every minute before any speed is measured (no speed exists: one
    /// reading only). Three agent dispatches written by the gate do the same on a fresh
    /// service. Ten minutes later, with no measured speed, it is every 5 minutes again.
    #[test]
    fn an_expected_rise_does_not_change_the_shared_read_deadline() {
        for by_dispatch in [false, true] {
            let dir = Scratch::new();
            let service = Service::open(dir.path()).unwrap();
            let calls = std::sync::Arc::new(std::sync::atomic::AtomicUsize::new(0));
            let mut windows = snapshot(20., 3_600_000).windows;
            windows[0].resets_at = Some(crate::util::now_millis() + 3_600_000);
            *service.source.lock().unwrap() = Box::new(FakeSource { calls, result: Ok(windows) });
            let initial = service.refresh(Path::new("unused"), true);
            assert_eq!(initial.refresh_interval_ms, REFRESH_INTERVAL_MS);
            if by_dispatch {
                let now = crate::util::now_millis();
                fs::write(dir.path().join("engine-state").join(DISPATCH_LOG), format!("{now}\n{now}\n{now}\n")).unwrap();
                service.refresh(Path::new("unused"), false);
            } else {
                for _ in 0..3 { service.lease_started(); }
            }
            let view = service.view();
            assert!(view.speeds.is_empty(), "nothing was measured yet");
            assert_eq!(view.refresh_interval_ms, FAST_REFRESH_INTERVAL_MS, "dispatch={by_dispatch}");
            assert_eq!(view.next_check_at, initial.next_check_at);
            let later = crate::util::now_millis() + EXPECTED_RISE_MS + 1;
            assert_eq!(service.snapshot.lock().unwrap().view(policy(), later).refresh_interval_ms, REFRESH_INTERVAL_MS,
                "the expected rise ends by itself");
        }
    }

    /// **Z2 / G13 of the two-day cleanup: every reading is kept, oldest first, never rewritten.**
    /// Otto's trace of 2026-10-29 09:50Z could not recover the readings of 09:30-09:48Z, because
    /// `claude-quota.json` keeps only the latest. One refresh reads Account 1 (a figure) and an
    /// added Work (signed out); a turn then merges a reading its lease streamed. All three are in
    /// the history, each naming its account and where it came from, and the first two lines are
    /// still exactly as written. On main the history file does not exist.
    #[test]
    fn every_reading_is_appended_to_the_history_and_none_is_rewritten() {
        let dir = Scratch::new();
        let service = Service::open(dir.path()).unwrap();
        let work = service.accounts.add("Work").unwrap();
        let calls = std::sync::Arc::new(std::sync::atomic::AtomicUsize::new(0));
        let now = crate::util::now_millis();
        let at = |used: f64| vec![Window { id: "five_hour".into(), label: "Five-hour".into(), used_percent: used,
            resets_at: Some(now + 3_600_000), duration_ms: 18_000_000 }];
        *service.source.lock().unwrap() = Box::new(FakeSource { calls: calls.clone(), result: Ok(at(20.)) });
        service.extra.lock().unwrap().insert(work.id.clone(), (
            std::sync::Arc::new(Mutex::new(Box::new(FakeSource { calls, result: Err(ReadError::SignedOut) }) as Box<dyn Source>)),
            Snapshot::default()));
        service.refresh(Path::new("unused"), false);
        let history = dir.path().join("engine-state/claude-quota-readings.jsonl");
        let lines = |text: &str| text.lines().map(|l| serde_json::from_str::<Value>(l).unwrap()).collect::<Vec<_>>();
        let first = fs::read_to_string(&history).expect("the readings are written to the history");
        let read = lines(&first);
        assert_eq!(read.len(), 2, "{first}");
        assert_eq!((read[0]["account"].as_str(), read[0]["source"].as_str()), (Some("1"), Some("probe")));
        assert_eq!(read[0]["windows"][0]["usedPercent"], json!(20.0));
        assert_eq!((read[1]["account"].as_str(), read[1]["error"].as_str()), (Some(work.id.as_str()), Some("SignedOut")));
        service.before_turn("1", Some((at(30.), now + 1_000)));
        let second = fs::read_to_string(&history).unwrap();
        assert!(second.starts_with(&first), "earlier readings are never rewritten:\n{second}");
        let streamed = &lines(&second)[2];
        assert_eq!((streamed["account"].as_str(), streamed["source"].as_str()), (Some("1"), Some("streamed")));
        assert_eq!((streamed["at"].as_u64(), streamed["windows"][0]["usedPercent"].clone()), (Some(now + 1_000), json!(30.0)));
    }

    // ---- fill-first: several accounts, read by fake `claude` scripts -------------------

    /// A fake `claude` that answers `get_usage` with the figures in `usage.json` of the
    /// folder it was started under (`CLAUDE_CONFIG_DIR`), or `usage-1.json` beside it for
    /// Account 1, which runs with the app's own environment. `root` is the quota service's
    /// data folder, so an added account's folder is under `root/claude-accounts/`.
    #[cfg(unix)]
    pub(crate) fn fake_claude(root: &Path) -> PathBuf {
        use std::os::unix::fs::PermissionsExt;
        let path = root.join("claude-fixture");
        fs::write(&path, format!(r#"#!/usr/bin/env python3
import json, os, sys
{ADDED_ACCOUNT_PY}
usage = os.path.join(os.environ["CLAUDE_CONFIG_DIR"], "usage.json") if added else "{}"
for line in sys.stdin:
    v = json.loads(line)
    kind = v["request"]["subtype"]
    five, weekly, weekly_reset = json.load(open(usage))
    limits = {{"seven_day": {{"utilization": weekly, "resets_at": weekly_reset}}}}
    if five is not None:
        limits["five_hour"] = {{"utilization": five, "resets_at": "2099-01-01T00:00:00Z"}}
    payload = {{}} if kind == "initialize" else {{"rate_limits_available": True, "rate_limits": limits}}
    print(json.dumps({{"type": "control_response", "response": {{"subtype": "success", "request_id": v["request_id"], "response": payload}}}}), flush=True)
"#, root.join("usage-1.json").display())).unwrap();
        fs::set_permissions(&path, fs::Permissions::from_mode(0o700)).unwrap();
        path
    }
    /// Python for a fake `claude` beside the quota service's data folder: `root` is that
    /// folder and `added` says whether this process runs for an added account, whose
    /// `CLAUDE_CONFIG_DIR` the probe sets to a folder under `root/claude-accounts/`. Account 1's
    /// reader inherits the caller's `CLAUDE_CONFIG_DIR`, which can be ANY folder, including
    /// one of the developer's own `.../claude-accounts/<id>` (the lead's session on its second
    /// account, 2026-10-29): only the test's own folder says it is an added account.
    #[cfg(unix)]
    const ADDED_ACCOUNT_PY: &str = r#"root = os.path.dirname(os.path.realpath(__file__))
_accounts = os.path.join(root, "claude-accounts") + os.sep
_folder = os.environ.get("CLAUDE_CONFIG_DIR", "")
added = bool(_folder) and os.path.realpath(_folder).startswith(_accounts)"#;

    pub(crate) fn usage(path: &Path, five: f64, weekly: f64, weekly_reset: &str) {
        fs::write(path, serde_json::to_vec(&json!([five, weekly, weekly_reset])).unwrap()).unwrap();
    }
    /// An account with no five-hour limit: Claude Code's answer carries only `seven_day`, as the
    /// CEO's own account did on 2026-10-31 (`~/.claude/statusline-payload.json` at 18:23Z:
    /// `{"seven_day": {"used_percentage": 49, ...}}`, no `five_hour`).
    pub(crate) fn usage_weekly_only(path: &Path, weekly: f64, weekly_reset: &str) {
        fs::write(path, serde_json::to_vec(&json!([null, weekly, weekly_reset])).unwrap()).unwrap();
    }

    /// **His answer 2, both settings, on readings taken by the real probe under each folder.**
    /// Account 1's five-hour window is at 93%; Account 2 ("Work") is at 10%. With Pause (the
    /// default) nothing moves: the 93% rule pauses exactly as before. With Switch, Account 2
    /// is put in use, the one-line notice is written once something runs under it, and the
    /// top-level reading every existing
    /// reader uses now describes Account 2.
    #[test]
    #[cfg(unix)]
    fn at_93_percent_of_the_five_hour_window_pause_stays_and_switch_moves_to_the_next_account() {
        let root = Scratch::new();
        let bin = fake_claude(root.path());
        let service = Service::open(root.path()).unwrap();
        let work = service.accounts.add("Work").unwrap();
        usage(&root.path().join("usage-1.json"), 93., 40., "2099-01-05T00:00:00Z");
        usage(&work.folder.clone().unwrap().join("usage.json"), 10., 20., "2099-01-06T00:00:00Z");
        service.set_policy(policy()).unwrap();
        let view = service.refresh(&bin, true);
        assert_eq!(view.at_threshold, crate::claude_accounts::AtThreshold::Pause, "Pause is the default");
        assert_eq!(service.accounts.in_use().id, "1", "Pause never switches");
        assert_eq!(view.accounts.len(), 2);
        assert_eq!(view.accounts[1].windows[0].used_percent, 10., "Account 2 was read under its own folder");
        assert_eq!(view.windows[0].used_percent, 93.);

        let view = service.set_at_threshold(crate::claude_accounts::AtThreshold::Switch).unwrap();
        assert_eq!(service.accounts.in_use().id, work.id, "Switch moves to the account with room");
        assert_eq!(view.windows[0].used_percent, 10., "the published reading is the account in use");
        assert!(view.accounts[1].in_use && !view.accounts[0].in_use);
        assert_eq!(service.accounts.take_notice(), None, "nothing has run under Work yet");
        assert_eq!(view.last_switch, None, "no card before the switch has happened");
        service.accounts.ran_on("reply-on-work", &work.id);
        // Round 18's words. The five-hour reset is 2099, and before the webview has said its
        // offset the span is said, so only the parts that do not move with the clock are exact.
        let line = service.accounts.take_notice().unwrap();
        assert!(line.starts_with("I switched the team to your **Work** account. Account 1 had used 93% of its 5-hour limit, and it is fresh again in "), "{line}");
        assert!(line.ends_with(".\n\nNothing stopped. The team carried on right where it was."), "{line}");
        let view = service.view();
        assert_eq!(view.last_switch.as_ref().map(|s| (s.from.as_str(), s.to.as_str(), s.why.as_str(), s.used)),
            Some(("1", work.id.as_str(), "fiveHour", Some(93.))), "the card after a switch reads it from the view");
        let published: View = gate::read_json(&root.path().join("engine-state/claude-quota.json")).unwrap();
        assert_eq!(published.windows[0].used_percent, 10.);
    }

    /// **An account with no five-hour limit** (the CEO, 2026-10-31: "If no 5-hour-limit data,
    /// then don't show/don't handle it"). A current reading with only the week is a complete
    /// reading: work is admitted (never Unknown for want of a five-hour figure), no five-hour
    /// point is computed, and the weekly rule alone holds it, at 99% until the week resets.
    /// Old is still old: a weekly-only reading past the check interval is Unknown, as any is.
    #[test]
    fn a_reading_with_only_the_week_is_complete_and_only_the_weekly_rule_holds_it() {
        let week = |used: f64| Snapshot { windows: vec![Window { id: "seven_day".into(), label: "Weekly".into(),
            used_percent: used, resets_at: Some(NOW + 48 * 3_600_000), duration_ms: 168 * 3_600_000 }],
            checked_at: Some(NOW), ..Default::default() };
        let view = week(49.).view(policy(), NOW);
        assert_eq!(view.admission, Admission::Ready, "a weekly-only reading is not an unknown one");
        assert_eq!(view.act_at, [("seven_day".to_string(), 99.)].into(), "no five-hour point");
        assert!(view.release.is_none() && view.pre_hold.is_empty(), "no five-hour release or pre-hold");
        assert_eq!(week(99.).view(policy(), NOW).admission, Admission::Held { resets_at: NOW + 48 * 3_600_000 });
        assert_eq!(week(49.).view(policy(), NOW + REFRESH_INTERVAL_MS).admission, Admission::Unknown, "old is old");
        // With a five-hour window too, today's rule, unchanged: 93% holds, 92% is ready.
        let mut both = week(49.);
        both.windows.push(Window { id: "five_hour".into(), label: "Five-hour".into(), used_percent: 93.,
            resets_at: Some(NOW + 3 * 3_600_000), duration_ms: 18_000_000 });
        assert_eq!(both.view(policy(), NOW).admission, Admission::Held { resets_at: NOW + 3 * 3_600_000 });
        both.windows[1].used_percent = 92.;
        assert_eq!(both.view(policy(), NOW).admission, Admission::Ready);
        // A five-hour window that disappears takes its speed with it: 7% -> 11% in a minute is
        // fast (checks every minute); the next reading has only the week, and the check is every
        // 5 minutes again, with no five-hour pre-hold left to publish.
        let mut gone = Snapshot::default();
        gone.accept(five_hour_at(7.), NOW);
        gone.accept(five_hour_at(11.), NOW + 60_000);
        assert_eq!(gone.view(policy(), NOW + 60_000).refresh_interval_ms, FAST_REFRESH_INTERVAL_MS);
        gone.accept(week(49.).windows, NOW + 120_000);
        let view = gone.view(policy(), NOW + 120_000);
        assert_eq!((view.refresh_interval_ms, view.admission), (REFRESH_INTERVAL_MS, Admission::Ready));
        assert!(view.speeds.is_empty() && view.pre_hold.is_empty() && view.rises.is_empty(), "{:?}", view.speeds);
    }

    /// **The same, through the real probe and the account switch.** Both accounts answer with
    /// only the week. Nothing is shown or held for a five-hour window; with Switch chosen
    /// nothing moves at 40%; at 99% of Account 1's week the switch moves to Work, on the weekly
    /// rule. An account whose five-hour window disappears stops carrying it from that reading on.
    #[test]
    #[cfg(unix)]
    fn an_account_with_no_five_hour_window_switches_on_the_weekly_rule_alone() {
        let root = Scratch::new();
        let bin = fake_claude(root.path());
        let service = Service::open(root.path()).unwrap();
        let work = service.accounts.add("Work").unwrap();
        let one = root.path().join("usage-1.json");
        usage(&one, 50., 40., "2099-01-05T00:00:00Z");
        usage_weekly_only(&work.folder.clone().unwrap().join("usage.json"), 20., "2099-01-06T00:00:00Z");
        service.set_policy(policy()).unwrap();
        service.set_at_threshold(crate::claude_accounts::AtThreshold::Switch).unwrap();
        let view = service.refresh(&bin, true);
        assert!(view.windows.iter().any(|w| w.id == "five_hour"), "Account 1 still has its five-hour window");
        assert_eq!(view.accounts[1].windows.iter().map(|w| w.id.as_str()).collect::<Vec<_>>(), ["seven_day"]);

        // Account 1's five-hour window disappears: from this reading on it is neither shown nor judged.
        usage_weekly_only(&one, 40., "2099-01-05T00:00:00Z");
        let view = service.refresh_fixture(&bin);
        assert_eq!(view.windows.iter().map(|w| w.id.as_str()).collect::<Vec<_>>(), ["seven_day"], "one meter");
        assert!(!view.act_at.contains_key("five_hour"), "{:?}", view.act_at);
        assert_eq!(view.admission, Admission::Ready, "no unknown reading for want of a five-hour window");
        assert_eq!(view.message, None);
        assert_eq!(service.accounts.in_use().id, "1", "40% of the week: nothing moves");

        usage_weekly_only(&one, 99., "2099-01-05T00:00:00Z");
        service.refresh_fixture(&bin);
        assert_eq!(service.accounts.in_use().id, work.id, "at 99% of the week the switch moves to Work");
        service.accounts.ran_on("reply-on-work", &work.id);
        let view = service.view();
        assert_eq!(view.admission, Admission::Ready, "Work's weekly-only reading admits work");
        assert_eq!(view.last_switch.as_ref().map(|s| s.why.as_str()), Some("weekly"));
    }

    /// **A five-hour hold in place ends when the window disappears** (mid-job review
    /// rv-20261031T192316Z-d2322984-98af, the app's side of it). At 95% the separate-process gate
    /// holds work; the next reading carries only the week, and from that reading the gate admits
    /// work: there is no five-hour limit left to wait for. Nothing waits for the old reset.
    #[test]
    #[cfg(unix)]
    fn a_five_hour_hold_in_place_ends_when_the_window_disappears() {
        let root = Scratch::new();
        let bin = fake_claude(root.path());
        let service = Service::open(root.path()).unwrap();
        let one = root.path().join("usage-1.json");
        let state = root.path().join("engine-state");
        usage(&one, 95., 40., "2099-01-05T00:00:00Z");
        service.set_policy(policy()).unwrap();
        let view = service.refresh(&bin, true);
        assert!(matches!(view.admission, Admission::Held { .. }), "{:?}", view.admission);
        assert!(!gate::admission(&state, crate::util::now_millis()).allows_work(), "the gate holds at 95%");

        usage_weekly_only(&one, 40., "2099-01-05T00:00:00Z");
        let view = service.refresh_fixture(&bin);
        assert_eq!(view.admission, Admission::Ready, "no five-hour window: the hold is over");
        assert!(view.release.is_none());
        assert!(gate::admission(&state, crate::util::now_millis()).allows_work(), "the gate admits the held work now");
    }

    /// **Feedback item 8 (the CEO 2026-10-06), on readings taken by the real probe under each
    /// folder.** Account 1 is at 30% of its week; Work is at 97%. He picks Work: it is in use and
    /// the published reading is Work's. The pick survives a relaunch of the service. At 99% the
    /// automatic switch moves back to Account 1. An account with no reading, or with no room,
    /// cannot be picked, and the refusal says why.
    #[test]
    #[cfg(unix)]
    fn he_picks_the_account_that_drains_first_and_it_survives_a_relaunch() {
        let root = Scratch::new();
        let bin = fake_claude(root.path());
        let service = Service::open(root.path()).unwrap();
        let work = service.accounts.add("Work").unwrap();
        let spare = service.accounts.add("Spare").unwrap();
        let work_usage = work.folder.clone().unwrap().join("usage.json");
        usage(&root.path().join("usage-1.json"), 10., 30., "2099-01-05T00:00:00Z");
        usage(&work_usage, 10., 97., "2099-01-06T00:00:00Z");
        service.set_policy(policy()).unwrap();
        service.refresh(&bin, true);
        assert_eq!(service.accounts.in_use().id, "1");
        let refused = service.use_account_first(&spare.id).unwrap_err().to_string();
        assert_eq!(refused, "Spare has no reading yet. Sign it in, then refresh.");
        assert_eq!(service.accounts.in_use().id, "1");

        let view = service.use_account_first(&work.id).unwrap();
        assert_eq!(service.accounts.in_use().id, work.id);
        assert!(view.accounts.iter().any(|a| a.id == work.id && a.in_use));
        assert_eq!(view.windows.iter().find(|w| w.id == "seven_day").unwrap().used_percent, 97., "the published reading is Work's");
        drop(service);

        let service = Service::open(root.path()).unwrap();
        assert_eq!(service.accounts.in_use().id, work.id, "the pick survives a relaunch");
        usage(&work_usage, 10., 99., "2099-01-06T00:00:00Z");
        service.refresh_fixture(&bin);
        assert_eq!(service.accounts.in_use().id, "1", "at 99% of Work's week the switch moves on");
        let refused = service.use_account_first(&work.id).unwrap_err().to_string();
        assert_eq!(refused, "Work has no room right now, so Rich would switch away from it at once.");
        assert_eq!(service.accounts.in_use().id, "1");
    }

    #[cfg(unix)]
    #[test]
    fn unknown_alternative_can_be_account_one() {
        let root = Scratch::new();
        let bin = fake_claude(root.path());
        let service = std::sync::Arc::new(Service::open(root.path()).unwrap()
            .with_limit_probe(std::sync::Arc::new(Mutex::new(bin.clone())), |_, _| {}));
        let mut notices = Vec::new();
        usage(&root.path().join("usage-1.json"), 20., 30., "2099-01-05T00:00:00Z");
        let work = service.accounts.add("Work").unwrap();
        service.accounts.use_first(&work.id).unwrap();
        let outcome = service.recover_limit("chat", &work.id, None, |msg| notices.push(msg.to_string()));
        assert_eq!(outcome, crate::claude_accounts::AfterLimit::Continue);
        assert!(notices.is_empty());
        assert_eq!(service.accounts.in_use().id, "1");
        assert_eq!(service.view().held_until, None);
        assert!(service.take_notes().iter().all(|n| !n.contains("Every account")));
    }

    #[cfg(unix)]
    #[test]
    fn unknown_alternative_failed_check_names_the_account_without_claiming_exhaustion() {
        let root = Scratch::new();
        let bin = fake_claude(root.path());
        let service = std::sync::Arc::new(Service::open(root.path()).unwrap()
            .with_limit_probe(std::sync::Arc::new(Mutex::new(bin.clone())), |_, _| {}));
        let mut notices = Vec::new();
        usage(&root.path().join("usage-1.json"), 20., 30., "2099-01-05T00:00:00Z");
        service.refresh(&bin, false);
        service.accounts.add("Work").unwrap(); // no usage answer
        let outcome = service.recover_limit("chat", "1", None, |msg| notices.push(msg.to_string()));
        assert_eq!(outcome, crate::claude_accounts::AfterLimit::NoRoom);
        service.note_held();
        assert!(service.view().held_until.is_some());
        let notes = service.take_notes();
        assert!(notes.iter().all(|n| !n.contains("Every account")), "{notes:?}");
        assert_eq!(notices, ["RichOS couldn’t check usage for Work."]);
    }

    /// **All accounts exhausted** (Frank's finding 2): held until the soonest reset among
    /// them, in the view and in the separate-process gate, even with the pause switch off.
    /// With one account nothing changes: no hold appears.
    #[test]
    #[cfg(unix)]
    fn when_every_account_is_exhausted_work_is_held_until_the_soonest_reset() {
        let root = Scratch::new();
        let bin = fake_claude(root.path());
        let service = Service::open(root.path()).unwrap();
        service.set_policy(Policy::default()).unwrap();
        let work = service.accounts.add("Work").unwrap();
        usage(&root.path().join("usage-1.json"), 20., 99.5, "2099-01-05T00:00:00Z");
        usage(&work.folder.clone().unwrap().join("usage.json"), 20., 100., "2099-01-03T00:00:00Z");
        let view = service.refresh(&bin, true);
        assert!(!view.policy.enabled, "the pause switch is off");
        let soonest = reset(&json!("2099-01-03T00:00:00Z")).unwrap();
        assert_eq!(view.held_until, Some(soonest));
        assert_eq!(view.admission, Admission::Held { resets_at: soonest });
        // Round 16: Rich says it once, naming the account that comes back first.
        // Before the webview has said its offset, the span is said.
        let notes = service.take_notes();
        assert_eq!(notes.len(), 1, "{notes:?}");
        assert!(notes[0].starts_with("Every account is used up. Agents hold their place until Work's window resets in "), "{notes:?}");
        assert!(notes[0].ends_with(", the soonest."), "{notes:?}");
        service.refresh(&bin, true);
        assert!(service.take_notes().is_empty(), "said once while the hold lasts");
        // With the offset and three agents working, round 16's words with the clock time.
        service.set_utc_offset(0);
        service.set_agents_working(3);
        service.was_held.store(false, std::sync::atomic::Ordering::SeqCst);
        service.refresh(&bin, true);
        assert_eq!(service.take_notes(), vec![format!(
            "Every account is used up. 3 agents are holding their place until {}, when Work's window resets, the soonest.",
            clock(soonest, 0, crate::util::now_millis()))]);
        let state = root.path().join("engine-state");
        assert_eq!(gate::admission(&state, crate::util::now_millis()), Admission::Held { resets_at: soonest });
        // One account left: today's behavior, no hold.
        service.remove_account(&work.id).unwrap();
        assert_eq!(service.view().held_until, None);
        assert_eq!(gate::admission(&state, crate::util::now_millis()), Admission::Disabled);
    }

    /// A reading the lease on `account` streamed, `hours` ahead so each one is newer than the
    /// last and none measures as fast.
    fn stream(service: &Service, account: &str, weekly: f64, weekly_reset: &str, hours: u64) {
        let windows = vec![
            Window { id: "five_hour".into(), label: "Five-hour".into(), used_percent: 10., resets_at: reset(&json!("2099-01-01T00:00:00Z")), duration_ms: 5 * 3_600_000 },
            Window { id: "seven_day".into(), label: "Weekly".into(), used_percent: weekly, resets_at: reset(&json!(weekly_reset)), duration_ms: 168 * 3_600_000 },
        ];
        service.before_turn(account, Some((windows, crate::util::now_millis() + hours * 3_600_000)));
    }

    /// Every path in `value` holding the number `target`, outside what names Home (account 1) itself:
    /// its own `accounts[]` row, and a switch away from it (`from: "1"`, Recent changes and the
    /// last switch, which say "Home" with its figure). A path ending in an `allowed` suffix is a
    /// threshold (a weekly point, the reset trigger), not a usage figure.
    fn outside_home(value: &Value, target: f64, path: &str, allowed: &[&str], found: &mut Vec<String>) {
        match value {
            Value::Number(n) if n.as_f64() == Some(target) && !allowed.iter().any(|a| path.ends_with(a)) => found.push(path.to_string()),
            Value::Array(items) => for (i, item) in items.iter().enumerate() {
                if item.get("id").and_then(Value::as_str) == Some("1") && path.ends_with("accounts") { continue; }
                outside_home(item, target, &format!("{path}[{i}]"), allowed, found);
            },
            Value::Object(fields) => {
                if fields.get("from").and_then(Value::as_str) == Some(crate::claude_accounts::ACCOUNT_ONE) { return; }
                for (key, field) in fields {
                    let at = if path.is_empty() { key.clone() } else { format!("{path}.{key}") };
                    outside_home(field, target, &at, allowed, found);
                }
            }
            _ => {}
        }
    }

    /// **EVERY USAGE CONSUMER FOLLOWS THE ACCOUNT IN USE** (richos-hq follow-ups.md, 7fed0bef; the
    /// CEO, 2026-10-28: "This idiotic shit shouldn't need any manual checking. That should all be
    /// automated."). That day the app ran on Work while `mcp__richos_quota__status` answered
    /// `weeklyUsed 99` with no account named, Home's figure from the shared reset record, and a
    /// lead deferred work until Thursday on it.
    ///
    /// Home is at 99% of its week (and of its five hours), resetting in 16 h; Work is at 3% of its
    /// week and 28% of its five hours. The reset record is seeded with Home's 99, and every ambient
    /// source a consumer could fall back on says 99 too: HOME's status-line payload, no
    /// CLAUDE_CONFIG_DIR, a `claude` that only fails, so a consumer that bypasses the app's own
    /// reading reads 99 (the terminal path is run once to show the trap is armed). The app switches
    /// the way it does, with no agent step: Home's 99 arrives before a turn and `before_turn` moves
    /// the account in use to Work. Then every consumer must report Work: the published file, the
    /// gate (admission, and no order to a helper on Work while a helper on Home is ordered off it),
    /// the quota tool, `quota-watch.sh --once` and second review's quota hold. Then Home's week is
    /// fresh again with its five hours still at 99, Rich picks Home first (`use_account_first`), and
    /// every one of them flips to Home and holds.
    #[test]
    #[cfg(unix)]
    fn every_usage_consumer_follows_the_account_in_use() {
        use std::process::Command;
        let root = Scratch::new();
        let app = root.path().join("app");
        let state = app.join("engine-state");
        let engine = Path::new(env!("CARGO_MANIFEST_DIR")).join("../../../engine").canonicalize().unwrap();
        let service = Service::open(&app).unwrap();
        service.accounts.rename("1", "Home").unwrap();
        let work = service.accounts.add("Work").unwrap();
        assert_eq!(work.id, "2");
        {
            // The added account's record, as `refresh_accounts` creates it (no probe here).
            let folder = work.folder.clone().unwrap();
            service.extra.lock().unwrap().entry(work.id.clone()).or_insert_with(|| service.reader(folder));
        }
        let (hour, now) = (3_600_000, crate::util::now_millis() / 1000 * 1000);
        let home_week_reset = now + 16 * hour;
        let window = |id: &str, used: f64, resets: u64, duration: u64| Window {
            id: id.into(), label: if id == "five_hour" { "Five-hour".into() } else { "Weekly".into() },
            used_percent: used, resets_at: Some(resets), duration_ms: duration };
        let (five, week) = (5 * hour, 168 * hour);

        // The shared reset record carries Home's 99, read under Home's sign-in.
        struct HomeRecord(String);
        impl resets::Transport for HomeRecord {
            fn account(&mut self) -> Result<resets::Account, String> { Ok(resets::Account { key: "home-fixture".into() }) }
            fn usage(&mut self) -> Result<Value, String> {
                Ok(json!({"seven_day":{"utilization":99,"resets_at":self.0},
                    "cedar_ember":{"eligible":false,"ineligible_reason":"no_grant","next_grant_id":null,"cooldown_until":null,"grants":[]}}))
            }
            fn redeem(&mut self, _: &str, _: &str) -> Result<Value, String> { Err("never redeemed here".into()) }
        }
        let at = time::OffsetDateTime::from_unix_timestamp((home_week_reset / 1000) as i64).unwrap();
        let iso = format!("{:04}-{:02}-{:02}T{:02}:{:02}:{:02}Z", at.year(), u8::from(at.month()), at.day(),
            at.hour(), at.minute(), at.second());
        let seeded = service.resets.refresh_transport(&mut HomeRecord(iso)).unwrap();
        assert_eq!(seeded.weekly_used, Some(99.), "the record itself keeps Home's figure (R1: it is not changed)");

        // Traps: everything a consumer could read instead of the app says 99.
        let home = root.path().join("home");
        fs::create_dir_all(home.join(".claude")).unwrap();
        let secs = |ms: u64| ms / 1000;
        fs::write(home.join(".claude/statusline-payload.json"), json!({"rate_limits":{
            "five_hour":{"used_percentage":99,"resets_at":secs(now + hour)},
            "seven_day":{"used_percentage":99,"resets_at":secs(home_week_reset)}}}).to_string()).unwrap();
        let entity = root.path().join("entity");
        fs::create_dir_all(&entity).unwrap();
        fs::write(entity.join("orchestration.config"), "PROTECTED_PATHS=\"\"\nQUOTA_PAUSE_PERCENT=93\n").unwrap();
        let scope = root.path().join("scope.json");
        atomic_write(&scope, &json!({"version":1,"actions_allowed":true,"background_work_allowed":true})).unwrap();
        let accounts_list = app.join(crate::claude_accounts::LIST_FILE);
        assert!(accounts_list.exists(), "the account list the app's review-watch is given");
        // One environment for every engine child, from nothing: no CLAUDE_CONFIG_DIR, no app state.
        let engine_child = |program: &str, app_state: Option<&Path>| {
            let mut command = Command::new(program);
            command.env_clear().current_dir(root.path())
                .env("PATH", std::env::var_os("PATH").unwrap_or_default())
                .env("HOME", &home).env("TMPDIR", root.path())
                .env("QUOTA_CLAUDE_BIN", "/usr/bin/false")
                .env("QUOTA_WATCH_STATE_DIR", root.path().join("quota-watch-state"))
                .env("RICHOS_ENTITY_ROOT", &entity)
                .env("RICHOS_WORKSPACES_DIR", root.path().join("workspaces"))
                .env("PYTHONDONTWRITEBYTECODE", "1");
            if let Some(app_state) = app_state { command.env("RICHOS_APP_STATE", app_state); }
            command
        };
        let once = |app_state: Option<&Path>| {
            let out = engine_child("bash", app_state).arg(engine.join("scripts/quota-watch.sh")).arg("--once").output().unwrap();
            (out.status.code(), String::from_utf8_lossy(&out.stdout).into_owned() + &String::from_utf8_lossy(&out.stderr))
        };
        // **The review's hold runs in review-watch's OWN environment** (review_watch.rs
        // `app_environment`, exactly what the app's watcher and so every app review gets), never in
        // `engine_child`'s: the second review of d37b1f0de (rv-20261028T184535Z-d37b1f0d-e0d9) found
        // this step passing only because `engine_child` handed it RICHOS_ENTITY_ROOT and its
        // QUOTA_PAUSE_PERCENT=93, which the app's watcher never has; there quota-watch answered
        // UNKNOWN and a Claude review started during a hold. HOME is the trap's (its status line
        // says 99), and the working directory holds no orchestration.config.
        let review_hold = || {
            let program = "import json, sys\nsys.path.insert(0, sys.argv[1])\nimport second_review\n\
                print(json.dumps(second_review.quota_hold(sys.argv[2], sys.argv[3])))";
            let environment = crate::review_watch::app_environment(&std::env::var("PATH").unwrap_or_default(), "");
            for key in ["RICHOS_ENTITY_ROOT", "CLAUDE_PROJECT_DIR", "RICHOS_APP_STATE", "QUOTA_CLAUDE_BIN"] {
                assert!(!environment.contains_key(key), "review-watch's environment now carries {key}: re-read this test");
            }
            let out = Command::new("python3").env_clear().current_dir(root.path()).envs(&environment)
                .env("HOME", &home).arg("-I").arg("-c").arg(program)
                .arg(engine.join("scripts/lib")).arg(&engine).arg(&accounts_list).output().unwrap();
            assert!(out.status.success(), "{}", String::from_utf8_lossy(&out.stderr));
            serde_json::from_slice::<(bool, String)>(&out.stdout).unwrap()
        };
        let tool = || reset_tools::status(&app, &resets::Service::new(&app), crate::util::now_millis(), Some(state.as_os_str()), None).unwrap();
        let published = || serde_json::from_slice::<Value>(&fs::read(state.join("claude-quota.json")).unwrap()).unwrap();
        let top = |view: &Value, id: &str| view["windows"].as_array().unwrap().iter()
            .find(|w| w["id"] == id).map(|w| w["usedPercent"].as_f64().unwrap());
        let (trap_code, trap_text) = once(None);
        assert_eq!(trap_code, Some(1), "the trap is armed: outside the app the status line's 99 holds: {trap_text}");

        // The readings arrive before turns, Work's first; Home's 99 then moves the app to Work.
        assert_eq!(service.before_turn(&work.id, Some((vec![window("five_hour", 28., now + 2 * hour, five),
            window("seven_day", 3., now + 100 * hour, week)], now))), "1");
        assert_eq!(service.before_turn("1", Some((vec![window("five_hour", 99., now + hour, five),
            window("seven_day", 99., home_week_reset, week)], now))), "2", "Home at 99% of its week: the app moves to Work");

        // 1. The published file: Work's figures, Work named, no weekly figure of the record's.
        let view = published();
        assert_eq!((top(&view, "seven_day"), top(&view, "five_hour")), (Some(3.), Some(28.)), "{view}");
        assert_eq!((view["inUse"]["id"].as_str(), view["inUse"]["label"].as_str()), (Some("2"), Some("Work")), "{view}");
        assert!(view["resets"].get("weeklyUsed").is_none_or(Value::is_null), "{}", view["resets"]);
        assert!(view["resets"].get("weeklyResetsAt").is_none_or(Value::is_null), "{}", view["resets"]);
        let mut found = Vec::new();
        outside_home(&view, 99., "", &["actAt.seven_day", ".weeklyPoint", "resets.weeklyThreshold"], &mut found);
        assert!(found.is_empty(), "99 outside Home's own row: {found:?} in {view}");
        outside_home(&view, home_week_reset as f64, "", &[], &mut found);
        assert!(found.is_empty(), "Home's weekly reset outside Home's own row: {found:?} in {view}");

        // 2. The gate: Work admits work.
        assert_eq!(gate::admission(&state, crate::util::now_millis()), Admission::Ready);

        // 3. The quota tool: Work, named, with Work's figures and the gate's own admission, nothing of Home's.
        let reply = tool();
        assert_eq!((reply["account"]["id"].as_str(), reply["account"]["label"].as_str()), (Some("2"), Some("Work")), "{reply}");
        assert_eq!(top(&reply, "seven_day"), Some(3.), "{reply}");
        assert_eq!(reply["admission"]["state"], "ready", "{reply}");
        let mut found = Vec::new();
        outside_home(&reply, 99., "", &[], &mut found);
        outside_home(&reply, home_week_reset as f64, "", &[], &mut found);
        assert!(found.is_empty(), "Home's figures in the tool's reply: {found:?} in {reply}");
        let text = reply.to_string();
        assert!(!text.contains("99%") && !text.contains(&home_week_reset.to_string()) && !text.contains("Home"), "{text}");
        assert!(reply["resets"].get("weeklyUsed").is_none() && reply["resets"].get("weeklyThreshold").is_none(), "{reply}");

        // 4. quota-watch.sh --once for the app: Work, below the line.
        let (code, said) = once(Some(&state));
        assert_eq!(code, Some(0), "{said}");
        assert!(said.contains("account Work") && !said.contains("status-line"), "{said}");

        // 5. Second review's quota hold, in App mode, in review-watch's own environment: the gate's
        // own decision on the published file, naming the account in use.
        let (held, reading) = review_hold();
        assert!(!held && reading.contains("app's gate") && reading.contains("Work (account 2)"), "{reading}");
        assert_eq!(held, !gate::admission(&state, crate::util::now_millis()).allows_work(), "{reading}");

        // Back on Home, the app's own way: its week is fresh, its five hours still at 99, and Rich
        // picks Home first. Every consumer flips to Home and holds.
        service.before_turn("1", Some((vec![window("five_hour", 99., now + hour, five),
            window("seven_day", 2., now + 160 * hour, week)], crate::util::now_millis().max(now + 1))));
        assert_eq!(service.accounts.in_use().id, "2", "Work still in use until Home is picked");
        service.use_account_first("1").unwrap();
        let view = published();
        assert_eq!((view["inUse"]["id"].as_str(), top(&view, "five_hour")), (Some("1"), Some(99.)), "{view}");
        assert!(view["resets"].get("weeklyUsed").is_none_or(Value::is_null), "{}", view["resets"]);
        assert!(matches!(gate::admission(&state, crate::util::now_millis()), Admission::Held { .. }));
        let reply = tool();
        assert_eq!((reply["account"]["id"].as_str(), reply["account"]["label"].as_str(), reply["admission"]["state"].as_str()),
            (Some("1"), Some("Home"), Some("held")), "{reply}");
        let (code, said) = once(Some(&state));
        assert_eq!(code, Some(1), "{said}");
        assert!(said.contains("account Home"), "{said}");
        let (held, reading) = review_hold();
        assert!(held && reading.contains("HOLDS") && reading.contains("Home (account 1)"), "{reading}");
        assert_eq!(held, !gate::admission(&state, crate::util::now_millis()).allows_work(), "{reading}");
    }

    /// **An app review's hold is the gate's own decision, case for case** (second review of
    /// 2097df51c: the review read the service's published `admission`, which the gate recomputes
    /// with other inputs, so a review could start during a hold the gate enforced). The engine's
    /// reader (`quota_watch.gate_admission`, which `second_review.quota_hold` uses in the app) is
    /// run over 600 published files, each a real `Service::publish` with the fields the gate reads
    /// varied around its boundaries: five-hour and weekly use near the pause and handoff points,
    /// resets around the 20-minute exemption and already past, speeds below and above the fast
    /// check, a reading fresh, old, missing or dated ahead, an empty answer, an error, every
    /// account exhausted, the published policy and the setting file beside it. It must hold exactly
    /// when `gate::admission` does not allow work, until the same moment.
    ///
    /// With main's staggered release (merge of 2026-10-29) the gate also judges the five-hour
    /// point on the speed before the hold (`preHold`), holds inside the last 20 minutes, and judges
    /// a call on its own account's row (`gate::decide` with an account). So the files vary
    /// `preHold` too, a third carry an `accounts` list whose row for Work has its own reading, and
    /// the account asked about is Work, Home, one with no row, or none: the reader must agree
    /// with `gate::decide` for that account.
    #[test]
    fn the_review_hold_is_the_gates_own_decision() {
        let root = Scratch::new();
        let service = Service::open(root.path()).unwrap();
        service.set_policy(Policy { enabled: true, pause_percent: 93 }).unwrap();
        service.publish().unwrap();
        let template: Value = serde_json::from_slice(&fs::read(root.path().join("engine-state/claude-quota.json")).unwrap()).unwrap();
        let now: u64 = 1_900_000_000_000;
        let mut seed: u64 = 0x9E37_79B9_7F4A_7C15;
        let mut pick = |n: usize| { seed ^= seed << 13; seed ^= seed >> 7; seed ^= seed << 17; (seed % n as u64) as usize };
        let offsets = |v: &[Option<i64>], i: usize| v[i].map(|d| (now as i64 + d) as u64);
        let (minute, hour) = (60_000i64, 3_600_000i64);
        let five_used = [0., 50., 79.9, 80., 92.99, 93., 93.5, 97., 99., 100.];
        let week_used = [10., 93., 94., 95., 96., 98., 99., 99.1, 100.];
        let five_reset = [Some(-minute), Some(0), Some(1), Some(10 * minute), Some(20 * minute - 1), Some(20 * minute), Some(20 * minute + 1), Some(hour), None];
        let week_reset = [Some(-1), Some(1), Some(24 * hour), Some(80 * hour), None];
        let speeds = [None, Some(0.), Some(1e-6), Some(1. / 60_000.), Some(2e-5), Some(5e-4)];
        let checked = [None, Some(-30_000), Some(-299_999), Some(-300_000), Some(-hour), Some(5_000)];
        let held_until = [None, Some(-1), Some(10 * minute)];
        let policies = [json!({"enabled": true, "pausePercent": 93}), json!({"enabled": false, "pausePercent": 93}),
            json!({"enabled": true, "pausePercent": 80}), json!({"enabled": true, "pausePercent": 0})];
        let settings = [None, Some(json!({"enabled": true, "pausePercent": 93})), Some(json!({"enabled": false, "pausePercent": 93})),
            Some(json!({"enabled": true, "pausePercent": 80})), Some(json!({"enabled": "yes"}))];
        let window = |id: &str, used: f64, resets: Option<u64>| json!({"id": id, "label": id, "usedPercent": used,
            "resetsAt": resets, "durationMs": if id == "five_hour" { 18_000_000u64 } else { 604_800_000u64 }});
        let pre_holds = [None, Some(0.), Some(1. / 60_000.), Some(2e-5), Some(5e-4)];
        let mut cases = Vec::new();
        for i in 0..600 {
            let app = root.path().join(format!("case-{i}"));
            let state = app.join("engine-state");
            fs::create_dir_all(&state).unwrap();
            let mut view = template.clone();
            // One account's reading, the fields `gate::decide` takes from a row or the top level.
            let reading = |pick: &mut dyn FnMut(usize) -> usize, into: &mut Value| {
                let mut windows = Vec::new();
                if pick(8) != 0 { windows.push(window("five_hour", five_used[pick(five_used.len())], offsets(&five_reset, pick(five_reset.len())))); }
                if pick(4) != 0 { windows.push(window("seven_day", week_used[pick(week_used.len())], offsets(&week_reset, pick(week_reset.len())))); }
                // The fallback treats Fable separately when a general reading is present.
                // The other model weeks still take part in account admission.
                if pick(3) == 0 {
                    let model = ["model:Fable", fable::STREAM_ID, "seven_day_opus", "seven_day_sonnet"][pick(4)];
                    windows.push(window(model, week_used[pick(week_used.len())], offsets(&week_reset, pick(week_reset.len()))));
                }
                into["windows"] = json!(windows);
                let mut speed_map = serde_json::Map::new();
                for id in ["five_hour", "seven_day"] {
                    if let Some(s) = speeds[pick(speeds.len())] { speed_map.insert(id.into(), json!(s)); }
                }
                into["speeds"] = Value::Object(speed_map);
                into["weeklyPausePoints"] = match pick(3) {
                    0 => json!({"seven_day": 94.}), 1 => json!({"seven_day": 99.4}), _ => json!({}) };
                into["fableEstimatedUsed"] = if pick(2) == 0 { json!(99.92) } else { Value::Null };
                into["preHold"] = match pre_holds[pick(pre_holds.len())] { Some(s) => json!({"five_hour": s}), None => json!({}) };
                let checked_at = offsets(&checked, pick(checked.len()));
                into["checkedAt"] = json!(checked_at);
                into["emptyAt"] = match pick(4) {
                    0 => json!(checked_at.map(|c| c - 1)), 1 => json!(checked_at.map(|c| c + 1)), 2 => json!(now - 10), _ => Value::Null };
                into["message"] = if pick(5) == 0 { json!("fixture error") } else { Value::Null };
            };
            reading(&mut pick, &mut view);
            if pick(3) == 0 {
                let mut work = json!({"id": "2", "label": "Work", "inUse": true});
                reading(&mut pick, &mut work);
                let mut home = json!({"id": "1", "label": "Home", "inUse": false});
                for key in ["windows", "speeds", "weeklyPausePoints", "fableEstimatedUsed", "preHold", "checkedAt", "emptyAt", "message"] { home[key] = view[key].clone(); }
                view["accounts"] = json!([home, work]);
            }
            let account = [None, Some("1"), Some("2"), Some("9")][pick(4)];
            view["heldUntil"] = json!(offsets(&held_until, pick(held_until.len())));
            view["policy"] = policies[pick(policies.len())].clone();
            // The published admission is never the answer: here it is a coin toss.
            view["admission"] = if pick(2) == 0 { json!({"state": "ready"}) } else { json!({"state": "held", "resetsAt": now + 1}) };
            fs::write(state.join("claude-quota.json"), view.to_string()).unwrap();
            if let Some(setting) = &settings[pick(settings.len())] {
                fs::write(app.join("claude-quota-policy.json"), setting.to_string()).unwrap();
            }
            let gate = gate::decide(&state, account, now).0;
            cases.push((state, account, gate, view));
        }
        let engine = std::path::Path::new(env!("CARGO_MANIFEST_DIR")).join("../../../engine").canonicalize().unwrap();
        let program = "import json, sys\nsys.path.insert(0, sys.argv[1])\nimport quota_watch\n\
            print(json.dumps([quota_watch.gate_admission(s, n / 1000, a) for s, n, a in json.load(sys.stdin)]))";
        let mut child = std::process::Command::new("python3").arg("-I").arg("-c").arg(program).arg(engine.join("scripts/lib"))
            .env("PYTHONDONTWRITEBYTECODE", "1")
            .stdin(std::process::Stdio::piped()).stdout(std::process::Stdio::piped()).spawn().unwrap();
        let input = json!(cases.iter().map(|(state, account, _, _)| json!([state, now, account])).collect::<Vec<_>>()).to_string();
        std::io::Write::write_all(&mut child.stdin.take().unwrap(), input.as_bytes()).unwrap();
        let out = child.wait_with_output().unwrap();
        assert!(out.status.success());
        let answers: Vec<Value> = serde_json::from_slice(&out.stdout).unwrap();
        let mut differ = Vec::new();
        let mut held_seen = 0;
        for ((_, account, gate, view), answer) in cases.iter().zip(&answers) {
            let want_until = match gate { Admission::Held { resets_at } => Some(resets_at / 1000), _ => None };
            held_seen += usize::from(want_until.is_some());
            if answer["held"].as_bool() != Some(!gate.allows_work()) || answer["until"].as_u64() != want_until {
                differ.push(format!("gate {gate:?} on {account:?}, review {answer} for {view}"));
            }
        }
        assert!(differ.is_empty(), "{} of 600 differ; first: {}", differ.len(), differ[0]);
        assert!((30..=570).contains(&held_seen), "the cases must both hold and admit in number: {held_seen} of 600 held");
    }

    /// **A file an older app wrote names no account in use** (the live file of 2026-10-28 17:14Z,
    /// written by the installed app before `inUse` existed). The quota tool then names the
    /// `accounts[]` row marked in use, never Account 1 by default: that named Home beside Work's
    /// figures. With no accounts list it is the one account; a list with no row in use is refused.
    #[test]
    fn the_quota_tool_names_the_account_in_use_from_a_file_an_older_app_wrote() {
        let root = Scratch::new();
        let service = Service::open(root.path()).unwrap();
        service.accounts.rename("1", "Home").unwrap();
        let work = service.accounts.add("Work").unwrap();
        service.accounts.use_first(&work.id).unwrap();
        service.publish().unwrap();
        let path = root.path().join("engine-state/claude-quota.json");
        let older = |edit: &dyn Fn(&mut Value)| {
            service.publish().unwrap(); // each case starts from the file the app writes
            let mut file: Value = serde_json::from_slice(&fs::read(&path).unwrap()).unwrap();
            file.as_object_mut().unwrap().remove("inUse");
            edit(&mut file);
            fs::write(&path, file.to_string()).unwrap();
            reset_tools::status(root.path(), &resets::Service::new(root.path()), crate::util::now_millis(), None, None)
        };
        let reply = older(&|_| {}).unwrap();
        assert_eq!((reply["account"]["id"].as_str(), reply["account"]["label"].as_str()), (Some("2"), Some("Work")), "{reply}");
        let reply = older(&|file| { file["accounts"] = json!([]); file["firstLabel"] = json!("Home"); }).unwrap();
        assert_eq!((reply["account"]["id"].as_str(), reply["account"]["label"].as_str()), (Some("1"), Some("Home")), "{reply}");
        let refused = older(&|file| for row in file["accounts"].as_array_mut().into_iter().flatten() { row["inUse"] = json!(false); });
        assert!(refused.is_err(), "{refused:?}");
        service.publish().unwrap();
        let reply = reset_tools::status(root.path(), &resets::Service::new(root.path()), crate::util::now_millis(), None, None).unwrap();
        assert_eq!(reply["account"]["id"], "2", "{reply}");
    }

    /// **Round 18: Rich suggests a second account, once** (the CEO 2026-10-06, feedback item 9:
    /// "Non-technical users should also be able to take advantage of the multi-account setup").
    /// One account at 85% of its week: nothing. At 86%: the line, with its kind, so the
    /// conversation can put Add a second account and Not now under it. Never again after that,
    /// not even after a relaunch; Not now is remembered and published.
    #[test]
    #[cfg(unix)]
    fn one_account_at_86_percent_of_its_week_rich_suggests_a_second_account_once_ever() {
        let root = Scratch::new();
        let bin = fake_claude(root.path());
        let service = Service::open(root.path()).unwrap();
        service.set_utc_offset(0);
        usage(&root.path().join("usage-1.json"), 10., 85., "2099-01-05T09:00:00Z");
        service.refresh(&bin, true);
        assert!(service.take_account_notes().is_empty(), "85% says nothing");
        stream(&service, "1", 86.4, "2099-01-05T09:00:00Z", 1);
        let notes = service.take_account_notes();
        assert_eq!(notes, vec![("nudge".to_string(),
            "Your Claude account has used **86%** of this week's limit. It is fresh again on Monday at 9:00 AM. \
             If it runs out before then, the team pauses until it is.\n\nIf you have a second Claude account, \
             for example one for work, I can switch to it when this one is nearly full, so the team keeps working.".to_string())]);
        assert!(!notes[0].1.contains('\u{2014}') && !notes[0].1.contains('\u{2013}'), "no m-dash or n-dash");
        stream(&service, "1", 86.6, "2099-01-05T09:00:00Z", 2);
        assert!(service.take_account_notes().is_empty(), "queued once");
        // Queued while no conversation could take it, and lost to a relaunch: queued again,
        // because it is recorded as said only once it is written into the conversation.
        let service = Service::open(root.path()).unwrap();
        stream(&service, "1", 86.8, "2099-01-05T09:00:00Z", 1);
        assert_eq!(service.take_account_notes().len(), 1, "a line never written is queued again");
        service.accounts.noted("nudge", "turn_nudge").unwrap();
        stream(&service, "1", 87., "2099-01-05T09:00:00Z", 2);
        assert!(service.take_account_notes().is_empty(), "said once");
        let service = Service::open(root.path()).unwrap();
        stream(&service, "1", 88., "2099-01-05T09:00:00Z", 1);
        assert!(service.take_account_notes().is_empty(), "said once ever, a relaunch included");
        service.accounts.answer_nudge("notNow").unwrap();
        let view = service.view();
        assert_eq!(view.nudge.as_ref().and_then(|n| n.turn.as_deref()), Some("turn_nudge"));
        assert_eq!(view.nudge.as_ref().and_then(|n| n.answer.as_deref()), Some("notNow"));
        assert_eq!(view.notes, vec![crate::claude_accounts::NoteTurn { turn: "turn_nudge".into(), kind: "nudge".into() }]);
    }

    /// **Round 18: every account close to its weekly limit, said once while it lasts.** Home at
    /// 96% and Work at 93%: the line names both figures and when the soonest is fresh again. A
    /// second check says nothing. Once Work's week is fresh (5%) and then near again, it is said
    /// again. One account under 90% says nothing.
    #[test]
    #[cfg(unix)]
    fn when_every_account_is_near_its_week_rich_says_so_once_while_that_lasts() {
        let root = Scratch::new();
        let bin = fake_claude(root.path());
        let service = Service::open(root.path()).unwrap();
        service.set_utc_offset(0);
        service.accounts.rename("1", "Home").unwrap();
        let work = service.accounts.add("Work").unwrap();
        let work_usage = work.folder.clone().unwrap().join("usage.json");
        usage(&root.path().join("usage-1.json"), 10., 96., "2099-01-03T09:00:00Z");
        usage(&work_usage, 10., 89., "2099-01-04T06:00:00Z");
        service.refresh(&bin, true);
        assert!(service.take_account_notes().is_empty(), "Work at 89% is not near");
        stream(&service, &work.id, 93., "2099-01-04T06:00:00Z", 1);
        assert_eq!(service.take_account_notes(), vec![("bothNear".to_string(),
            "Heads up: both of your Claude accounts are close to their weekly limit. Home has used 96% and Work 93%.\n\n\
             When they run out, the team pauses until Home is fresh again on Saturday at 9:00 AM. Nothing is lost. \
             If you have another Claude account, add it and the team keeps going.".to_string())]);
        service.before_turn("1", None);
        assert!(service.take_account_notes().is_empty(), "said once while it lasts");
        stream(&service, &work.id, 5., "2099-01-11T06:00:00Z", 2);
        assert!(service.take_account_notes().is_empty());
        stream(&service, &work.id, 94., "2099-01-11T06:00:00Z", 3);
        assert_eq!(service.take_account_notes().len(), 1, "near again after it was not: said again");
    }

    #[test]
    fn round_18_says_a_moment_as_today_tomorrow_or_the_weekday() {
        // 2001-09-09T01:46:40Z, a Sunday.
        let now = 1_000_000_000_000;
        assert_eq!(when_long(now + 3_600_000, Some(0), now), "today at 2:47 AM");
        assert_eq!(when_long(now + 24 * 3_600_000, Some(0), now), "tomorrow at 1:47 AM");
        assert_eq!(when_long(now + 72 * 3_600_000, Some(0), now), "on Wednesday at 1:47 AM");
        // Two hours west, now is Saturday 11:46 PM and an hour on is Sunday 12:47 AM.
        assert_eq!(when_long(now + 3_600_000, Some(-120), now), "tomorrow at 12:47 AM", "the webview's offset");
        assert_eq!(when_long(now + 3 * 3_600_000, None, now), "in 3 h", "before the webview has said its offset");
    }

    #[test]
    fn fast_usage_stays_in_the_settings_view_with_the_measured_rise_and_worker_count() {
        let dir = Scratch::new();
        let service = Service::open(dir.path()).unwrap();
        service.set_policy(Policy { enabled: true, pause_percent: 93 }).unwrap();
        service.set_agents_working(15);
        let now = crate::util::now_millis();
        service.snapshot.lock().unwrap().accept(five_hour_at(40.), now - 13 * 60_000);
        service.snapshot.lock().unwrap().accept(five_hour_at(71.), now - 60_000);
        let view = service.view();
        assert_eq!(view.refresh_interval_ms, FAST_REFRESH_INTERVAL_MS);
        assert_eq!(view.agents_working, 15);
        assert_eq!(view.rises.get("five_hour"), Some(&Rise { from: 40., to: 71., ms: 12 * 60_000 }));
        assert!(service.take_notes().is_empty());
    }

    /// Clock times as round 16 writes them (`fmtWhen`), at the webview's offset, rounded to
    /// the minute: a time today, a weekday on any other day.
    #[test]
    fn clock_times_are_said_at_the_webviews_offset() {
        let at = |text: &str| reset(&json!(text)).unwrap();
        let now = at("2026-10-05T00:00:00Z");
        assert_eq!(clock(at("2026-10-05T02:17:00Z"), 0, now), "2:17 AM");
        assert_eq!(clock(at("2026-10-05T02:17:31Z"), 0, now), "2:18 AM", "rounded to the nearest minute");
        assert_eq!(clock(at("2026-10-05T13:05:00Z"), 0, now), "1:05 PM");
        assert_eq!(clock(at("2026-10-05T00:20:00Z"), 0, now), "12:20 AM");
        assert_eq!(clock(at("2026-10-07T00:20:00Z"), 0, now), "Wed 12:20 AM");
        // California (UTC-7): 02:17Z is 7:17 PM on the 4th, the same local day as 00:00Z.
        assert_eq!(clock(at("2026-10-05T02:17:00Z"), -420, now), "7:17 PM");
    }

    #[test]
    fn spans_are_said_the_way_round_16_writes_them() {
        assert_eq!(words(1), "1 min");
        assert_eq!(words(41 * 60_000), "41 min");
        assert_eq!(words(60 * 60_000), "1 h");
        assert_eq!(words(101 * 60_000), "1 h 41 min");
        assert_eq!(words(48 * 3_600_000), "2 d");
        assert_eq!(words(51 * 3_600_000), "2 d 3 h");
    }

    #[test]
    fn g5_removed_accounts_late_reading_cannot_hold_its_replacement() {
        use std::sync::{Arc, mpsc};
        struct Delayed { entered: mpsc::Sender<()>, release: mpsc::Receiver<()> }
        impl Source for Delayed {
            fn read(&mut self, _: &Path, _: &Path) -> Result<Vec<Window>, ReadError> {
                self.entered.send(()).unwrap();
                // Hang guard only: the test releases this read after the replacement is read.
                self.release.recv_timeout(std::time::Duration::from_secs(10)).unwrap();
                Ok(live(99.5).windows)
            }
        }
        let root = Scratch::new();
        let service = Arc::new(Service::open(root.path()).unwrap());
        service.set_policy(policy()).unwrap();
        *service.snapshot.lock().unwrap() = live(99.5);
        let old = service.accounts.add("Old").unwrap();
        let (entered, started) = mpsc::channel();
        let (release, released) = mpsc::channel();
        service.extra.lock().unwrap().insert(old.id.clone(), (
            Arc::new(Mutex::new(Box::new(Delayed { entered, release: released }) as Box<dyn Source>)), Snapshot::default()));
        let reading = service.clone();
        let pending = std::thread::spawn(move || reading.refresh_accounts(Path::new("unused-provider"), true));
        // Hang guard only: the observed fact is that the old read entered its provider.
        started.recv_timeout(std::time::Duration::from_secs(10)).unwrap();
        service.remove_account(&old.id).unwrap();
        let replacement = service.accounts.add("New").unwrap();
        service.extra.lock().unwrap().insert(replacement.id.clone(), (
            Arc::new(Mutex::new(Box::new(FakeSource {
                calls: Arc::new(std::sync::atomic::AtomicUsize::new(0)), result: Ok(live(10.).windows),
            }) as Box<dyn Source>)), Snapshot::default()));
        service.refresh_accounts(Path::new("unused-provider"), true);
        service.decide();
        assert!(service.view().admission.allows_work());
        release.send(()).unwrap();
        pending.join().unwrap();
        service.decide();
        let view = service.view();
        assert!(view.admission.allows_work(), "a removed account held the replacement: {view:?}");
        assert_eq!(service.extra.lock().unwrap()[&replacement.id].1.windows[1].used_percent, 10.);
    }

    struct FakeSource {
        calls: std::sync::Arc<std::sync::atomic::AtomicUsize>,
        result: Result<Vec<Window>, ReadError>,
    }
    impl Source for FakeSource {
        fn read(&mut self, _: &Path, _: &Path) -> Result<Vec<Window>, ReadError> {
            self.calls.fetch_add(1, std::sync::atomic::Ordering::SeqCst);
            self.result.clone()
        }
    }
    /// Two accounts, Account 1 named Home and an added Work, each read at `home` and `work`
    /// percent of its five hours (its week at 20%), automatic pause on.
    fn home_and_work(home: f64, work: f64) -> (Scratch, Service, crate::claude_accounts::Account) {
        let root = Scratch::new();
        let service = Service::open(root.path()).unwrap();
        service.set_policy(policy()).unwrap();
        service.accounts.rename("1", "Home").unwrap();
        let account = service.accounts.add("Work").unwrap();
        let now = crate::util::now_millis();
        let at = |used: f64| Snapshot { checked_at: Some(now), windows: vec![
            Window { id: "five_hour".into(), label: "Five-hour".into(), used_percent: used,
                resets_at: Some(now + 3 * 3_600_000), duration_ms: 18_000_000 },
            Window { id: "seven_day".into(), label: "Weekly".into(), used_percent: 20.,
                resets_at: Some(now + 48 * 3_600_000), duration_ms: 168 * 3_600_000 }], ..Default::default() };
        *service.snapshot.lock().unwrap() = at(home);
        let calls = std::sync::Arc::new(std::sync::atomic::AtomicUsize::new(0));
        service.extra.lock().unwrap().insert(account.id.clone(), (
            std::sync::Arc::new(Mutex::new(Box::new(FakeSource { calls, result: Err(ReadError::Failed) }) as Box<dyn Source>)),
            at(work)));
        (root, service, account)
    }

    /// **Item 3 of 2026-10-29: nothing marks or announces the new account until Stu has really
    /// moved.** The CEO: *"I saw "switching to home" and the Home account was listed first in
    /// the list. But apparently it didn't actually switch."* Work is in use and Stu's session
    /// runs on it; Work reaches 95% of its five hours and the switch to Home is decided. New
    /// sessions start on Home from now on, but Stu's still runs on Work, so the screen keeps
    /// Work marked in use, the top-level reading stays Work's, no switch card and no "I switched
    /// the team" line. Once his session is on Home (`Renewal::Moved` reports it through
    /// `back_end_on`), Home is marked in use and its reading is the one shown; the card and the
    /// line follow once a reply of Rich's ran on Home too, as before. On main the switch marked
    /// Home in use and published Home's reading the moment it was decided.
    #[test]
    fn the_new_account_is_marked_in_use_only_once_stus_session_has_moved() {
        let (_root, service, work) = home_and_work(10., 95.);
        service.accounts.use_first(&work.id).unwrap();
        service.accounts.back_end_on("thread-stu", Some(&work.id));
        let view = service.set_at_threshold(crate::claude_accounts::AtThreshold::Switch).unwrap();
        assert_eq!(service.accounts.in_use().id, "1", "the switch to Home is decided");
        assert_eq!(service.lease_account().id, "1", "every new session starts on Home");
        let marked = |view: &View| view.accounts.iter().filter(|a| a.in_use).map(|a| a.label.clone()).collect::<Vec<_>>();
        let five = |view: &View| view.windows.iter().find(|w| w.id == "five_hour").unwrap().used_percent;
        assert_eq!(marked(&view), vec!["Work".to_string()], "Stu still runs on Work: Work stays marked in use");
        assert_eq!(five(&view), 95., "the reading shown is Work's, where the work runs");
        assert_eq!(view.last_switch, None, "no switch card before the move");
        assert_eq!(service.accounts.take_notice(), None, "no \"I switched the team\" before the move");

        service.accounts.back_end_on("thread-stu", Some("1"));
        let view = service.view();
        assert_eq!(marked(&view), vec!["Home".to_string()], "Stu is on Home: Home is in use now");
        assert_eq!(five(&view), 10.);
        service.accounts.ran_on("reply-on-home", "1");
        assert!(service.accounts.take_notice().is_some_and(|line| line.starts_with("I switched the team to your **Home** account.")));
        assert_eq!(service.view().last_switch.map(|s| (s.from, s.to)), Some((work.id.clone(), "1".to_string())));
    }

    /// **Item 3, the rest: a move that cannot happen yet says so, and new work already uses
    /// the new account's configuration.** Home is in use with Stu on it; Home reaches 95% and
    /// the switch to Work is decided. Every new session (Rich's next turn, Stu's next session
    /// and so every helper inside it) is opened on `lease_account`, now Work with Work's own
    /// folder: `CLAUDE_CONFIG_DIR` and `RICHOS_CLAUDE_ACCOUNT` come from it
    /// (`EngineProfile::configure`). Stu's session still runs a helper, so the work host reports
    /// `Renewal::Waits` (`move_waits`): the view says the move is blocked, from Home to Work. The
    /// gate judges a helper still in Stu's old session on Home (95%: held) and one in a new
    /// session on Work (10%: goes on). When Stu moves, the move is over.
    #[test]
    fn a_move_that_cannot_happen_yet_says_so_and_new_work_uses_the_new_account() {
        let (_root, service, work) = home_and_work(95., 10.);
        service.accounts.back_end_on("thread-stu", Some("1"));
        service.set_at_threshold(crate::claude_accounts::AtThreshold::Switch).unwrap();
        let next = service.lease_account();
        assert_eq!((next.id.as_str(), next.folder.as_ref()), (work.id.as_str(), work.folder.as_ref()),
            "new turns and workers are opened under Work's own folder");
        let moving = crate::claude_accounts::Moving { from: "1".into(), to: work.id.clone(), blocked: false };
        assert_eq!(service.view().moving, Some(moving.clone()));
        service.accounts.move_waits("thread-stu");
        assert_eq!(service.view().moving, Some(crate::claude_accounts::Moving { blocked: true, ..moving }),
            "Stu's session still runs something: the move cannot happen yet");
        assert!(service.view().accounts.iter().any(|a| a.id == "1" && a.in_use));

        service.publish().unwrap();
        let state = _root.path().join("engine-state");
        let now = crate::util::now_millis();
        assert!(matches!(gate::decide(&state, Some("1"), now).0, Admission::Held { .. }), "a helper still on Home is held");
        assert!(gate::decide(&state, Some(&work.id), now).0.allows_work(), "a helper on Work goes on");
        // **The file names the account its figures are** (merge of main into the account-in-use
        // fix, 2026-10-29): during the move the top level is Home's, where the work still runs,
        // so `inUse` names Home, the row marked in use, never Work, where new sessions start.
        // A held call is refused with the name of its own account.
        let published: View = gate::read_json(&state.join("claude-quota.json")).unwrap();
        assert_eq!(published.in_use.as_ref().map(|a| (a.id.as_str(), a.label.as_str())), Some(("1", "Home")),
            "the top level is Home's 95%: it must name Home");
        assert_eq!(published.windows.iter().find(|w| w.id == "five_hour").map(|w| w.used_percent), Some(95.));
        assert_eq!(gate::held_named(&state, "1"), "Home (account 1)");
        assert_eq!(gate::held_named(&state, &work.id), format!("Work (account {})", work.id));
        // **A review in the move starts on Work and is judged on Work** (second review of
        // 0cdf39aee, P2: second_review.quota_hold judged the top level, Home at 95%, and held a
        // review that runs on Work at 10%). Run in review-watch's own environment, on the account
        // list the app writes, exactly as an app review reads it.
        let engine = Path::new(env!("CARGO_MANIFEST_DIR")).join("../../../engine").canonicalize().unwrap();
        let program = "import json, sys\nsys.path.insert(0, sys.argv[1])\nimport second_review\n\
            print(json.dumps(second_review.quota_hold(sys.argv[2], sys.argv[3])))";
        let environment = crate::review_watch::app_environment(&std::env::var("PATH").unwrap_or_default(), "");
        let out = std::process::Command::new("python3").env_clear().current_dir(_root.path()).envs(&environment)
            .env("HOME", _root.path()).env("PYTHONDONTWRITEBYTECODE", "1").arg("-I").arg("-c").arg(program)
            .arg(engine.join("scripts/lib")).arg(&engine).arg(_root.path().join(crate::claude_accounts::LIST_FILE))
            .output().unwrap();
        assert!(out.status.success(), "{}", String::from_utf8_lossy(&out.stderr));
        let (held, line): (bool, String) = serde_json::from_slice(&out.stdout).unwrap();
        assert!(!held, "a review on Work at 10% was held on Home's 95%: {line}");
        assert!(line.contains(&format!("Work (account {})", work.id)), "the review names Work's reading: {line}");
        // **And the quota tool answers each session for its own account** (second review of
        // 0b0afd1f1, P2): a Work session (RICHOS_CLAUDE_ACCOUNT=2) was told Home's held admission.
        let tool = |caller: Option<&str>| reset_tools::status(_root.path(), &resets::Service::new(_root.path()),
            crate::util::now_millis(), None, caller).unwrap();
        let five_of = |reply: &Value| reply["windows"].as_array().unwrap().iter()
            .find(|w| w["id"] == "five_hour").and_then(|w| w["usedPercent"].as_f64());
        let on_work = tool(Some(&work.id));
        assert_eq!((on_work["account"]["id"].as_str(), on_work["account"]["label"].as_str(), five_of(&on_work)),
            (Some(work.id.as_str()), Some("Work"), Some(10.)), "{on_work}");
        assert_eq!(on_work["admission"]["state"], "ready", "a Work session is told Work's admission: {on_work}");
        assert_eq!(on_work["state"], "fresh", "{on_work}");
        for caller in [Some("1"), None, Some("9")] {
            let reply = tool(caller);
            assert_eq!((reply["account"]["id"].as_str(), five_of(&reply)), (Some("1"), Some(95.)), "{caller:?}: {reply}");
            assert_eq!(reply["admission"]["state"], "held", "{caller:?}: {reply}");
        }

        service.accounts.back_end_on("thread-stu", Some(&work.id));
        let view = service.view();
        assert_eq!(view.moving, None, "the move is over");
        assert!(view.accounts.iter().any(|a| a.id == work.id && a.in_use));
    }

    #[test]
    fn a_reset_ends_the_old_hold_without_spending_an_extra_read() {
        struct Flips(std::sync::Arc<Mutex<Vec<Window>>>, std::sync::Arc<std::sync::atomic::AtomicUsize>);
        impl Source for Flips {
            fn read(&mut self, _: &Path, _: &Path) -> Result<Vec<Window>, ReadError> {
                self.1.fetch_add(1, std::sync::atomic::Ordering::SeqCst);
                Ok(self.0.lock().unwrap().clone())
            }
        }
        let five = |used: f64, resets_at: u64| vec![Window { id: "five_hour".into(), label: "Five-hour".into(),
            used_percent: used, resets_at: Some(resets_at), duration_ms: 18_000_000 }];
        let dir = Scratch::new();
        let service = Service::open(dir.path()).unwrap();
        service.set_policy(policy()).unwrap();
        let state = dir.path().join("engine-state");
        let reset = crate::util::now_millis() - 2_000;
        let answer = std::sync::Arc::new(Mutex::new(five(95., reset)));
        let calls = std::sync::Arc::new(std::sync::atomic::AtomicUsize::new(0));
        *service.source.lock().unwrap() = Box::new(Flips(answer.clone(), calls.clone()));
        service.snapshot.lock().unwrap().accept(five(95., reset), reset - 60_000);

        // The check at the reset: Claude still says the window that ended.
        service.refresh(Path::new("unused"), false);
        assert_eq!(calls.load(std::sync::atomic::Ordering::SeqCst), 1, "the check at the reset is taken");
        let view = service.view();
        assert!(view.admission.allows_work(), "the clock already ended the old hold");
        let store = service.usage_store(Path::new("unused"), "1", None);
        assert_eq!(view.next_check_at, Some(store.saved().next_request_at(crate::util::now_millis(), REFRESH_INTERVAL_MS)));

        let new_reset = crate::util::now_millis() + 5 * 3_600_000;
        *answer.lock().unwrap() = five(3., new_reset);
        service.refresh(Path::new("unused"), true);
        assert_eq!(calls.load(std::sync::atomic::Ordering::SeqCst), 1, "the reset does not spend another slot");
        service.refresh_fixture(Path::new("unused"));
        assert_eq!(calls.load(std::sync::atomic::Ordering::SeqCst), 2);
        let published: View = gate::read_json(&state.join("claude-quota.json")).unwrap();
        let shown = published.windows.iter().find(|w| w.id == "five_hour").unwrap();
        assert_eq!((shown.used_percent, shown.resets_at), (3., Some(new_reset)));
        assert_eq!(gate::admission(&state, crate::util::now_millis()), Admission::Ready);
    }

    #[test]
    fn startup_and_session_signals_wake_without_bypassing_the_cache() {
        use std::time::Duration;
        use std::sync::atomic::Ordering;
        let dir = Scratch::new();
        let service = std::sync::Arc::new(Service::open(dir.path()).unwrap());
        let calls = std::sync::Arc::new(std::sync::atomic::AtomicUsize::new(0));
        let mut windows = snapshot(20., 3_600_000).windows;
        windows[0].resets_at = Some(crate::util::now_millis() + 3_600_000);
        *service.source.lock().unwrap() = Box::new(FakeSource { calls: calls.clone(), result: Ok(windows) });
        service.set_policy(Policy::default()).unwrap();
        assert!(!service.view().policy.enabled);
        assert!(service.wait_for_refresh(Duration::ZERO), "startup requests a read even with pause off");
        service.refresh_in_background(Path::new("unused"));
        assert_eq!(calls.load(Ordering::SeqCst), 1);

        // The reading is fresh but outside the short duplicate-request cooldown.
        service.snapshot.lock().unwrap().checked_at = Some(crate::util::now_millis() - 10_000);
        service.refresh(Path::new("unused"), false);
        assert_eq!(calls.load(Ordering::SeqCst), 1, "ordinary polling still uses the cache");
        let (tx, rx) = std::sync::mpsc::channel();
        let reader = service.clone();
        let thread = std::thread::spawn(move || {
            let force = reader.wait_for_refresh(Duration::from_secs(30));
            reader.refresh_in_background(Path::new("unused"));
            tx.send(force).unwrap();
        });
        service.request_refresh();
        // The monitor's answer is the verdict: `true` only if the request woke it, `false` if
        // its own 30 s interval ran out first. So the wait for that answer is a hang guard
        // beyond the interval, not a clock on the wake; it was 2 s, which failed on a busy Mac
        // while the monitor was right (audit R9).
        assert!(rx.recv_timeout(Duration::from_secs(120)).expect("the monitor never answered"),
            "session start wakes the sleeping monitor");
        thread.join().unwrap();
        assert_eq!(calls.load(Ordering::SeqCst), 1, "session start respects the five-minute cache");
        service.request_refresh(); service.request_refresh();
        let force = service.wait_for_refresh(Duration::ZERO);
        assert!(force);
        service.refresh_in_background(Path::new("unused"));
        assert_eq!(calls.load(Ordering::SeqCst), 1, "simultaneous sessions share the last reading");
        assert!(!service.wait_for_refresh(Duration::ZERO));
        service.set_connecting(true);
        service.wait_for_refresh(Duration::ZERO);
        service.set_connecting(false);
        assert!(service.wait_for_refresh(Duration::ZERO), "sign-in completion wakes the reader");
        service.refresh_in_background(Path::new("unused"));
        assert_eq!(calls.load(Ordering::SeqCst), 1, "the unchanged sign-in shares the same budget");
    }

    #[test]
    fn manual_refresh_and_background_retry_share_the_same_five_minute_budget() {
        use std::sync::atomic::Ordering;
        let dir = Scratch::new();
        let service = Service::open(dir.path()).unwrap();
        let calls = std::sync::Arc::new(std::sync::atomic::AtomicUsize::new(0));
        *service.source.lock().unwrap() =
            Box::new(FakeSource { calls: calls.clone(), result: Err(ReadError::Failed) });
        assert!(service.refresh(Path::new("unused"), true).retry_at.is_some());
        assert_eq!(calls.load(Ordering::SeqCst), 1);
        service.refresh(Path::new("unused"), true);
        assert_eq!(calls.load(Ordering::SeqCst), 1, "a double-click right after a failure is still absorbed");
        let mut windows = snapshot(20., 3_600_000).windows;
        windows[0].resets_at = Some(crate::util::now_millis() + 3_600_000);
        *service.source.lock().unwrap() = Box::new(FakeSource { calls: calls.clone(), result: Ok(windows) });
        service.refresh(Path::new("unused"), false);
        assert_eq!(calls.load(Ordering::SeqCst), 1, "the automatic check still waits out the backoff");
        service.refresh(Path::new("unused"), true);
        assert_eq!(calls.load(Ordering::SeqCst), 1, "Refresh uses the saved refusal until the deadline");
        let view = service.refresh_fixture(Path::new("unused"));
        assert_eq!(calls.load(Ordering::SeqCst), 2, "the next eligible request can come from Refresh");
        assert!(view.retry_at.is_none(), "and its answer replaces the old failure");
    }
    /// Walk of nightly 36, D1: Claude Code 2.1.289 sometimes answers `get_usage` with
    /// `rate_limits_available: true` and `rate_limits: null` (`qa/usage-shape.sh`). That is no
    /// reading this time: nothing reported as unreadable, no ten-minute lock, the next check on
    /// the normal schedule, and with the pause on, new work is not held waiting on it. On main
    /// it was `Malformed`, with `retry_at` ten minutes out (the panel's locked Refresh) and
    /// `Unknown` (new background work held until a reading came).
    #[test]
    fn a_null_usage_answer_is_no_reading_this_time_and_never_locks_or_holds() {
        use std::sync::atomic::Ordering;
        let null = json!({"rate_limits_available": true, "rate_limits": null, "subscription_type": "max"});
        assert_eq!(normalize(&null), Err(ReadError::NoReading));
        // An answer that is genuinely unreadable is still reported as unreadable.
        for bad in [json!({"rate_limits_available": true}), json!({"rate_limits_available": true, "rate_limits": "x"}),
            json!({"rate_limits_available": true, "rate_limits": {}})] {
            assert_eq!(normalize(&bad), Err(ReadError::Malformed), "{bad}");
        }
        let dir = Scratch::new();
        let service = Service::open(dir.path()).unwrap();
        service.set_policy(policy()).unwrap();
        let calls = std::sync::Arc::new(std::sync::atomic::AtomicUsize::new(0));
        *service.source.lock().unwrap() = Box::new(FakeSource { calls: calls.clone(), result: normalize(&null) });
        let before = crate::util::now_millis();
        let view = service.refresh(Path::new("unused"), true);
        assert_eq!(calls.load(Ordering::SeqCst), 1);
        assert_eq!(view.retry_at, None, "no ten-minute lock");
        assert_eq!(view.message, None, "nothing is reported as unreadable");
        assert_eq!(view.state, State::Unavailable, "no figures, so no reading to show");
        let empty = view.empty_at.expect("the empty answer is recorded");
        assert!(empty >= before);
        let store = service.usage_store(Path::new("unused"), "1", None);
        assert_eq!(view.next_check_at, Some(store.saved().next_request_at(crate::util::now_millis(), REFRESH_INTERVAL_MS)));
        assert_eq!(view.admission, Admission::NoReading);
        assert!(view.admission.allows_work(), "a missing reading does not hold new background work");
        // The gate, a separate process, decides the same from the published file.
        assert_eq!(gate::admission(&dir.path().join("engine-state"), crate::util::now_millis()), Admission::NoReading);
        // The automatic check waits for the schedule; no tight loop on null answers.
        service.refresh(Path::new("unused"), false);
        assert_eq!(calls.load(Ordering::SeqCst), 1, "the automatic check waits for the normal interval");
        service.refresh(Path::new("unused"), true);
        assert_eq!(calls.load(Ordering::SeqCst), 1, "a manual check shares the first request's budget");
        service.refresh_fixture(Path::new("unused"));
        assert_eq!(calls.load(Ordering::SeqCst), 2);

        // With figures from earlier, a null answer keeps them and is not a failure.
        let mut s = snapshot(20., 3_600_000);
        assert_eq!(s.view(policy(), NOW + REFRESH_INTERVAL_MS).admission, Admission::Unknown,
            "the reading just went out of date and its check is on its way: work waits, as round 16 draws");
        s.empty(ReadError::NoReading, NOW + REFRESH_INTERVAL_MS);
        let view = s.view(policy(), NOW + REFRESH_INTERVAL_MS + 1);
        assert_eq!(view.windows.len(), 1, "the last figures are kept");
        assert_eq!((view.retry_at, view.message), (None, None));
        assert_eq!(view.state, State::Stale);
        assert_eq!(view.admission, Admission::NoReading, "that check came back empty: work is not held on it");
        assert_eq!(view.next_check_at, Some(NOW + 2 * REFRESH_INTERVAL_MS));
        // Figures that prove a hold still hold, until their window resets.
        let mut high = snapshot(94., 3_600_000);
        high.empty(ReadError::NoReading, NOW + REFRESH_INTERVAL_MS);
        assert!(matches!(high.view(policy(), NOW + REFRESH_INTERVAL_MS + 1).admission, Admission::Held { .. }));
        // A null answer after a failure clears the failure and its backoff.
        let mut failed = snapshot(20., 3_600_000);
        failed.empty(ReadError::Failed, NOW + 1);
        assert!(failed.view(policy(), NOW + 2).retry_at.is_some());
        failed.empty(ReadError::NoReading, NOW + 2);
        assert_eq!(failed.view(policy(), NOW + 3).retry_at, None);
        // A real reading ends it.
        failed.accept(snapshot(21., 3_600_000).windows, NOW + 4);
        assert_eq!(failed.view(policy(), NOW + 5).empty_at, None);
        assert_eq!(failed.view(policy(), NOW + 5).admission, Admission::Ready);
    }
    #[test]
    fn fresh_install_pauses_at_the_five_hour_line() {
        let dir = Scratch::new();
        let policy = Service::open(dir.path()).unwrap().view().policy;
        assert_eq!((policy.enabled, policy.line()), (true, Some(93)));
    }

    #[test]
    #[cfg(unix)]
    fn a_move_requests_the_selected_account_even_before_it_becomes_active() {
        let root = Scratch::new();
        let service = Service::open(root.path()).unwrap();
        let work = service.accounts.add("Work").unwrap();
        let folder = work.folder.as_deref().unwrap();
        let bin = fake_claude(root.path());
        let reset = "2099-01-05T00:00:00Z";
        usage(&root.path().join("usage-1.json"), 20., 40., reset);
        usage(&folder.join("usage.json"), 10., 20., reset);
        service.refresh(&bin, true);
        let store = service.usage_store(&bin, &work.id, Some(folder));
        let age_ten_minutes = || store.backdate_request(crate::util::now_millis() + 20 * 60_000);
        let weekly = || service.observed_readings()[&work.id].windows.iter()
            .find(|window| window.id == "seven_day").unwrap().used_percent;

        age_ten_minutes();
        usage(&folder.join("usage.json"), 10., 25., reset);
        service.refresh_accounts(&bin, false);
        assert_eq!(weekly(), 20., "an idle account outside its 30-minute slot keeps the saved reading");
        service.request_account_refresh(&work.id);
        service.refresh_accounts(&bin, false);
        assert_eq!(service.accounts.in_use().id, "1");
        assert_eq!(weekly(), 25., "the chosen account uses its eligible 5-minute slot before it is active");

        age_ten_minutes();
        usage(&folder.join("usage.json"), 10., 30., reset);
        service.refresh_accounts(&bin, false);
        assert_eq!(weekly(), 25., "the move requests just one check");
    }

    #[test]
    fn cache_failure_backoff_policy_persistence_and_account_invalidation() {
        let dir = Scratch::new();
        let service = Service::open(dir.path()).unwrap();
        let calls = std::sync::Arc::new(std::sync::atomic::AtomicUsize::new(0));
        let mut windows = snapshot(69., 3_600_000).windows;
        windows[0].resets_at = Some(crate::util::now_millis() + 3_600_000);
        *service.source.lock().unwrap() = Box::new(FakeSource {
            calls: calls.clone(),
            result: Ok(windows),
        });
        service.refresh(Path::new("unused"), false);
        service.refresh(Path::new("unused"), false);
        service.refresh(Path::new("unused"), true);
        assert_eq!(calls.load(std::sync::atomic::Ordering::SeqCst), 1);
        service.set_policy(policy()).unwrap();
        assert!(Service::open(dir.path()).unwrap().view().policy.enabled);
        service.disconnect();
        assert_eq!(service.view().admission, Admission::Unknown);
        *service.source.lock().unwrap() = Box::new(FakeSource {
            calls: calls.clone(),
            result: Err(ReadError::Failed),
        });
        assert!(service
            .refresh_fixture(Path::new("unused"))
            .retry_at
            .is_some());
        service.refresh(Path::new("unused"), true);
        assert_eq!(calls.load(std::sync::atomic::Ordering::SeqCst), 2);
        assert_eq!(service.view().state, State::Stale);
        service.set_connecting(true);
        service.refresh(Path::new("unused"), true);
        assert_eq!(
            calls.load(std::sync::atomic::Ordering::SeqCst),
            2,
            "sign-in suspends quota reads"
        );
        service.set_connecting(false);
        service.refresh(Path::new("unused"), true);
        assert_eq!(
            calls.load(std::sync::atomic::Ordering::SeqCst),
            2,
            "reopening the same connection preserves its budget"
        );
    }

    #[cfg(unix)]
    fn script(path: &Path, body: &str) -> PathBuf {
        use std::os::unix::fs::PermissionsExt;
        fs::write(path, body).unwrap();
        fs::set_permissions(path, fs::Permissions::from_mode(0o700)).unwrap();
        path.to_path_buf()
    }
    #[cfg(unix)]
    fn wait_until(what: &str, done: impl Fn() -> bool) {
        // A hang guard on a Python child starting, never a clock on the behavior.
        let until = std::time::Instant::now() + std::time::Duration::from_secs(60);
        while !done() {
            assert!(std::time::Instant::now() < until, "never happened: {what}");
            std::thread::sleep(std::time::Duration::from_millis(5));
        }
    }

    /// **Hunt part 1 v3, finding 48.** Two overlapping refreshes (the monitor and the manual
    /// refresh both call `refresh`) while an added account's read is in flight. The second
    /// one must never read that account with a reader that is not its own: Account 1 is at
    /// 99.5% weekly, Work at 10%, and Work must stay Work — read under its own folder, not
    /// held — on this refresh and every later one.
    #[test]
    #[cfg(unix)]
    fn overlapping_refreshes_never_read_an_added_account_with_account_ones_reader() {
        let root = Scratch::new();
        let dir = root.path().to_path_buf();
        let bin = script(&dir.join("claude-fixture"), &format!("#!/usr/bin/env python3
import json, os, sys, time
{ADDED_ACCOUNT_PY}
{}", r#"for line in sys.stdin:
    v = json.loads(line)
    payload = {}
    if v["request"]["subtype"] != "initialize":
        if added:
            open(os.path.join(root, "added-started"), "w").close()
            while not os.path.exists(os.path.join(root, "release-added")): time.sleep(0.005)
        else:
            with open(os.path.join(root, "default-reads"), "a") as f: f.write("x\n")
            if len(open(os.path.join(root, "default-reads")).read().splitlines()) == 2:
                open(os.path.join(root, "default-second-started"), "w").close()
                while not os.path.exists(os.path.join(root, "release-default-second")): time.sleep(0.005)
        used = 10 if added else 99.5
        payload = {"rate_limits_available": True, "rate_limits": {
            "five_hour": {"utilization": 10, "resets_at": "2099-01-01T00:00:00Z"},
            "seven_day": {"utilization": used, "resets_at": "2099-01-05T00:00:00Z"}}}
    print(json.dumps({"type": "control_response", "response": {"subtype": "success", "request_id": v["request_id"], "response": payload}}), flush=True)
"#));
        let service = std::sync::Arc::new(Service::open(&dir).unwrap());
        let work = service.accounts.add("Work").unwrap();
        let (one, b1) = (service.clone(), bin.clone());
        let first = std::thread::spawn(move || one.refresh(&b1, true));
        wait_until("Work's read started", || dir.join("added-started").exists());
        let (two, b2) = (service.clone(), bin.clone());
        let second = std::thread::spawn(move || two.refresh(&b2, true));
        wait_until("the second refresh read or finished", || {
            dir.join("default-second-started").exists() || second.is_finished()
        });
        fs::write(dir.join("release-added"), b"").unwrap();
        first.join().unwrap();
        fs::write(dir.join("release-default-second"), b"").unwrap();
        second.join().unwrap();
        let weekly = |view: &View| view.accounts.iter().find(|a| a.id == work.id).unwrap()
            .windows.iter().find(|w| w.id == "seven_day").unwrap().used_percent;
        let view = service.view();
        assert_eq!(weekly(&view), 10., "Work shows Account 1's usage");
        assert_eq!(view.held_until, None, "work is held although Work has room");
        // A later refresh still reads Work under Work's folder.
        let earlier = Some(crate::util::now_millis() - 10_000);
        service.snapshot.lock().unwrap().checked_at = earlier;
        service.extra.lock().unwrap().get_mut(&work.id).unwrap().1.checked_at = earlier;
        let view = service.refresh(&bin, true);
        assert_eq!(weekly(&view), 10., "the wrong reader survived into the next refresh");
        assert_eq!(view.held_until, None);
        service.shutdown();
    }

    /// **Hunt part 1 v3, finding 49.** A usage limit refused Account 1 (the backstop holds it
    /// until 2099), then a reset was used: the marker changed and the fresh reading shows 2%.
    /// The old hold must not outlive the reset that ended it.
    #[test]
    #[cfg(unix)]
    fn a_reset_ends_the_usage_limit_hold_its_fresh_reading_contradicts() {
        let root = Scratch::new();
        let bin = fake_claude(root.path());
        let service = Service::open(root.path()).unwrap();
        let work = service.accounts.add("Work").unwrap();
        usage(&root.path().join("usage-1.json"), 10., 99.5, "2099-01-05T00:00:00Z");
        usage(&work.folder.clone().unwrap().join("usage.json"), 10., 99.5, "2099-01-06T00:00:00Z");
        service.refresh(&bin, true);
        let until = 4_071_254_400_000u64;
        assert_eq!(service.limit_reached("1", Some(until)), crate::claude_accounts::AfterLimit::NoRoom);
        usage(&root.path().join("usage-1.json"), 10., 2., "2099-01-12T00:00:00Z");
        fs::write(root.path().join("claude-reset-refresh.json"), b"{\"outcome\":\"used\"}").unwrap();
        let view = service.refresh_fixture(&bin);
        assert_eq!(view.accounts[0].windows.iter().find(|w| w.id == "seven_day").unwrap().used_percent, 2.);
        assert_eq!(service.accounts.limited_until("1"), None, "the reset left the old limit in place");
        assert_eq!(view.held_until, None);
        assert!(!matches!(view.admission, Admission::Held { .. }), "{:?}", view.admission);
        service.shutdown();
    }

    /// **Hunt part 1 v3, finding 51.** Quit's stop must interrupt EVERY account's pending
    /// read. Account 1's second read never answers; Work was read after Account 1's reader
    /// started, so a single shared fence pointed at Work and quit waited out the 20 s request
    /// deadline. The bound is the probe's own (`probe.rs`, half of `DEADLINE`).
    #[test]
    #[cfg(unix)]
    fn shutdown_interrupts_account_ones_pending_read_after_another_account_was_read() {
        let root = Scratch::new();
        let dir = root.path().to_path_buf();
        let bin = script(&dir.join("claude-fixture"), &format!("#!/usr/bin/env python3
import json, os, sys, time
{ADDED_ACCOUNT_PY}
{}", r#"n = 0
for line in sys.stdin:
    v = json.loads(line)
    payload = {}
    if v["request"]["subtype"] != "initialize":
        n += 1
        if not added and n == 2:
            open(os.path.join(root, "default-pending"), "w").close()
            while True: time.sleep(0.02)
        payload = {"rate_limits_available": True, "rate_limits": {
            "five_hour": {"utilization": 5, "resets_at": "2099-01-01T00:00:00Z"},
            "seven_day": {"utilization": 5, "resets_at": "2099-01-05T00:00:00Z"}}}
    print(json.dumps({"type": "control_response", "response": {"subtype": "success", "request_id": v["request_id"], "response": payload}}), flush=True)
"#));
        let service = std::sync::Arc::new(Service::open(&dir).unwrap());
        service.accounts.add("Work").unwrap();
        let first = service.refresh(&bin, true);
        assert!(first.accounts.iter().all(|a| a.checked_at.is_some()), "{:?}", first.accounts);
        service.age_shared_request_for_test(&bin, "1", None);
        let reader = service.clone();
        let refreshing = std::thread::spawn(move || reader.refresh(&bin, true));
        wait_until("Account 1's second read is pending", || dir.join("default-pending").exists());
        assert!(service.snapshot.try_lock().is_ok(), "turn admission can still read quota during the probe");
        let began = std::time::Instant::now();
        service.shutdown();
        let took = began.elapsed();
        refreshing.join().unwrap();
        assert!(took < std::time::Duration::from_secs(10), "quit waited {took:?} for Account 1's read");
    }
}
