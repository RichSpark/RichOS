//! Local chat-list facts, scoped by the same thread binding as its conversation.
use crate::{AppState, NavigationTree, ThreadRow};
use richos_core::{
    assignment::{self, AssignmentState, NoticeKind},
    git_name,
    ledger::{AttentionTier, GroupedThreadHistory, Source, TurnState},
    questions::{Question, State},
    quota::{self, holds::Hold},
    read_view::SpineView,
    util::now_millis,
};
use serde::{Deserialize, Serialize};
use std::collections::HashMap;
use tauri::{AppHandle, Emitter, Listener, Manager};

#[derive(Clone, Default, Debug, PartialEq, Serialize, Deserialize)]
#[serde(default)]
pub(crate) struct Preferences {
    pub seen_at: Option<u64>,
    pub unread: bool,
    pub later: Option<Later>,
    pub back_at: Option<u64>,
    pub archived_at: Option<u64>,
}

#[derive(Clone, Debug, PartialEq, Serialize, Deserialize)]
pub(crate) struct Later {
    pub since: u64,
    pub until: u64,
}

#[derive(Clone, Default, Debug, Serialize)]
pub(crate) struct Facts {
    pub question_count: usize,
    pub waiting_since: Option<u64>,
    pub question_at: Option<u64>,
    pub stopped_at: Option<u64>,
    pub failure_at: Option<u64>,
    pub working_since: Option<u64>,
    pub paused: bool,
    pub balance_pause: Option<quota::credits::BalancePause>,
    /// Paused because the app's end cut its work off: it continues when he writes here, not
    /// when usage is available.
    pub cut_off: bool,
    pub team_working: bool,
    pub recovering: bool,
    #[serde(skip)]
    unconfirmed_assignments: bool,
    pub resume_at: Option<u64>,
    pub result_at: Option<u64>,
    pub long_finish_at: Option<u64>,
    pub input_at: Option<u64>,
    pub detail: Option<String>,
}

#[derive(Default, Serialize)]
pub(crate) struct Row {
    #[serde(flatten)]
    pub facts: Facts,
    pub seen_at: u64,
    pub unread: bool,
    pub later_until: Option<u64>,
    pub back_at: Option<u64>,
    pub technical: bool,
}

fn latest(slot: &mut Option<u64>, at: u64) {
    *slot = Some(slot.map_or(at, |before| before.max(at)));
}

fn earliest(slot: &mut Option<u64>, at: u64) {
    *slot = Some(slot.map_or(at, |before| before.min(at)));
}

/// What the chat row says while work the app's end cut off is paused (`turn_gate` `cut_off`,
/// the `cut-off-by-app-end` interruption): nothing runs until he writes there.
const CUT_OFF_DETAIL: &str = "Continues when you write";

// The first save has one card for the whole app, stored outside the team question store.
// Read it once per snapshot. The ask remains on disk after either answer.
fn open_git_name(root: &std::path::Path) -> Option<git_name::Asked> {
    git_name::asked(root).filter(|_| git_name::choice(root).is_none())
}

impl Facts {
    fn include_first_save(&mut self, asked: Option<&git_name::Asked>, entity: &str, thread: &str) {
        if let Some(card) = asked.filter(|a| a.entity_id == entity && a.thread_id == thread) {
            self.question_count += 1;
            earliest(&mut self.waiting_since, card.at_ms);
            latest(&mut self.question_at, card.at_ms);
        }
    }
}

