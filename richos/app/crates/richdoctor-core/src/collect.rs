//! **THE COLLECTORS: A SMALL INCIDENT PACKET, NOT A MACHINE DUMP** (PRD §5).
//!
//! Diagnostic categories, one read-only collector each, shared by Claude's support tool ([`crate::mcp`])
//! and the no-AI path. The V1 source map, and nothing else:
//!
//! | Category | Sources |
//! |---|---|
//! | installation | RichDoctor's version; RichOS's Info.plist in `/Applications` and `~/Applications`; macOS version (`SystemVersion.plist`), CPU kind, memory class |
//! | startup_crash | `startup.log` and `launch.log` with their previous generations under `~/Library/Logs/RichOS/`; `launches.json` under `~/Library/Application Support/com.richos.app/`; matching `.ips` reports under `~/Library/Logs/DiagnosticReports/` |
//! | conversation_failure | `conversation-ledger.jsonl` under the app data root: allowlisted failure, interruption and voice playback fields |
//! | configuration | `config.json` current settings; bounded RichPass, RichFiles and update diagnostics |
//! | richmeet | bounded, recent host actions with relative ages, stage, outcome and duration |
//! | richscribe | `dictation.log`'s lines in the window (model, timing, errors; it never holds words) |
//! | claude_availability | CLI version, sign-in, API credit routing and automatic Fable fallback |
//!
//! Nothing under `~/Library/Application Support/RichOS/` (the engine, corpus and loro root) is
//! ever read. Every source is opened read-only, never through RichOS's own store openers
//! (`Ledger::open`, `LaunchStore::open` create and repair), with no migration, repair, rotation
//! or truncation; a link out of its root is refused; a missing root stays missing. Each source
//! has a 5-second read bound and a 2 MiB cap, the whole draft a 10 MiB cap, and every result
//! says what it is: collected, absent, denied, unreadable, unsupported or truncated.
use crate::evidence::{Coverage, Item, Status, REPORT_INPUT_CAP, SOURCE_INPUT_CAP, SOURCE_READ_BOUND};
use crate::scrub::{self, Context};
use serde::{Deserialize, Serialize};
use std::path::{Path, PathBuf};

#[derive(Debug, Clone, Copy, PartialEq, Eq, Hash, Serialize, Deserialize)]
#[serde(rename_all = "snake_case")]
pub enum Category {
    Installation,
    StartupCrash,
    ConversationFailure,
    Configuration,
    Richscribe,
    RichFinder,
    #[serde(rename = "richmeet")]
    RichMeet,
    ClaudeAvailability,
}

impl Category {
    pub const ALL: [Category; 8] =
        [Category::Installation, Category::StartupCrash, Category::ConversationFailure, Category::Configuration, Category::Richscribe, Category::RichFinder, Category::RichMeet, Category::ClaudeAvailability];

    pub fn parse(s: &str) -> Option<Category> {
        Category::ALL.into_iter().find(|c| c.as_str() == s)
    }
    pub fn as_str(self) -> &'static str {
        match self {
            Category::Installation => "installation",
            Category::StartupCrash => "startup_crash",
            Category::ConversationFailure => "conversation_failure",
            Category::Configuration => "configuration",
            Category::Richscribe => "richscribe",
            Category::RichFinder => "richfinder",
            Category::RichMeet => "richmeet",
            Category::ClaudeAvailability => "claude_availability",
        }
    }
    /// Round 39's progress line while this runs.
    pub fn progress(self) -> &'static str {
        match self {
            Category::Installation => "Checking which RichOS is installed…",
            Category::StartupCrash => "Checking what happened when RichOS last opened…",
            Category::ConversationFailure => "Checking what happened in the conversation that stopped…",
            Category::Configuration => "Checking a few RichOS settings…",
            Category::Richscribe => "Checking what RichScribe recorded…",
            Category::RichFinder => "Checking RichFinder timings…",
            Category::RichMeet => "Checking recent RichMeet actions…",
            Category::ClaudeAvailability => "Checking whether Claude Code is working…",
        }
    }
    /// The folded line once it finished.
    pub fn done(self) -> &'static str {
        match self {
            Category::Installation => "Checked which RichOS is installed",
            Category::StartupCrash => "Checked what happened when RichOS last opened",
            Category::ConversationFailure => "Checked the conversation that stopped",
            Category::Configuration => "Checked a few RichOS settings",
            Category::Richscribe => "Checked what RichScribe recorded",
            Category::RichFinder => "Checked RichFinder timings",
            Category::RichMeet => "Checked recent RichMeet actions",
            Category::ClaudeAvailability => "Checked whether Claude Code is working",
        }
    }
}

/// The incident window (PRD §5): the 30 minutes around the time the person gave, or, when the
/// time is unknown, the last day with the most recent failed attempt preferred.
#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize)]
pub struct Window {
    pub start: u64,
    pub end: u64,
    /// Whether the person gave the time.
    pub known: bool,
}

impl Window {
    pub const HALF: u64 = 30 * 60 * 1000;
    pub fn around(at: u64) -> Window {
        Window { start: at.saturating_sub(Self::HALF), end: at + Self::HALF, known: true }
    }
    pub fn unknown(now: u64) -> Window {
        Window { start: now.saturating_sub(24 * 3600 * 1000), end: now + 60_000, known: false }
    }
    /// "Earlier today": from local midnight to now.
    pub fn today(now: u64) -> Window {
        let off = crate::util::local_offset_seconds(now) * 1000;
        let local = now as i64 + off;
        let midnight = (local - local.rem_euclid(86_400_000) - off).max(0) as u64;
        Window { start: midnight, end: now + 60_000, known: true }
    }
    pub fn contains(&self, t: u64) -> bool {
        (self.start..=self.end).contains(&t)
    }
}

/// What a collector may read and for which incident. Written by the host into the draft
/// (`scope.json`) and read by the support server: the model can name a category, never a place.
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct Scope {
    pub home: PathBuf,
    pub window: Window,
    /// The resolved Claude Code CLI, when found.
    #[serde(default)]
    pub claude_bin: Option<PathBuf>,
    /// The person allowed diagnostic collection. `false` ("Do not collect diagnostic information
    /// from this Mac") refuses every category but `installation`, whatever Claude asks for.
    #[serde(default = "allowed")]
    pub diagnostics: bool,
}

fn allowed() -> bool {
    true
}

impl Scope {
    fn data_root(&self) -> PathBuf {
        self.home.join("Library/Application Support").join(crate::RICHOS_IDENTIFIER)
    }
    fn logs_root(&self) -> PathBuf {
        self.home.join("Library/Logs/RichOS")
    }
    fn reports_root(&self) -> PathBuf {
        self.home.join("Library/Logs/DiagnosticReports")
    }
}

/// **A SOURCE INSIDE ITS ROOT, OR NOTHING.** The root's real location must be inside the home
/// folder it is named under, and the source's folder inside the root's real location: a link
/// that leads out of either is refused (PRD §5). The last component is opened without following
/// a link ([`crate::util::bounded_tail`]).
fn contained(root: &Path, source: &Path, home: &Path) -> Result<PathBuf, Status> {
    let real_home = std::fs::canonicalize(home).map_err(|e| Status::from_io(&e))?;
    let real_root = std::fs::canonicalize(root).map_err(|e| Status::from_io(&e))?;
    if !real_root.starts_with(&real_home) || !real_root.ends_with(root.strip_prefix(home).unwrap_or(root)) {
        return Err(Status::Unsupported);
    }
    let parent = source.parent().ok_or(Status::Unreadable)?;
    let real_parent = std::fs::canonicalize(parent).map_err(|e| Status::from_io(&e))?;
    if !real_parent.starts_with(&real_root) {
        return Err(Status::Unsupported);
    }
    Ok(real_parent.join(source.file_name().ok_or(Status::Unreadable)?))
}

/// A bounded read of one source, counted against the draft's remaining budget.
struct Read {
    text: String,
    truncated: bool,
    bytes: u64,
}

fn read_source(root: &Path, source: &Path, scope: &Scope, budget: &mut u64, from_end: bool) -> Result<Read, Status> {
    let path = contained(root, source, &scope.home)?;
    let cap = SOURCE_INPUT_CAP.min(*budget);
    if cap == 0 {
        return Err(Status::Truncated);
    }
    let read = if from_end { crate::util::bounded_tail(&path, cap, SOURCE_READ_BOUND) } else { crate::util::bounded_head(&path, cap, SOURCE_READ_BOUND) }.map_err(|e| {
        if e.raw_os_error() == Some(libc::ELOOP) {
            Status::Unsupported
        } else {
            Status::from_io(&e)
        }
    })?;
    *budget -= read.bytes.len() as u64;
    Ok(Read { truncated: read.truncated || cap < SOURCE_INPUT_CAP, bytes: read.bytes.len() as u64, text: String::from_utf8_lossy(&read.bytes).into_owned() })
}

/// A plain sentence for a source that could not be read.
fn missing_note(status: Status, what: &str) -> String {
    match status {
        Status::Absent => format!("{what} was not on this Mac."),
        Status::Denied => format!("macOS did not let RichDoctor read {}.", what.to_lowercase()),
        Status::Unsupported => format!("{what} was in a form RichDoctor cannot read safely, so it was left out."),
        Status::Truncated => format!("{what} was left out: the report's size limit for diagnostic information was reached."),
        _ => format!("{what} could not be read."),
    }
}

fn unread(category: Category, source: &str, status: Status) -> Item {
    let mut item = Item::new(category, source).expect("random source");
    item.status = status;
    item.note = missing_note(status, source);
    item.summary = item.note.clone();
    item
}

/// Finish an item: scrub its text, count what was removed, set its status.
fn finish(mut item: Item, text: &str, ctx: &Context, truncated: bool) -> Item {
    let (clean, removed) = scrub::scrub(text.trim_end(), ctx);
    item.text = clean;
    item.removed = removed;
    item.status = if truncated { Status::Truncated } else { Status::Collected };
    if truncated && item.note.is_empty() {
        item.note = "Only the most recent part was read, to stay within the size limit.".into();
    }
    item
}

/// **COLLECT ONE CATEGORY.** `used` is the input the draft has already read; the return value
/// is the items, every one sanitized.
pub fn collect(category: Category, scope: &Scope, ctx: &Context, used: u64) -> Vec<Item> {
    let mut budget = REPORT_INPUT_CAP.saturating_sub(used);
    match category {
        Category::Installation => vec![installation(scope, ctx)],
        Category::StartupCrash => startup_crash(scope, ctx, &mut budget),
        Category::ConversationFailure => vec![conversation_failure(scope, ctx, &mut budget)],
        Category::Configuration => vec![
            configuration(scope, ctx, &mut budget),
            richbrief_prompt_log(scope, ctx, &mut budget),
            richpass(scope, ctx, &mut budget),
            companion_timing(scope, ctx, &mut budget, CompanionTiming::Files),
            update_timing(scope, ctx, &mut budget),
            companion_timing(scope, ctx, &mut budget, CompanionTiming::Gestures),
            companion_timing(scope, ctx, &mut budget, CompanionTiming::Desktop),
            suite_memory_health(scope, ctx),
            place_health(scope, ctx, &mut budget),
            codex_channel_health(scope, ctx, &mut budget),
        ],
        Category::Richscribe => vec![richscribe(scope, ctx, &mut budget)],
        Category::RichFinder => vec![richfinder_timing(scope, ctx, &mut budget)],
        Category::RichMeet => vec![richmeet_health(scope, ctx, &mut budget)],
        Category::ClaudeAvailability => vec![claude_availability(scope), claude_quota(scope,ctx,&mut budget)],
    }
}

// ---------------------------------------------------------------------------------------
// installation
// ---------------------------------------------------------------------------------------

fn sysctl_u64(name: &str) -> Option<u64> {
    let name = std::ffi::CString::new(name).ok()?;
    let mut value: u64 = 0;
    let mut size = std::mem::size_of::<u64>();
    // SAFETY: sysctlbyname writes at most `size` bytes into `value`.
    let rc = unsafe { libc::sysctlbyname(name.as_ptr(), &mut value as *mut u64 as *mut libc::c_void, &mut size, std::ptr::null_mut(), 0) };
    (rc == 0).then_some(if size == 4 { value & 0xffff_ffff } else { value })
}

/// "Apple silicon" or "Intel": the Mac's own CPU, also when RichDoctor runs translated.
pub fn cpu_kind() -> &'static str {
    if sysctl_u64("hw.optional.arm64") == Some(1) || std::env::consts::ARCH == "aarch64" { "Apple silicon" } else { "Intel" }
}

/// "16 GB": the memory, rounded to a size class, never an exact figure.
pub fn memory_class() -> Option<String> {
    let bytes = sysctl_u64("hw.memsize")?;
    let gb = (bytes as f64 / (1u64 << 30) as f64).round() as u64;
    Some(format!("{gb} GB"))
}

/// macOS's version, from its own `SystemVersion.plist` (no program run).
pub fn macos_version() -> Option<String> {
    let read = crate::util::bounded_head(Path::new("/System/Library/CoreServices/SystemVersion.plist"), 64 * 1024, SOURCE_READ_BOUND).ok()?;
    let dict = plist::from_bytes::<plist::Value>(&read.bytes).ok()?.into_dictionary()?;
    dict.get("ProductVersion")?.as_string().map(str::to_string)
}

/// The Versions section's first line.
pub fn versions_first_line(version: &str) -> String {
    format!("RichDoctor {version}")
}

fn installation(scope: &Scope, ctx: &Context) -> Item {
    let mut item = Item::new(Category::Installation, "Installation").expect("random source");
    item.label = "which RichOS is installed".into();
    item.coverage = Coverage::Current;
    let found = crate::install::richos(&scope.home);
    let macos = macos_version();
    let memory = memory_class();
    let mut lines = vec![versions_first_line(crate::VERSION)];
    lines.push(format!("macOS {} · {}{}", macos.as_deref().unwrap_or("version unknown"), cpu_kind(), memory.as_ref().map(|m| format!(" · {m} memory")).unwrap_or_default()));
    if found.is_empty() {
        lines.push("RichOS: not found in Applications or in the user Applications folder".into());
    }
    for f in &found {
        let what = match (&f.version, f.identity_ok) {
            (Some(v), true) => format!("RichOS {v}{}", f.build.as_ref().filter(|b| *b != v).map(|b| format!(" (build {b})")).unwrap_or_default()),
            (Some(v), false) => format!("an app named RichOS.app, version {v}, that does not identify as RichOS"),
            (None, _) => "RichOS, version unreadable".into(),
        };
        lines.push(format!("{what} in {}", f.place.words()));
    }
    item.facts = serde_json::json!({
        "richdoctor": crate::VERSION, "macos": macos, "cpu": cpu_kind(), "memory": memory,
        "richos": found, "line": crate::install::installation_line(&found), "ambiguous": crate::install::ambiguous(&found),
    });
    item.summary = lines[1..].join("; ");
    finish(item, &lines.join("\n"), ctx, false)
}

// ---------------------------------------------------------------------------------------
// startup_crash
// ---------------------------------------------------------------------------------------

/// One `startup.log` entry (`startup_alert.rs::log_entry`'s shape).
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct StartupEntry {
    pub at: Option<u64>,
    pub header: String,
    pub body: String,
}

