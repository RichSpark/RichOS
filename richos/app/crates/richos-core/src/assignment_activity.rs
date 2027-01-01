//! A current display of assignment work, derived from the provider and the work receipts.
use crate::app_cleanup::{process_start, ProcessStart};
use crate::assignment::{Assignment, AssignmentState};
use crate::status_tools::StatusToolScope;
use crate::work_status::{self, Receipts};
use serde::{Deserialize, Serialize};
use std::collections::{HashMap, HashSet};
use std::path::{Path, PathBuf};

#[derive(Clone, Debug, PartialEq, Eq, Serialize, Deserialize)]
pub(crate) enum Cause {
    Input(String),
    WorkerResult(Vec<String>),
    Monitor(Vec<String>),
}

#[derive(Clone, Debug, PartialEq, Eq, Serialize, Deserialize)]
pub(crate) struct Turn {
    pub session: String,
    pub started_at: u64,
    pub cause: Cause,
}

#[derive(Serialize, Deserialize)]
struct PublishedTurns {
    owner: u32,
    owner_start: String,
    turns: Vec<PublishedTurn>,
}

#[derive(Serialize, Deserialize)]
struct PublishedTurn {
    supervised: bool,
    turn: Turn,
}

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub struct Display {
    pub state: Option<AssignmentState>,
    pub working_since: Option<u64>,
}

fn path(scope: &StatusToolScope) -> Result<PathBuf, String> {
    Ok(crate::session_tools::inbox(scope, "stu")?.with_file_name("assignment-activity.observation"))
}

pub(crate) fn publish(scope: &StatusToolScope, turns: &[Turn]) -> Result<(), String> {
    let path = path(scope)?;
    if turns.is_empty() {
        return std::fs::remove_file(path).or_else(|error| {
            if error.kind() == std::io::ErrorKind::NotFound { Ok(()) } else { Err(error) }
        }).map_err(|error| error.to_string());
    }
    let owner = std::process::id();
    let ProcessStart::Running(owner_start) = process_start(owner) else {
        return Err("Could not verify the work host process.".into());
    };
    let turns = turns.iter().map(|turn| PublishedTurn {
        supervised: crate::lease_commands::LiveLeases::process().contains(&turn.session),
        turn: turn.clone(),
    }).collect();
    crate::quota::atomic_write(&path, &PublishedTurns { owner, owner_start, turns })
        .map_err(|error| error.to_string())
}

fn valid_session(session: &str) -> bool {
    !session.is_empty() && session.len() <= 128
        && session.bytes().all(|b| b.is_ascii_alphanumeric() || matches!(b, b'-' | b'_'))
}

fn verified_lease(state: &Path, session: &str, owner: u32) -> bool {
    if !valid_session(session) {
        return false;
    }
    let path = crate::lease_commands::state_path(state, session);
    let Some(value) = bounded_json::<serde_json::Value>(&path) else { return false };
    value["owner"].as_u64() == Some(owner.into())
        && value["ended"] == false
        && value["provider"].as_u64().and_then(|pid| u32::try_from(pid).ok())
            .is_some_and(|pid| pid > 0 && matches!(process_start(pid), ProcessStart::Running(_)))
}

fn bounded_json<T: serde::de::DeserializeOwned>(path: &Path) -> Option<T> {
    let metadata = std::fs::symlink_metadata(path).ok()?;
    if !metadata.is_file() || metadata.len() > 128 * 1024 {
        return None;
    }
    serde_json::from_slice(&std::fs::read(path).ok()?).ok()
}

pub(crate) fn current_turns(scope: &StatusToolScope) -> Option<Vec<Turn>> {
    let saved: PublishedTurns = bounded_json(&path(scope).ok()?)?;
    if !matches!(process_start(saved.owner), ProcessStart::Running(now) if now == saved.owner_start) {
        return None;
    }
    Some(saved.turns.into_iter()
        .filter(|entry| !entry.supervised || verified_lease(&scope.state_root, &entry.turn.session, saved.owner))
        .map(|entry| entry.turn).collect())
}