#[allow(clippy::too_many_arguments)]
fn facts(
    history: &GroupedThreadHistory<'_>,
    state_root: &std::path::Path,
    work: &richos_core::work_host::WorkHost,
    gate: &richos_core::turn_gate::TurnGate,
    row: &ThreadRow,
    questions: &[Question],
    first_save: Option<&git_name::Asked>,
    holds: &[Hold],
    reset: Option<(u64, &'static str)>,
) -> Facts {
    let mut result = Facts::default();
    let Some(entity) = &row.entity_id else {
        return result;
    };
    let turns = history.turns_for(&row.id);
    let mut team_since = None;
    // Stu's words Rich is still answering: a finished job's result is on its way to the user.
    let mut report_since = history.pending_report_since(&row.id);
    let mut reports = Vec::new();
    let mut newest_progress = 0;
    let mut stop_detail = None;
    let mut stopped_independently = false;
    let mut work_detail = None;
    // The team's input the app's end cut off, held by the one rule until he acts here.
    let mut cut_off = gate.cut_off(&row.id);
    let cut_off_tag = richos_core::interruption::InterruptionCause::CutOffByAppEnd.tag();
    let restart_successors: std::collections::HashSet<_> = turns
        .iter()
        .filter(|turn| turn.ended_at.is_none())
        .filter_map(|turn| turn.superseded_by.as_deref())
        .collect();
    for turn in turns
        .iter()
        .copied()
        .filter(|turn| turn.source != Source::Internal && turn.superseded_by.is_none())
    {
        if matches!(turn.source, Source::Text | Source::Jam) {
            latest(&mut result.input_at, turn.created_at);
        }
        if turn.source == Source::Proactive {
            if turn.tier != Some(AttentionTier::Silent) {
                latest(&mut result.result_at, turn.created_at);
            }
            continue;
        }
        newest_progress = newest_progress.max(turn.created_at);
        match turn.state {
            TurnState::Received | TurnState::InFlight => {
                earliest(
                    &mut result.working_since,
                    turn.started_at.unwrap_or(turn.created_at),
                );
                if turn.stu_report() {
                    earliest(&mut report_since, turn.created_at);
                }
                result.recovering |= restart_successors.contains(turn.id.as_str());
                work_detail = Some("Rich".to_owned());
            }
            TurnState::Completed => {
                if let Some(at) = turn.ended_at.filter(|_| !turn.assistant_text.trim().is_empty()) {
                    latest(&mut result.result_at, at);
                    if turn.stu_report() {
                        reports.push((turn.created_at, at));
                    }
                    if is_long(turn.started_at.unwrap_or(turn.created_at), at) {
                        latest(&mut result.long_finish_at, at);
                    }
                }
            }
            // Rich's answer the app's end cut off is paused, not stopped: his next message
            // here carries it on, and that newer turn then reads as progress.
            TurnState::Interrupted if turn.interruption.as_ref().is_some_and(|record| record.cause == cut_off_tag) => {
                cut_off = true;
            }
            TurnState::Interrupted | TurnState::Stopped => {
                let at = turn
                    .ended_at
                    .or(turn.stop_requested_at)
                    .unwrap_or(turn.created_at);
                if result.stopped_at.is_none_or(|old| at >= old) {
                    result.stopped_at = Some(at);
                    stopped_independently = turn.state == TurnState::Interrupted;
                    stop_detail = turn.stop_reason.clone();
                }
            }
        }
    }
    for question in questions.iter().filter(|q| &q.entity_id == entity) {
        if question.state == State::Open {
            result.question_count += 1;
            earliest(&mut result.waiting_since, question.created_at);
            latest(&mut result.question_at, question.created_at);
        }
        if let Some(answer) = &question.answer {
            latest(&mut result.input_at, answer.at);
        }
    }
    result.include_first_save(first_save, entity, &row.id);
    let scan = assignment::scan_all(state_root, entity, &row.id);
    // After the user's Stop that report says "stopped": Rich works until he has answered it, the
    // team does not.
    let stopped_last = scan.as_ref().is_ok_and(|scan| scan.rows.iter().max_by_key(|job| job.updated_at_ms)
        .is_some_and(|job| job.user_stop_requested_at_ms.is_some()));
    if let Some(at) = report_since {
        earliest(if stopped_last { &mut result.working_since } else { &mut team_since }, at);
    }
    if let Ok(scan) = scan {
        let activities = work.assignment_activity(&scan.rows);
        let newest = scan.rows.last().map(|job| job.registered_at_ms);
        let mut handoff = None;
        for (job, activity) in scan.rows.into_iter().zip(activities) {
            let Some(status) = activity.state else { continue };
            result.unconfirmed_assignments |= status == AssignmentState::Unknown;
            newest_progress = newest_progress.max(job.registered_at_ms);
            // A job the app's end cut off (its record still says it was starting or running)
            // starts nothing by itself until he writes here: the rule holds its handoff.
            if !gate.written(&row.id) && job.updated_at_ms < gate.since_ms() && matches!(job.reported_state(),
                Some(AssignmentState::Registered | AssignmentState::Preparing | AssignmentState::Running)) {
                cut_off = true;
            }
            // During a reload the previous helper has ended and the next has
            // not started. Settlement also precedes the message to Rich.
            match status {
                AssignmentState::Registered | AssignmentState::Unknown if job.updated_at_ms >= gate.since_ms() => {
                    latest(&mut handoff, job.registered_at_ms);
                }
                AssignmentState::Blocked => {
                    earliest(&mut result.waiting_since, job.updated_at_ms);
                    latest(&mut result.question_at, job.updated_at_ms);
                }
                AssignmentState::WaitingForQuota => result.paused = true,
                AssignmentState::Running if activity.working_since.is_some() => {
                    earliest(&mut team_since, job.registered_at_ms);
                }
                AssignmentState::Failed | AssignmentState::Interrupted
                    if result.stopped_at.is_none_or(|old| job.updated_at_ms >= old) =>
                {
                    result.stopped_at = Some(job.updated_at_ms);
                    stopped_independently = status == AssignmentState::Failed;
                    stop_detail = Some(job.detail);
                }
                AssignmentState::Settled => {
                    let next = reports.partition_point(|(start, _)| *start < job.updated_at_ms);
                    if let Some(&(_, at)) = reports.get(next) {
                        if is_long(job.registered_at_ms, job.updated_at_ms) {
                            latest(&mut result.long_finish_at, at);
                        }
                    } else if job.updated_at_ms >= gate.since_ms() {
                        latest(&mut handoff, job.registered_at_ms);
                    }
                }
                _ => {}
            }
            for notice in job
                .notices
                .iter()
                .filter(|n| matches!(n.kind, NoticeKind::Answer | NoticeKind::Settled))
            {
                if let Some(at) = notice.delivered_at_ms {
                    latest(&mut result.result_at, at);
                    if is_long(job.registered_at_ms, at) {
                        latest(&mut result.long_finish_at, at);
                    }
                }
            }
        }
        // A folded report must not backdate live work. Between workers and
        // replies, though, the last job to finish can be the first one started.
        if let Some(start) = handoff.filter(|start| match team_since {
            Some(_) => Some(*start) == newest,
            None => work.handoff_pending(entity, &row.id),
        }) {
            earliest(&mut team_since, start);
        }
    }
    if let Some(at) = team_since {
        earliest(&mut result.working_since, at);
        result.team_working = true;
        work_detail = Some("Team · running".into());
    }
    // The answer to a failed piece of work is a newer attempt in this chat.
    if result.stopped_at.is_some_and(|at| at < newest_progress) {
        result.stopped_at = None;
        stop_detail = None;
    }
    // User Stop is visible on the row. Only an actual failure warrants a background alert.
    result.failure_at = result.stopped_at.filter(|_| stopped_independently);
    let hold = holds.iter().find(|hold| &hold.entity_id == entity);
    result.paused |= hold.is_some();
    result.resume_at = reset.filter(|_| result.paused).map(|(at, _)| at);
    // Work the app's end cut off, paused until he writes here: nothing runs, so the chat says
    // "Paused", never "Working".
    // Work that does run now in this chat (input that arrived while the app is open) is
    // shown as working instead.
    let cut_off = cut_off && result.working_since.is_none() && !result.paused
        && result.waiting_since.is_none() && result.stopped_at.is_none();
    if cut_off {
        result.paused = true;
        result.cut_off = true;
        result.working_since = None;
        result.team_working = false;
    }
    result.detail = if cut_off {
        Some(CUT_OFF_DETAIL.to_owned())
    } else if result.waiting_since.is_some() {
        let front_desk = questions
            .iter()
            .find(|q| q.state == State::Open && &q.entity_id == entity)
            .is_some_and(|q| q.asker == "front_desk");
        Some(if front_desk {
            "Asked by Rich"
        } else if result.question_count > 0 {
            "Asked by the team"
        } else {
            "Assignment blocked"
        }.to_owned())
    } else if result.stopped_at.is_some() {
        stop_detail.filter(|s| !s.is_empty())
    } else if result.paused {
        let limit = reset.map_or("Usage limit", |(_, limit)| limit);
        Some(match hold.and_then(|h| h.account.as_deref()) {
            Some(account) => format!("{limit} · {account}"),
            None => limit.to_owned(),
        })
    } else {
        work_detail
    };
    result
}

const LONG_JOB_MS: u64 = 5 * 60_000;

fn is_long(start: u64, end: u64) -> bool {
    end.saturating_sub(start) >= LONG_JOB_MS
}

fn project(prefs: &Preferences, facts: &Facts, now: u64) -> Preferences {
    let mut next = prefs.clone();
    if let Some(later) = &prefs.later {
        let urgent = [facts.question_at, facts.failure_at]
            .into_iter()
            .flatten()
            .filter(|at| *at > later.since)
            .min();
        if facts
            .input_at
            .is_some_and(|at| at > later.since && at < later.until)
        {
            next.later = None;
        } else if urgent.is_some_and(|at| at < later.until) {
            next.later = None;
            // The more specific question or failure is already in Needs you.
            next.back_at = None;
        } else if now >= later.until {
            next.later = None;
            next.back_at = Some(later.until);
        }
    }
    next
}

pub(crate) fn snapshot(state: &AppState, history: &GroupedThreadHistory<'_>, tree: &mut NavigationTree) {
    let started = std::time::Instant::now();
    let now = now_millis();
    let state_root = state.data_dir.join("engine-state");
    let mut questions: HashMap<String, Vec<Question>> = HashMap::new();
    let first_save = open_git_name(&state_root);
    let question_records = crate::question_host::store(state).all();
    let question_unavailable = question_records.is_err();
    if let Ok(all) = question_records {
        for question in all {
            questions
                .entry(question.thread_id.clone())
                .or_default()
                .push(question);
        }
    }
    let mut holds: HashMap<String, Vec<Hold>> = HashMap::new();
    let quota_records = quota::holds::read(&state_root, None);
    let quota_unavailable = quota_records.is_err();
    if let Ok(activity) = quota_records {
        for hold in activity.held {
            holds.entry(hold.thread_id.clone()).or_default().push(hold);
        }
    }
    let view = state.quota.view();
    let reset = quota_reset(&view);
    let facts: Vec<_> = rows(tree)
        .map(|row| {
            facts(
                history,
                &state_root,
                &state.work,
                &state.turn_gate,
                row,
                questions.get(&row.id).map_or(&[], Vec::as_slice),
                first_save.as_ref(),
                holds.get(&row.id).map_or(&[], Vec::as_slice),
                reset,
            )
        })
        .collect();
    let unconfirmed_assignments = facts.iter().any(|f| f.unconfirmed_assignments);
    let config = state.config.lock().unwrap();
    let switch = &view.fable_switch;
    let (models, _) = quota::fable::lease_choices(
        switch.account.as_ref().is_some_and(|id| switch.active.contains_key(id)),
        config.lease_models(),
        config.effort_choices(),
    );
    let mut nav = state.nav.lock().unwrap();
    let since = nav.state().chat_list_since.unwrap_or(now);
    let mut changes = Vec::new();
    for (row, mut facts) in tree
        .groups
        .iter_mut()
        .flat_map(|g| &mut g.threads)
        .chain(&mut tree.unbound)
        .zip(facts)
    {
        row.archived = nav.state().archived_threads.contains(&row.id);
        row.pinned = nav.state().pinned_threads.contains(&row.id);
        if let Some(pause) = view.api_credits.balance_pause.filter(|_| {
            !facts.cut_off && (facts.working_since.is_some() || facts.paused || row.has_pending_turn)
        }) {
            facts.balance_pause = Some(pause);
            facts.paused = true;
            facts.resume_at = pause.plan_at;
            facts.detail = None;
        }
        if facts.detail.as_deref() == Some("Rich") {
            facts.detail = Some(format!("Rich · {}", model_name(models.rich)));
        } else if facts.team_working
            && !facts.paused
            && facts.waiting_since.is_none()
            && facts.stopped_at.is_none()
        {
            facts.detail = facts
                .detail
                .map(|detail| format!("{detail} · {}", model_name(models.stu)));
        }
        let before = nav
            .state()
            .chat_list
            .get(&row.id)
            .cloned()
            .unwrap_or_default();
        let mut after = project(&before, &facts, now);
        let unarchive = row.archived
            && [
                facts.question_at,
                facts.failure_at,
                facts.result_at,
                facts.input_at,
            ]
            .into_iter()
            .flatten()
            .any(|at| at > before.archived_at.unwrap_or(since));
        if unarchive {
            row.archived = false;
            after.archived_at = None;
        }
        if before != after || unarchive {
            changes.push((row.id.clone(), after.clone(), unarchive));
        }
        let technical = config.techy_mode(&row.id, row.entity_id.as_deref()).enabled;
        if !technical {
            facts.detail = None;
        }
        row.chat = Row {
            technical,
            seen_at: after.seen_at.unwrap_or(since),
            unread: after.unread
                || facts
                    .result_at
                    .is_some_and(|at| at > after.seen_at.unwrap_or(since)),
            later_until: after.later.map(|later| later.until),
            back_at: after.back_at,
            facts,
        };
    }
    drop(config);
    if (nav.state().chat_list_since.is_none() || !changes.is_empty())
        && nav
            .update_chat_list(|prefs| {
                prefs.chat_list_since = Some(since);
                for (id, after, unarchive) in changes {
                    if unarchive {
                        prefs.archived_threads.retain(|thread| thread != &id);
                    }
                    prefs.chat_list.insert(id, after);
                }
            })
            .is_err()
    {
        record("preferences", "write-failed", None);
    }
    record(
        "local snapshot",
        if question_unavailable || quota_unavailable {
            "partial"
        } else if unconfirmed_assignments {
            "assignment-activity-unconfirmed"
        } else {
            "read"
        },
        Some(started.elapsed().as_millis()),
    );
}

fn model_name(model: richos_core::config::ModelChoice) -> &'static str {
    use richos_core::config::ModelChoice;
    match model {
        ModelChoice::Opus => "Opus",
        _ => "Fable",
    }
}