/// The entries of a startup log, in order. Lines before the first header are kept as an entry
/// with no time, so nothing is silently dropped.
pub fn startup_entries(text: &str) -> Vec<StartupEntry> {
    let mut out: Vec<StartupEntry> = Vec::new();
    for line in text.lines() {
        if let Some(h) = line.strip_prefix("==== ").and_then(|l| l.strip_suffix(" ====")) {
            let at = h.split_whitespace().next().and_then(crate::util::parse_utc_stamp);
            out.push(StartupEntry { at, header: h.to_string(), body: String::new() });
        } else if !line.trim().is_empty() {
            if out.is_empty() {
                out.push(StartupEntry { at: None, header: String::new(), body: String::new() });
            }
            let e = out.last_mut().unwrap();
            if !e.body.is_empty() {
                e.body.push('\n');
            }
            e.body.push_str(line);
        }
    }
    out
}

/// Entries inside the window, or, when none are, the last `fallback` of them.
fn pick<T: Clone>(all: &[T], at: impl Fn(&T) -> Option<u64>, window: &Window, fallback: usize) -> (Vec<T>, Coverage) {
    let inside: Vec<T> = all.iter().filter(|e| at(e).is_some_and(|t| window.contains(t))).cloned().collect();
    if !inside.is_empty() {
        return (inside, Coverage::InWindow);
    }
    let n = all.len();
    (all[n.saturating_sub(fallback)..].to_vec(), if n == 0 { Coverage::Unknown } else { Coverage::MostRecent })
}

fn when_words(times: &[u64]) -> String {
    let clocks: Vec<String> = times.iter().map(|t| crate::util::local_clock(*t)).collect();
    match clocks.as_slice() {
        [] => String::new(),
        [one] => one.clone(),
        [a, b] => format!("{a} and {b}"),
        [rest @ .., last] => format!("{} and {last}", rest.join(", ")),
    }
}

fn startup_crash(scope: &Scope, ctx: &Context, budget: &mut u64) -> Vec<Item> {
    let mut items = Vec::new();
    // The startup log and its one older generation.
    let logs = scope.logs_root();
    let mut entries = Vec::new();
    let (mut collected, mut worst) = (false, None);
    let (mut bytes, mut truncated) = (0u64, false);
    for name in ["startup.log.1", "startup.log"] {
        match read_source(&logs, &logs.join(name), scope, budget, true) {
            Ok(r) => {
                bytes += r.bytes;
                truncated |= r.truncated;
                entries.extend(startup_entries(&r.text));
                collected = true;
            }
            // A missing older generation is normal; any other failure is what is reported.
            Err(Status::Absent) => {}
            Err(s) => worst = Some(s),
        }
    }
    if collected {
        let (picked, coverage) = pick(&entries, |e| e.at, &scope.window, 2);
        let mut item = Item::new(Category::StartupCrash, "Startup log").expect("random source");
        item.coverage = coverage;
        item.input_bytes = bytes;
        item.observed_at = picked.iter().filter_map(|e| e.at).max();
        let times: Vec<u64> = picked.iter().filter_map(|e| e.at).collect();
        item.label = if times.is_empty() { "the startup log".into() } else { format!("the startup log from {}", when_words(&times)) };
        item.summary = match (picked.len(), coverage) {
            (0, _) => "The startup log holds no recorded failures.".into(),
            (n, Coverage::InWindow) => format!("{n} recorded startup failure(s) in the incident window, at {}.", when_words(&times)),
            (n, _) => format!("No startup failure was recorded in the incident window; the {n} most recent are shown, at {}.", when_words(&times)),
        };
        let text: Vec<String> = picked.iter().map(|e| if e.header.is_empty() { e.body.clone() } else { format!("{}\n{}", e.header, e.body) }).collect();
        if picked.is_empty() {
            item.note = "The startup log was read and holds no failure records. It is written only when a start fails before the window opens.".into();
        }
        items.push(finish(item, &text.join("\n"), ctx, truncated));
    } else {
        items.push(unread(Category::StartupCrash, "Startup log", worst.unwrap_or(Status::Absent)));
    }
    items.push(launches(scope, ctx, budget));
    items.extend(crash_reports(scope, ctx, budget));
    items.push(launch_timing(scope, ctx, budget));
    items
}

fn launch_timing(scope: &Scope, ctx: &Context, budget: &mut u64) -> Item {
    let root = scope.logs_root();
    let source = "Launch timing";
    let mut lines = Vec::new();
    let mut missing = Status::Absent;
    let mut input_bytes = 0;
    let mut found_file = false;
    let mut truncated = false;
    for name in ["launch.log.1", "launch.log"] {
        match read_source(&root, &root.join(name), scope, budget, true) {
            Ok(read) => {
                found_file = true;
                input_bytes += read.bytes;
                truncated |= read.truncated;
                lines.extend(read.text.lines().filter_map(|line| {
                    let (stamp, rest) = line.split_once(" RichOS ")?;
                    let at = crate::util::parse_utc_stamp(stamp)?;
                    let (_, event) = rest.split_once(" [richos] ")?;
                    if !event.starts_with("launch timing: ")
                        && !event.starts_with("native splash: ")
                        && !event.starts_with("launch engine check completed: ")
                        && !event.starts_with("setup tour: ")
                    {
                        return None;
                    }
                    Some((at, line.chars().take(1024).collect::<String>()))
                }));
            }
            Err(Status::Absent) => {}
            Err(status) => missing = status,
        }
    }
    if !found_file {
        return unread(Category::StartupCrash, source, missing);
    }
    let window = Window { start: scope.window.start / 1000 * 1000, ..scope.window };
    let (selected, coverage) = pick(&lines, |(at, _)| Some(*at), &window, 12);
    let mut item = Item::new(Category::StartupCrash, source).expect("random source");
    item.input_bytes = input_bytes;
    item.coverage = coverage;
    item.observed_at = selected.iter().map(|(at, _)| *at).max();
    item.summary = match coverage {
        Coverage::InWindow => "Launch timing, splash and setup tour events in the incident window.",
        Coverage::MostRecent => "The most recent launch timing, splash and setup tour events.",
        _ => "The launch log holds no timing, splash or setup tour events.",
    }.into();
    if missing != Status::Absent {
        item.note = missing_note(missing, "Some launch log files");
    }
    truncated |= selected.len() > 80;
    let text: Vec<_> = selected.into_iter().rev().take(80).rev().map(|(_, line)| line).collect();
    finish(item, &text.join("\n"), ctx, truncated || missing != Status::Absent)
}

fn richbrief_prompt_log(scope: &Scope, ctx: &Context, budget: &mut u64) -> Item {
    let source = "RichBrief prompt decisions";
    let root = scope.logs_root();
    let mut records = Vec::new();
    let window = Window { start: scope.window.start / 1000 * 1000, ..scope.window };
    let mut earlier_setup = None;
    let mut input_bytes = 0;
    let mut truncated = false;
    let mut missing = Status::Absent;
    for name in ["launch.log.1", "launch.log"] {
        match read_source(&root, &root.join(name), scope, budget, true) {
            Ok(read) => {
                input_bytes += read.bytes;
                truncated |= read.truncated;
                records.extend(read.text.lines().filter_map(|line| {
                    let (stamp, rest) = line.split_once(" RichOS ")?;
                    let at = crate::util::parse_utc_stamp(stamp)?;
                    if let Some((_, state)) = rest.split_once(" [richos] RichBrief Apple guests: ") {
                        if !matches!(state, "unavailable" | "pending" | "partial" | "listed") { return None; }
                        return Some((at, format!("{stamp} Apple guests: {state}")));
                    }
                    if let Some((_, raw)) = rest.split_once(" [richos] RichBrief calendar setup: ") {
                        let fields: serde_json::Value = serde_json::from_str(raw).ok()?;
                        let (google, testing, microsoft) = (fields["google"].as_bool()?,
                            fields["googleTesting"].as_bool()?, fields["microsoft"].as_bool()?);
                        let setup = format!("{stamp} Calendar setup: Google={google} testing={testing} Outlook={microsoft}");
                        if at < window.start {
                            earlier_setup = Some(setup.clone());
                        }
                        return Some((at, setup));
                    }
                    if let Some((_, event)) = rest.split_once(" [richos] RichBrief calendar: ") {
                        let fields: serde_json::Value = serde_json::from_str(event).ok()?;
                        let stage = fields["stage"].as_str()?;
                        if !matches!(stage, "idle" | "opening" | "waiting" | "checking" | "denied" |
                            "timeout" | "nobrowser" | "failed" | "expired" | "unavailable" | "ready") { return None; }
                        let safe = serde_json::json!({"calendar":stage, "attempt":fields["attempt"].as_u64()?,
                            "change":fields["change"].as_bool()?, "elapsedMs":fields["elapsedMs"].as_u64()?});
                        return Some((at, format!("{stamp} {safe}")));
                    }
                    let (_, event) = rest.split_once(" [richos] RichBrief prompt: ")?;
                    let fields: serde_json::Value = serde_json::from_str(event).ok()?;
                    let app: String = fields["app"].as_str().unwrap_or("unknown").chars().take(120).collect();
                    let pid = fields["pid"].as_i64();
                    let outcome = fields["outcome"].as_str()?;
                    let reason = fields["reason"].as_str()?;
                    if !matches!(outcome, "shown" | "skipped") || reason.len() > 48
                        || !reason.bytes().all(|byte| byte.is_ascii_lowercase() || byte == b'_') {
                        return None;
                    }
                    let event = serde_json::json!({ "outcome": outcome, "reason": reason, "app": app, "pid": pid });
                    Some((at, format!("{stamp} {event}")))
                }));
            }
            Err(Status::Absent) => {}
            Err(status) => missing = status,
        }
    }
    if input_bytes == 0 {
        return unread(Category::Configuration, source, missing);
    }
    let (selected, coverage) = pick(&records, |(at, _)| Some(*at), &window, 12);
    let mut item = Item::new(Category::Configuration, source).expect("random source");
    item.input_bytes = input_bytes;
    item.coverage = coverage;
    item.observed_at = selected.iter().map(|(at, _)| *at).max();
    item.summary = match coverage {
        Coverage::InWindow => "RichBrief prompt decisions in the incident window.",
        Coverage::MostRecent => "The most recent RichBrief prompt decisions.",
        _ => "The launch log contains no RichBrief prompt decisions.",
    }.into();
    // A Mac may run for days between launches. Keep the last pre-window setup
    // as dated context only. Never use a later launch to explain an incident.
    let mut text = Vec::new();
    if coverage == Coverage::InWindow {
        if let Some(line) = earlier_setup {
            text.push(format!("Before window: {line}"));
        }
    }
    let limit = 80 - text.len();
    truncated |= selected.len() > limit;
    text.extend(selected.into_iter().rev().take(limit).rev().map(|(_, line)| line));
    finish(item, &text.join("\n"), ctx, truncated || missing != Status::Absent)
}

fn launches(scope: &Scope, ctx: &Context, budget: &mut u64) -> Item {
    let root = scope.data_root();
    let source = "Launch record";
    let r = match read_source(&root, &root.join("launches.json"), scope, budget, false) {
        Ok(r) => r,
        Err(s) => return unread(Category::StartupCrash, source, s),
    };
    let v: serde_json::Value = match serde_json::from_str(&r.text) {
        Ok(v) if !r.truncated => v,
        _ => {
            let mut item = unread(Category::StartupCrash, source, Status::Unsupported);
            item.input_bytes = r.bytes;
            item.note = "The launch record could not be read: it is not in a form RichDoctor knows.".into();
            item.summary = item.note.clone();
            return item;
        }
    };
    let mut item = Item::new(Category::StartupCrash, source).expect("random source");
    item.input_bytes = r.bytes;
    item.label = "the launch record".into();
    if v["schema_version"].as_u64() != Some(1) {
        item.status = Status::Unsupported;
        item.note = format!("The launch record is format {}, which this RichDoctor does not read.", v["schema_version"]);
        item.summary = item.note.clone();
        return item;
    }
    let starts: Vec<u64> = v["starts"].as_array().map(|a| a.iter().filter_map(|x| x.as_u64()).collect()).unwrap_or_default();
    let (picked, coverage) = pick(&starts, |t| Some(*t), &scope.window, 3);
    item.coverage = coverage;
    item.observed_at = picked.last().copied();
    let mut lines = Vec::new();
    lines.push(match coverage {
        Coverage::InWindow => format!("Recorded starts in the incident window: {}", picked.iter().map(|t| crate::util::utc_stamp(*t)).collect::<Vec<_>>().join(", ")),
        _ if starts.is_empty() => "No start has been recorded.".into(),
        _ => format!("No start recorded in the incident window. Most recent recorded starts: {}", picked.iter().map(|t| crate::util::utc_stamp(*t)).collect::<Vec<_>>().join(", ")),
    });
    match v["open_run"]["started_at"].as_u64() {
        Some(t) => lines.push(format!("The run that started at {} did not record a clean quit (it may still be running or it ended without quitting).", crate::util::utc_stamp(t))),
        None => lines.push("The last run recorded a clean quit.".into()),
    }
    lines.push("A start is recorded only after a quit; a restart after a crash is not counted.".into());
    item.summary = lines[0].clone();
    finish(item, &lines.join("\n"), ctx, false)
}

/// The crash report's own two documents: the one-line header and the body.
fn ips_documents(text: &str) -> Option<(serde_json::Value, serde_json::Value)> {
    let (head, body) = text.split_once('\n')?;
    Some((serde_json::from_str(head).ok()?, serde_json::from_str(body).ok()?))
}

/// "2026-10-22 08:43:11.00 -0700" -> epoch millis.
fn ips_time(s: &str) -> Option<u64> {
    let mut parts = s.split_whitespace();
    let (date, time, zone) = (parts.next()?, parts.next()?, parts.next()?);
    let time = time.split('.').next()?;
    let utc = crate::util::parse_utc_stamp(&format!("{date}T{time}Z"))? as i64;
    let sign = if zone.starts_with('-') { -1 } else { 1 };
    let z = zone.trim_start_matches(['+', '-']);
    let (h, m) = (z.get(0..2)?.parse::<i64>().ok()?, z.get(2..4)?.parse::<i64>().ok()?);
    Some((utc - sign * (h * 3600 + m * 60) * 1000) as u64)
}