fn provider_running(scope: &StatusToolScope, session: &str, hosted: &[String]) -> bool {
    if hosted.iter().any(|id| id == session) {
        return true;
    }
    let state = &scope.state_root;
    let recorded = work_status::session_record(state, &scope.entity_id, &scope.thread_id, session)
        .ok().flatten()
        .filter(|record| !record.ended)
        .and_then(|record| record.process)
        .is_some_and(|(pid, start)| matches!(process_start(pid), ProcessStart::Running(now) if now == start));
    recorded || (valid_session(session) && bounded_json::<serde_json::Value>(
        &crate::lease_commands::state_path(state, session),
    ).and_then(|v| v["owner"].as_u64())
        .and_then(|pid| u32::try_from(pid).ok())
        .is_some_and(|owner| verified_lease(state, session, owner)))
}

/// The read-only status tool runs in its own process. It reads the same projection
/// using the host's process-checked turn observation.
pub(crate) fn read(scope: &StatusToolScope, rows: &[Assignment]) -> Vec<Display> {
    static INDEX: std::sync::Mutex<Option<work_status::ReceiptIndex>> = std::sync::Mutex::new(None);
    let turns = current_turns(scope).unwrap_or_default();
    let receipts = INDEX.lock().unwrap().get_or_insert_with(Default::default)
        .launches(&scope.state_root, &scope.entity_id, &scope.thread_id).ok();
    project(scope, rows, receipts.as_ref(), &[], &turns, &HashSet::new())
}

/// The app and its reviewer use the same UTC process-start identity. Never trust
/// a saved lock, a reused PID or a receipt for a different teammate.
fn live_pid(record: &serde_json::Value, field: &str, start: Option<&str>) -> bool {
    let Some(pid) = record[field].as_u64().and_then(|n| u32::try_from(n).ok()) else { return false };
    matches!(process_start(pid), ProcessStart::Running(found) if start.is_none_or(|s| found == s))
}

// A revision keeps the first writer's work key. Both the running review and the
// verdict name the current writer and session, even across a change of account.
fn same_writer(record: &serde_json::Value, session: &str, name: &str) -> bool {
    record["session"] == session && record["name"] == name
        && record["work"].as_str().is_some_and(|work| work.starts_with("teammate:"))
}

fn last_handover(root: &Path, session: &str, name: &str) -> Option<f64> {
    use std::io::{Read, Seek, SeekFrom};
    let path = root.join("attempts.jsonl");
    if !path.symlink_metadata().ok()?.is_file() { return None; }
    let mut file = std::fs::File::open(path).ok()?;
    let offset = file.metadata().ok()?.len().saturating_sub(64 * 1024);
    file.seek(SeekFrom::Start(offset)).ok()?;
    let mut tail = Vec::new();
    file.take(64 * 1024).read_to_end(&mut tail).ok()?;
    tail.split(|b| *b == b'\n').rev().find_map(|line| {
        let row: serde_json::Value = serde_json::from_slice(line).ok()?;
        (same_writer(&row, session, name) && row["trigger"] == "handover" && row["outcome"] == "verdict")
            .then(|| row["ended_at"].as_f64()).flatten()
    })
}

/// The review and stall monitors each look once a minute. Bridge the transfer only
/// until the receiving monitor has looked. Bound even a stuck monitor's snapshot.
fn awaiting_look(sent: f64, looked: f64, now: f64) -> bool {
    looked < sent && sent <= now && now - sent <= 120.0
}