/// What a reply shown on the phone, finished at `at`, does to a chat's marks: `None` when it
/// changes nothing. A chat marked unread by hand on the Mac after it was read there loses the
/// mark too, though the reply is not newer than what was seen.
fn seen_on_phone(chat: &Preferences, since: u64, at: u64) -> Option<Preferences> {
    let seen = chat.seen_at.unwrap_or(since);
    if at <= seen && !chat.unread {
        return None;
    }
    let mut next = chat.clone();
    next.seen_at = Some(at.max(seen));
    next.unread = false;
    if next.back_at.is_some_and(|back| back <= at) {
        next.back_at = None;
    }
    Some(next)
}

pub(crate) fn reply_seen_on_phone(app: &AppHandle, state: &AppState, thread: &str, at: u64) {
    let mut nav = state.nav.lock().unwrap();
    let since = nav.state().chat_list_since.unwrap_or(0);
    let before = nav.state().chat_list.get(thread).cloned().unwrap_or_default();
    let Some(after) = seen_on_phone(&before, since, at) else { return };
    if nav.update_chat_list(|prefs| { prefs.chat_list.insert(thread.to_owned(), after); }).is_ok() {
        drop(nav);
        drop(app.emit("rich://chat-list-preferences", ()));
    }
}

pub(crate) fn quota_reset(quota: &quota::View) -> Option<(u64, &'static str)> {
    let quota::Admission::Held { resets_at } = quota.admission else {
        return None;
    };
    let weekly = quota.windows.iter().any(|w| {
        w.id == "seven_day"
            && w.used_percent >= quota::resets::WEEKLY_THRESHOLD
            && w.resets_at == Some(resets_at)
    });
    Some(if weekly {
        (resets_at, "Weekly usage limit")
    } else {
        (
            resets_at.saturating_sub(20 * 60_000).saturating_add(1),
            "5-hour limit",
        )
    })
}

