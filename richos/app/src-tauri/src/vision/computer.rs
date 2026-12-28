//! One blocking owner from the approval through the last input. The conversation
//! socket supplies identity, never an approval. No native pointers cross threads.
use super::{checked, rv_begin, rv_live, take, Check, Handle, Native};
use richos_core::{
    read_view::{SpineReader, SpineView},
    search_tools::ConversationGrant,
    Source, TurnState,
};
use serde_json::{json, Value};
use std::{
    ffi::{c_char, CString},
    sync::{
        mpsc::{self, RecvTimeoutError, Sender, SyncSender},
        Arc, Mutex, Weak,
    },
    time::{Duration, Instant},
};

extern "C" {
    fn rv_computer(job: Handle, request: *const c_char, check: Check, data: Handle) -> *mut c_char;
}

type Reply = Result<Value, String>;
struct Call {
    request: Value,
    reply: Sender<Reply>,
}
struct Owner {
    grant: Weak<ConversationGrant>,
    turn: String,
    job: String,
    send: SyncSender<Call>,
}
static OWNER: Mutex<Option<Owner>> = Mutex::new(None);
const ENDED: &str =
    "RichVision stopped. Report only changes you verified. Do not try again without a new request.";
const BUSY: &str = "Another step is running. Wait for its result before continuing.";
fn interactive(source: Source, state: TurnState) -> bool {
    matches!(source, Source::Text | Source::Jam) && state == TurnState::InFlight
}

fn current<'a>(
    view: &'a impl SpineView,
    grant: &ConversationGrant,
) -> Option<&'a richos_core::ledger::Turn> {
    let binding = grant.binding();
    if !grant.is_live() || view.active_binding() != Some(binding) {
        return None;
    }
    view.ledger()
        .thread_turns_scoped(binding)
        .ok()?
        .last()
        .copied()
        .filter(|t| {
            interactive(t.source, t.state)
                && !t.quarantined
                && !t.pressed
                && t.superseded_by.is_none()
                && t.stop_requested_at.is_none()
                && !t.user_text.trim().is_empty()
        })
}

pub(crate) fn call(reader: &SpineReader, grant: &Arc<ConversationGrant>, request: &Value) -> Reply {
    let view = reader.snapshot();
    let mut input = request.clone();
    let job = input
        .as_object_mut()
        .and_then(|o| o.remove("job"))
        .and_then(|v| v.as_str().map(str::to_owned))
        .filter(|s| s.len() == 36)
        .ok_or(ENDED)?;
    let name = input
        .as_object_mut()
        .and_then(|o| o.remove("action"))
        .ok_or("Missing action")?;
    let name = name.as_str().ok_or("Invalid action")?;
    let request = richos_core::vision::computer::request(name, input)?;
    let (reply, rx) = mpsc::channel();
    let message = Call { request, reply };
    {
        let mut slot = OWNER.lock().map_err(|_| ENDED)?;
        let same = slot
            .as_ref()
            .filter(|o| o.grant.ptr_eq(&Arc::downgrade(grant)));
        if name == "begin" {
            let turn = current(view.as_ref(), grant).ok_or(ENDED)?;
            if same.is_some_and(|o| o.turn == turn.id) {
                return Err(ENDED.into());
            }
            let company = view
                .entity_registry()
                .get(grant.binding().entity_id())
                .ok_or(ENDED)?
                .display_name
                .clone();
            let (send, calls) = mpsc::sync_channel(0);
            let reader = reader.clone();
            let access = grant.clone();
            let id = turn.id.clone();
            let task = turn.user_text.clone();
            std::thread::Builder::new()
                .name("richvision-job".into())
                .spawn(move || {
                    // The conversation is free to finish its acknowledgement.
                    // Only this approved job can act while Rich answers elsewhere.
                    let live = || {
                        let view = reader.snapshot();
                        access.is_live()
                            && view.active_binding() == Some(access.binding())
                            && view
                                .ledger()
                                .thread_turns_scoped(access.binding())
                                .is_ok_and(|turns| {
                                    turns.iter().any(|t| {
                                        t.id == id
                                            && matches!(
                                                t.state,
                                                TurnState::InFlight | TurnState::Completed
                                            )
                                            && !t.quarantined
                                            && !t.pressed
                                            && t.stop_requested_at.is_none()
                                            && t.superseded_by.is_none()
                                    })
                                })
                    };
                    run(message, calls, &company, &task, live);
                })
                .map_err(|_| "Could not start RichVision.")?;
            *slot = Some(Owner {
                grant: Arc::downgrade(grant),
                turn: turn.id.clone(),
                job,
                send,
            });
        } else {
            let owner = same
                .filter(|o| o.job == job)
                .ok_or("Begin a job first. If stopped, do not restart.")?;
            owner.send.try_send(message).map_err(|e| match e {
                mpsc::TrySendError::Disconnected(_) => ENDED,
                mpsc::TrySendError::Full(_) => BUSY,
            })?;
        }
    }
    rx.recv().map_err(|_| ENDED)?
}