fn review_active(scope: &StatusToolScope, row: &Assignment, session: &str, name: &str) -> bool {
    use serde_json::Value;
    use sha2::{Digest, Sha256};
    if !valid_session(session) || !valid_session(name) { return false; }
    let state = &scope.state_root;
    let root = crate::review_watch::state_dir(state);
    let key = format!("{session}--{name}");
    let now = crate::util::now_millis() as f64 / 1000.0;
    let watcher = || bounded_json::<Value>(&root.join("host-child-app.json"))
        .filter(|owner| owner["mode"] == "app" && live_pid(owner, "pid", None));
    let last_look = || bounded_json::<Value>(&root.join("sessions/app/told.json"))
        .and_then(|r| r["last_look"].as_f64());
    if let Ok(entries) = std::fs::read_dir(root.join("locks")) {
        for file in entries.flatten().take(1024) {
            if file.path().extension().is_none_or(|ext| ext != "lock") { continue; }
            let Some(lock) = bounded_json::<Value>(&file.path()) else { continue };
            if !same_writer(&lock, session, name) { continue; }
            if lock["pid_start"].as_str().is_some_and(|start| live_pid(&lock, "pid", Some(start))) {
                return true;
            }
            // A reviewer can exit between polls. Its live parent still owns the
            // handover until the first poll that collects the verdict.
            if watcher().is_some_and(|owner| owner["pid"] == lock["watcher"])
                && last_look().is_some_and(|at| now >= at && now - at <= 120.0) {
                return true;
            }
        }
    }
    let waiting = || crate::questions::Store::new(state).list(&scope.entity_id, &scope.thread_id)
        .is_ok_and(|questions| questions.iter().any(|q| q.state == crate::questions::State::Open
            && q.obligation_id.as_ref() == Some(&row.obligation_id)));
    // Saved notices and handovers from a prior launch stay quiet until this
    // conversation opens for work. Use the review monitor's own open-chat record.
    let gate = state.join("turn-gate.json");
    if gate.exists() && !bounded_json::<Value>(&gate).is_some_and(|gate|
        gate["open"].as_array().is_some_and(|rows| rows.iter().any(|chat|
            chat["entity_id"] == scope.entity_id && chat["thread_id"] == scope.thread_id))) {
        return false;
    }
    if crate::session_tools::notice_waiting(scope, name) {
        return true;
    }
    if let Some(ended) = last_handover(&root, session, name) {
        let monitor = state.join("stall-watch").join(session).join("monitor.json");
        return bounded_json::<Value>(&monitor).is_some_and(|m| m["session"] == session
            && m["last_look"].as_f64().is_some_and(|at| awaiting_look(ended, at, now))
            && live_pid(&m, "pid", None) && !waiting());
    }
    // Before the first scan the worker must have actually handed in a changed
    // checkout. An empty run, discarded work or a request for the owner's decision
    // cannot become an indefinite job just because a session is still connected.
    let Ok(identity) = serde_json::to_vec(&[&scope.entity_id, &scope.thread_id]) else { return false };
    let partition = format!("{:x}", Sha256::digest(identity));
    let path = state.join("workspaces").join(partition).join("agents").join(format!("{key}.json"));
    let Some(agent) = bounded_json::<Value>(&path) else { return false };
    agent["key"] == key && agent["session_id"] == session && agent["disposition"].is_null()
        && agent["end"]["signal"] == "SubagentStop"
        && agent["end"]["at"].as_f64().zip(last_look()).is_some_and(|(end, at)| awaiting_look(end, at, now))
        && agent["workspaces"].as_array().is_some_and(|spaces| spaces.iter().any(|w|
            w["kind"] == "cc" && w["proof_report"]["head"].as_str().zip(w["start"].as_str())
                .is_some_and(|(head, base)| !head.is_empty() && head != base)))
        && watcher().is_some() && !waiting()
}

/// Whether `turn` works on this job.
pub(crate) fn serves(turn: &Turn, row: &Assignment, launches: Option<&work_status::Launches>) -> bool {
    let state = row.reported_state();
    match &turn.cause {
        Cause::Input(id) => id == &row.id,
        Cause::Monitor(names) => state != Some(AssignmentState::Blocked)
            && launches.is_some_and(|l| l.workers.iter().any(|(session, name, _)|
                session == &turn.session && names.contains(name))),
        Cause::WorkerResult(tasks) => state != Some(AssignmentState::Blocked)
            && launches.is_some_and(|launches| launches.tasks.iter()
                .any(|(session, id)| session == &turn.session && tasks.contains(id))),
    }
}