/// The fields of one RichOS crash report worth an engineer's time, and none of its paths,
/// other processes' images or registers.
pub fn crash_summary(header: &serde_json::Value, body: &serde_json::Value) -> String {
    let mut lines = Vec::new();
    lines.push(format!(
        "{} {} (build {}) on {}",
        header["app_name"].as_str().unwrap_or("RichOS"),
        header["app_version"].as_str().unwrap_or("?"),
        header["build_version"].as_str().unwrap_or("?"),
        header["os_version"].as_str().unwrap_or("?")
    ));
    if let Some(t) = header["timestamp"].as_str() {
        lines.push(format!("Crashed: {t}"));
    }
    let ex = &body["exception"];
    if !ex.is_null() {
        lines.push(format!("Exception: {} {}", ex["type"].as_str().unwrap_or(""), ex["signal"].as_str().unwrap_or("")).trim_end().to_string());
    }
    let term = &body["termination"];
    if !term.is_null() {
        lines.push(format!("Termination: {} {}", term["namespace"].as_str().unwrap_or(""), term["indicator"].as_str().unwrap_or("")).trim_end().to_string());
    }
    if let Some(asi) = body["asi"].as_object() {
        for (image, messages) in asi.iter().take(4) {
            for m in messages.as_array().into_iter().flatten().filter_map(|m| m.as_str()).take(3) {
                lines.push(format!("{image}: {}", m.chars().take(500).collect::<String>()));
            }
        }
    }
    let images: Vec<String> = body["usedImages"].as_array().map(|a| a.iter().map(|i| i["name"].as_str().unwrap_or("?").to_string()).collect()).unwrap_or_default();
    let faulting = body["faultingThread"].as_u64().unwrap_or(0) as usize;
    if let Some(frames) = body["threads"].get(faulting).and_then(|t| t["frames"].as_array()) {
        lines.push(format!("Crashed thread {faulting}, top frames:"));
        for f in frames.iter().take(12) {
            let image = f["imageIndex"].as_u64().and_then(|i| images.get(i as usize)).cloned().unwrap_or_else(|| "?".into());
            let symbol = f["symbol"].as_str().map(|s| s.chars().take(160).collect::<String>()).unwrap_or_else(|| format!("+{}", f["imageOffset"]));
            lines.push(format!("  {image}  {symbol}"));
        }
    }
    lines.join("\n")
}

fn crash_reports(scope: &Scope, ctx: &Context, budget: &mut u64) -> Vec<Item> {
    let root = scope.reports_root();
    let source = "Crash record";
    let entries = match std::fs::read_dir(&root) {
        Ok(e) => e,
        Err(e) => {
            let status = Status::from_io(&e);
            let mut item = unread(Category::StartupCrash, source, status);
            if status == Status::Absent {
                item.note = "No crash record for RichOS was on this Mac.".into();
                item.summary = item.note.clone();
            }
            return vec![item];
        }
    };
    // Only RichOS's own reports are opened: a name pre-filter, then the report's own identity.
    let mut candidates: Vec<(u64, PathBuf)> = entries
        .filter_map(|e| e.ok())
        .filter(|e| {
            let n = e.file_name().to_string_lossy().to_ascii_lowercase();
            (n.starts_with("richos") || n.starts_with("richos-tauri")) && n.ends_with(".ips")
        })
        .filter_map(|e| Some((e.metadata().ok()?.modified().ok()?.duration_since(std::time::UNIX_EPOCH).ok()?.as_millis() as u64, e.path())))
        .collect();
    candidates.sort();
    let mut reports = Vec::new();
    for (_, path) in candidates.iter().rev().take(10) {
        let Ok(r) = read_source(&root, path, scope, budget, false) else { continue };
        let Some((header, body)) = ips_documents(&r.text) else { continue };
        if header["bundleID"].as_str() != Some(crate::RICHOS_IDENTIFIER) {
            continue;
        }
        let at = header["timestamp"].as_str().and_then(ips_time);
        reports.push((at, crash_summary(&header, &body), r.bytes));
    }
    reports.reverse();
    let (picked, coverage) = pick(&reports, |r| r.0, &scope.window, 1);
    if picked.is_empty() {
        let mut item = unread(Category::StartupCrash, source, Status::Absent);
        item.note = "No crash record for RichOS was on this Mac.".into();
        item.summary = item.note.clone();
        return vec![item];
    }
    picked
        .into_iter()
        .map(|(at, text, bytes)| {
            let mut item = Item::new(Category::StartupCrash, source).expect("random source");
            item.coverage = coverage;
            item.observed_at = at;
            item.input_bytes = bytes;
            item.label = at.map(|t| format!("the crash record from {}", crate::util::local_clock(t))).unwrap_or_else(|| "the crash record".into());
            item.summary = format!("A RichOS crash record{}.", at.map(|t| format!(" from {}", crate::util::local_clock(t))).unwrap_or_default());
            finish(item, &text, ctx, false)
        })
        .collect()
}

// ---------------------------------------------------------------------------------------
// conversation_failure
// ---------------------------------------------------------------------------------------

/// One allowlisted ledger record, as it may be shown. Only these fields ever leave the
/// ledger: no message, prompt, tool payload, conversation name, turn or request id.
pub fn ledger_line(line: &str) -> Option<(u64, String)> {
    let v: serde_json::Value = serde_json::from_str(line.trim()).ok()?;
    let at = v["at"].as_u64()?;
    let bounded = |s: &str, n: usize| s.chars().take(n).collect::<String>();
    let shown = match v["event"].as_str()? {
        "UpstreamFailure" => {
            let r = &v["record"];
            let mut s = format!("upstream failure: {}", r["fault"].as_str().unwrap_or("unknown"));
            if let Some(status) = r["status"].as_u64() {
                s.push_str(&format!(", status {status}"));
            }
            if let Some(m) = r["ceo_message"].as_str() {
                s.push_str(&format!(" · shown: \"{}\"", bounded(m, 300)));
            }
            s
        }
        "TurnInterruptionCause" => {
            let r = &v["record"];
            format!("interruption cause: {}{}", r["cause"].as_str().unwrap_or("unknown"), if r["offers_retry"].as_bool() == Some(true) { " (retry offered)" } else { "" })
        }
        "TurnInterrupted" => format!("turn interrupted: {}{}", bounded(v["reason"].as_str().unwrap_or(""), 300), if v["recovered_after_restart"].as_bool() == Some(true) { " (found after a restart)" } else { "" }),
        "VoiceReplyObserved" => {
            let observation = &v["observation"];
            match observation["kind"].as_str()? {
                "cutoff" => format!(
                    "voice playback stopped, confirmed chunk: {}, unconfirmed chunk: {}",
                    observation["last_confirmed"].is_string(),
                    observation["first_unconfirmed"].is_string()
                ),
                "withdrawn" => "voice reply withdrawn".to_string(),
                _ => return None,
            }
        }
        _ => return None,
    };
    Some((at, format!("{} {shown}", crate::util::utc_stamp(at))))
}

fn conversation_failure(scope: &Scope, ctx: &Context, budget: &mut u64) -> Item {
    let root = scope.data_root();
    let source = "Conversation record";
    let r = match read_source(&root, &root.join("conversation-ledger.jsonl"), scope, budget, true) {
        Ok(r) => r,
        Err(s) => return unread(Category::ConversationFailure, source, s),
    };
    let records: Vec<(u64, String)> = r.text.lines().filter_map(ledger_line).collect();
    let (picked, coverage) = pick(&records, |x| Some(x.0), &scope.window, 6);
    let mut item = Item::new(Category::ConversationFailure, source).expect("random source");
    item.input_bytes = r.bytes;
    item.coverage = coverage;
    item.observed_at = picked.last().map(|x| x.0);
    item.label = "conversation failures, interruptions and voice playback".into();
    item.summary = match (picked.len(), coverage) {
        (0, _) => "No failure, interruption or voice playback is recorded in the conversation record.".into(),
        (n, Coverage::InWindow) => format!("{n} failure, interruption or voice playback record(s) in the incident window."),
        (n, _) => format!("None in the incident window; the {n} most recent failure, interruption or voice playback records are shown."),
    };
    if picked.is_empty() {
        item.note = "The conversation record was read: it holds no failure, interruption or voice playback record in what was read.".into();
    }
    let text: Vec<String> = picked.into_iter().map(|x| x.1).collect();
    finish(item, &text.join("\n"), ctx, r.truncated)
}

// ---------------------------------------------------------------------------------------
// configuration
// ---------------------------------------------------------------------------------------

fn configuration(scope: &Scope, ctx: &Context, budget: &mut u64) -> Item {
    let root = scope.data_root();
    let source = "RichOS settings";
    let r = match read_source(&root, &root.join("config.json"), scope, budget, false) {
        Ok(r) => r,
        Err(s) => return unread(Category::Configuration, source, s),
    };
    let mut item = Item::new(Category::Configuration, source).expect("random source");
    item.input_bytes = r.bytes;
    item.coverage = Coverage::Current;
    item.label = "a few RichOS settings".into();
    let Ok(v) = serde_json::from_str::<serde_json::Value>(&r.text) else {
        item.status = Status::Unreadable;
        item.note = "RichOS's settings file could not be read: it is damaged or incomplete.".into();
        item.summary = item.note.clone();
        return item;
    };
    let onoff = |b: Option<bool>| b.map(|b| if b { "on" } else { "off" }).unwrap_or("not set");
    let lines = [
        format!("Settings format: {}", v["schema_version"].as_u64().map(|n| n.to_string()).unwrap_or_else(|| "not stated (an early format)".into())),
        format!("Technical view, default for conversations: {}", onoff(v["techy_default"].as_bool())),
        format!("Theme: {}", v["theme"].as_str().unwrap_or("not set (follows the Mac)")),
        format!("Text size: {}%", v["font_scale"].as_u64().unwrap_or(100)),
        format!("Splash screen sound: {}", onoff(v["opening_sound"].as_bool().or(Some(true)))),
        "These are the settings as they are now. They do not show what they were when the problem happened.".to_string(),
    ];
    item.summary = "Current settings (not a history).".into();
    finish(item, &lines.join("\n"), ctx, false)
}

// The latest outcome for each supported operation. Never read a project, receipt or brief.
fn place_health(scope: &Scope, ctx: &Context, budget: &mut u64) -> Item {
    let category = Category::Configuration;
    let source = "RichPlace operations";
    let missing = |status| unread(category, source, status);
    if !scope.diagnostics {
        return missing(Status::Denied);
    }
    let root = scope.data_root();
    let mut item = Item::new(category, source).expect("random source");
    let mut lines = Vec::new();
    for stage in ["draw", "image", "produce"] {
        let name = format!("engine-state/place-{stage}.json");
        let path = match contained(&root, &root.join(&name), &scope.home) {
            Ok(path) if path.ends_with(&name) => path,
            _ => continue,
        };
        let limit = (*budget).min(512);
        if limit == 0 {
            break;
        }
        let Ok(read) = crate::util::bounded_head(&path, limit, SOURCE_READ_BOUND) else { continue };
        let bytes = read.bytes.len() as u64;
        *budget -= bytes;
        item.input_bytes += bytes;
        if read.truncated {
            continue;
        }
        let Ok(row) = serde_json::from_slice::<serde_json::Value>(&read.bytes) else { continue };
        let (Some(at), Some(ms), Some(outcome)) = (row["at_ms"].as_u64(), row["elapsed_ms"].as_u64(), row["outcome"].as_str()) else { continue };
        if row["stage"].as_str() != Some(stage)
            || !matches!(outcome, "ok" | "failed" | "refused" | "timeout" | "stopped" | "superseded" | "limit") {
            continue;
        }
        item.observed_at = Some(item.observed_at.unwrap_or(0).max(at));
        lines.push(format!("{stage} {outcome} elapsed_ms={ms} at_ms={at}"));
    }
    if lines.is_empty() {
        return Item { input_bytes: item.input_bytes, ..missing(Status::Absent) };
    }
    item.coverage = Coverage::Current;
    item.summary = "Latest RichPlace tool durations including validation and cleanup.".into();
    finish(item, &lines.join("\n"), ctx, false)
}

fn suite_memory_health(scope: &Scope, ctx: &Context) -> Item {
    let state_root = scope.data_root().join("engine-state");
    memory_health_item(richos_core::suite_memory::health(&state_root), ctx)
}

fn memory_health_item(health: richos_core::suite_memory::Health, ctx: &Context) -> Item {
    let source = "Suite memory sampler";
    let category = Category::Configuration;
    let Some(sampled_at_ms) = health.sampled_at_ms.and_then(|at| u64::try_from(at).ok()) else {
        return unread(category, source, if health.status == "unreadable" { Status::Unreadable } else { Status::Absent });
    };
    let mut item = Item::new(category, source).expect("random source");
    item.observed_at = Some(sampled_at_ms);
    item.coverage = Coverage::Current;
    item.summary = format!("Most recent suite memory capture: {}.", health.status);
    let text = format!(
        "{}
same_user_processes={} matched_processes={} unreadable_processes={} capture_us={}",
        item.summary, health.same_user_processes, health.matched_processes,
        health.unreadable_processes, health.capture_us
    );
    finish(item, &text, ctx, false)
}

// Read a single bounded, private file. A meeting directory also contains
// invitations and host credentials, none of which are diagnostic sources.
fn richmeet_health(scope: &Scope, ctx: &Context, budget: &mut u64) -> Item {
    let source = "RichMeet host history";
    let category = Category::RichMeet;
    let missing = |status| unread(category, source, status);
    if !scope.diagnostics {
        return missing(Status::Denied);
    }
    let root = scope.data_root();
    let file = root.join("engine-state/richmeet/health.json");
    let path = match contained(&root, &file, &scope.home) {
        Ok(path) if path.ends_with("engine-state/richmeet/health.json") => path,
        Ok(_) => return missing(Status::Unsupported),
        Err(status) => return missing(status),
    };
    let limit = (*budget).min(16 * 1024);
    if limit == 0 {
        return missing(Status::Truncated);
    }
    let read = match crate::util::bounded_head(&path, limit, SOURCE_READ_BOUND) {
        Ok(read) => read,
        Err(e) => return missing(Status::from_io(&e)),
    };
    let bytes = read.bytes.len() as u64;
    *budget -= bytes;
    let failed = |status| Item { input_bytes: bytes, ..missing(status) };
    if read.truncated {
        return failed(Status::Truncated);
    }
    let Ok(rows) = serde_json::from_slice::<Vec<serde_json::Value>>(&read.bytes) else {
        return failed(Status::Unreadable);
    };
    let now = crate::util::now_millis();
    let mut invalid = false;
    let mut lines = Vec::new();
    // Report::fit keeps the tail of a shortened excerpt. Keep the most
    // recent action last, even if the report needs to shrink.
    for row in &rows[rows.len().saturating_sub(64)..] {
        let Some((at, line)) = richmeet_action(row, now) else {
            invalid = true;
            continue;
        };
        if at <= now && now - at <= 7 * 86_400_000 && scope.window.contains(at) {
            lines.push(line);
        }
    }
    if lines.is_empty() {
        if invalid { return failed(Status::Unreadable); }
        let mut item = failed(Status::Absent);
        item.note = "No RichMeet host actions were recorded in this time window.".into();
        item.summary = item.note.clone();
        return item;
    }
    let mut item = Item::new(category, source).expect("random source");
    item.input_bytes = bytes;
    item.coverage = Coverage::InWindow;
    item.label = source.into();
    item.summary = format!("RichMeet host actions in the incident window ({}) with outcomes and durations.", lines.len());
    if invalid { item.note = "Some RichMeet records could not be read.".into(); }
    finish(item, &lines.join("\n"), ctx, rows.len() > 64)
}