#[richos_command::command]
pub(crate) fn set_chat_list_state(
    app: AppHandle,
    state: tauri::State<AppState>,
    thread_id: String,
    action: String,
    until: Option<u64>,
    seen_at: Option<u64>,
) -> Result<(), String> {
    let view = state.reader.snapshot();
    if !view.ledger().threads().iter().any(|thread| thread.id == thread_id) {
        return Err("This chat could not be found".into());
    }
    if !matches!(
        action.as_str(),
        "seen" | "read" | "unread" | "later" | "now"
    ) {
        return Err("Unknown chat-list action".into());
    }
    let now = now_millis();
    if action == "later" && until.is_none_or(|at| at <= now || at > now + 8 * 86_400_000) {
        return Err("Choose a future time in the next seven days".into());
    }
    let mut nav = state.nav.lock().unwrap();
    nav.update_chat_list(|prefs| {
        let chat = prefs.chat_list.entry(thread_id).or_default();
        match action.as_str() {
            "seen" | "read" => {
                let at = seen_at.unwrap_or(now).min(now);
                chat.seen_at = Some(chat.seen_at.unwrap_or(0).max(at));
                chat.unread = false;
                if action == "seen" && chat.back_at.is_some_and(|back| back <= at) {
                    chat.back_at = None;
                }
            }
            "unread" => chat.unread = true,
            "later" => {
                chat.later = until.map(|until| Later { since: now, until });
                chat.back_at = None;
            }
            "now" => chat.later = None,
            _ => {}
        }
    })
    .map_err(|e| e.to_string())?;
    drop(nav);
    drop(app.emit("rich://chat-list-preferences", ()));
    Ok(())
}

fn rows(tree: &NavigationTree) -> impl Iterator<Item = &ThreadRow> {
    tree.groups
        .iter()
        .flat_map(|g| &g.threads)
        .chain(&tree.unbound)
}

/// A killed provider need not leave a final callback or receipt change. Recheck only
/// while the sidebar has current team activity to withdraw.
fn activity_recheck<'a>(mut facts: impl Iterator<Item = &'a Facts>, now: u64) -> Option<u64> {
    facts.any(|fact| fact.team_working || fact.balance_pause.is_some()).then_some(now.saturating_add(3_000))
}

