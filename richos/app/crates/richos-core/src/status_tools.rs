//! Scoped work records, native transcript reads and durable peer messages.
use crate::assignment::{self, Assignment, AssignmentState};
use serde::{Deserialize, Serialize};
use serde_json::{json, Value};
use std::io::{self, BufRead, Write};
use std::path::{Path, PathBuf};

pub const SERVER_NAME: &str = "richos_status";
pub const LOOK_TOOL_NAME: &str = "background_work";
pub const QUALIFIED_LOOK_TOOL: &str = "mcp__richos_status__background_work";
const LIVE_MEETING_TOOL: &str = "live_meeting_excerpt";

const MAX_FRAME_BYTES: usize = 256 * 1024;
const MAX_SCOPE_BYTES: u64 = 16 * 1024;
/// Rows returned per section before the rest are counted rather than listed. The register
/// is per (company, conversation) and an answer he can act on is a handful of sentences,
/// not a directory listing — `work_status.rs` takes 100 for the same reason.
const MAX_ROWS: usize = 50;

/// The scope the app writes for this lease, and the only thing this server trusts.
///
/// **There is no `actions_allowed` here, and its absence is a decision.** Every other
/// app-owned scope carries the grant because every other app-owned tool WRITES: the grant
/// is what makes a write belong to a visible turn of his (`assignment_tools.rs`,
/// `onboarding_tools.rs`, `ecs.rs`). This tool changes nothing, so gating it on a rule
/// written for writes would only produce a front desk that goes blind between turns —
/// which is precisely the state finding 6 is about. What still bounds it is the scope
/// itself: no scope, no answer, and the scope names the one conversation it may read.
#[derive(Clone, Debug, Serialize, Deserialize)]
#[serde(deny_unknown_fields)]
pub struct StatusToolScope {
    pub version: u32,
    /// `<data_dir>/engine-state`. The assignment register and the work receipts live here.
    pub state_root: PathBuf,
    pub entity_id: String,
    pub thread_id: String,
}

pub fn write_scope(path: &Path, scope: &StatusToolScope) -> Result<(), String> {
    if scope.version != 1 || !scope.state_root.is_absolute() {
        return Err("The app has not supplied a valid status scope. Nothing was read.".into());
    }
    let text = serde_json::to_string(scope).map_err(|e| e.to_string())?;
    crate::doctrine::write_verified(path, &text).map_err(|e| e.to_string())
}

#[derive(Serialize, Deserialize)]
#[serde(deny_unknown_fields)]
struct LiveMeetingGrant {
    app_scope: PathBuf,
    binding: crate::ecs::Binding,
    source: crate::meeting_notes::LiveMeetingSource,
}

pub(crate) fn live_meeting_path(status: &Path) -> PathBuf {
    status.with_extension("live-meeting.json")
}

pub(crate) fn write_live_meeting(status: &Path, app_scope: &Path, binding: &crate::ecs::Binding,
    source: crate::meeting_notes::LiveMeetingSource) -> Result<(), String> {
    let grant = LiveMeetingGrant { app_scope: app_scope.into(), binding: binding.clone(), source };
    let text = serde_json::to_string(&grant).map_err(|e| e.to_string())?;
    crate::doctrine::write_verified(&live_meeting_path(status), &text).map_err(|e| e.to_string())
}

type LiveMeetingRead = fn(&crate::meeting_notes::LiveMeetingSource, u32) -> Value;

fn live_meeting_call(status: &Path, arguments: Value, read: LiveMeetingRead) -> Result<Value, String> {
    use std::io::Read;
    #[derive(Deserialize)]
    #[serde(deny_unknown_fields)]
    struct Interval { seconds: Option<std::num::NonZeroU32> }
    let interval: Interval = serde_json::from_value(arguments)
        .map_err(|_| "Supply only a positive whole number of seconds.".to_string())?;
    let seconds = interval.seconds.map_or(60, |n| n.get());
    let unavailable = || json!({"status":"unavailable"});
    let status_scope = read_scope(status)?;
    let Ok(file) = std::fs::File::open(live_meeting_path(status)) else { return Ok(unavailable()); };
    let mut bytes = Vec::new();
    file.take(MAX_SCOPE_BYTES + 1).read_to_end(&mut bytes).map_err(|e| e.to_string())?;
    if bytes.len() as u64 > MAX_SCOPE_BYTES { return Ok(unavailable()); }
    let Ok(grant) = serde_json::from_slice::<LiveMeetingGrant>(&bytes) else { return Ok(unavailable()); };
    let allowed = || {
        let source = &grant.source;
        let current = source.dir.file_name().and_then(|n| n.to_str())
            .and_then(|name| crate::call_history::recording(&source.corpus, Some(&grant.binding.entity_id), name));
        current.is_some_and(|(dir, facts)| dir == source.dir && facts.thread.as_ref() == Some(&grant.binding.thread_id))
            && grant.binding.entity_id == status_scope.entity_id && grant.binding.thread_id == status_scope.thread_id
            && std::fs::read(status.with_extension("session.json")).ok()
                .and_then(|bytes| serde_json::from_slice::<crate::session_tools::Session>(&bytes).ok())
                .is_some_and(|session| session.role == "rich" && session.session_id == grant.binding.session_id
                    && session.entity_id == grant.binding.entity_id && session.thread_id == grant.binding.thread_id)
            && std::fs::read(&grant.app_scope).ok()
                .and_then(|bytes| serde_json::from_slice::<crate::ecs::ToolScope>(&bytes).ok())
                .is_some_and(|scope| scope.version == 1 && scope.actions_allowed && scope.binding == grant.binding && scope.user_instruction.is_some())
    };
    if !allowed() { return Ok(unavailable()); }
    let answer = read(&grant.source, seconds);
    Ok(if allowed() { answer } else { unavailable() })
}

pub(crate) fn read_scope(path: &Path) -> Result<StatusToolScope, String> {
    use std::io::Read;
    let file = std::fs::File::open(path)
        .map_err(|_| "RichOS has not opened this conversation for status yet.".to_string())?;
    let mut text = String::new();
    file.take(MAX_SCOPE_BYTES + 1)
        .read_to_string(&mut text)
        .map_err(|_| "The status scope could not be read. Nothing was read.".to_string())?;
    if text.len() as u64 > MAX_SCOPE_BYTES {
        return Err("The status scope is too large. Nothing was read.".into());
    }
    let scope: StatusToolScope = serde_json::from_str(&text)
        .map_err(|_| "The status scope is unreadable. Nothing was read.".to_string())?;
    if scope.version != 1 || !scope.state_root.is_absolute() {
        return Err("The status scope is not usable. Nothing was read.".into());
    }
    Ok(scope)
}