// A fixed vocabulary on both sides of the file boundary. Never use a
// value from a malformed row in the evidence, even as an error message.
fn richmeet_action(row: &serde_json::Value, now: u64) -> Option<(u64, String)> {
    let fields = row.as_array()?;
    let at = row[0].as_u64()?;
    let action = row[1].as_str()?;
    let stage = row[2].as_str()?;
    let outcome = row[3].as_str()?;
    let ms = row[4].as_u64()?;
    let operation = |s: &str| matches!(s, "prepare" | "publish" | "open" | "list" | "activity" | "move" | "change" | "cancel" | "update");
    if !operation(action) || !(operation(stage) || matches!(stage, "details" | "claim" | "create" | "upload" | "ticket" | "calendar" | "candidates" | "review"))
        || !matches!(outcome, "ok" | "error" | "refused") || ms > 86_400_000 {
        return None;
    }
    let detail = match fields.len() {
        5 => String::new(),
        6 => match fields[5].as_str()? {
            code @ ("rate_limit" | "in_progress" | "service" | "request" | "permission" | "timeout" | "network"
                | "keychain" | "keychain_timeout" | "invalid_reply")
                if outcome != "ok" => format!(" ({})", code.replace('_', " ")),
            _ => return None,
        },
        _ => return None,
    };
    let hours = now.saturating_sub(at) / 3_600_000;
    Some((at, format!("Age {hours} h  {action} / {stage}  {outcome}{detail}  {ms} ms")))
}

fn codex_channel_health(scope: &Scope, ctx: &Context, budget: &mut u64) -> Item {
    let source = "Codex connection watcher";
    let category = Category::Configuration;
    let root = scope.data_root();
    let path = root.join("engine-state/codex-watch/health.json");
    let read = match read_source(&root, &path, scope, budget, false) {
        Ok(read) => read,
        Err(status) => return unread(category, source, status),
    };
    let Some((at, waiting, held)) = codex_channel_health_fields(&read.text) else {
        return unread(category, source, Status::Unreadable);
    };
    let mut item = Item::new(category, source).expect("random source");
    item.input_bytes = read.bytes;
    item.observed_at = Some(at);
    item.coverage = Coverage::Current;
    item.label = source.into();
    item.summary = format!("The last recorded scan deferred automatic routing: {waiting}. Held sources: {held}.");
    let mut text = item.summary.clone();
    if let Some(repair) = codex_ownership_health_line(&read.text) {
        text.push('\n');
        text.push_str(&repair);
    }
    if let Some(handover) = codex_handover_health_line(&read.text) {
        text.push('\n');
        text.push_str(&handover);
    }
    if let Some(dispatch) = codex_dispatch_health_line(&read.text) {
        text.push('\n');
        text.push_str(&dispatch);
    }
    finish(item, &text, ctx, read.truncated)
}

fn codex_ownership_health_line(text: &str) -> Option<String> {
    let record: serde_json::Value = serde_json::from_str(text).ok()?;
    let repair = record.get("ownership_repair")?;
    let at = repair["at_ms"].as_u64()?;
    let outcome = match repair["outcome"].as_str()? {
        outcome @ ("moved" | "held") => outcome,
        _ => return None,
    };
    Some(format!("Legacy Codex company repair: {outcome} (at {at} ms)."))
}

fn codex_handover_health_line(text: &str) -> Option<String> {
    let record: serde_json::Value = serde_json::from_str(text).ok()?;
    let handover = record.get("terminal_handover")?;
    let at = handover["at_ms"].as_u64()?;
    let outcome = match handover["outcome"].as_str()? {
        "transferred" => "transferred",
        "already_owned" => "already owned",
        "refused" => "refused",
        _ => return None,
    };
    Some(format!("Last Codex handover to the terminal: {outcome} (at {at} ms)."))
}

fn codex_dispatch_health_line(text: &str) -> Option<String> {
    let record: serde_json::Value = serde_json::from_str(text).ok()?;
    let dispatch = record.get("dispatch")?;
    let at = dispatch["at_ms"].as_u64()?;
    let elapsed = dispatch["elapsed_ms"].as_u64()?;
    let preflight = dispatch["preflight_ms"].as_u64().map_or("unavailable".into(), |n| format!("{n} ms"));
    let reading = match dispatch["reading"].as_str()? {
        state @ ("available" | "unavailable") => state,
        _ => return None,
    };
    fn outcome(value: &serde_json::Value) -> &str {
        match value.as_str() {
            Some(state @ ("none" | "unavailable" | "unconfirmed" | "reset" | "alreadyRedeemed"
                | "nothingToReset" | "noCredit" | "previousAttempt" | "otherProvider"
                | "accountUnavailable" | "accountChanged" | "resetInProgress")) => state,
            _ => "unavailable",
        }
    }
    let reset = outcome(&dispatch["reset"]);
    let in_flight = match dispatch["in_flight_source"].as_str() {
        Some(source @ ("event" | "poll")) => {
            format!(" In-flight reset {} ({source}).", outcome(&dispatch["in_flight_reset"]))
        }
        _ => String::new(),
    };
    let retry = outcome(&dispatch["retry_reset"]);
    let exit = dispatch["exit_code"].as_i64()?;
    let at_limit = dispatch["quota_failed"].as_bool()?;
    Some(format!("Last Codex dispatch at {at} (Unix ms). Preflight {preflight}. Elapsed {elapsed} ms. Usage reading {reading}. Reset {reset}.{in_flight} Retry reset {retry}. Quota failure {at_limit}. Exit {exit}."))
}

fn codex_channel_health_fields(text: &str) -> Option<(u64, bool, u64)> {
    let record: serde_json::Value = serde_json::from_str(text).ok()?;
    Some((record["at_ms"].as_u64()?, record["waiting"].as_bool()?, record["held"].as_u64()?))
}

pub const SEARCH_TIMING_LOG: &str = "richfinder-timing.jsonl";

/// Read only the fixed timing fields. Unknown text in the file is discarded.
pub fn search_timing_lines(text: &str) -> Vec<(u64, String)> {
    text.lines().filter_map(|line| {
        let record = serde_json::from_str::<serde_json::Value>(line).ok()?;
        let at = record["at_ms"].as_u64()?;
        let operation = record["operation"].as_u64()?;
        let mode = record["mode"].as_str()?;
        let total = record["total_ms"].as_f64()?;
        let build: String = record["build"].as_str()?.chars()
            .filter(|c| c.is_ascii_hexdigit() || matches!(c, '-' | '.' | '+')).take(64).collect();
        if mode == "palette_size" {
            let outcome = record["outcome"].as_str()?;
            if !matches!(outcome, "saved" | "save_failed" | "restored" | "limited") { return None; }
            let width = record["width_px"].as_u64()?;
            let height = record["height_px"].as_u64()?;
            return Some((at, format!("{} build={build} resize={operation} outcome={outcome} size={width}x{height}px elapsed={total:.1}ms", crate::util::utc_stamp(at))));
        }
        if !matches!(mode, "meaning" | "words" | "words_fallback" | "superseded" | "unavailable") { return None; }
        let stages = record["stages"].as_array()?.iter().take(24).filter_map(|stage| {
            let name = stage[0].as_str()?;
            let ms = stage[1].as_f64()?;
            matches!(name, "lock" | "lexical" | "embedding" | "nearest" | "nearest_resident_vectors" | "passage_selection" | "reranker" | "total" | "conversations" | "company_memory" | "memory_projection" | "revision_promoted" | "revision_no_match")
                .then(|| format!("{name}={ms:.1}ms"))
        }).collect::<Vec<_>>().join(" ");
        Some((at, format!("{} build={build} query={operation} mode={mode} response={total:.1}ms {stages}", crate::util::utc_stamp(at))))
    }).collect()
}

fn richfinder_timing(scope: &Scope, ctx: &Context, budget: &mut u64) -> Item {
    let root = scope.data_root();
    let source = "RichFinder timing log";
    let category = Category::RichFinder;
    let reads: Vec<_> = [format!("{SEARCH_TIMING_LOG}.1"), SEARCH_TIMING_LOG.to_string()]
        .iter().map(|name| read_source(&root, &root.join(name), scope, budget, true)).collect();
    if reads.iter().all(Result::is_err) {
        return unread(category, source, reads.into_iter().filter_map(Result::err).find(|s| *s != Status::Absent).unwrap_or(Status::Absent));
    }
    let reads: Vec<_> = reads.into_iter().filter_map(Result::ok).collect();
    let lines: Vec<_> = reads.iter().flat_map(|read| search_timing_lines(&read.text)).collect();
    let (picked, coverage) = pick(&lines, |row| Some(row.0), &scope.window, 10);
    let selected: Vec<_> = picked.into_iter().rev().take(50).rev().collect();
    let mut item = Item::new(category, source).expect("random source");
    item.input_bytes = reads.iter().map(|read| read.bytes).sum();
    item.coverage = coverage;
    item.observed_at = selected.last().map(|row| row.0);
    item.label = "the RichFinder timing log".into();
    item.summary = format!("{} RichFinder timing record(s).", selected.len());
    let text = selected.into_iter().map(|row| row.1).collect::<Vec<_>>().join("\n");
    finish(item, &text, ctx, reads.iter().any(|read| read.truncated))
}

enum CompanionTiming { Files, Gestures, Desktop }

fn companion_timing(scope: &Scope, ctx: &Context, budget: &mut u64, lane: CompanionTiming) -> Item {
    let category = Category::Configuration;
    let (source, filename) = match lane {
        CompanionTiming::Files => ("RichFiles timing log", "richfiles-timing.jsonl"),
        CompanionTiming::Gestures => ("RichFiles Window Gestures log", "richfiles-window-gestures.jsonl"),
        CompanionTiming::Desktop => ("RichDesktop timing log", "richdesktop-timing.jsonl"),
    };
    let root = scope.logs_root();
    let read = match read_source(&root, &root.join(filename), scope, budget, true) {
        Ok(read) => read,
        Err(status) => return unread(category, source, status),
    };
    let lines: Vec<_> = read.text.lines().filter_map(|line| {
        let record: serde_json::Value = serde_json::from_str(line).ok()?;
        let at = record["atMS"].as_u64()?;
        let id = record["id"].as_str()?;
        let build = record["build"].as_str()?;
        let operation = record["operation"].as_str()?;
        let outcome = record["outcome"].as_str()?;
        let duration = record["workerMS"].as_u64()?;
        let total = record["total"].as_u64()?;
        let confirmed = record["confirmed"].as_u64()?;
        let known_operation = match lane {
            CompanionTiming::Gestures => matches!(operation, "windowGestureAvailability" | "windowGestureMaximize" | "windowGestureRestore"
                | "windowGestureDockMinimize" | "windowGestureDockRestore" | "desktopDeleteShortcut" | "desktopFolderOpen"
                | "windowGestureTile" | "windowGestureTileRestore" | "windowSwitcherList" | "windowSwitcherActivate"),
            CompanionTiming::Desktop => matches!(operation, "canvasLink" | "windowImport" | "windowImportRetry" | "desktopPreview" | "sweepFeedback" | "sweepTransition" | "sweepFromParking" | "sweepPlacement" | "sweepReveal"
                | "desktopHandoff" | "wheelSettle" | "desktopReopen" | "desktopResizeSnap" | "updateRestart"
                | "dockInput" | "dockSource" | "dockApproach" | "dockPreview" | "dockRelease" | "dockPlacement" | "dockReturn"
                | "settingsRead" | "settingsWrite" | "settingsApply" | "menuReveal" | "commandReveal"),
            CompanionTiming::Files => matches!(operation, "listing" | "listingVisible" | "copy" | "move" | "replacementPreflight" | "replacementReview" | "recovery" | "gitHistory" | "gitComparison" | "railVideoFrame"
                | "suiteRestartRunning" | "richFilesSuiteRestart" | "richGlanceSuiteRestart" | "captureHelperSuiteRestart" | "gesturesSuiteRestart"
                | "windowPlacement" | "transferStall" | "transferSelection" | "cleanupScan" | "cleanupDuplicates" | "cleanupTrash" | "cleanupDelete"
                | "openWithDiscovery" | "toolbarTooltip" | "selectionMarquee"
                | "glanceDisplay" | "glanceDecode" | "glanceFolder" | "glancePreview" | "glanceDefaults" | "glanceMetadata" | "glanceViewerEdit"
                | "glanceCaptureFrame" | "glanceWindowComposite" | "glanceCaptureOutput" | "glanceCaptureSession" | "glanceScrollCapture" | "glanceCompare" | "glanceOCR" | "glanceSearch" | "glancePin" | "glanceRedactedCopy" | "glanceShare"
                | "glanceAnnotationDefaults"
                | "glanceCaptureHelperStart" | "glanceCaptureHelperLogin" | "glanceCaptureHelperMenu" | "glanceCaptureShortcutLaunch" | "glanceCaptureMenuLaunch"),
        };
        if id.len() != 36 || !id.bytes().all(|b| b.is_ascii_hexdigit() || b == b'-')
            || build.len() > 40 || !build.bytes().all(|b| b.is_ascii_alphanumeric() || b".-+".contains(&b))
            || !known_operation
            || !matches!(outcome, "complete" | "issues" | "canceled" | "unavailable" | "interrupted")
            || confirmed > total {
            return None;
        }
        let first_rows = record["firstRowsMS"].as_u64().filter(|ms| *ms <= duration)
            .map(|ms| format!(" first_rows={ms}ms")).unwrap_or_default();
        let compact_reason = record["compactReason"].as_str().filter(|reason| {
            matches!(lane, CompanionTiming::Desktop) && operation == "desktopReopen" && matches!(*reason,
                "exactRecord" | "missingRecord" | "changedRecord" | "runningWindow" | "liveTile" |
                "appReopened" | "unconfirmedFrame" | "waitingForSibling" | "noEligibleMatch" | "stateChanged" | "noCandidate")
        }).map(|reason| format!(" compact_reason={reason}")).unwrap_or_default();
        let scroll_failure = record["scrollCaptureFailure"].as_str().filter(|reason| {
            operation == "glanceScrollCapture" && outcome == "issues" && matches!(*reason,
                "conflictingPixels" | "lostOverlap" | "incompleteCoverage" | "noMotion" | "sourceChanged" |
                "streamInterrupted" | "noFrame" | "finalFrameUnavailable" | "sizeLimit" | "timeLimit" | "accessibility")
        }).map(|reason| format!(" scroll_failure={reason}")).unwrap_or_default();
        let process = if matches!(operation, "suiteRestartRunning" | "richFilesSuiteRestart" | "richGlanceSuiteRestart"
            | "captureHelperSuiteRestart" | "gesturesSuiteRestart")
        {
            let app = record["application"].as_str()?;
            let pid = u32::try_from(record["pid"].as_u64()?).ok()?;
            if pid == 0 || !matches!(app, "app.richos.richfiles" | "app.richos.richglance"
                | "app.richos.richglance.capture-helper" | "app.richos.richfiles.window-gestures") {
                return None;
            }
            format!(" application={app} pid={pid}")
        } else {
            String::new()
        };
        Some((at, format!("{} build={build} id={id} operation={operation} outcome={outcome} worker={duration}ms{first_rows} confirmed={confirmed}/{total}{scroll_failure}{process}{compact_reason}",
                          crate::util::utc_stamp(at))))
    }).collect();
    if lines.is_empty() {
        return unread(category, source, if read.text.is_empty() { Status::Absent } else { Status::Unreadable });
    }
    let (picked, coverage) = pick(&lines, |row| Some(row.0), &scope.window, 10);
    let selected: Vec<_> = picked.into_iter().rev().take(50).rev().collect();
    let mut item = Item::new(category, source).expect("random source");
    item.input_bytes = read.bytes;
    item.coverage = coverage;
    item.observed_at = selected.last().map(|row| row.0);
    let suite = if matches!(lane, CompanionTiming::Desktop) { "RichDesktop" } else { "RichFiles" };
    item.summary = format!("{} {suite} timing record(s).", selected.len());
    let text = selected.into_iter().map(|row| row.1).collect::<Vec<_>>().join("\n");
    finish(item, &text, ctx, read.truncated)
}