pub(crate) fn watch(app: AppHandle) {
    use crate::chat_notifications::{self, Kind};
    use notify::Watcher;
    use std::{sync::mpsc, time::Duration};

    let started = now_millis();
    let (wake, events) = mpsc::sync_channel(1);
    for event in [
        "rich://chat-list-preferences",
        "rich://turn-status",
        "rich://ceo-message",
        "rich://turn-error",
        "rich://turn-completed",
        "rich://thread-summary-updated",
        "rich://work-notice",
        "rich://assignment-activity-changed",
        "rich://question-upserted",
        "rich://git-name",
        "rich://chat-list-clock-changed",
        "rich://fable-quota-switch",
    ] {
        let wake = wake.clone();
        app.listen(event, move |_| {
            let _sent = wake.try_send(());
        });
    }
    std::thread::Builder::new()
        .name("richos-chat-list".into())
        .spawn(move || {
            let state = app.state::<AppState>();
            let root = state.data_dir.join("engine-state");
            let mut watcher = notify::recommended_watcher({
                let wake = wake.clone();
                move |event: notify::Result<notify::Event>| {
                    if event.is_ok_and(|event| {
                        !event.kind.is_access()
                            && event.paths.iter().any(|p| {
                                p.components().any(|part| {
                                    matches!(
                                        part.as_os_str().to_str(),
                                        Some("claude-quota.json" | "assignments" | "work-receipts" | "sessions" | "quota-waits" | "questions")
                                    )
                                })
                            })
                    }) {
                        let _sent = wake.try_send(());
                    }
                }
            })
            .ok();
            if watcher
                .as_mut()
                .is_none_or(|w| w.watch(&root, notify::RecursiveMode::Recursive).is_err())
            {
                record("observer", "file-watch-unavailable", None);
            }
            let mut reported = HashMap::<String, [u64; 4]>::new();
            loop {
                let tree = crate::navigation_snapshot(&state);
                let mut next_due = activity_recheck(rows(&tree).map(|row| &row.chat.facts), now_millis());
                for row in rows(&tree) {
                    let chat = &row.chat;
                    let f = &chat.facts;
                    let found = [f.question_at, f.failure_at, f.long_finish_at, chat.back_at];
                    let previous = reported.entry(row.id.clone()).or_insert([started; 4]);
                    let kinds = [Kind::Question, Kind::Stopped, Kind::Finished, Kind::Back];
                    for (index, (at, kind)) in found.into_iter().zip(kinds).enumerate() {
                        if let Some(at) = at.filter(|at| *at > previous[index]) {
                            previous[index] = at;
                            if !row.archived
                                && chat.later_until.is_none()
                                && (matches!(kind, Kind::Question | Kind::Stopped | Kind::Back)
                                    || at > chat.seen_at)
                            {
                                chat_notifications::post(&app, row, at, kind);
                            }
                        }
                    }
                    if let Some(at) = chat.later_until {
                        earliest(&mut next_due, at);
                    }
                }
                if let Some(window) = crate::conversation_window(&app) {
                    drop(window.emit_to(window.label(), "rich://chat-list-changed", &tree));
                }
                // The paired phone's list follows the same snapshot (design round 174).
                if let Some(phone) = app.try_state::<std::sync::Arc<crate::phone::PhoneRuntime>>() {
                    phone.chats_changed(&tree);
                }
                // Questions, turns and receipt changes also wake the observer. Re-evaluate the
                // next reminder and the current activity after the Mac sleeps.
                let pause = next_due
                    .map(|at| Duration::from_millis(at.saturating_sub(now_millis()).max(1)));
                match pause {
                    Some(pause) => {
                        let _event = events.recv_timeout(pause);
                    }
                    None => {
                        if events.recv().is_err() {
                            break;
                        }
                    }
                }
                // Coalesce atomic renames, ledger and structured events from one transition.
                std::thread::sleep(Duration::from_millis(100));
                while events.try_recv().is_ok() {}
            }
        })
        .expect("start chat list observer");
}

static DIAGNOSTICS: std::sync::Mutex<std::collections::VecDeque<String>> =
    std::sync::Mutex::new(std::collections::VecDeque::new());

pub(crate) fn record(stage: &'static str, outcome: &'static str, duration_ms: Option<u128>) {
    if let Ok(mut recent) = DIAGNOSTICS.lock() {
        if recent.len() >= 24 {
            recent.pop_front();
        }
        let build = option_env!("RICHOS_SOURCE_SHA").unwrap_or(env!("CARGO_PKG_VERSION"));
        let duration = duration_ms.map_or_else(String::new, |ms| format!(" · {ms} ms"));
        recent.push_back(format!("{build} · {stage} · {outcome}{duration}"));
    }
}

pub(crate) fn recent_diagnostics() -> Option<String> {
    let recent = DIAGNOSTICS.lock().ok()?;
    (!recent.is_empty()).then(|| recent.iter().cloned().collect::<Vec<_>>().join("\n"))
}

#[cfg(test)]
mod tests {
    /// Read on one, read on the other (design round 174): a chat marked unread by hand on
    /// the Mac is read again when its reply is on the phone's screen.
    #[test]
    fn a_reply_shown_on_the_phone_clears_new_and_a_mark_set_by_hand() {
        use super::{seen_on_phone, Preferences};
        let chat = |seen_at, unread| Preferences { seen_at, unread, ..Preferences::default() };
        // A new reply: seen now.
        assert_eq!(seen_on_phone(&chat(Some(100), false), 0, 200), Some(chat(Some(200), false)));
        // Already seen and not marked: nothing changes.
        assert_eq!(seen_on_phone(&chat(Some(300), false), 0, 200), None);
        // Seen on the Mac, then marked unread there: the mark goes and what was seen stays.
        assert_eq!(seen_on_phone(&chat(Some(300), true), 0, 200), Some(chat(Some(300), false)));
        // Never opened anywhere: counted from when the list began.
        assert_eq!(seen_on_phone(&chat(None, false), 150, 100), None);
    }