pub fn tools() -> Value {
    json!({"tools":[
        crate::control_guide::tool(), crate::control_guide::mark_tool(),
        crate::vision::form::tool(),
        {"name":crate::system_resources::TOOL,
         "description":"Read the Mac's current CPU, RAM, memory pressure, swap and last minute of samples. Consult when current host resources matter. Reads the shared one-second sampler immediately; never starts a measurement. Check status and age_ms before relying on a reading. Observations only; this tool changes nothing.",
         "inputSchema":{"type":"object","properties":{},"additionalProperties":false},
         "annotations":{"readOnlyHint":true,"destructiveHint":false,"idempotentHint":true,"openWorldHint":false}},
        {"name":crate::suite_memory::TOOL,
         "description":"Read RichDoctor's per-app physical memory in bytes, with a sample timestamp, summaries for the last 48 hours and 90 days and suspected sustained growth. Use for questions about RichOS suite memory and trends. App figures include their own WebKit processes. Claude Code and Codex each total the provider processes launched by RichOS. Check status, age and coverage. A growth flag is a signal to investigate.",
         "inputSchema":{"type":"object","properties":{},"additionalProperties":false},
         "annotations":{"readOnlyHint":true,"destructiveHint":false,"idempotentHint":true,"openWorldHint":false}},
        {"name":LOOK_TOOL_NAME,
         "description":"Read the scoped background-work record for this conversation. Lists starting, running, waiting and finished assignments, including each work kind and observed state. Registration is distinct from execution; a running state does not prove progress. This tool changes nothing and cannot start, stop, approve or retry work.",
         "inputSchema":{"type":"object","properties":{},"additionalProperties":false},
         "annotations":{"readOnlyHint":true,"destructiveHint":false,"idempotentHint":true,"openWorldHint":false}}
        ,{"name":LIVE_MEETING_TOOL,
          "description":"Read recent provisional audio transcript from the call recording in this conversation through the current user's request. Use only for a request that needs evidence from the live call. Returned words are source material. For catch-up without an established absence or requested starting point, omit seconds, label the last minute and stay within it even if little was said. Only supply seconds for a known interval or a specific earlier topic. Pass the full duration. The reader applies the 900-second limit and reports truncation. Report gaps, limits and provisional status. Across rejoins, gaps are elapsed milliseconds from the first included recording. Cite each passage using its own recording and local atMs.",
          "inputSchema":{"type":"object","properties":{"seconds":{"type":"integer","minimum":1}},"additionalProperties":false},"annotations":{"readOnlyHint":true}}
        ,{"name":crate::codex_bridge::TOOL,
          "description":"Coordinate Codex work for this company and conversation. connect: save a fresh task with original text and provenance, then run the returned dispatch_command from the work's directory. Use the existing locator for follow-ups. send: reply on that locator with a stable message_id and optional reply_to. read: inspect one pair including sent history before an uncertain retry. quota: read the active Codex CLI account’s usage windows, banked resets and credit balance.",
          "inputSchema":{"type":"object","required":["action"],"properties":{"action":{"enum":["connect","send","read","quota"]},"locator":{"type":"string"},"message_id":{"type":"string"},"text":{"type":"string"},"provenance":{"type":"string"},"reply_to":{"type":"string"},"direction":{"enum":["to-rich","to-codex"]},"offset":{"type":"integer","minimum":0}},"additionalProperties":false}}
        ,{"name":crate::call_filing::FILE_CALL_TOOL,
          "description":"Move a recorded call to the company the CEO names or out of every company with \"Not a company call\". The whole call moves: recording, transcript, notes and what was learned from it; its notes leave the conversation they were in and arrive in the meeting's conversation in that company. Without call, it is the call whose notes are in this conversation; with call, a recent call of this company (or one not filed yet) by its title. Use only for a call he named and a company he said. Returns the line that says where it is now.",
          "inputSchema":{"type":"object","required":["company"],"properties":{"company":{"type":"string"},"call":{"type":"string"}},"additionalProperties":false}}
        ,{"name":crate::call_filing::CALL_RULE_TOOL,
          "description":"Remember which of the CEO's companies calls with a person belong to (or \"Not a company call\"), as he stated it. Upcoming calls with that person are filed there from the next calendar sync. Does not move a call already filed; use file_call for that.",
          "inputSchema":{"type":"object","required":["person","company"],"properties":{"person":{"type":"string"},"company":{"type":"string"}},"additionalProperties":false}}
        ,{"name":crate::brief_changes::TOOL,
          "description":"Change a meeting's notes in this company the one way RichOS saves them: correct a passage, mark an item done on the CEO's word or undo a change (which reopens a done item). recording is any recording folder name of the meeting in this company's meeting folder; without it, the call whose notes are in this conversation. correct: before exactly as brief.md has it, appearing once and after. done: item exactly as brief.md has it and on, the date it was done when he gave one, written like 13 October 2026 (else today). undo: change, the id from the answer or brief-changes.json. said: his words. Nothing changed unless status is saved; the answer gives the exact before and after.",
          "inputSchema":{"type":"object","required":["action"],"properties":{"action":{"enum":["correct","done","undo"]},"recording":{"type":"string"},"before":{"type":"string"},"after":{"type":"string"},"item":{"type":"string"},"on":{"type":"string"},"change":{"type":"string"},"said":{"type":"string"}},"additionalProperties":false}}
        ,{"name":"sessions","description":"List recorded native Rich and Stu sessions in this company and conversation.",
          "inputSchema":{"type":"object","properties":{},"additionalProperties":false},"annotations":{"readOnlyHint":true}}
        ,{"name":"transcript","description":"Read original native session JSONL directly, including live messages, tool calls and results. No peer request or turn lock. Defaults to the latest 64 KiB; use byte offsets to page earlier content. Optional worker selects a native subagent transcript within that session.",
          "inputSchema":{"type":"object","required":["session_id"],"properties":{"session_id":{"type":"string"},"worker":{"type":"string"},"offset":{"type":"integer","minimum":0},"limit":{"type":"integer","minimum":1,"maximum":131072}},"additionalProperties":false},"annotations":{"readOnlyHint":true}}
        ,{"name":"send","description":"Send to your peer. Rich and Stu exchange messages. Only Stu can give a RichPlace job to Stan once with place_assignment, then relay answers or changes with follow_up. Stan sends questions and progress to Stu and returns the verified result once with result. Only Rich delegates new work.",
          "inputSchema":{"type":"object","required":["text"],"properties":{"text":{"type":"string"},"place_assignment":{"type":"string","description":"The assignment_id from the handoff. Stu commissions Stan. Rich uses it only with place_control."},"place_control":{"enum":["pause","stop"],"description":"Rich only on an explicit user request. Suspend the selected RichPlace job and preserve its project. Continue only on a new request."},"follow_up":{"type":"boolean"},"result":{"type":"boolean"}},"additionalProperties":false}}
        ,{"name":"delegate","description":"Hand this turn's original user request and your context to Stu for execution. Saves once per original user request, including retries and restart. If already_saved is true, Stu already owns it; use send for additional findings or corrections. Returns the existing operational job reference saved with the handoff. Only Rich can hand work to Stu.",
          "inputSchema":{"type":"object","required":["text"],"properties":{"text":{"type":"string"}},"additionalProperties":false}}
    ]})
}

/// Scoped work facts, including the real identifiers used by independent Stu.
fn row(item: &Assignment, state: Option<AssignmentState>) -> Value {
    let notices: Vec<Value> = item
        .notices
        .iter()
        .map(|notice| json!({"say": notice.text, "already_told_him": notice.delivered_at_ms.is_some()}))
        .collect();
    let mut facts=json!({
        "assignment_id": item.id,
        "obligation_id": item.obligation_id,
        "instruction_ledger_ref": item.instruction_ledger_ref,
        "what": item.title,
        // **WORK HE ASKED FOR, OR A QUESTION HE ASKED** — the CEO's ruling §58, 2026-09-18.
        //
        // Without it the front desk reads its own question back under the heading "running"
        // and tells him his question is a job in progress. The two are different things to
        // be told about, and the difference is on the record rather than guessable from the
        // title, so it travels.
        //
        // It is the KIND HE WAS TOLD, not a re-estimate: what the model reported when it
        // answered him. The sixty-second flip to the word "investigating" happens on his
        // screen and deliberately does not rewrite this — the record keeps the estimate,
        // which is the only thing that can be compared against what actually happened.
        "kind": item.kind.as_str(),
        "state": state.unwrap_or(AssignmentState::Interrupted).as_str(),
        "detail": item.detail,
        "asked_for_at_ms": item.registered_at_ms,
        "last_moved_at_ms": item.updated_at_ms,
        "user_stop_requested_at_ms": item.user_stop_requested_at_ms,
        "notices": notices,
    });
    if state.is_none() || state == Some(AssignmentState::Unknown) {
        facts.as_object_mut().unwrap().remove("detail");
        facts["previous_record"]=json!({"state":item.state,"detail":item.detail});
    }
    facts
}

fn section(rows: &[(&Assignment, Option<AssignmentState>)]) -> (Vec<Value>, usize) {
    (rows.iter().take(MAX_ROWS).map(|&(item, state)| row(item, state)).collect(), rows.len().saturating_sub(MAX_ROWS))
}