fn update_timing(scope: &Scope, ctx: &Context, budget: &mut u64) -> Item {
    let category = Category::Configuration;
    let source = "RichOS update timing log";
    let root = scope.data_root();
    let name = crate::update_timing::LOG;
    let mut reads = Vec::new();
    let mut missing = Status::Absent;
    for name in [format!("{name}.1"), name.to_string()] {
        match read_source(&root, &root.join(name), scope, budget, true) {
            Ok(read) => reads.push(read),
            Err(Status::Absent) => {}
            Err(status) => missing = status,
        }
    }
    if reads.is_empty() {
        return unread(category, source, missing);
    }
    let lines: Vec<_> = reads.iter().flat_map(|read| read.text.lines()).filter_map(|line| {
        let mut fields = line.split_whitespace();
        let at = crate::util::parse_utc_stamp(fields.next()?)?;
        if fields.next()? != "update" {
            return None;
        }
        let build = fields.next()?.strip_prefix("build=")?;
        let pid = fields.next()?.strip_prefix("pid=")?.parse::<u32>().ok()?;
        let attempt = fields.next()?.strip_prefix("attempt=")?.parse::<u64>().ok()?;
        let phase = fields.next()?.strip_prefix("phase=")?;
        let outcome = fields.next()?.strip_prefix("outcome=")?;
        let elapsed = fields.next()?.strip_prefix("elapsed_ms=")?.parse::<u64>().ok()?;
        let quit_part = phase == crate::update_timing::QUIT && crate::update_timing::QUIT_PARTS.contains(&outcome);
        if fields.next().is_some()
            || build.len() > 64 || !build.bytes().all(|b| b.is_ascii_alphanumeric() || b".-+".contains(&b))
            || !quit_part && (!matches!(phase, "settings_reveal" | "downloading" | "installing" | "ready" | "restarting" | "restart_notice" | "publication")
            || !matches!(outcome, "visible" | "clipped" | "downloading" | "installing" | "ready" | "restarting" | "idle" | "available"
                | "signature" | "offline" | "network" | "manifest" | "install" | "busy" | "configuration"
                | "other" | "failed" | "deferred" | "helper_failed" | "quit_requested" | "published" | "migrated" | "permission"))
        {
            return None;
        }
        Some((at, format!("{} build={build} pid={pid} attempt={attempt} phase={phase} outcome={outcome} elapsed_ms={elapsed}", crate::util::utc_stamp(at))))
    }).collect();
    if lines.is_empty() {
        let status = if reads.iter().all(|read| read.text.is_empty()) { Status::Absent } else { Status::Unreadable };
        return unread(category, source, status);
    }
    let (picked, coverage) = pick(&lines, |row| Some(row.0), &scope.window, 10);
    let selected: Vec<_> = picked.into_iter().rev().take(50).rev().collect();
    let mut item = Item::new(category, source).expect("random source");
    item.input_bytes = reads.iter().map(|read| read.bytes).sum();
    item.coverage = coverage;
    item.observed_at = selected.last().map(|row| row.0);
    item.summary = format!("{} RichOS update phase timing record(s).", selected.len());
    let text = selected.into_iter().map(|row| row.1).collect::<Vec<_>>().join("\n");
    finish(item, &text, ctx, missing != Status::Absent || reads.iter().any(|read| read.truncated))
}

// ---------------------------------------------------------------------------------------
// richscribe
// ---------------------------------------------------------------------------------------

fn richscribe(scope: &Scope, ctx: &Context, budget: &mut u64) -> Item {
    let root = scope.data_root();
    let source = "RichScribe log";
    let mut reads = Vec::new();
    let mut missing = Status::Absent;
    // Read the older file first; ordinary rotation is bounded to one backup.
    for name in ["dictation.log.1", "dictation.log"] {
        match read_source(&root, &root.join(name), scope, budget, true) {
            Ok(r) => reads.push(r),
            Err(Status::Absent) => {},
            Err(s) => missing = s,
        }
    }
    if reads.is_empty() { return unread(Category::Richscribe, source, missing); }
    let truncated = reads.iter().any(|r| r.truncated) || missing != Status::Absent;
    let bytes = reads.iter().map(|r| r.bytes).sum();
    let lines: Vec<(Option<u64>, String)> = reads.iter().flat_map(|r| r.text.lines())
        .filter(|l| !l.trim().is_empty())
        .map(|l| (l.split_whitespace().next().and_then(crate::util::parse_utc_stamp), l.chars().take(1024).collect())).collect();
    // Dictation timestamps have second precision. Include the containing
    // second when a more precise incident start falls within it.
    let window = Window { start: scope.window.start / 1000 * 1000, ..scope.window };
    let (picked, coverage) = pick(&lines, |x| x.0, &window, 20);
    let picked: Vec<(Option<u64>, String)> = picked.into_iter().rev().take(200).rev().collect();
    let mut item = Item::new(Category::Richscribe, source).expect("random source");
    item.input_bytes = bytes;
    item.coverage = coverage;
    item.observed_at = picked.iter().filter_map(|x| x.0).max();
    item.label = "the RichScribe log".into();
    if missing != Status::Absent { item.note = missing_note(missing, "Some RichScribe log files"); }
    item.summary = format!("{} RichScribe log line(s){}.", picked.len(), if coverage == Coverage::InWindow { " in the incident window" } else { ", the most recent" });
    let text: Vec<String> = picked.into_iter().map(|x| x.1).collect();
    finish(item, &text.join("\n"), ctx, truncated)
}

/// RichPass uses the existing Configuration category. No enrollment paths or HTML are read.
fn richpass(scope:&Scope,ctx:&Context,budget:&mut u64)->Item {
    let root=scope.data_root();let source="RichPass protection log";let mut reads=Vec::new();let mut missing=Status::Absent;
    for name in ["richpass.log.1","richpass.log"] {match read_source(&root,&root.join(name),scope,budget,true){Ok(r)=>reads.push(r),Err(Status::Absent)=>{},Err(s)=>missing=s}}
    if reads.is_empty(){return unread(Category::Configuration,source,missing);}
    let bytes=reads.iter().map(|r|r.bytes).sum();let truncated=reads.iter().any(|r|r.truncated)||missing!=Status::Absent;
    let lines:Vec<(Option<u64>,String)>=reads.iter().flat_map(|r|r.text.lines()).filter(|l|!l.trim().is_empty()).map(|l|(l.split_whitespace().next().and_then(crate::util::parse_utc_stamp),l.chars().take(512).collect())).collect();
    let (picked,coverage)=pick(&lines,|x|x.0,&scope.window,20);
    let text:Vec<_>=picked.into_iter().rev().take(200).rev().map(|x|x.1).collect();
    let mut item=Item::new(Category::Configuration,source).expect("random source");item.input_bytes=bytes;item.coverage=coverage;item.label="RichPass protection checks".into();item.summary=format!("{} checks; file contents and protected paths are excluded.",text.len());
    finish(item,&text.join("\n"),ctx,truncated)
}

// ---------------------------------------------------------------------------------------
// claude_availability
// ---------------------------------------------------------------------------------------

/// Claude Code's own version line, run with an environment built from nothing and bounded.
fn claude_version(bin: &Path) -> Option<String> {
    use std::io::Read as _;
    let mut command = std::process::Command::new(bin);
    command.arg("--version").env_clear().envs(crate::adapter::environment(|k| std::env::var(k).ok())).stdin(std::process::Stdio::null()).stdout(std::process::Stdio::piped()).stderr(std::process::Stdio::null());
    richos_core::owned_process::OwnedChild::configure(&mut command);
    let mut raw = command.spawn().ok()?;
    let mut out = raw.stdout.take()?;
    let mut child = richos_core::owned_process::OwnedChild::new(raw);
    let reader = std::thread::spawn(move || {
        let mut s = Vec::new();
        (&mut out).take(4096).read_to_end(&mut s).ok();
        s
    });
    let deadline = std::time::Instant::now() + std::time::Duration::from_secs(10);
    loop {
        match child.try_wait() {
            Ok(Some(_)) => break,
            Ok(None) if std::time::Instant::now() < deadline => std::thread::sleep(std::time::Duration::from_millis(20)),
            _ => {
                child.kill().ok();
                child.wait().ok();
                return None;
            }
        }
    }
    let s = String::from_utf8_lossy(&reader.join().ok()?).trim().to_string();
    (!s.is_empty()).then(|| s.chars().take(80).collect())
}

/// The default sign-in, as `claude auth status` answers it, in RichDoctor's words. Only a
/// confirmed negative is "signed out" (PRD §4).
pub fn sign_in_words(state: &richos_core::provider_auth::AuthState) -> &'static str {
    use richos_core::provider_auth::AuthState;
    match state {
        AuthState::Connected => "the default sign-in answered as signed in",
        AuthState::SignedOut => "the default sign-in answered as signed out",
        AuthState::Unavailable => "Claude Code could not be run",
        _ => "RichDoctor could not check the default sign-in",
    }
}

// Whitelist aggregate routing facts. Never forward the account list,
// credential references, provider text or any part of a Keychain entry.
fn claude_quota(scope: &Scope, ctx: &Context, budget: &mut u64) -> Item {
    let source = "Claude quota and API credits";
    let category = Category::ClaudeAvailability;
    let root = scope.data_root();
    let read = match read_source(&root, &root.join("engine-state/claude-quota.json"), scope, budget, false) {
        Ok(read) => read,
        Err(status) => return unread(category, source, status),
    };
    #[derive(serde::Deserialize)]
    struct Snapshot {
        #[serde(rename = "apiCredits")]
        credits: richos_core::quota::credits::Status,
        #[serde(rename = "fableSwitch")]
        fable: Option<richos_core::quota::fable::View>,
    }
    let Ok(snapshot) = serde_json::from_str::<Snapshot>(&read.text) else {
        return unread(category, source, if read.truncated {Status::Truncated} else {Status::Unsupported});
    };
    let mut item = Item::new(category,source).expect("random source");
    item.input_bytes = read.bytes;
    let status = snapshot.credits;
    let enabled = status.connections.values().filter(|c| c.enabled).count();
    let reasons: Vec<_> = status.connections.values().filter_map(|c| c.stopped).take(8).collect();
    let mut summary = format!("API credits enabled on {enabled} plans. Selected {}. Recorded stops {reasons:?}.",status.selected.is_some());
    if let Some(fable) = snapshot.fable {
        let active = fable.active.len();
        let setting = if fable.enabled { "on" } else { "off" };
        summary.push_str(&format!(" Automatic Fable fallback is {setting}. Active switches {active}."));
        if fable.changes.last().is_some_and(|change|
            change.reason == Some(richos_core::quota::fable::ChangeReason::FableRoomConfirmed)) {
            summary.push_str(" The latest switch ended when a reading showed Fable quota available.");
        }
    }
    item.summary = summary.clone();
    finish(item,&summary,ctx,read.truncated)
}