    use super::*;

    #[test]
    fn team_handoffs_keep_working_until_there_is_a_reply_to_read() {
        use richos_core::{cognition::MockLeaseFactory, entity::EntityId, ledger::Ledger,
            session_tools, status_tools::StatusToolScope, turn_gate::TurnGate, work_host::{SilentNotifier, WorkHost}};
        let dir = tempfile::tempdir().unwrap();
        let root = dir.path();
        let gate = TurnGate::at_launch(root);
        let mut ledger = Ledger::open(root.join("ledger.jsonl")).unwrap();
        let id = ledger.create_thread("Website", &EntityId::parse("shop").unwrap()).unwrap();
        let binding = ledger.thread_binding(&id).unwrap();
        gate.user_acted(&binding);
        let row = ThreadRow {
            id: id.clone(), entity_id: Some("shop".into()), title: "Website".into(), display_title: "Website".into(), titled: true,
            binding_revision: 1, created_at: 1, last_activity: 1, message_count: 0, pinned: false,
            archived: false, last_turn_state: None, has_pending_turn: false, chat: Row::default(),
        };
        let work = WorkHost::new(root, Box::new(MockLeaseFactory::new(vec![])), std::sync::Arc::new(SilentNotifier));
        let read = |ledger: &Ledger| facts(&ledger.grouped_thread_history(),
            root, &work, &gate, &row, &[], None, &[], None);
        let receipt = assignment::register(root, &assignment::Registration {
            entity_id: "shop".into(), thread_id: id.clone(), obligation_id: "footer".into(),
            instruction_ledger_ref: format!("ledger:{id}:request"), instruction_sha256: "a".repeat(64),
            title: "Update the footer".into(), repositories: Vec::new(), needs_screen: false,
        }).unwrap();
        let mut job = assignment::read(root, "shop", &id, &receipt.id).unwrap();
        let folder = std::fs::read_dir(root.join("assignments")).unwrap().flatten()
            .find(|f| f.path().is_dir()).unwrap().path();
        let save = |job: &assignment::Assignment| std::fs::write(folder.join(format!("{}.json", job.id)),
            serde_json::to_vec(job).unwrap()).unwrap();
        let scope = StatusToolScope { version: 1, state_root: root.into(), entity_id: "shop".into(), thread_id: id.clone() };
        let message = |to: &str, from: &str| {
            let path = session_tools::inbox(&scope, to).unwrap();
            std::fs::create_dir_all(path.parent().unwrap()).unwrap();
            std::fs::write(&path, format!("{{\"from\":\"{from}\",\"text\":\"Ready\"}}\n")).unwrap();
            path
        };
        job.state = AssignmentState::Preparing;
        save(&job);
        assert!(!read(&ledger).team_working, "an old assignment alone is not activity");
        let reload = message("stu", "team-reload");
        let activating = read(&ledger);
        std::fs::remove_file(reload).unwrap();
        job.state = AssignmentState::Settled;
        save(&job);
        let delivery = message("rich", "stu");
        let settled = read(&ledger);
        std::fs::remove_file(delivery).unwrap();
        let report = ledger.record_prompt_received(&binding, r#"{"from":"stu","text":"Ready"}"#, Source::Agent).unwrap();
        ledger.mark_turn_started(&report, "rich").unwrap();
        assert!(ledger.grouped_thread_history().turns_for(&id).is_empty(), "the report itself stays private");
        let checking = read(&ledger);
        ledger.append_assistant_delta(&report, "The footer is updated.", 0).unwrap();
        let writing = read(&ledger);
        ledger.complete_turn(&report, "end_turn").unwrap();
        let answered = read(&ledger);
        assert_eq!(settled.result_at, None, "settling the assignment is not a new answer");
        for (stage, facts) in [("reload", activating), ("delivery", settled), ("checking", checking), ("writing", writing)] {
            assert!(facts.team_working, "{stage}: {facts:?}");
            assert_eq!(facts.working_since, Some(job.registered_at_ms), "{stage}");
            assert_eq!(facts.result_at, None, "{stage}");
        }
        assert!(!answered.team_working && answered.working_since.is_none());
        assert_eq!(answered.result_at, ledger.turn(&report).unwrap().ended_at);

        // A later settlement with no separate reply must never date the next job.
        use richos_core::app_cleanup;
        use sha2::{Digest, Sha256};
        let now = answered.result_at.unwrap() + 1;
        job.registered_at_ms = now - 3 * 3_600_000;
        job.updated_at_ms = now;
        save(&job);
        let second = assignment::register(root, &assignment::Registration {
            entity_id: "shop".into(), thread_id: id.clone(), obligation_id: "hours".into(),
            instruction_ledger_ref: format!("ledger:{id}:hours"), instruction_sha256: "b".repeat(64),
            title: "Update the hours".into(), repositories: Vec::new(), needs_screen: false,
        }).unwrap();
        let mut next = assignment::read(root, "shop", &id, &second.id).unwrap();
        next.registered_at_ms = now + 1;
        next.updated_at_ms = now + 1;
        next.state = AssignmentState::Running;
        save(&next);
        let part = format!("{:x}", Sha256::digest(serde_json::to_vec(&["shop", id.as_str()]).unwrap()));
        let receipts = root.join("work-receipts").join(&part);
        let sessions = root.join("workspaces").join(&part).join("sessions");
        let events = root.join("evidence/stu-one");
        for dir in [&receipts, &sessions, &events] { std::fs::create_dir_all(dir).unwrap(); }
        let app_cleanup::ProcessStart::Running(start) = app_cleanup::process_start(std::process::id()) else { panic!() };
        std::fs::write(sessions.join("stu-one.json"), serde_json::json!({
            "session_id":"stu-one", "pid":std::process::id(), "pid_start":start
        }).to_string()).unwrap();
        std::fs::write(receipts.join("worker.json"), serde_json::json!({
            "schema":1, "binding":{"entity_id":"shop","thread_id":id,"session_id":"stu-one"},
            "request":{"obligation_id":"hours","role":"worker"}, "status":"running","agent_id":"w1","tool_use_id":"t1"
        }).to_string()).unwrap();
        let callback = |event| serde_json::json!({"schema":1, "callback":{
            "session_id":"stu-one","hook_event_name":event,"agent_id":"w1","agent_type":"ace",
            "tool_name":"Agent","tool_response":{"status":"async_launched","agentId":"w1"}
        }}).to_string() + "\n";
        std::fs::write(events.join(".lock"), "").unwrap();
        std::fs::write(events.join("callbacks.jsonl"), callback("SubagentStart") + &callback("PostToolUse")).unwrap();
        assert_eq!(read(&ledger).working_since, Some(next.registered_at_ms));

        // The shorter second job was answered first. The older job is now
        // settling with its own reply still in transit.
        next.state = AssignmentState::Settled;
        next.registered_at_ms = job.registered_at_ms + 1;
        next.updated_at_ms = ledger.turn(&report).unwrap().created_at;
        save(&next);
        let delivery = message("rich", "stu");
        let last = read(&ledger);
        assert!(last.team_working, "the older job still has a reply on the way");
        assert_eq!(last.working_since, Some(job.registered_at_ms));
        std::fs::remove_file(delivery).unwrap();
        assert!(!read(&ledger).team_working);
    }

    /// Stu's "stopped" after the user's Stop kept "Your team is working on this" under Rich's own
    /// words that nothing runs any more, until Rich had finished them.
    #[test]
    fn a_report_after_the_users_stop_is_rich_s_work_and_not_the_team_s() {
        use richos_core::{cognition::MockLeaseFactory, entity::EntityId, ledger::Ledger,
            turn_gate::TurnGate, work_host::{SilentNotifier, WorkHost}};
        let dir = tempfile::tempdir().unwrap();
        let root = dir.path();
        let gate = TurnGate::at_launch(root);
        let mut ledger = Ledger::open(root.join("ledger.jsonl")).unwrap();
        let id = ledger.create_thread("Website", &EntityId::parse("shop").unwrap()).unwrap();
        let binding = ledger.thread_binding(&id).unwrap();
        gate.user_acted(&binding);
        let row = ThreadRow {
            id: id.clone(), entity_id: Some("shop".into()), title: "Website".into(), display_title: "Website".into(), titled: true,
            binding_revision: 1, created_at: 1, last_activity: 1, message_count: 0, pinned: false,
            archived: false, last_turn_state: None, has_pending_turn: false, chat: Row::default(),
        };
        let work = WorkHost::new(root, Box::new(MockLeaseFactory::new(vec![])), std::sync::Arc::new(SilentNotifier));
        let read = |ledger: &Ledger| facts(&ledger.grouped_thread_history(), root, &work, &gate, &row, &[], None, &[], None);
        let job = assignment::register(root, &assignment::Registration {
            entity_id: "shop".into(), thread_id: id.clone(), obligation_id: "footer".into(),
            instruction_ledger_ref: format!("ledger:{id}:request"), instruction_sha256: "a".repeat(64),
            title: "Update the footer".into(), repositories: Vec::new(), needs_screen: false,
        }).unwrap();
        assignment::record_user_stop(root, "shop", &id, &job.id).unwrap();

        let report = ledger.record_prompt_received(&binding, r#"{"from":"stu","text":"Stopped"}"#, Source::Agent).unwrap();
        ledger.mark_turn_started(&report, "rich").unwrap();
        let checking = read(&ledger);
        ledger.append_assistant_delta(&report, "The footer is stopped and nothing is still running.", 0).unwrap();
        let writing = read(&ledger);
        ledger.complete_turn(&report, "end_turn").unwrap();
        for (stage, facts) in [("checking", checking), ("writing", writing)] {
            assert!(!facts.team_working, "{stage}: the team is said to work after the Stop: {facts:?}");
            assert!(facts.working_since.is_some(), "{stage}: Rich still works");
        }
        let answered = read(&ledger);
        assert!(!answered.team_working && answered.working_since.is_none());
    }

    #[test]
    fn first_save_needs_the_owner_only_in_the_asking_chat_until_answered() {
        let dir = tempfile::tempdir().unwrap();
        let root = dir.path();
        let row = |entity: &str, thread: &str| {
            let mut facts = Facts {
                working_since: Some(100),
                ..Facts::default()
            };
            facts.include_first_save(open_git_name(root).as_ref(), entity, thread);
            facts
        };
        git_name::ask(root, &git_name::Asked {
            entity_id: "travel".into(),
            thread_id: "tours".into(),
            folder: None,
            at_ms: 200,
        }).unwrap();
        let waiting = row("travel", "tours");
        assert_eq!(waiting.question_count, 1);
        assert_eq!((waiting.waiting_since, waiting.question_at), (Some(200), Some(200)));
        assert_eq!(row("travel", "guide").question_count, 0);
        assert_eq!(row("other", "tours").question_count, 0);
        git_name::use_richos(root).unwrap();
        let answered = row("travel", "tours");
        assert_eq!(answered.question_count, 0);
        assert_eq!((answered.waiting_since, answered.question_at), (None, None));
        assert_eq!(answered.working_since, Some(100));
    }

    #[test]
    fn later_returns_once_at_its_time_and_background_completion_does_not_wake_it() {
        let prefs = Preferences {
            later: Some(Later {
                since: 100,
                until: 300,
            }),
            ..Preferences::default()
        };
        let completed = Facts {
            result_at: Some(175),
            long_finish_at: Some(175),
            ..Facts::default()
        };
        assert_eq!(project(&prefs, &completed, 299), prefs);
        let due = project(&prefs, &completed, 300);
        assert_eq!(due.later, None);
        assert_eq!(due.back_at, Some(300));
        assert_eq!(project(&due, &completed, 900), due);
    }

    #[test]
    fn only_new_questions_failures_or_user_input_can_wake_a_chat_early() {
        let prefs = Preferences {
            later: Some(Later {
                since: 100,
                until: 300,
            }),
            ..Preferences::default()
        };
        let old_question = Facts {
            question_count: 1,
            question_at: Some(90),
            ..Facts::default()
        };
        assert_eq!(project(&prefs, &old_question, 120), prefs);
        for signal in [
            Facts {
                question_at: Some(111),
                ..Facts::default()
            },
            Facts {
                failure_at: Some(111),
                ..Facts::default()
            },
            Facts {
                input_at: Some(111),
                ..Facts::default()
            },
        ] {
            let next = project(&prefs, &signal, 120);
            assert!(next.later.is_none());
            assert!(next.back_at.is_none());
        }
    }

    #[test]
    fn current_team_activity_keeps_the_sidebar_refreshing_until_it_clears() {
        let working = Facts { team_working: true, ..Facts::default() };
        let quiet = Facts::default();
        assert_eq!(activity_recheck([&quiet, &working].into_iter(), 10_000), Some(13_000));
        assert_eq!(activity_recheck([&quiet].into_iter(), 13_000), None);
    }

    #[test]
    fn bug_report_excerpt_keeps_only_bounded_outcomes() {
        use crate::call_filing_host::measured_history;
        let text = "a private call";
        assert!(measured_history::<()>("RichBrief playback", || Err(text.into())).is_err());
        measured_history("RichBrief transcript", || Ok(text)).unwrap();
        measured_history("RichBrief earlier calls", || Ok(text)).unwrap();
        measured_history("RichBrief search", || Ok(text)).unwrap();
        let loaded = measured_history("RichBrief list", || Ok(text)).unwrap();
        assert_eq!(loaded, text);
        assert!(measured_history::<()>("RichBrief notes", || Err(text.into())).is_err());
        crate::call_filing_host::call_history_rendered(128, 42, None);
        // Exercise the opener here, before this same test fills the bounded buffer.
        use crate::opener::open_answer_link_with;
        let address = "https://example.org/private-query";
        open_answer_link_with(address, |_| Ok(())).unwrap();
        assert!(open_answer_link_with(address, |_| Err("unavailable".into())).is_err());
        assert!(open_answer_link_with("file:///etc/hosts", |_| panic!("launched a file")).is_err());
        let report = crate::chat_list::recent_diagnostics().unwrap();
        assert!(report.contains("answer link · opened"));
        assert!(report.contains("answer link · open failed"));
        assert!(report.contains("answer link · refused"));
        assert!(!report.contains(address));
        assert!(report.contains("RichBrief list · first rows mounted · 42 ms"));
        assert!(report.contains("RichBrief list · read · "));
        assert!(report.contains("RichBrief search · read · "));
        assert!(report.contains("RichBrief earlier calls · read · "));
        assert!(report.contains("RichBrief playback · unavailable · "));
        assert!(report.contains("RichBrief transcript · read · "));
        assert!(report.contains("RichBrief notes · unavailable · "));
        assert!(!report.contains(text));
        for n in 0..30 {
            record("synthetic snapshot", "read", Some(n));
        }
        let excerpt = recent_diagnostics().unwrap();
        assert_eq!(excerpt.lines().count(), 24);
        assert!(excerpt.lines().last().unwrap().ends_with("29 ms"));
        assert!(include_str!("bug_report.rs").contains("chat_list::recent_diagnostics()"));
    }

    #[test]
    fn unread_snooze_and_notification_choices_round_trip_through_navigation_store() {
        let folder = tempfile::tempdir().unwrap();
        let path = folder.path().join("navigation.json");
        std::fs::write(&path, r#"{"pinned_threads":["example"]}"#).unwrap();
        let mut store = crate::nav::NavStore::open(&path);
        assert!(store.state().mac_chat_notifications && store.state().chat_notification_sounds);
        store
            .update_chat_list(|state| {
                state.chat_list.insert(
                    "example".into(),
                    Preferences {
                        seen_at: Some(120),
                        unread: true,
                        later: Some(Later {
                            since: 121,
                            until: 555,
                        }),
                        ..Preferences::default()
                    },
                );
                state.chat_notification_sounds = false;
            })
            .unwrap();
        let saved = crate::nav::NavStore::open(path);
        let chat = &saved.state().chat_list["example"];
        assert_eq!(chat.seen_at, Some(120));
        assert!(chat.unread);
        assert_eq!(chat.later.as_ref().unwrap().until, 555);
        assert!(!saved.state().chat_notification_sounds);
        assert!(saved.state().mac_chat_notifications);
        assert_eq!(saved.state().pinned_threads, ["example"]);
    }
}