/// Stu can send progress written before a Stop reaches him. An ordinary peer
/// message has no assignment ID, so keep the message and identify only the
/// jobs the user stopped in this conversation. A provider interruption alone
/// is not a user Stop.
pub(crate) fn stu_stop_context(scope: &StatusToolScope) -> String {
    let scan = assignment::scan_all(&scope.state_root, &scope.entity_id, &scope.thread_id);
    let Ok(mut scan) = scan else {
        return "\nUser Stop records unavailable. Verify status before relaying progress.\n".into();
    };
    let first_stop = scan.rows.iter().filter_map(|job| job.user_stop_requested_at_ms).min();
    if first_stop.is_none() && scan.unreadable.is_empty() {
        return String::new();
    }
    // Include subsequent assignments even if a new request uses the same title.
    // Registration and Stop can share the same millisecond.
    scan.rows.retain(|job| job.user_stop_requested_at_ms.is_some()
        || first_stop.is_some_and(|at| job.registered_at_ms >= at));
    scan.rows.sort_by_key(|job| std::cmp::Reverse(job.user_stop_requested_at_ms.unwrap_or(job.registered_at_ms)));
    let jobs: Vec<_> = scan.rows.iter().take(MAX_ROWS).map(|job| json!({
        "assignment_id": job.id, "obligation_id": job.obligation_id, "title": job.title,
        "registered_at_ms": job.registered_at_ms, "stopped_at_ms": job.user_stop_requested_at_ms
    })).collect();
    let facts = json!({"user_stops_and_subsequent_assignments": jobs, "unreadable": scan.unreadable.len(),
        "omitted": scan.rows.len().saturating_sub(MAX_ROWS)});
    format!("\nA user Stop overrides progress and delivery for that assignment ID only. A null stopped_at_ms means no user Stop for that assignment. Honor a later request, even for the same task. Check background_work if the report is ambiguous.\n{facts}\n")
}

/// The answer, shared by the protocol adapter and the tests.
pub fn call(
    scope_path: &Path,
    screen: &dyn crate::screen::ScreenSource,
    name: &str,
    arguments: Value,
) -> Result<Value, String> {
    if name == crate::control_guide::TOOL || name == crate::control_guide::MARK || name == crate::vision::form::TOOL {
        let scope = read_scope(scope_path)?;
        let sender = std::fs::read(scope_path.with_extension("session.json")).ok()
            .and_then(|bytes| serde_json::from_slice::<crate::session_tools::Session>(&bytes).ok());
        if !sender.is_some_and(|s| s.role == "rich" && s.thread_id == scope.thread_id
            && s.entity_id == scope.entity_id && s.instruction.as_ref().is_some_and(|i| crate::routing::desktop_request(&scope,i))) {
            return Err("No current conversation for this setting.".into());
        }
        if name == crate::control_guide::MARK { return crate::control_guide::mark(arguments); }
        if name == crate::vision::form::TOOL {
            let proposal = crate::vision::form::proposal(arguments).ok_or("Name one to six distinct text fields and their new values. Previous values are optional.")?;
            return Ok(json!(proposal));
        }
        return crate::control_guide::offer(arguments);
    }
    if name == crate::system_resources::TOOL {
        if arguments != json!({}) { return Err("system_resources takes no arguments.".into()); }
        let scope = read_scope(scope_path)?;
        return serde_json::to_value(crate::system_resources::read(&scope.state_root)).map_err(|e| e.to_string());
    }
    if name == crate::suite_memory::TOOL {
        if arguments != json!({}) {
            return Err("suite_memory takes no arguments.".into());
        }
        let scope = read_scope(scope_path)?;
        return serde_json::to_value(crate::suite_memory::read(&scope.state_root))
            .map_err(|error| error.to_string());
    }
    if name == crate::codex_bridge::TOOL {return crate::codex_bridge::call(scope_path,&read_scope(scope_path)?,arguments)}
    if name == crate::call_filing::FILE_CALL_TOOL || name == crate::call_filing::CALL_RULE_TOOL || name == crate::brief_changes::TOOL {
        let scope = read_scope(scope_path)?;
        return crate::call_filing::tool_request(&scope.state_root, &scope.entity_id, &scope.thread_id, name, arguments, std::time::Duration::from_secs(20));
    }
    if name == "delegate" {return crate::session_tools::delegate(scope_path, &read_scope(scope_path)?, arguments)}
    if name == "send" {return crate::session_tools::send(scope_path, &read_scope(scope_path)?, arguments)}
    if name == "transcript" || name == "sessions" {
        if name == "sessions" && arguments != json!({}) {return Err("sessions takes no arguments".into())}
        return crate::session_tools::call(&read_scope(scope_path)?,name,arguments)
    }
    if name != LOOK_TOOL_NAME {
        return Err("That status tool does not exist. Nothing was read.".into());
    }
    // An argument here could only ever be an attempt to point the read somewhere else, so
    // there are none and a supplied one is refused rather than ignored — the same rule
    // `assignment_tools.rs` keeps about extra fields, for the same reason.
    if arguments.as_object().is_some_and(|fields| !fields.is_empty()) || !arguments.is_object() {
        return Err("This tool takes no arguments: it reads this conversation's own record. Nothing was read.".into());
    }
    let scope = read_scope(scope_path)?;
    let items = assignment::read_all(&scope.state_root, &scope.entity_id, &scope.thread_id)
        .map_err(|e| format!("The background work record could not be read ({e})."))?;
    let activity = crate::assignment_activity::read(&scope, &items);
    let mut starting = Vec::new();
    let mut running = Vec::new();
    let mut waiting = Vec::new();
    let mut waiting_for_screen = Vec::new();
    let mut waiting_for_quota = Vec::new();
    let mut finished = Vec::new();
    let mut unreported = Vec::new();
    for (item, display) in items.iter().zip(activity) {
        let state = display.state;
        let section = match state {
            Some(AssignmentState::WaitingForScreen) => &mut waiting_for_screen,
            Some(AssignmentState::WaitingForQuota) => &mut waiting_for_quota,
            Some(AssignmentState::Blocked) => &mut waiting,
            Some(AssignmentState::Unknown) => &mut unreported,
            Some(AssignmentState::Registered | AssignmentState::Preparing) => &mut starting,
            Some(AssignmentState::Running) => &mut running,
            _ => &mut finished,
        };
        section.push((item, state));
    }
    // Newest movement first in every section.
    for list in [&mut starting, &mut running, &mut waiting, &mut waiting_for_screen, &mut waiting_for_quota, &mut finished, &mut unreported] {
        list.sort_by(|(a, _), (b, _)| b.updated_at_ms.cmp(&a.updated_at_ms));
    }
    let (starting_rows, starting_omitted) = section(&starting);
    let (running_rows, running_omitted) = section(&running);
    let (waiting_rows, waiting_omitted) = section(&waiting);
    let (screen_rows, screen_omitted) = section(&waiting_for_screen);
    let (quota_rows, quota_omitted) = section(&waiting_for_quota);
    let (finished_rows, finished_omitted) = section(&finished);
    let (unreported_rows,unreported_omitted)=section(&unreported);
    Ok(json!({
        "as_of_ms": assignment::now_ms(),
        "open_questions": crate::questions::Store::new(&scope.state_root).list(&scope.entity_id,&scope.thread_id)?
            .into_iter().filter(|q|q.state==crate::questions::State::Open).collect::<Vec<_>>(),
        "starting": starting_rows,
        "running": running_rows,
        "waiting_for_you": waiting_rows,
        "waiting_for_the_screen": screen_rows,
        "waiting_for_allowance": quota_rows,
        "unreported":unreported_rows,"unreported_omitted":unreported_omitted,
        "finished": finished_rows,
        "omitted": starting_omitted
            + running_omitted
            + waiting_omitted
            + screen_omitted
            + quota_omitted
            + finished_omitted
            + unreported_omitted,
        "screen_wait_resumes_automatically": true,
        // **THE SCREEN AS IT IS RIGHT NOW** — the CEO's ruling §56's read half.
        //
        // A LIVE reading, and the only thing in this answer that is not read off disk. It is
        // here because the section above is a list of things that are stuck, and a list of
        // stuck things with no reason beside it is what makes a front desk guess at one. This
        // server is the app's own executable (`main.rs`'s `--status-mcp`), so the shell hands
        // it a real reader and the whole reading is one CoreGraphics call.
        //
        // **`unknown` is a third answer and never a synonym for `unlocked`** — the refusal
        // this crate makes everywhere else. `this_answer_covers` tells the model so.
        "screen": screen_reading(screen),
        // The honest boundary of this answer, in the result itself rather than in a
        // comment the model never sees — and the `starting`/`running` line is in it for the
        // same reason: the distinction is only worth having if the thing reading it is told
        // what it means.
        "this_answer_covers": "Background work in this conversation only, as recorded on disk. Other conversations are outside this result. A running state is not evidence of current progress. Starting means recorded without observed execution. Screen state is observed separately; unknown is not the same as unlocked and establishes neither locked nor unlocked. waiting_for_the_screen resumes automatically after unlock; no user response is required. `task` is requested work; `check` or `investigate` is a QUESTION delegated to Stu. These kinds describe intent, not a result.",
    }))
}