fn claude_availability(scope: &Scope) -> Item {
    let mut item = Item::new(Category::ClaudeAvailability, "Claude Code").expect("random source");
    item.coverage = Coverage::Current;
    item.label = "whether Claude Code is working".into();
    let Some(bin) = scope.claude_bin.as_ref().filter(|b| b.is_file()) else {
        item.status = Status::Collected;
        item.text = "Claude Code: not found in the places it is normally installed.".into();
        item.summary = item.text.clone();
        return item;
    };
    let version = claude_version(bin);
    // The CLI's DEFAULT configuration: `None` folder, and RichDoctor removed CLAUDE_CONFIG_DIR
    // from its own environment at startup, so status_in cannot inherit one.
    let auth = richos_core::provider_auth::status_in(bin, None);
    let lines = [format!("Claude Code: found, version {}", version.as_deref().unwrap_or("unknown")), format!("Sign-in: {}", sign_in_words(&auth.state))];
    item.summary = lines.join("; ");
    item.text = lines.join("\n");
    item.status = Status::Collected;
    item
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn richmeet_report_limits_the_window_and_never_copies_identifiers() {
        use crate::report::{Input, Provenance, Report};
        let h = home();
        let now = crate::util::now_millis();
        let scope = scope(&h.0, Window::unknown(now));
        let path = scope.data_root().join("engine-state/richmeet/health.json");
        let ctx = Context::default();
        let read = |window: Window| {
            collect(Category::RichMeet, &Scope { window, ..scope.clone() }, &ctx, 0)
                .into_iter().find(|i| i.source == "RichMeet host history").expect("RichMeet evidence")
        };
        assert_eq!(read(scope.window.clone()).note, "RichMeet host history was not on this Mac.");
        for code in ["keychain", "keychain_timeout", "invalid_reply"] {
            let row = serde_json::json!([now,"list","list","error",47,code]);
            assert!(richmeet_action(&row, now).unwrap().1.contains(&code.replace('_', " ")));
        }
        assert_eq!(Category::parse("richmeet"), Some(Category::RichMeet));
        assert!(crate::report::without_ai_categories(true).contains(&Category::RichMeet));
        assert!(!crate::report::without_ai_categories(false).contains(&Category::RichMeet));
        assert_eq!(read(scope.window.clone()).status, Status::Absent);
        let secrets = ["https://meet.richos.ceo/dana/qwrtp-123456", "qwrtp", "123456", "room-687",
            "Deal review", "Dana Lake", "dana@example.invalid", "192.0.2.147", "Boardroom", "Studio microphone"];
        let mut rows = vec![serde_json::json!([now, "publish", "create", "refused", 27, "rate_limit"]),
            serde_json::json!([now, "update", "calendar", "refused", 18]),
            serde_json::json!([now-2*86_400_000, "move", "move", "ok", 58]),
            serde_json::json!([now-8*86_400_000, "cancel", "cancel", "ok", 961]),
            serde_json::json!([now+60_000, "list", "list", "ok", 100]),
            serde_json::json!([now, "list", "list", "error", -5])];
        for field in secrets {
            for index in 1..6 {
                let mut row = rows[0].clone();
                row[index] = serde_json::json!(field);
                rows.push(row);
            }
        }
        rows.push(serde_json::json!([now,"list","list","error",42,"network","private extra field"]));
        rows.push(serde_json::json!(["private timestamp","list","list","ok",42]));
        write(&path, &serde_json::to_string(&rows).unwrap());
        let denied = Scope { diagnostics: false, ..scope.clone() };
        assert_eq!(collect(Category::RichMeet, &denied, &ctx, 0)[0].status, Status::Denied);
        assert_eq!(collect(Category::RichMeet, &scope, &ctx, REPORT_INPUT_CAP - 10)[0].input_bytes, 10);
        let item = read(scope.window.clone());
        assert_eq!(item.status, Status::Collected);
        assert_eq!(item.coverage, Coverage::InWindow);
        assert!(item.text.contains("rate limit") && item.text.contains("27 ms"));
        assert!(!item.text.contains("move") && !item.text.contains("cancel") && !item.text.contains("list"));
        assert!(item.text.contains("update / calendar  refused  18 ms"));
        assert_eq!(item.text.lines().count(), 2);
        let evidence = [item];
        let report = Report::build(&Input {
            report_id: "diagnostic-check", description: "RichMeet", answers: &[], when: "Today",
            evidence: &evidence, drafted: None, provenance: Provenance::WithoutAi, screenshots: &[],
            relay: "", ctx: &ctx,
        });
        let (title, body) = report.render();
        assert_eq!(report.exact(), format!("{title}\n\n{body}"));
        assert!(body.contains("rate limit"));
        for value in secrets { assert!(!report.exact().contains(value)); }
        assert!(!body.contains(&now.to_string()));
        assert!(read(Window::around(now-2*86_400_000)).text.contains("58 ms"));
        assert!(!read(Window::around(now-8*86_400_000)).status.has_text());
        let mut many = vec![serde_json::json!([now,"publish","create","ok",9876])];
        many.extend(vec![serde_json::json!([now,"list","list","ok",8]); 63]);
        many.push(serde_json::json!([now,"publish","claim","refused",21,"rate_limit"]));
        write(&path, &serde_json::to_string(&many).unwrap());
        let truncated = read(scope.window.clone());
        assert_eq!(truncated.status, Status::Truncated);
        assert_eq!(truncated.text.lines().count(), 64);
        assert!(!truncated.text.contains("9876"));
        assert!(truncated.text.lines().last().unwrap().contains("rate limit"));
        let short = Report::build(&Input {
            report_id: "large", description: &"x".repeat(58_000), answers: &[], when: "Today",
            evidence: &[truncated], drafted: None, provenance: Provenance::WithoutAi,
            screenshots: &[], relay: "", ctx: &ctx,
        }).exact();
        assert!(short.contains("rate limit"));
        write(&path, &"x".repeat(16385));
        let large = read(scope.window.clone());
        assert_eq!(large.status, Status::Truncated);
        assert!(large.input_bytes <= 16384 && large.text.is_empty());
        write(&path, "private broken json");
        assert_eq!(read(scope.window.clone()).status, Status::Unreadable);
        std::fs::remove_file(&path).unwrap();
        std::os::unix::fs::symlink("other", &path).unwrap();
        write(&path.with_file_name("other"), &serde_json::to_string(&rows).unwrap());
        assert!(read(scope.window.clone()).text.is_empty());
    }

    #[test]
    fn api_credits_health_excludes_private_fields() {
        let h = home();
        let scope = scope(&h.0, Window::around(T));
        let read = |used| collect(Category::ClaudeAvailability,&scope,&Context::default(),used).pop().unwrap();
        assert_eq!(read(0).status,Status::Absent);
        let root=scope.data_root();
        std::fs::create_dir_all(&root).unwrap();
        std::fs::write(root.join("claude-api-credits.json"),r#"{"1":{"enabled":true,"route":"api-private","stopped":"invalidKey"}}"#).unwrap();
        let service=richos_core::quota::Service::open(&root).unwrap();
        assert_eq!(service.view().api_credits.connections.len(),1);
        let item=read(0);
        assert!(item.text.contains("InvalidKey") && !item.text.contains("private"));
        assert_eq!(read(REPORT_INPUT_CAP).status,Status::Truncated);
    }

    #[test]
    fn fable_recovery_reports_only_aggregate_switch_state() {
        let h = home();
        let scope = scope(&h.0, Window::around(T));
        let now = crate::util::now_millis();
        let service = richos_core::quota::Service::open(&scope.data_root()).unwrap();
        let sample = |used, at| {
            let window = |id: &str, used_percent| richos_core::quota::Window {
                id: id.into(), label: "private label".into(), used_percent,
                resets_at: Some(now + 600_000), duration_ms: 604_800_000,
            };
            service.before_turn("1", Some((vec![window("seven_day", 40.), window("model:Fable", used)], at)));
            service.mark_fable_conversation("private thread");
            let item = collect(Category::ClaudeAvailability, &scope, &Context::default(), 0).pop().unwrap();
            assert_eq!(item.status, Status::Collected);
            assert!(!item.text.contains("private") && !item.summary.contains("private"));
            item.text
        };
        assert!(sample(100., now - 60_000).contains("Active switches 1."));
        assert!(sample(0., now).contains("Active switches 0. The latest switch ended when a reading showed Fable quota available."));
    }

    #[test]
    fn place_health_collects_only_known_operation_fields() {
        let h = home();
        let scope = scope(&h.0, Window::around(T));
        let root = scope.data_root().join("engine-state");
        write(&root.join("place-draw.json"), r#"{"stage":"draw","at_ms":1792658590000,"elapsed_ms":48,"outcome":"ok","brief":"secret"}"#);
        write(&root.join("place-image.json"), r#"{"stage":"image","at_ms":1792658590000,"elapsed_ms":230,"outcome":"limit","prompt":"secret"}"#);
        write(&root.join("place-begin.json"), r#"{"stage":"begin","at_ms":1,"elapsed_ms":3,"outcome":"ok"}"#);
        let item = collect(Category::Configuration, &scope, &Context::default(), 0)
            .into_iter().find(|item| item.source == "RichPlace operations").unwrap();
        assert_eq!(item.status, Status::Collected);
        assert!(item.text.contains("draw ok elapsed_ms=48"));
        assert!(item.text.contains("image limit elapsed_ms=230"));
        assert!(!item.text.contains("secret"));
        assert!(!item.text.contains("begin"));
        assert!(item.input_bytes <= 1536);
    }

    #[test]
    fn suite_memory_support_collects_capture_health() {
        let h = home();
        let scope = scope(&h.0, Window::around(T));
        let empty = collect(Category::Configuration, &scope, &Context::default(), 0)
            .into_iter().find(|item| item.source == "Suite memory sampler").unwrap();
        assert_eq!(empty.status, Status::Absent);
        let health = richos_core::suite_memory::Health {
            status: "partial",
            sampled_at_ms: Some(T as i64),
            same_user_processes: 15,
            matched_processes: 6,
            unreadable_processes: 1,
            capture_us: 1440,
        };
        let item = memory_health_item(health, &Context::default());
        assert_eq!(item.status, Status::Collected);
        assert_eq!(item.observed_at, Some(T));
        assert!(item.text.contains("capture: partial"));
        assert!(item.text.contains("matched_processes=6 unreadable_processes=1 capture_us=1440"));
    }

    #[test]
    fn codex_health_uses_only_the_watcher_fields() {
        let h = home();
        let scope = scope(&h.0, Window::around(T));
        let path = scope.data_root().join("engine-state/codex-watch/health.json");
        let collect_health = || collect(Category::Configuration, &scope, &Context::default(), 0)
            .pop().unwrap();
        assert_eq!(collect_health().status, Status::Absent);
        write(&path, r#"{"at_ms":15,"waiting":true,"held":2,"text":"private task","dispatch":{
            "at_ms":14,"elapsed_ms":100,"preflight_ms":12,"reading":"available","reset":"none",
            "in_flight_source":"poll","in_flight_reset":"reset",
            "retry_reset":"private retry","quota_failed":true,"exit_code":1,"balance":"private balance"
        },"ownership_repair":{"at_ms":13,"outcome":"moved","thread_id":"private thread"},
        "terminal_handover":{"at_ms":12,"outcome":"transferred","locator":"private pair"}}"#);
        let result = collect_health();
        assert_eq!(result.status, Status::Collected);
        assert_eq!(result.observed_at, Some(15));
        assert!(result.text.contains("deferred automatic routing: true"));
        assert!(result.text.contains("Held sources: 2"));
        assert!(result.text.contains("Legacy Codex company repair: moved (at 13 ms)."));
        assert!(result.text.contains("Last Codex handover to the terminal: transferred (at 12 ms)."));
        assert!(result.text.contains("Preflight 12 ms. Elapsed 100 ms."));
        assert!(result.text.contains("Reset none. In-flight reset reset (poll). Retry reset unavailable. Quota failure true. Exit 1."));
        assert!(!result.text.contains("private"));
        write(&path, r#"{"at_ms":15,"waiting":"unknown","held":2}"#);
        assert_eq!(collect_health().status, Status::Unreadable);
    }

    struct Home(PathBuf);
    impl Drop for Home {
        fn drop(&mut self) {
            std::fs::remove_dir_all(&self.0).ok();
        }
    }
    fn home() -> Home {
        let h = std::env::temp_dir().join(format!("rd-collect-{}", crate::util::hex(&crate::util::random_bytes(4).unwrap())));
        std::fs::create_dir_all(&h).unwrap();
        Home(std::fs::canonicalize(&h).unwrap())
    }
    fn scope(home: &Path, window: Window) -> Scope {
        Scope { home: home.to_path_buf(), window, claude_bin: None, diagnostics: true }
    }
    const T: u64 = 1_792_658_590_000; // 2026-10-22T08:43:10Z

    fn write(path: &Path, text: &str) {
        std::fs::create_dir_all(path.parent().unwrap()).unwrap();
        std::fs::write(path, text).unwrap();
    }

    #[test]
    fn startup_log_entries_in_the_window_are_collected_and_scrubbed() {
        let h = home();
        let log = format!(
            "==== {} RichOS 1.2.0 pid 10 ====\nexecutable: /Applications/RichOS.app/Contents/MacOS/richos-tauri\nfailure: old\n\n==== {} RichOS 1.2.1 pid 11 ====\nexecutable: {}/Applications/RichOS.app/Contents/MacOS/richos-tauri\nfailure: the engine did not start\n\n",
            crate::util::utc_stamp(T - 86_400_000),
            crate::util::utc_stamp(T),
            h.0.display()
        );
        write(&h.0.join("Library/Logs/RichOS/startup.log"), &log);
        let mut ctx = Context::with(h.0.file_name().unwrap().to_string_lossy().into(), vec![]);
        ctx.home = h.0.display().to_string();
        let items = collect(Category::StartupCrash, &scope(&h.0, Window::around(T)), &ctx, 0);
        let log = &items[0];
        assert_eq!(log.status, Status::Collected);
        assert_eq!(log.coverage, Coverage::InWindow);
        assert!(log.text.contains("failure: the engine did not start") && !log.text.contains("failure: old"), "{}", log.text);
        assert!(!log.text.contains(&h.0.display().to_string()) && log.text.contains("[path removed]"), "{}", log.text);
        assert_eq!(log.removed.paths, 1);
        // No launch record and no crash report: explicit omissions, never "no errors".
        assert_eq!(items[1].status, Status::Absent);
        assert_eq!(items[2].status, Status::Absent);
        assert!(items[2].note.contains("No crash record"));
    }

    #[test]
    fn richbrief_prompt_collection_retains_only_decision_fields() {
        let h = home();
        let root = h.0.join("Library/Logs/RichOS");
        let old = crate::util::utc_stamp(T - 86_400_000);
        let when = crate::util::utc_stamp(T);
        write(&root.join("launch.log.1"), &format!(
            "{old} RichOS 1.3.13 pid 11 [richos] RichBrief prompt: {{\"outcome\":\"shown\",\"reason\":\"calendar_due\",\"app\":\"Old app\",\"pid\":12}}\n"
        ));
        write(&root.join("launch.log"), &format!(
            "{when} RichOS 1.3.13 pid 11 [richos] RichBrief prompt: {{\"outcome\":\"skipped\",\"reason\":\"screen_recording\",\"app\":\"Screen Recording\",\"pid\":45,\"title\":\"Private title\"}}\n\
             {when} RichOS 1.3.16 pid 11 [richos] RichBrief Apple guests: partial\n\
             {when} RichOS 1.3.16 pid 11 [richos] RichBrief Apple guests: private@example.test\n\
             {when} RichOS 1.3.16 pid 11 [richos] RichBrief calendar setup: {{\"google\":true,\"googleTesting\":true,\"microsoft\":true,\"secret\":\"Not for logs\"}}\n\
             {when} RichOS 1.3.16 pid 11 [richos] RichBrief calendar: {{\"stage\":\"checking\",\"change\":true,\"attempt\":6,\"elapsedMs\":987,\"account\":\"Not for logs\"}}\n\
             {when} RichOS 1.3.13 pid 11 [richos] RichBrief prompt: {{\"outcome\":\"shown\",\"reason\":\"app_input_with_playback\",\"app\":\"Zoom\",\"pid\":63}}\n"
        ));
        let items = collect(Category::Configuration, &scope(&h.0, Window::around(T)), &Context::default(), 0);
        let prompts = items.iter().find(|item| item.source == "RichBrief prompt decisions").expect("prompt evidence");
        assert_eq!(prompts.coverage, Coverage::InWindow);
        assert!(prompts.text.contains("screen_recording") && prompts.text.contains("\"pid\":45"));
        assert!(prompts.text.contains("\"elapsedMs\":987") && !prompts.text.contains("Not for logs"));
        assert!(prompts.text.contains("Calendar setup: Google=true testing=true Outlook=true"));
        assert!(prompts.text.contains("Apple guests: partial") && !prompts.text.contains("private@example.test"));
        assert!(prompts.text.contains("Zoom") && prompts.text.contains("app_input_with_playback"));
        assert!(!prompts.text.contains("Old app") && !prompts.text.contains("Private title"));
    }

    #[test]
    fn richbrief_long_session_keeps_only_the_preceding_setup_as_context() {
        let h = home();
        let root = h.0.join("Library/Logs/RichOS");
        let setup = |at, google| format!(
            "{} RichOS 1.3.16 pid 4 [richos] RichBrief calendar setup: {{\"google\":{google},\"googleTesting\":{google},\"microsoft\":true,\"extra\":\"hidden\"}}\n",
            crate::util::utc_stamp(at));
        let before = T - 86_400_000;
        write(&root.join("launch.log.1"), &(setup(before - 1000, true) + &setup(before, false)));
        write(&root.join("launch.log"), &format!(
            "{} RichOS 1.3.16 pid 4 [richos] RichBrief calendar: {{\"stage\":\"unavailable\",\"change\":false,\"attempt\":1,\"elapsedMs\":0}}\n{}",
            crate::util::utc_stamp(T), setup(T + 86_400_000, true)));
        let items = collect(Category::Configuration, &scope(&h.0, Window::around(T)), &Context::default(), 0);
        let item = items.iter().find(|item| item.source == "RichBrief prompt decisions").unwrap();
        assert_eq!(item.coverage, Coverage::InWindow);
        assert_eq!(item.observed_at, Some(T));
        assert!(item.text.contains("Before window:") && item.text.contains("Google=false testing=false Outlook=true"));
        assert!(item.text.contains("unavailable") && !item.text.contains("hidden") && !item.text.contains("Google=true"));
    }

    #[test]
    fn launch_timing_collects_splash_and_setup_tour_outcomes() {
        let h = home();
        let root = h.0.join("Library/Logs/RichOS");
        let old = crate::util::utc_stamp(T - 86_400_000);
        let when = crate::util::utc_stamp(T);
        write(&root.join("launch.log.1"), &format!(
            "{old} RichOS 1.2.0 pid 10 [richos] native splash: old outcome\n"
        ));
        write(&root.join("launch.log"), &format!(
            "{when} RichOS 1.2.1 pid 11 [richos] launch timing: splash started playing 350 ms\n\
             {when} RichOS 1.2.1 pid 11 [richos] native splash: audio output ready at 551 ms after process start\n\
             {when} RichOS 1.2.1 pid 11 [richos] native splash: audio cue scheduling refused at 552 ms after process start\n\
             {when} RichOS 1.2.1 pid 11 [richos] native splash: renderer missed the authored endpoint, falling back at 2999 ms of playback at 3349 ms after process start\n\
             {when} RichOS 1.2.1 pid 11 [richos] launch engine check completed: full, once for this runtime (6535 files read), 1090 ms\n\
             {when} RichOS 1.2.1 pid 11 [richos] native splash: renderer counted 300 frames, 45 dropped, 0 corrupted at 5320 ms after process start\n\
             {when} RichOS 1.2.1 pid 11 [richos] setup tour: Complete, pointer shown at 805 ms, 9 visits, reduced motion false, ended at 18975 ms after sheet opened\n\
             {when} RichOS 1.2.1 pid 11 [richos] unrelated detail\n"
        ));
        let items = collect(Category::StartupCrash, &scope(&h.0, Window::around(T)), &Context::default(), 0);
        let timing = items.iter().find(|item| item.source == "Launch timing").expect("launch evidence");
        assert_eq!(timing.status, Status::Collected);
        assert_eq!(timing.coverage, Coverage::InWindow);
        assert!(timing.text.contains("1.2.1 pid 11") && timing.text.contains("350 ms"));
        assert!(timing.text.contains("audio output ready at 551 ms after process start"));
        assert!(timing.text.contains("audio cue scheduling refused at 552 ms after process start"));
        assert!(timing.text.contains("2999 ms of playback at 3349 ms after process start"));
        assert!(timing.text.contains("renderer counted 300 frames, 45 dropped, 0 corrupted"));
        assert!(timing.text.contains("launch engine check completed: full, once for this runtime (6535 files read), 1090 ms"));
        assert!(timing.text.contains("setup tour: Complete, pointer shown at 805 ms, 9 visits"));
        assert!(!timing.text.contains("old outcome") && !timing.text.contains("unrelated detail"));
    }

    #[test]
    fn richfinder_diagnostics_collect_only_known_timing_fields() {
        let h = home();
        let scope = scope(&h.0, Window::around(T));
        let record = serde_json::json!({
            "at_ms": T,
            "operation": 3,
            "build": "a123",
            "mode": "meaning",
            "total_ms": 152.1,
            "query": "private-search-terms",
            "stages": [["embedding", 10.2], ["revision_promoted", 0.3], ["nearest_resident_vectors", 1.2], ["private-stage-label", 8.1]]
        });
        let resized = serde_json::json!({
            "at_ms": T,
            "operation": 4,
            "build": "a123",
            "mode": "palette_size",
            "outcome": "restored",
            "width_px": 1250,
            "height_px": 800,
            "total_ms": 203.1,
            "query": "private-search-terms"
        });
        write(&scope.data_root().join(SEARCH_TIMING_LOG), &format!("{record}\n{resized}"));
        let items = collect(Category::RichFinder, &scope, &Context::default(), 0);
        let timing = items.iter().find(|item| item.source == "RichFinder timing log").unwrap();
        assert_eq!(timing.status, Status::Collected);
        assert_eq!(timing.coverage, Coverage::InWindow);
        assert!(timing.text.contains("response=152.1ms embedding=10.2ms revision_promoted=0.3ms"), "{}", timing.text);
        assert!(timing.text.contains("nearest_resident_vectors=1.2ms"), "{}", timing.text);
        assert!(timing.text.contains("resize=4 outcome=restored size=1250x800px elapsed=203.1ms"), "{}", timing.text);
        assert!(!timing.text.contains("private-"));
    }

    #[test]
    fn richfiles_diagnostics_collect_counts_without_file_paths() {
        let h = home();
        let scope = scope(&h.0, Window::around(T));
        let record = serde_json::json!({
            "atMS": T,
            "id": "0F048A0D-D200-48DE-9294-FF8C71B8E1AF",
            "build": "1",
            "operation": "listing",
            "outcome": "canceled",
            "workerMS": 145,
            "firstRowsMS": 32,
            "total": 300,
            "confirmed": 290,
            "path": "/Users/person/Private/Customer names"
        });
        let mut glance = record.clone();
        glance["operation"] = serde_json::json!("glanceDecode");
        glance["outcome"] = serde_json::json!("issues");
        let mut defaults = record.clone();
        defaults["operation"] = serde_json::json!("glanceDefaults");
        let mut metadata = record.clone();
        metadata["operation"] = serde_json::json!("glanceMetadata");
        metadata["note"] = serde_json::json!("Personal RichCleaner note");
        metadata["scrollCaptureFailure"] = serde_json::json!("lostOverlap");
        let captures = [
            "glanceViewerEdit",
            "glanceCaptureFrame",
            "glanceWindowComposite",
            "glanceCaptureSession",
            "glanceCaptureOutput",
            "glanceCompare",
            "glanceScrollCapture",
            "glanceAnnotationDefaults",
            "glanceCaptureHelperStart",
            "glanceCaptureHelperLogin",
            "glanceCaptureHelperMenu",
            "glanceCaptureShortcutLaunch",
            "glanceCaptureMenuLaunch",
            "railVideoFrame",
            "windowPlacement",
            "transferStall",
            "transferSelection",
            "openWithDiscovery",
            "selectionMarquee",
            "listingVisible",
        ]
        .map(|stage| {
            let mut capture = record.clone();
            capture["operation"] = serde_json::json!(stage);
            capture["screen"] = serde_json::json!("Private screen content");
            if stage == "glanceAnnotationDefaults" {
                capture["outcome"] = serde_json::json!("complete");
                capture["total"] = serde_json::json!(1);
                capture["confirmed"] = serde_json::json!(1);
            }
            if stage == "glanceScrollCapture" {
                capture["outcome"] = serde_json::json!("issues");
                capture["scrollCaptureFailure"] = serde_json::json!("conflictingPixels");
                let mut invalid = capture.clone();
                invalid["scrollCaptureFailure"] = serde_json::json!("Private text pretending to be a reason");
                return format!("{capture}\n{invalid}");
            }
            capture.to_string()
        }).join("\n");
        let cleanup = ["cleanupScan", "cleanupDuplicates", "cleanupTrash", "cleanupDelete"]
            .map(|operation| {
                let mut event = record.clone();
                event["operation"] = serde_json::json!(operation);
                event["filename"] = serde_json::json!("Private reviewed filename");
                event.to_string()
            }).join("\n");
        let mut suite = record.clone();
        suite["operation"] = serde_json::json!("richFilesSuiteRestart");
        suite["outcome"] = serde_json::json!("interrupted");
        suite["application"] = serde_json::json!("app.richos.richfiles");
        suite["pid"] = serde_json::json!(123);
        let mut gestures = record.clone();
        gestures["operation"] = serde_json::json!("windowGestureDockRestore");
        gestures["title"] = serde_json::json!("Private window title");
        let mut tooltip = record.clone();
        tooltip["operation"] = serde_json::json!("toolbarTooltip");
        tooltip["outcome"] = serde_json::json!("complete");
        tooltip["workerMS"] = serde_json::json!(357);
        tooltip["total"] = serde_json::json!(1);
        tooltip["confirmed"] = serde_json::json!(1);
        let replacement = ["replacementPreflight", "replacementReview"].map(|operation| {
            let mut sample = record.clone();
            sample["operation"] = serde_json::json!(operation);
            sample["filename"] = serde_json::json!("Private replacement filename");
            sample.to_string()
        }).join("\n");
        write(&scope.logs_root().join("richfiles-timing.jsonl"), &format!("{record}\n{glance}\n{defaults}\n{metadata}\n{captures}\n{cleanup}\n{suite}\n{tooltip}\n{replacement}"));
        let mut desktop_delete = record.clone();
        desktop_delete["operation"] = serde_json::json!("desktopDeleteShortcut");
        desktop_delete["path"] = serde_json::json!("/Users/private/Desktop/test.txt");
        let extra_gestures = ["desktopFolderOpen", "windowGestureTile", "windowGestureTileRestore", "windowSwitcherList", "windowSwitcherActivate"]
            .map(|operation| {
                let mut event = gestures.clone();
                event["operation"] = serde_json::json!(operation);
                event.to_string()
            }).join("\n");
        write(&scope.logs_root().join("richfiles-window-gestures.jsonl"),
              &format!("{gestures}\n{desktop_delete}\n{extra_gestures}\n{record}"));
        let mut desktop = record.clone();
        desktop["operation"] = serde_json::json!("canvasLink");
        desktop["title"] = serde_json::json!("Private workspace window title");
        let mut inventory = desktop.clone();
        inventory["operation"] = serde_json::json!("windowImport");
        inventory["outcome"] = serde_json::json!("issues");
        inventory["total"] = serde_json::json!(5);
        inventory["confirmed"] = serde_json::json!(3);
        let mut retry = inventory.clone();
        retry["operation"] = serde_json::json!("windowImportRetry");
        retry["outcome"] = serde_json::json!("complete");
        retry["total"] = serde_json::json!(2);
        retry["confirmed"] = serde_json::json!(2);
        let mut settings = record.clone();
        settings["operation"] = serde_json::json!("settingsWrite");
        settings["outcome"] = serde_json::json!("complete");
        let mut reveal = settings.clone();
        reveal["operation"] = serde_json::json!("commandReveal");
        reveal["total"] = serde_json::json!(1);
        reveal["confirmed"] = serde_json::json!(1);
        let docking = ["sweepTransition", "sweepFromParking", "sweepPlacement", "sweepReveal", "desktopHandoff", "dockInput", "dockSource", "dockApproach", "dockPreview", "dockRelease", "dockPlacement", "dockReturn", "desktopResizeSnap", "updateRestart"]
            .map(|operation| {
                let mut sample = reveal.clone();
                sample["operation"] = serde_json::json!(operation);
                sample["title"] = serde_json::json!("Private workspace window title");
                sample.to_string()
            }).join("\n");
        let reasons = ["exactRecord", "missingRecord", "changedRecord", "runningWindow", "liveTile",
                       "appReopened", "unconfirmedFrame", "waitingForSibling", "noEligibleMatch", "stateChanged", "noCandidate"];
        let recovery = reasons.iter().copied().chain(["Private reason"]).map(|reason| {
            let mut sample = reveal.clone();
            sample["operation"] = serde_json::json!("desktopReopen");
            sample["compactReason"] = serde_json::json!(reason);
            sample.to_string()
        }).collect::<Vec<_>>().join("\n");
        write(&scope.logs_root().join("richdesktop-timing.jsonl"), &format!("{desktop}\n{inventory}\n{retry}\n{settings}\n{reveal}\n{docking}\n{recovery}\n{record}"));
        let items = collect(Category::Configuration, &scope, &Context::default(), 0);
        let desktop = items.iter().find(|item| item.source == "RichDesktop timing log").unwrap();
        assert_eq!(desktop.status, Status::Collected);
        assert!(desktop.text.contains("operation=canvasLink outcome=canceled worker=145ms first_rows=32ms confirmed=290/300"));
        assert!(desktop.text.contains("operation=windowImport outcome=issues worker=145ms first_rows=32ms confirmed=3/5"));
        assert!(desktop.text.contains("operation=windowImportRetry outcome=complete worker=145ms first_rows=32ms confirmed=2/2"));
        assert!(desktop.text.contains("operation=settingsWrite outcome=complete"));
        assert!(desktop.text.contains("operation=commandReveal outcome=complete worker=145ms first_rows=32ms confirmed=1/1"));
        for operation in ["sweepTransition", "sweepFromParking", "sweepPlacement", "sweepReveal", "desktopHandoff", "dockInput", "dockSource", "dockApproach", "dockPreview", "dockRelease", "dockPlacement", "dockReturn", "desktopResizeSnap", "updateRestart"] {
            assert!(desktop.text.contains(&format!("operation={operation} outcome=complete")));
        }
        for reason in reasons {
            assert!(desktop.text.contains(&format!("operation=desktopReopen outcome=complete worker=145ms first_rows=32ms confirmed=1/1 compact_reason={reason}")));
        }
        assert!(!desktop.text.contains("Private reason"));
        assert!(!desktop.text.contains("Private workspace window title"));
        assert!(!desktop.text.contains("operation=copy"));
        let timing = items.iter().find(|item| item.source == "RichFiles timing log").unwrap();
        assert_eq!(timing.status, Status::Collected);
        assert_eq!(timing.coverage, Coverage::InWindow);
        assert!(timing.text.contains("outcome=canceled worker=145ms first_rows=32ms confirmed=290/300"));
        assert!(timing.text.contains("operation=glanceDecode outcome=issues"));
        assert!(timing.text.contains("operation=glanceDefaults"));
        assert!(timing.text.contains("operation=glanceMetadata"));
        assert!(timing.text.contains("operation=glanceViewerEdit"));
        assert!(timing.text.contains("operation=glanceCaptureFrame"));
        assert!(timing.text.contains("operation=glanceWindowComposite"));
        assert!(timing.text.contains("operation=glanceCaptureSession"));
        assert!(timing.text.contains("operation=glanceCaptureOutput"));
        assert!(timing.text.contains("operation=glanceCompare"));
        assert!(timing.text.contains("operation=glanceAnnotationDefaults outcome=complete"));
        assert!(timing.text.contains("operation=richFilesSuiteRestart outcome=interrupted"));
        assert!(timing.text.contains("application=app.richos.richfiles pid=123"));
        for stage in ["glanceCaptureHelperStart", "glanceCaptureHelperLogin", "glanceCaptureHelperMenu", "glanceCaptureShortcutLaunch", "glanceCaptureMenuLaunch"] {
            assert!(timing.text.contains(&format!("operation={stage}")));
        }
        assert!(timing.text.contains("operation=glanceScrollCapture outcome=issues"));
        assert!(timing.text.contains("scroll_failure=conflictingPixels"));
        assert!(!timing.text.contains("scroll_failure=lostOverlap"));
        assert!(!timing.text.contains("Private text pretending"));
        assert!(timing.text.contains("operation=railVideoFrame"));
        assert!(timing.text.contains("operation=windowPlacement"));
        assert!(timing.text.contains("operation=transferStall"));
        assert!(timing.text.contains("operation=transferSelection"));
        assert!(timing.text.contains("operation=openWithDiscovery"));
        assert!(timing.text.contains("operation=toolbarTooltip outcome=complete worker=357ms"));
        assert!(timing.text.contains("operation=replacementPreflight outcome=canceled worker=145ms"));
        assert!(timing.text.contains("operation=replacementReview outcome=canceled worker=145ms"));
        assert!(!timing.text.contains("Private replacement filename"));
        assert!(timing.text.contains("operation=selectionMarquee outcome=canceled"));
        assert!(timing.text.contains("operation=listingVisible"));
        for stage in ["cleanupScan", "cleanupDuplicates", "cleanupTrash", "cleanupDelete"] {
            assert!(timing.text.contains(&format!("operation={stage}")));
        }
        assert!(!timing.text.contains("Private reviewed filename"));
        let window_gestures = items.iter().find(|item| item.source == "RichFiles Window Gestures log").unwrap();
        assert_eq!(window_gestures.status, Status::Collected);
        assert!(window_gestures.text.contains("operation=windowGestureDockRestore"));
        assert!(window_gestures.text.contains("operation=desktopDeleteShortcut"));
        for operation in ["desktopFolderOpen", "windowGestureTile", "windowGestureTileRestore", "windowSwitcherList", "windowSwitcherActivate"] {
            assert!(window_gestures.text.contains(&format!("operation={operation}")));
        }
        assert!(!window_gestures.text.contains("/Users/private/Desktop"));
        assert!(!window_gestures.text.contains("operation=listing"));
        assert!(!timing.text.contains("Private screen content"));
        assert!(!window_gestures.text.contains("Private window title"));
        assert!(!timing.text.contains("Personal RichCleaner note"));
        assert!(!timing.text.contains("Customer names"));
    }

    #[test]
    fn update_timing_collects_producer_records_and_refuses_unrecognized_fields() {
        use std::io::Write;
        let h = home();
        let scope = scope(&h.0, Window::around(T));
        let root = scope.data_root();
        std::fs::create_dir_all(&root).unwrap();
        for (at, phase, outcome, ms) in [
            (T - 86_400_000, "installing", "ready", 70),
            (T - 100, "settings_reveal", "visible", 12),
            (T - 50, "settings_reveal", "clipped", 15),
            (T, "installing", "ready", 17_000),
            (T + 3000, "restart_notice", "quit_requested", 3000),
            (T + 4000, "publication", "migrated", 280),
            (T + 5000, "publication", "permission", 150),
            (T + 6000, "quit", "leases", 640),
            (T + 6000, "quit", "elsewhere", 82),
        ] {
            crate::update_timing::record(&root, at, 42, phase, outcome, ms, "1.3.1");
        }
        let path = root.join(crate::update_timing::LOG);
        let mut file = std::fs::OpenOptions::new().append(true).open(path).unwrap();
        writeln!(file, "{} update build=1.3.1 pid=1 attempt=42 phase=installing outcome=ready elapsed_ms=81 path=/Users/private", crate::util::utc_stamp(T)).unwrap();
        let items = collect(Category::Configuration, &scope, &Context::default(), 0);
        let timing = items.iter().find(|item| item.source == "RichOS update timing log").unwrap();
        assert_eq!(timing.status, Status::Collected);
        assert_eq!(timing.coverage, Coverage::InWindow);
        assert!(timing.text.contains("phase=settings_reveal outcome=visible elapsed_ms=12"));
        assert!(timing.text.contains("phase=settings_reveal outcome=clipped elapsed_ms=15"));
        assert!(timing.text.contains("attempt=42 phase=installing outcome=ready elapsed_ms=17000"));
        assert!(timing.text.contains("phase=restart_notice outcome=quit_requested elapsed_ms=3000"));
        assert!(timing.text.contains("phase=publication outcome=migrated elapsed_ms=280"));
        assert!(timing.text.contains("phase=publication outcome=permission elapsed_ms=150"));
        assert!(timing.text.contains("phase=quit outcome=leases elapsed_ms=640"));
        assert!(!timing.text.contains("elapsed_ms=82"), "only the quit's own parts");
        assert!(!timing.text.contains("elapsed_ms=70"));
        assert!(!timing.text.contains("elapsed_ms=81"));
    }

    #[test]
    fn a_missing_root_stays_missing_and_nothing_is_created() {
        let h = home();
        for c in Category::ALL {
            let items = collect(c, &scope(&h.0, Window::unknown(T)), &Context::default(), 0);
            assert!(!items.is_empty(), "{c:?}");
        }
        assert!(!h.0.join("Library/Application Support").exists(), "a collector created a folder");
        assert!(!h.0.join("Library/Logs/RichOS").exists());
    }

    #[test]
    fn a_link_out_of_the_root_is_refused() {
        let h = home();
        let outside = h.0.join("outside");
        write(&outside.join("startup.log"), "==== 2026-10-22T08:43:10Z RichOS 1 pid 1 ====\nfailure: secret place\n");
        std::fs::create_dir_all(h.0.join("Library/Logs")).unwrap();
        std::os::unix::fs::symlink(&outside, h.0.join("Library/Logs/RichOS")).unwrap();
        let items = collect(Category::StartupCrash, &scope(&h.0, Window::around(T)), &Context::default(), 0);
        assert_eq!(items[0].status, Status::Unsupported);
        assert!(items[0].text.is_empty());
        // And a link as the file itself.
        std::fs::remove_file(h.0.join("Library/Logs/RichOS")).unwrap();
        std::fs::create_dir_all(h.0.join("Library/Logs/RichOS")).unwrap();
        std::os::unix::fs::symlink(outside.join("startup.log"), h.0.join("Library/Logs/RichOS/startup.log")).unwrap();
        let items = collect(Category::StartupCrash, &scope(&h.0, Window::around(T)), &Context::default(), 0);
        assert_eq!(items[0].status, Status::Unsupported);
    }

    #[test]
    fn the_ledger_yields_only_allowlisted_fields() {
        let h = home();
        let lines = [
            format!(r#"{{"event":"PromptSubmitted","turn_id":"t1","text":"my private plan for Acme","at":{T}}}"#),
            format!(r#"{{"event":"UpstreamFailure","turn_id":"t1","record":{{"fault":"overloaded","status":529,"request_id":"req_123","model":"x","ceo_message":"Anthropic is overloaded.","loss_message":"Your words are saved."}},"at":{T}}}"#),
            format!(r#"{{"event":"TurnInterruptionCause","turn_id":"t1","record":{{"cause":"upstream","ceo_message":"m","offers_retry":true}},"at":{T}}}"#),
            format!(r#"{{"event":"VoiceReplyObserved","turn_id":"t1","observation":{{"kind":"cutoff","confirmed_chunks":1,"last_confirmed":"Heard private text","first_unconfirmed":"Unheard private text"}},"at":{T}}}"#),
            format!(r#"{{"event":"VoiceReplyObserved","turn_id":"t1","observation":{{"kind":"withdrawn"}},"at":{T}}}"#),
            "not json at all".to_string(),
        ];
        write(&h.0.join("Library/Application Support/com.richos.app/conversation-ledger.jsonl"), &lines.join("\n"));
        let before = std::fs::read(h.0.join("Library/Application Support/com.richos.app/conversation-ledger.jsonl")).unwrap();
        let item = &collect(Category::ConversationFailure, &scope(&h.0, Window::around(T)), &Context::default(), 0)[0];
        assert_eq!(item.status, Status::Collected);
        assert!(item.text.contains("upstream failure: overloaded, status 529") && item.text.contains("interruption cause: upstream (retry offered)"), "{}", item.text);
        assert!(item.text.contains("voice playback stopped, confirmed chunk: true, unconfirmed chunk: true"), "{}", item.text);
        assert!(item.text.contains("voice reply withdrawn"), "{}", item.text);
        for leaked in ["private plan", "Acme", "req_123", "t1", "Your words are saved", "Heard private text", "Unheard private text"] {
            assert!(!item.text.contains(leaked), "{leaked} leaked: {}", item.text);
        }
        assert_eq!(std::fs::read(h.0.join("Library/Application Support/com.richos.app/conversation-ledger.jsonl")).unwrap(), before, "the ledger is byte-identical");
    }

    #[test]
    fn settings_are_current_not_history_and_a_damaged_file_says_so() {
        let h = home();
        let path = h.0.join("Library/Application Support/com.richos.app/config.json");
        write(&path, r#"{"schema_version":1,"techy_default":true,"theme":"dark","company_name":"SecretCo","user_name":"Jane Doe"}"#);
        let item = &collect(Category::Configuration, &scope(&h.0, Window::unknown(T)), &Context::default(), 0)[0];
        assert!(item.text.contains("Technical view, default for conversations: on") && item.text.contains("as they are now"), "{}", item.text);
        assert!(!item.text.contains("SecretCo") && !item.text.contains("Jane"));
        write(&path, "{\"schema_version\":1,");
        assert_eq!(collect(Category::Configuration, &scope(&h.0, Window::unknown(T)), &Context::default(), 0)[0].status, Status::Unreadable);
    }

    #[test]
    fn richscribe_preserves_timing_details_across_rotation_without_loading_speech() {
        let h = home();
        let root = h.0.join("Library/Application Support/com.richos.app");
        let stamp = crate::util::utc_stamp(T);
        let timing = serde_json::json!({"schema":1,"pid":12,"seq":7,"version":"1.2.0", "stage":"finish_received",
            "elapsed_ms":30000,"since_finish_ms":0,"detail":{"updates":14,"max_sampled_window_ms":1720},
            "padding":"x".repeat(430)});
        write(&root.join("dictation.log.1"), &format!("{stamp} dictation timing {timing}\n"));
        write(&root.join("dictation.log"), &format!("{stamp} dictation timing {{\"stage\":\"preview_stopped\",\"since_finish_ms\":420}}\n"));
        let item = &collect(Category::Richscribe, &scope(&h.0, Window::around(T)), &Context::default(), 0)[0];
        assert_eq!(item.status, Status::Collected);
        assert_eq!(item.text.lines().count(), 2);
        let first = item.text.lines().next().unwrap().split_once("dictation timing ").unwrap().1;
        let parsed: serde_json::Value = serde_json::from_str(first).unwrap();
        assert_eq!(parsed["stage"], "finish_received");
        assert_eq!(parsed["detail"]["max_sampled_window_ms"], 1720);
        assert!(item.text.contains("preview_stopped"));
        assert!(item.text.contains("420"));
    }

    #[test]
    fn richscribe_keeps_the_incident_start_second_in_a_fractional_window() {
        let h = home();
        let log = h.0.join("Library/Application Support/com.richos.app/dictation.log");
        let line = |at, stage| format!("{} dictation timing {{\"stage\":\"{stage}\"}}\n", crate::util::utc_stamp(at));
        write(&log, &[
            line(T - 1000, "unrelated_before"),
            line(T, "capture_ready"),
            line(T + 1000, "delivery_completed"),
            line(T + 2000, "unrelated_after"),
        ].concat());
        let window = Window { start: T + 108, end: T + 1999, known: true };
        let item = &collect(Category::Richscribe, &scope(&h.0, window), &Context::default(), 0)[0];
        assert_eq!(item.coverage, Coverage::InWindow);
        assert!(item.text.contains("capture_ready"), "{}", item.text);
        assert!(item.text.contains("delivery_completed"), "{}", item.text);
        assert!(!item.text.contains("unrelated_"), "{}", item.text);
    }

    #[test]
    fn richpass_real_producer_is_bounded_and_collects_no_html_or_enrollment_path() {
        let h=home();let root=h.0.join("Library/Application Support/com.richos.app");std::fs::create_dir_all(&root).unwrap();
        crate::richpass_log::record(&root,T/1000,crate::richpass_log::Outcome::Blocked,Some(richos_core::richpass::Issue::Permission),42,false,"fixture-1.3.0");
        let richpass = |fixture: &std::path::Path, used| {
            collect(Category::Configuration, &scope(fixture, Window::around(T)), &Context::default(), used)
                .into_iter()
                .find(|item| item.source == "RichPass protection log")
                .expect("RichPass protection log")
        };
        let item = richpass(&h.0, 0);
        assert_eq!(item.status,Status::Collected);assert!(item.text.contains("phase=blocked elapsed_ms=42 event_watch=false"));
        assert!(item.text.contains("Permission") && item.text.contains("build=fixture-1.3.0"));
        assert!(!item.text.contains("/"));assert!(!item.text.contains("RichPass.html"));
        crate::richpass_log::failure(&root,T/1000,crate::richpass_log::FailurePoint::FileAction,Some(richos_core::richpass::Issue::Permission),"fixture-1.3.0");
        let action = richpass(&h.0, 0);
        assert!(action.text.contains("file_action outcome=unavailable problem=Some(Permission) elapsed_ms=unmeasured"));

        for _ in 0..700 {crate::richpass_log::record(&root,T/1000,crate::richpass_log::Outcome::Verified,None,7,true,"fixture-1.3.0");}
        assert!(root.join("richpass.log.1").exists());
        for file in ["richpass.log","richpass.log.1"]{assert!(std::fs::metadata(root.join(file)).unwrap().len()<66*1024);}
        assert_eq!(richpass(&h.0, REPORT_INPUT_CAP).status, Status::Truncated);
        let empty = home();
        assert_eq!(richpass(&empty.0, 0).status, Status::Absent);
    }

    #[test]
    fn the_report_input_cap_is_honored() {
        let h = home();
        write(&h.0.join("Library/Application Support/com.richos.app/dictation.log"), &format!("{} dictation: model small.en\n", crate::util::utc_stamp(T)).repeat(10));
        let item = &collect(Category::Richscribe, &scope(&h.0, Window::around(T)), &Context::default(), REPORT_INPUT_CAP)[0];
        assert_eq!(item.status, Status::Truncated);
        assert!(item.text.is_empty());
        let item = &collect(Category::Richscribe, &scope(&h.0, Window::around(T)), &Context::default(), 0)[0];
        assert_eq!(item.status, Status::Collected);
        assert_eq!(item.text.lines().count(), 10);
    }

    #[test]
    fn a_crash_report_is_read_only_when_it_is_richos_own() {
        let h = home();
        let dir = h.0.join("Library/Logs/DiagnosticReports");
        let header = r#"{"app_name":"RichOS","timestamp":"2026-10-22 08:43:11.00 +0000","app_version":"1.2.1","build_version":"1.2.1","bundleID":"com.richos.app","os_version":"macOS 15.6 (24G84)"}"#;
        let body = r#"{"exception":{"type":"EXC_CRASH","signal":"SIGABRT"},"termination":{"namespace":"SIGNAL","indicator":"Abort trap: 6"},"asi":{"libsystem_c.dylib":["abort() called"]},"faultingThread":0,"threads":[{"frames":[{"imageIndex":0,"symbol":"__pthread_kill"},{"imageIndex":1,"symbol":"richos_tauri::main"}]}],"usedImages":[{"name":"libsystem_kernel.dylib","path":"/usr/lib/system/libsystem_kernel.dylib"},{"name":"richos-tauri","path":"/Users/jdoe/Applications/RichOS.app/Contents/MacOS/richos-tauri"}]}"#;
        write(&dir.join("RichOS-2026-10-22-084311.ips"), &format!("{header}\n{body}"));
        write(&dir.join("RichOS-2026-10-22-084400.ips"), &format!("{}\n{body}", header.replace("com.richos.app", "com.other.app")));
        write(&dir.join("Safari-2026-10-22-084311.ips"), "x");
        let items = collect(Category::StartupCrash, &scope(&h.0, Window::around(T)), &Context::default(), 0);
        let crash: Vec<&Item> = items.iter().filter(|i| i.source == "Crash record").collect();
        assert_eq!(crash.len(), 1);
        assert_eq!(crash[0].observed_at, Some(T + 1000));
        assert!(crash[0].text.contains("Exception: EXC_CRASH SIGABRT") && crash[0].text.contains("richos-tauri  richos_tauri::main"), "{}", crash[0].text);
        assert!(!crash[0].text.contains("/Users/jdoe"));
    }
}