fn run(
    mut call: Call,
    calls: mpsc::Receiver<Call>,
    company: &str,
    task: &str,
    live: impl Fn() -> bool,
) {
    let (Ok(company), Ok(task)) = (CString::new(company), CString::new(task)) else {
        return;
    };
    let icon = include_bytes!("../../../ui/assets/app-icons/richvision-128.png");
    if !live() {
        return;
    }
    let raw = unsafe {
        rv_begin(
            company.as_ptr(),
            task.as_ptr(),
            true,
            false,
            icon.as_ptr(),
            icon.len(),
        )
    };
    if raw.is_null() {
        let _delivered = call.reply.send(Err(
            "RichVision couldn't start. Check Mac permissions or finish the other job.".into(),
        ));
        return;
    }
    let native = Native(raw);
    let started = Instant::now();
    let active =
        || started.elapsed() < Duration::from_secs(900) && live() && unsafe { rv_live(native.0) };
    for _ in 0..512 {
        if !active() {
            return;
        }
        if call.request["action"] == "finish" {
            let _delivered = call
                .reply
                .send(Ok(json!([{"type":"text","text":"Control released."}])));
            return;
        }
        let Ok(request) = CString::new(call.request.to_string()) else {
            return;
        };
        let step = Instant::now();
        let Some(result): Option<Value> = checked(&active, |check, data| {
            take(unsafe { rv_computer(native.0, request.as_ptr(), check, data) })
        }) else {
            return;
        };
        eprintln!(
            "[richvision] {} {} ms",
            call.request["action"],
            step.elapsed().as_millis()
        );
        if !active() {
            return;
        }
        let mut result = result;
        if call.request["action"] == "begin" {
            let Some(blocks) = result.as_array_mut() else {
                return;
            };
            blocks.insert(0,json!({"type":"text","text":format!("The person's original request: {}",task.to_string_lossy())}));
        }
        let reply = if let Some(msg) = result["error"].as_str() {
            Err(msg.to_owned())
        } else {
            Ok(result)
        };
        if call.reply.send(reply).is_err() {
            return;
        }
        let idle = Instant::now();
        loop {
            match calls.recv_timeout(Duration::from_millis(200)) {
                Ok(next) => {
                    call = next;
                    break;
                }
                Err(RecvTimeoutError::Timeout)
                    if idle.elapsed() < Duration::from_secs(90) && active() => {}
                _ => return,
            }
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    #[test]
    fn only_an_in_flight_human_turn_can_drive_the_mac() {
        for source in [Source::Text, Source::Jam] {
            assert!(interactive(source, TurnState::InFlight));
            for state in [
                TurnState::Received,
                TurnState::Completed,
                TurnState::Interrupted,
                TurnState::Stopped,
            ] {
                assert!(!interactive(source, state));
            }
        }
        for source in [Source::Internal, Source::Agent, Source::Proactive] {
            assert!(!interactive(source, TurnState::InFlight));
        }
    }
}