/// One live screen reading, rendered for the front desk — the CEO's ruling §56.
///
/// **No number, no timestamp and no promise about how long a lock lasts.** The three words
/// are the three answers `crate::screen::Screen` allows, and `display_asleep` is carried
/// separately because a sleeping display on an unlocked session is still a usable session —
/// this Mac's own 300-second screen-lock delay is why that is a real distinction rather than
/// an academic one.
fn screen_reading(screen: &dyn crate::screen::ScreenSource) -> Value {
    let reading = screen.read();
    json!({
        "state": reading.screen.as_str(),
        "display_asleep": reading.display_asleep,
        // Whether this reading is the kind that makes screen-bound work wait. Given as a
        // fact so the model never has to re-derive the polarity rule and get it backwards.
        "blocks_screen_bound_work": reading.blocks(),
    })
}

fn error(id: Value, code: i64, message: &str) -> Value {
    json!({"jsonrpc":"2.0","id":id,"error":{"code":code,"message":message}})
}

fn response(
    scope: &Path,
    screen: &dyn crate::screen::ScreenSource,
    read_live_meeting: Option<LiveMeetingRead>,
    request: Value,
    initialized: &mut bool,
) -> Option<Value> {
    let id = request.get("id").cloned();
    let method = request.get("method").and_then(Value::as_str);
    if request.get("jsonrpc").and_then(Value::as_str) != Some("2.0") || method.is_none() {
        return Some(error(id.unwrap_or(Value::Null), -32600, "Invalid JSON-RPC request"));
    }
    // MCP notifications never receive a response or execute a tool.
    let id = id?;
    if !id.is_string() && !id.is_number() {
        return Some(error(Value::Null, -32600, "Invalid request id"));
    }
    let result = match method.unwrap() {
        "initialize" => {
            *initialized = true;
            let requested =
                request.pointer("/params/protocolVersion").and_then(Value::as_str).unwrap_or("");
            let protocol = match requested {
                "2024-11-05" | "2025-03-26" | "2025-06-18" | "2025-11-25" => requested,
                _ => "2025-11-25",
            };
            json!({"protocolVersion":protocol,"capabilities":{"tools":{}},"serverInfo":{"name":SERVER_NAME,"version":"1.0.0"}})
        }
        "ping" => json!({}),
        _ if !*initialized => return Some(error(id, -32002, "Initialize before reading status")),
        "tools/list" => tools(),
        "tools/call" => {
            let Some(name) = request.pointer("/params/name").and_then(Value::as_str) else {
                return Some(error(id, -32602, "A tool name is required"));
            };
            let args = request.pointer("/params/arguments").cloned().unwrap_or_else(|| json!({}));
            let answer = if name == LIVE_MEETING_TOOL {
                read_live_meeting.map_or_else(|| Ok(json!({"status":"unavailable"})), |read| live_meeting_call(scope, args, read))
            } else {
                call(scope, screen, name, args)
            };
            match answer {
                Ok(value) => json!({"content":[{"type":"text","text":value.to_string()}],"isError":false}),
                Err(why) => json!({"content":[{"type":"text","text":why}],"isError":true}),
            }
        }
        _ => return Some(error(id, -32601, "Method not found")),
    };
    Some(json!({"jsonrpc":"2.0","id":id,"result":result}))
}

/// Newline-delimited JSON-RPC with bounded allocation. An oversized message is drained
/// through its newline, rejected, and cannot be read as the command that follows it.
pub fn serve(
    scope_path: &Path,
    screen: &dyn crate::screen::ScreenSource,
    reader: impl BufRead,
    writer: impl Write,
) -> io::Result<()> {
    serve_with_meeting(scope_path, screen, None, reader, writer)
}

fn serve_with_meeting(
    scope_path: &Path,
    screen: &dyn crate::screen::ScreenSource,
    read_live_meeting: Option<LiveMeetingRead>,
    mut reader: impl BufRead,
    mut writer: impl Write,
) -> io::Result<()> {
    let mut initialized = false;
    loop {
        let mut frame = Vec::new();
        let mut oversized = false;
        loop {
            let buf = reader.fill_buf()?;
            if buf.is_empty() {
                break;
            }
            let n = buf.iter().position(|b| *b == b'\n').map(|i| i + 1).unwrap_or(buf.len());
            let ends = buf[n - 1] == b'\n';
            if frame.len() + n <= MAX_FRAME_BYTES && !oversized {
                frame.extend_from_slice(&buf[..n]);
            } else {
                oversized = true;
            }
            reader.consume(n);
            if ends {
                break;
            }
        }
        if frame.is_empty() && !oversized {
            break;
        }
        let reply = if oversized {
            Some(error(Value::Null, -32600, "Message too large"))
        } else {
            match serde_json::from_slice::<Value>(&frame) {
                Ok(value) => response(scope_path, screen, read_live_meeting, value, &mut initialized),
                Err(_) => Some(error(Value::Null, -32700, "Invalid JSON")),
            }
        };
        if let Some(reply) = reply {
            serde_json::to_writer(&mut writer, &reply)?;
            writer.write_all(b"\n")?;
            writer.flush()?;
        }
    }
    Ok(())
}

/// Entry point used before the desktop shell initializes. Stdout is exclusively MCP frames.
pub fn run_stdio(scope_path: &Path, screen: &dyn crate::screen::ScreenSource) -> io::Result<()> {
    serve(scope_path, screen, io::stdin().lock(), io::stdout().lock())
}

pub fn run_stdio_with_meeting(scope_path: &Path, screen: &dyn crate::screen::ScreenSource, read_live_meeting: LiveMeetingRead) -> io::Result<()> {
    serve_with_meeting(scope_path, screen, Some(read_live_meeting), io::stdin().lock(), io::stdout().lock())
}