/// The job-specific evidence shared by the chat, status tool, Quit and updater.
pub(crate) fn active_since(scope: &StatusToolScope, row: &Assignment, launches: Option<&work_status::Launches>, turns: &[Turn]) -> Option<u64> {
    let state = row.reported_state();
    turns.iter().filter(|turn| serves(turn, row, launches)).map(|turn| turn.started_at).min().or_else(|| {
        // The reviewer belongs to the app. A provider switch cannot end it.
        (state != Some(AssignmentState::Blocked) && launches?.workers.iter().any(|(session, name, open)|
            *open && review_active(scope, row, session, name))).then_some(row.updated_at_ms)
    })
}

/// Current activity is attributed to the assignment whose handoff, command or worker result
/// is being handled, or whose named helper is running. An open record preserves history and
/// keeps its recovery path available when current activity cannot be confirmed.
pub(crate) fn project(
    scope: &StatusToolScope,
    rows: &[Assignment],
    receipts: Option<&Receipts>,
    hosted: &[String],
    turns: &[Turn],
    command_jobs: &HashSet<&str>,
) -> Vec<Display> {
    let mut agents: HashMap<&str, HashSet<String>> = HashMap::new();
    rows.iter().map(|row| {
        let state = row.reported_state();
        let inactive = Display { state, working_since: None };
        if !matches!(state, Some(AssignmentState::Registered | AssignmentState::Preparing | AssignmentState::Running | AssignmentState::Blocked)) {
            return inactive;
        }
        let launches = receipts.and_then(|r| r.by_obligation.get(&row.obligation_id));
        let turn_start = active_since(scope, row, launches, turns);
        if state == Some(AssignmentState::Blocked) && turn_start.is_none() {
            return inactive;
        }
        let mut worker_running = || launches.is_some_and(|launches| launches.unresolved.iter()
            .any(|(session, agent)| {
                let Some(agent) = agent else { return false };
                agents.entry(session).or_insert_with(|| {
                    if !provider_running(scope, session, hosted) { return HashSet::new(); }
                    crate::app_workers::status(&scope.state_root, Some(session)).items.into_iter()
                        .filter(|item| item.state == "active")
                        .filter_map(|item| item.agent_id)
                        .collect()
                }).contains(agent)
            }));
        match turn_start.or_else(|| (command_jobs.contains(row.id.as_str()) || worker_running()).then_some(row.updated_at_ms)) {
            Some(start) => Display { state: Some(AssignmentState::Running), working_since: Some(start) },
            None if state == Some(AssignmentState::Registered) => inactive,
            None => Display { state: Some(AssignmentState::Unknown), working_since: None },
        }
    }).collect()
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn a_published_turn_stops_counting_when_its_supervised_provider_exits() {
        let root = std::env::temp_dir().join(format!("assignment-activity-{}", uuid::Uuid::new_v4()));
        let scope = StatusToolScope {
            version: 1, state_root: root.clone(),
            entity_id: "depot".into(), thread_id: "thread-one".into(),
        };
        let owner = std::process::id();
        let ProcessStart::Running(owner_start) = process_start(owner) else {
            panic!("could not identify the test process");
        };
        let turn = Turn { session: "stu".into(), started_at: 42, cause: Cause::Input("job".into()) };
        crate::quota::atomic_write(&path(&scope).unwrap(), &PublishedTurns {
            owner, owner_start, turns: vec![PublishedTurn { supervised: true, turn: turn.clone() }],
        }).unwrap();
        let lease = crate::lease_commands::state_path(&root, "stu");
        let record = |ended| serde_json::json!({"owner":owner,"provider":owner,"ended":ended});
        assert_eq!(current_turns(&scope), Some(vec![]));
        crate::quota::atomic_write(&lease, &record(false)).unwrap();
        assert_eq!(current_turns(&scope), Some(vec![turn]));
        crate::quota::atomic_write(&lease, &record(true)).unwrap();
        assert_eq!(current_turns(&scope), Some(vec![]));
        std::fs::remove_dir_all(root).unwrap();
    }
}