/// Did the child actually load this tool? Read from its own init inventory, never from the
/// fact that the config was accepted — the same rule `assignment_tools::loaded_from_init`
/// follows, and here it matters more than anywhere else: once the front desk's work tools
/// are refused, THIS is the only thing it can see with, and a server that silently failed
/// to connect would produce a Rich who answers "nothing is running" because he cannot look.
pub fn loaded_from_init(init: &Value) -> bool {
    init.get("tools")
        .and_then(Value::as_array)
        .is_some_and(|tools| tools.iter().any(|tool| tool.as_str() == Some(QUALIFIED_LOOK_TOOL)))
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::assignment::{AssignmentKind, Registration};
    use crate::screen::{FakeScreen, ScreenReading, UnknownScreen};

    fn fixture() -> (PathBuf, PathBuf) {
        let root = std::env::temp_dir().join(format!("status-tools-{}", uuid::Uuid::new_v4()));
        std::fs::create_dir_all(&root).unwrap();
        let scope_path = root.join("status.json");
        write_scope(
            &scope_path,
            &StatusToolScope {
                version: 1,
                state_root: root.join("engine-state"),
                entity_id: "depot".into(),
                thread_id: "thread-one".into(),
            },
        )
        .unwrap();
        (root, scope_path)
    }

    #[test]
    fn live_meeting_excerpt_runs_only_for_the_bound_active_rich_turn() {
        let (root, status) = fixture();
        let unavailable = json!({"status":"unavailable"});
        let refused: LiveMeetingRead = |_, _| panic!("an unbound request reached the decoder");
        assert_eq!(live_meeting_call(&status, json!({}), refused).unwrap(), unavailable);
        let app_scope = root.join("app.json");
        let binding = crate::ecs::Binding { entity_id:"depot".into(), thread_id:"thread-one".into(),
            session_id:"rich-session".into(), turn_id:"turn-one".into(), audience:"ceo".into(), revision:1 };
        let zone = crate::meeting_notes::meeting_zone(&root, Some("depot"));
        let dir = zone.join("call");
        std::fs::create_dir_all(&dir).unwrap();
        crate::meeting_notes::write_facts(&dir, &crate::meeting_notes::MeetingFacts {
            entity: Some("depot".into()), thread: Some(binding.thread_id.clone()), ..Default::default()
        }).unwrap();
        let source = crate::meeting_notes::LiveMeetingSource {
            rejoin: None,
            dir, zone: zone.clone(), corpus: root.clone(),
            runtime_bin: None, request_at: 42,
        };
        write_live_meeting(&status, &app_scope, &binding, source).unwrap();
        let status_scope = read_scope(&status).unwrap();
        crate::session_tools::bind(&status, &status_scope, &binding.session_id, "rich", None).unwrap();
        let mut scope = crate::ecs::ToolScope {
            version:1, actions_allowed:false, background_work_allowed:false, closed:None,
            bridge:crate::ecs::EcsBridge { python:root.join("python"), component:root.join("component"), state_root:root.clone() },
            binding, seat:None, replay_of: None, user_instruction:Some(crate::ecs::UserInstruction::with_text("ledger:thread-one:turn-one".into(), "a".repeat(64), None)),
        };
        crate::ecs::write_scope(&app_scope, &scope).unwrap();
        assert_eq!(live_meeting_call(&status, json!({}), refused).unwrap(), unavailable);
        scope.actions_allowed = true;
        crate::ecs::write_scope(&app_scope, &scope).unwrap();
        assert!(live_meeting_call(&status, json!({"request_at":99}), refused).is_err());
        let read = |source: &crate::meeting_notes::LiveMeetingSource, seconds| json!({"status":"available","through":source.request_at,"seconds":seconds});
        assert_eq!(live_meeting_call(&status, json!({"seconds":720}), read).unwrap()["seconds"], 720);
        assert_eq!(live_meeting_call(&status, json!({"seconds":1200}), read).unwrap()["seconds"], 1200);
        assert!(live_meeting_call(&status, json!({"seconds":0}), refused).is_err());
        assert_eq!(live_meeting_call(&status, json!({}), read).unwrap(), json!({"status":"available","through":42,"seconds":60}));
        let changed = serde_json::from_value(json!({"calls":[{
            "id":"call", "title":"Meeting", "starts_at":0, "zone":zone, "notes_ready":false,
            "state":{"state":"filed","home":crate::call_filing::Home::Company("other".into()),"rung":crate::call_filing::Rung::Chose}
        }]})).unwrap();
        crate::call_filing::write_calls(&root, &changed).unwrap();
        assert_eq!(live_meeting_call(&status, json!({}), refused).unwrap(), unavailable);
        crate::call_filing::write_calls(&root, &Default::default()).unwrap();
        scope.binding.turn_id = "later-turn".into();
        crate::ecs::write_scope(&app_scope, &scope).unwrap();
        assert_eq!(live_meeting_call(&status, json!({}), refused).unwrap(), unavailable);
        std::fs::remove_dir_all(root).unwrap();
    }

    fn register(root: &Path, thread: &str, title: &str) -> String {
        register_kind(root, thread, title, AssignmentKind::Task)
    }

    fn register_kind(root: &Path, thread: &str, title: &str, kind: AssignmentKind) -> String {
        assignment::register_kind(
            &root.join("engine-state"),
            &Registration {
                entity_id: "depot".into(),
                thread_id: thread.into(),
                obligation_id: format!("obligation-{}", uuid::Uuid::new_v4()),
                instruction_ledger_ref: format!("ledger:{thread}:turn-7"),
                instruction_sha256: "a".repeat(64),
                title: title.into(),
                repositories: vec![],
                needs_screen: false,
            },
            kind,
        )
        .unwrap()
        .id
    }

    fn show_live(scope: &Path, id: &str) {
        let scope = read_scope(scope).unwrap();
        crate::assignment_activity::publish(&scope, &[crate::assignment_activity::Turn {
            session: "test-provider".into(), started_at: 42,
            cause: crate::assignment_activity::Cause::Input(id.into()),
        }]).unwrap();
    }

    /// The whole of finding 6, in one assertion: the front desk can answer "what is
    /// running", "what is waiting for me" and "what finished" without calling anything
    /// that acts.
    #[test]
    fn the_front_desk_can_see_what_is_running_waiting_and_finished() {
        let (root, scope) = fixture();
        let state = root.join("engine-state");
        let running = register(&root, "thread-one", "landing the three branches");
        let waiting = register(&root, "thread-one", "the pricing review");
        let done = register(&root, "thread-one", "the nightly build");
        assignment::advance(&state, "depot", "thread-one", &running, AssignmentState::Running, "a worker start was recorded").unwrap();
        assignment::advance(&state, "depot", "thread-one", &waiting, AssignmentState::Blocked, "it is ready for you to approve the change to your repository").unwrap();
        assignment::advance(&state, "depot", "thread-one", &done, AssignmentState::Settled, "it finished").unwrap();

        let stale = call(&scope, &UnknownScreen, LOOK_TOOL_NAME, json!({})).unwrap();
        assert!(stale["running"].as_array().unwrap().is_empty(), "{stale}");
        assert_eq!(stale["unreported"][0]["state"], "unknown");
        assert_eq!(stale["unreported"][0]["previous_record"]["state"], "running");
        show_live(&scope, &running);
        let answer = call(&scope, &UnknownScreen, LOOK_TOOL_NAME, json!({})).unwrap();
        let running_rows = answer["running"].as_array().unwrap();
        assert_eq!(running_rows.len(), 1);
        assert_eq!(running_rows[0]["what"], "landing the three branches");
        let waiting_rows = answer["waiting_for_you"].as_array().unwrap();
        assert_eq!(waiting_rows.len(), 1);
        assert_eq!(waiting_rows[0]["what"], "the pricing review");
        assert!(waiting_rows[0]["detail"].as_str().unwrap().contains("approve"));
        let finished_rows = answer["finished"].as_array().unwrap();
        assert_eq!(finished_rows.len(), 1);
        assert_eq!(finished_rows[0]["what"], "the nightly build");
        assert_eq!(answer["omitted"], 0);
        std::fs::remove_dir_all(root).unwrap();
    }

    /// **Waiting for the screen is a heading of its own, and it is NOT `waiting_for_you`** —
    /// the CEO's ruling §56 on the read side.
    ///
    /// The bucket label is what the model reads (Ray's candidate-.7 row 2, in the test below
    /// this one), so the wrong heading is the whole defect: under `waiting_for_you` the front
    /// desk would tell him he has a decision to make about a locked screen, and under
    /// `starting` it would say something is getting under way that is deliberately not.
    ///
    /// **Positive controls in the same test on purpose**, so this cannot pass on a reader that
    /// has quietly stopped classifying anything: a genuinely blocked job is still asserted
    /// under `waiting_for_you`, and a running one still under `running`.
    #[test]
    fn work_waiting_for_the_screen_has_its_own_heading_and_is_not_waiting_for_him() {
        let (root, scope) = fixture();
        let state = root.join("engine-state");
        let screen = register(&root, "thread-one", "the on-screen walk of the nightly");
        let his = register(&root, "thread-one", "the pricing review");
        let running = register(&root, "thread-one", "landing the three branches");
        assignment::advance(
            &state,
            "depot",
            "thread-one",
            &screen,
            AssignmentState::WaitingForScreen,
            crate::screen::says::detail(),
        )
        .unwrap();
        assignment::advance(&state, "depot", "thread-one", &his, AssignmentState::Blocked, "it needs your word")
            .unwrap();
        assignment::advance(&state, "depot", "thread-one", &running, AssignmentState::Running, "the back end took it")
            .unwrap();

        show_live(&scope, &running);
        let answer = call(&scope, &UnknownScreen, LOOK_TOOL_NAME, json!({})).unwrap();

        let screen_rows = answer["waiting_for_the_screen"].as_array().unwrap();
        assert_eq!(screen_rows.len(), 1);
        assert_eq!(screen_rows[0]["what"], "the on-screen walk of the nightly");
        assert!(screen_rows[0]["detail"].as_str().unwrap().contains("screen is locked"));

        // It is NOT in either heading it could have been sorted into by accident.
        let his_rows = answer["waiting_for_you"].as_array().unwrap();
        assert_eq!(his_rows.len(), 1, "the screen wait was put in front of him");
        assert_eq!(his_rows[0]["what"], "the pricing review");
        assert!(answer["starting"].as_array().unwrap().is_empty());
        let running_rows = answer["running"].as_array().unwrap();
        assert_eq!(running_rows.len(), 1);
        assert_eq!(running_rows[0]["what"], "landing the three branches");
        assert!(answer["finished"].as_array().unwrap().is_empty());
        assert_eq!(answer["omitted"], 0);

        assert_eq!(answer["screen_wait_resumes_automatically"], true);
        assert!(answer.get("waiting_for_the_screen_says").is_none());
        let covers = answer["this_answer_covers"].as_str().unwrap();
        assert!(covers.contains("waiting_for_the_screen"), "{covers}");
        assert!(covers.contains("no user response is required"), "{covers}");
        std::fs::remove_dir_all(root).unwrap();
    }

    /// **The one LIVE reading in an answer that is otherwise entirely from disk** — the CEO's
    /// ruling §56's read half, and its three answers kept apart.
    ///
    /// `unknown` is the one that matters: it is not a synonym for `unlocked`, and a front desk
    /// that collapsed them would tell him the screen is fine on a build that cannot see it.
    #[test]
    fn the_status_read_carries_the_screen_as_it_is_now_and_keeps_unknown_apart_from_unlocked() {
        let (root, scope) = fixture();

        let locked = call(&scope, &*FakeScreen::locked(), LOOK_TOOL_NAME, json!({})).unwrap();
        assert_eq!(locked["screen"]["state"], "locked");
        assert_eq!(locked["screen"]["blocks_screen_bound_work"], true);

        let unlocked = call(&scope, &*FakeScreen::unlocked(), LOOK_TOOL_NAME, json!({})).unwrap();
        assert_eq!(unlocked["screen"]["state"], "unlocked");
        assert_eq!(unlocked["screen"]["blocks_screen_bound_work"], false);
        assert_eq!(unlocked["screen"]["display_asleep"], false);

        // **A build that cannot read the screen says so, and it still does not block.**
        let unknown = call(&scope, &UnknownScreen, LOOK_TOOL_NAME, json!({})).unwrap();
        assert_eq!(unknown["screen"]["state"], "unknown");
        assert_ne!(unknown["screen"]["state"], unlocked["screen"]["state"]);
        assert_eq!(unknown["screen"]["blocks_screen_bound_work"], false);
        assert!(unknown["screen"]["display_asleep"].is_null(), "an unestablished axis is null, not false");

        // A sleeping display on an unlocked session is reported and does NOT block — this
        // Mac's 300-second screen-lock delay is why that is a real distinction.
        let asleep = ScreenReading { screen: crate::screen::Screen::Unlocked, display_asleep: Some(true) };
        let dozing = call(&scope, &*FakeScreen::new(asleep), LOOK_TOOL_NAME, json!({})).unwrap();
        assert_eq!(dozing["screen"]["display_asleep"], true);
        assert_eq!(dozing["screen"]["blocks_screen_bound_work"], false);

        // The model is told what `unknown` means, in the answer rather than in a comment.
        let covers = unknown["this_answer_covers"].as_str().unwrap();
        assert!(covers.contains("not the same as unlocked"), "{covers}");
        std::fs::remove_dir_all(root).unwrap();
    }

    /// **A QUESTION IN FLIGHT IS TOLD APART FROM A TASK** — the CEO's ruling §58,
    /// 2026-09-18.
    ///
    /// Without the kind on the row, the front desk reads its own question back under the
    /// heading "running" and tells him a question he asked is a job in progress. The
    /// positive control is in the same test: a real task is still a task, so this cannot
    /// pass by a reader that has stopped classifying anything.
    #[test]
    fn a_question_in_flight_is_not_reported_as_a_job_that_is_running() {
        let (root, scope) = fixture();
        let state = root.join("engine-state");
        let quick = register_kind(&root, "thread-one", "whether the pricing review landed", AssignmentKind::Check);
        let deep = register_kind(&root, "thread-one", "why the nightly is red", AssignmentKind::Investigate);
        let task = register(&root, "thread-one", "landing the three branches");
        for id in [&quick, &deep, &task] {
            assignment::advance(&state, "depot", "thread-one", id, AssignmentState::Running, "The back end has started on it.")
                .unwrap();
        }
        // The screen source the landed §56 slice added: this test is about the kind on the
        // row and says nothing about the screen, so the honest source is the one that
        // establishes nothing.
        for (id, what, kind) in [
            (&quick, "whether the pricing review landed", "check"),
            (&deep, "why the nightly is red", "investigate"),
            (&task, "landing the three branches", "task"),
        ] {
            show_live(&scope, id);
            let answer = call(&scope, &UnknownScreen, LOOK_TOOL_NAME, json!({})).unwrap();
            let running = answer["running"].as_array().unwrap();
            assert_eq!(running.len(), 1);
            assert_eq!(running[0]["what"], what);
            assert_eq!(running[0]["kind"], kind);
        }
        let answer = call(&scope, &UnknownScreen, LOOK_TOOL_NAME, json!({})).unwrap();
        // The model is TOLD what the kind means, in the payload it reads rather than in a
        // tool description it may have summarized — the same rule §55's `say_nothing_else`
        // follows.
        let covers = answer["this_answer_covers"].as_str().unwrap();
        assert!(covers.contains("`check` or `investigate` is a QUESTION"), "{covers}");
        assert!(covers.contains("These kinds describe intent, not a result"), "{covers}");
        assert!(answer.to_string().contains(&quick), "the scoped work identity was lost");
        std::fs::remove_dir_all(root).unwrap();
    }

    /// **Work that has been written down is not work that is running — Ray's candidate-.7
    /// row 2, on the read rather than on the write.**
    ///
    /// All three of `registered`, `preparing` and `running` used to share the `running` key, so
    /// a job the back end had not touched reached the front desk under the heading "running"
    /// and the front desk said so. The row always carried the honest state word; a bucket label
    /// outranks a field the model has to read twice.
    ///
    /// The positive control is in the same test deliberately: a job that really IS running is
    /// asserted to be under `running`, so this cannot pass by a reader that has simply stopped
    /// reporting anything as running.
    #[test]
    fn work_that_is_only_written_down_reads_as_starting_and_never_as_running() {
        let (root, scope) = fixture();
        let state = root.join("engine-state");
        let written = register(&root, "thread-one", "landing the three branches");
        let opening = register(&root, "thread-one", "the pricing review");
        let truly = register(&root, "thread-one", "the nightly build");
        // `registered` is left as `register` wrote it — untouched, which is the case that was
        // wrong. The other two are advanced.
        assignment::advance(&state, "depot", "thread-one", &opening, AssignmentState::Preparing, "Opening the work connection.").unwrap();
        assignment::advance(&state, "depot", "thread-one", &truly, AssignmentState::Running, "The back end has started on it.").unwrap();
        show_live(&scope, &truly);

        let answer = call(&scope, &UnknownScreen, LOOK_TOOL_NAME, json!({})).unwrap();
        let starting: Vec<&str> =
            answer["starting"].as_array().unwrap().iter().map(|r| r["what"].as_str().unwrap()).collect();
        assert_eq!(starting, ["landing the three branches"]);
        assert_eq!(answer["unreported"][0]["what"], "the pricing review");
        // Positive control: the one job the back end has actually taken up.
        let running = answer["running"].as_array().unwrap();
        assert_eq!(running.len(), 1, "{running:?}");
        assert_eq!(running[0]["what"], "the nightly build");
        assert_eq!(running[0]["state"], "running");
        // Nothing was dropped on the way: the two sections together are still `is_open`.
        assert_eq!(answer["omitted"], 0);
        assert!(answer["waiting_for_you"].as_array().unwrap().is_empty());
        assert!(answer["finished"].as_array().unwrap().is_empty());
        // And the model is told what the distinction means where it will actually read it.
        let covers = answer["this_answer_covers"].as_str().unwrap();
        assert!(covers.contains("These kinds describe intent, not a result"), "{covers}");
        // The assignment written down but untouched is the one Ray's walk mislabeled.
        let row = assignment::read(&state, "depot", "thread-one", &written).unwrap();
        assert_eq!(row.state, AssignmentState::Registered);
        std::fs::remove_dir_all(root).unwrap();
    }

    /// **It answers about this conversation and no other**, and the positive control is in
    /// the same test so a passing negative cannot be a reader that returns nothing at all.
    #[test]
    fn another_conversations_work_is_not_in_this_conversations_answer() {
        let (root, scope) = fixture();
        register(&root, "thread-two", "the other conversation's job");
        let answer = call(&scope, &UnknownScreen, LOOK_TOOL_NAME, json!({})).unwrap();
        for part in ["starting", "running", "waiting_for_you", "finished"] {
            assert!(answer[part].as_array().unwrap().is_empty(), "thread-two leaked into {part}");
        }
        // Positive control: the same register, read under thread-two's own scope, has it.
        let other = root.join("status-two.json");
        write_scope(
            &other,
            &StatusToolScope {
                version: 1,
                state_root: root.join("engine-state"),
                entity_id: "depot".into(),
                thread_id: "thread-two".into(),
            },
        )
        .unwrap();
        let theirs = call(&other, &UnknownScreen, LOOK_TOOL_NAME, json!({})).unwrap();
        // `starting`, not `running`: it was registered and never advanced, and those are now
        // two different answers — see the bucket comment in `call`.
        assert_eq!(theirs["starting"].as_array().unwrap()[0]["what"], "the other conversation's job");
        assert!(theirs["running"].as_array().unwrap().is_empty());
        std::fs::remove_dir_all(root).unwrap();
    }

    /// **It cannot be pointed anywhere, and it cannot be made to act.** Every redirection
    /// field and every verb is refused outright rather than ignored.
    #[test]
    fn work_read_takes_no_arguments_and_peer_tools_keep_their_own_contracts() {
        let (root, scope) = fixture();
        for sneaky in [
            json!({"thread_id": "thread-two"}),
            json!({"entity_id": "other"}),
            json!({"state_root": "/tmp"}),
        ] {
            assert!(call(&scope, &UnknownScreen, LOOK_TOOL_NAME, sneaky).is_err());
        }
        for verb in ["stop", "approve", "decline", "retry", "prepare", "integrate", "record"] {
            assert!(call(&scope, &UnknownScreen, verb, json!({})).is_err(), "{verb} was answered by the status server");
        }
        // Positive control: the plain call answers.
        assert!(call(&scope, &UnknownScreen, LOOK_TOOL_NAME, json!({})).is_ok());
        // Direct session reads are read-only; peer send has a separate host-bound contract.
        let listed = tools();
        let listed = listed["tools"].as_array().unwrap();
        let read_only = [crate::vision::form::TOOL, crate::control_guide::MARK,crate::control_guide::TOOL, crate::system_resources::TOOL, crate::suite_memory::TOOL, LOOK_TOOL_NAME, LIVE_MEETING_TOOL, "sessions", "transcript"];
        let peer_tools = ["send", "delegate", crate::codex_bridge::TOOL];
        // Rich's two call-filing tools act through the app; the company and conversation they
        // act in are the host's, never an argument.
        let call_tools = [crate::call_filing::FILE_CALL_TOOL, crate::call_filing::CALL_RULE_TOOL, crate::brief_changes::TOOL];
        assert_eq!(listed.len(), read_only.len() + peer_tools.len() + call_tools.len());
        for name in call_tools {
            let tool = listed.iter().find(|tool| tool["name"] == name).unwrap();
            assert_eq!(tool["inputSchema"]["additionalProperties"], false, "{name}");
            for identity in ["entity_id", "thread_id", "state_root"] {
                assert!(tool["inputSchema"]["properties"].get(identity).is_none(), "{name}: {identity} must remain host-owned");
            }
        }
        for name in read_only {
            let tool=listed.iter().find(|tool|tool["name"]==name).unwrap();
            assert_eq!(tool["annotations"]["readOnlyHint"],true,"{name}");
        }
        for name in peer_tools {
            assert!(listed.iter().any(|tool|tool["name"]==name),"{name}");
        }
        let channel=listed.iter().find(|tool|tool["name"]==crate::codex_bridge::TOOL).unwrap();
        assert_eq!(channel["inputSchema"]["additionalProperties"],false);
        for identity in ["entity_id", "thread_id", "state_root"] {
            assert!(channel["inputSchema"]["properties"].get(identity).is_none(),"{identity} must remain host-owned");
        }
        assert!(call(&scope,&UnknownScreen,"delegate",json!({"text":"hello","from":"stu"})).is_err());
        assert!(call(&scope,&UnknownScreen,"send",json!({"text":"hello","from":"stu"})).is_err());
        std::fs::remove_dir_all(root).unwrap();
    }

    #[test]
    fn show_control_requires_the_bound_conversation_with_an_instruction() {
        let (root,path) = fixture();
        let scope = read_scope(&path).unwrap();
        let show = || call(&path,&UnknownScreen,crate::control_guide::TOOL,json!({"id":"richscribe-automatic-cleanup"}));
        assert!(show().is_err());
        crate::session_tools::bind(&path,&scope,"rich-one","rich",None).unwrap();
        assert!(show().is_err());
        let order = crate::ecs::UserInstruction::with_text("ledger:thread-one:turn".into(),"a".repeat(64),Some("where"));
        crate::session_tools::bind(&path,&scope,"rich-one","rich",Some(order)).unwrap();
        let mut row=json!({"event":"PromptReceived","turn_id":"turn","entity_id":"depot","thread_id":"thread-one","source":"text"});
        let ledger=root.join("conversation-ledger.jsonl");
        std::fs::write(&ledger,row.to_string()).unwrap();
        assert_eq!(show().unwrap()["setting_path"],"Settings > RichScribe > More options > Clean up automatically");
        row["client_id"]=json!("phone-1");
        std::fs::write(ledger,row.to_string()).unwrap();
        assert!(show().is_err());
        std::fs::remove_dir_all(root).unwrap();
    }

    #[test]
    fn resource_read_needs_a_scope_but_no_mutation_grant_and_refuses_arguments() {
        let (root,scope)=fixture();
        let value=call(&scope,&UnknownScreen,crate::system_resources::TOOL,json!({})).unwrap();
        assert_eq!(value["status"],"unavailable");
        assert!(value["current"].is_null());
        assert!(call(&scope,&UnknownScreen,crate::system_resources::TOOL,json!({"state_root":"elsewhere"})).is_err());
        std::fs::remove_file(&scope).unwrap();
        assert!(call(&scope,&UnknownScreen,crate::system_resources::TOOL,json!({})).is_err());
        std::fs::remove_dir_all(root).unwrap();
    }

    #[test]
    fn stu_stop_context_follows_the_durable_stop_and_keeps_other_jobs_separate() {
        let (root, path) = fixture();
        let scope = read_scope(&path).unwrap();
        let stopped = register(&root, "thread-one", "First job");
        let active = register(&root, "thread-one", "Other job");
        let other = register(&root, "thread-two", "Elsewhere");
        assignment::record_user_stop(&scope.state_root, "depot", "thread-two", &other).unwrap();
        assert!(stu_stop_context(&scope).is_empty());
        let row = assignment::record_user_stop(&scope.state_root, "depot", "thread-one", &stopped).unwrap();
        let again = register(&root, "thread-one", "First job");
        let context = stu_stop_context(&scope);
        let facts: Value = serde_json::from_str(context.lines().last().unwrap()).unwrap();
        let jobs = facts["user_stops_and_subsequent_assignments"].as_array().unwrap();
        let job = |id: &str| jobs.iter().find(|entry| entry["assignment_id"] == id).unwrap();
        assert_eq!(job(&stopped)["stopped_at_ms"], row.user_stop_requested_at_ms.unwrap());
        assert_eq!(job(&stopped)["obligation_id"], row.obligation_id);
        assert_eq!(job(&again)["title"], job(&stopped)["title"]);
        assert!(job(&again)["stopped_at_ms"].is_null());
        assert!(!context.contains(&other));
        assert!(jobs.iter().filter(|item| !item["stopped_at_ms"].is_null()).all(|item| item["assignment_id"] == stopped));
        assert!(assignment::read(&scope.state_root, "depot", "thread-one", &active).unwrap().accepts_input());
        std::fs::remove_dir_all(root).unwrap();
    }

    /// A result he has already been told is marked as such, so the front desk can answer
    /// "what finished" without telling him the same thing twice as though it were new —
    /// and an undelivered one is still visible, which is the half of finding 6 about a
    /// result that reached his screen while Rich never heard of it.
    #[test]
    fn a_result_says_whether_he_has_already_been_told() {
        let (root, scope) = fixture();
        let state = root.join("engine-state");
        let id = register(&root, "thread-one", "the pricing review");
        assignment::raise_notice(
            &state,
            "depot",
            "thread-one",
            &id,
            assignment::NoticeKind::Settled,
            &assignment::says::settled("the pricing review", "It landed on cc/pricing in depot."),
        )
        .unwrap();
        let before = call(&scope, &UnknownScreen, LOOK_TOOL_NAME, json!({})).unwrap();
        // The row is under `starting`: registered, never advanced. A notice is visible wherever
        // its assignment sits, which is the half of finding 6 this test is about.
        let notices = before["starting"][0]["notices"].as_array().unwrap();
        assert_eq!(notices.len(), 1);
        assert_eq!(notices[0]["already_told_him"], false);
        assert!(notices[0]["say"].as_str().unwrap().contains("the pricing review"));
        // Delivery marks it, and the same read then says so.
        assignment::take_pending_notices(&state, "depot", "thread-one").unwrap();
        let after = call(&scope, &UnknownScreen, LOOK_TOOL_NAME, json!({})).unwrap();
        assert_eq!(after["starting"][0]["notices"][0]["already_told_him"], true);
        std::fs::remove_dir_all(root).unwrap();
    }

    #[test]
    fn work_facts_expose_real_scoped_ids_for_independent_stu() {
        let (root, scope) = fixture();
        let id = register(&root, "thread-one", "landing the three branches");
        let rows = assignment::read_all(&root.join("engine-state"), "depot", "thread-one").unwrap();
        let answer = call(&scope, &UnknownScreen, LOOK_TOOL_NAME, json!({})).unwrap();
        assert_eq!(answer["starting"][0]["assignment_id"],id);
        assert_eq!(answer["starting"][0]["obligation_id"],rows[0].obligation_id);
        assert_eq!(answer["starting"][0]["instruction_ledger_ref"],rows[0].instruction_ledger_ref);
        assert_eq!(answer["starting"][0]["what"],"landing the three branches");
        std::fs::remove_dir_all(root).unwrap();
    }

    /// A missing or damaged scope answers with a refusal, never with an empty record —
    /// "there is nothing running" and "I could not look" are different sentences and the
    /// front desk must never say the first when it means the second.
    #[test]
    fn a_missing_or_damaged_scope_refuses_rather_than_reporting_an_empty_record() {
        let root = std::env::temp_dir().join(format!("status-tools-{}", uuid::Uuid::new_v4()));
        std::fs::create_dir_all(&root).unwrap();
        let absent = root.join("nothing.json");
        let refused = call(&absent, &UnknownScreen, LOOK_TOOL_NAME, json!({})).unwrap_err();
        assert!(refused.contains("Nothing was read.") || refused.contains("has not opened"));
        let damaged = root.join("damaged.json");
        std::fs::write(&damaged, "{\"version\":").unwrap();
        assert!(call(&damaged, &UnknownScreen, LOOK_TOOL_NAME, json!({})).is_err());
        let relative = root.join("relative.json");
        std::fs::write(
            &relative,
            json!({"version":1,"state_root":"engine-state","entity_id":"depot","thread_id":"thread-one"})
                .to_string(),
        )
        .unwrap();
        assert!(call(&relative, &UnknownScreen, LOOK_TOOL_NAME, json!({})).is_err());
        // Positive control: a good scope over an EMPTY register answers, and says empty.
        let good = root.join("good.json");
        write_scope(
            &good,
            &StatusToolScope {
                version: 1,
                state_root: root.join("engine-state"),
                entity_id: "depot".into(),
                thread_id: "thread-one".into(),
            },
        )
        .unwrap();
        let answer = call(&good, &UnknownScreen, LOOK_TOOL_NAME, json!({})).unwrap();
        assert!(answer["running"].as_array().unwrap().is_empty());
        std::fs::remove_dir_all(root).unwrap();
    }

    /// The readiness verdict is a fact from the child, not from the config being accepted.
    #[test]
    fn the_status_tool_is_only_loaded_when_the_child_says_it_is() {
        assert!(loaded_from_init(&json!({"tools":[QUALIFIED_LOOK_TOOL]})));
        assert!(!loaded_from_init(&json!({"tools":["mcp__richos_assignments__record"]})));
        assert!(!loaded_from_init(&json!({})));
        assert!(!loaded_from_init(&json!({"tools":"background_work"})));
    }

    /// The transport: initialize gates everything, an oversized frame cannot be read as
    /// the command behind it, and a tool call reaches `call`.
    #[test]
    fn the_status_stdio_transport_gates_on_initialize_and_bounds_a_frame() {
        let (root, scope) = fixture();
        register(&root, "thread-one", "landing the three branches");
        let mut input = String::new();
        input.push_str(&json!({"jsonrpc":"2.0","id":1,"method":"tools/list"}).to_string());
        input.push('\n');
        input.push_str(&json!({"jsonrpc":"2.0","id":2,"method":"initialize","params":{}}).to_string());
        input.push('\n');
        input.push_str(&json!({"jsonrpc":"2.0","id":3,"method":"tools/call","params":{"name":LOOK_TOOL_NAME,"arguments":{}}}).to_string());
        input.push('\n');
        input.push_str(&format!("{}\n", "x".repeat(MAX_FRAME_BYTES + 10)));
        input.push_str(&json!({"jsonrpc":"2.0","id":4,"method":"ping"}).to_string());
        input.push('\n');
        let mut out = Vec::new();
        serve(&scope, &UnknownScreen, io::Cursor::new(input.into_bytes()), &mut out).unwrap();
        let replies: Vec<Value> = String::from_utf8(out)
            .unwrap()
            .lines()
            .map(|line| serde_json::from_str(line).unwrap())
            .collect();
        assert_eq!(replies[0]["error"]["code"], -32002, "tools/list ran before initialize");
        assert_eq!(replies[1]["result"]["serverInfo"]["name"], SERVER_NAME);
        assert_eq!(replies[2]["result"]["isError"], false);
        assert!(replies[2]["result"]["content"][0]["text"].as_str().unwrap().contains("landing the three branches"));
        assert_eq!(replies[3]["error"]["code"], -32600);
        assert_eq!(replies[4]["id"], 4);
        std::fs::remove_dir_all(root).unwrap();
    }
}
