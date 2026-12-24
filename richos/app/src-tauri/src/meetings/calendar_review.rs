//! A model can propose a change. Only a click in the original conversation
//! can claim it, and only once, even after a crash or another window opening.
use super::*;
use richos_core::read_view::SpineView;
use serde_json::{json, Value};
use sha2::{Digest, Sha256};
use std::fs;
use std::io::Write;
use std::os::unix::fs::OpenOptionsExt;

const CLOSED: &str = "Ask Rich to check the calendar again.";

fn submit(bytes: &[u8], state: &Path) -> Option<Value> {
    // Fixed entry point in the delivered engine. No event data in arguments,
    // no model-facing command or approval flag. Pass the checked bytes by pipe.
    let service = service_cli()?;
    let module = service
        .parent()?
        .parent()?
        .join("lib/workspace/calendar-event.js");
    let mut cmd = Command::new(node_bin());
    installed_paths(&mut cmd);
    let mut child = cmd
        .args([
            "--input-type=module",
            "-e",
            r#"
        import fs from 'node:fs';
        import {pathToFileURL} from 'node:url';
        const {submitCalendarReview} = await import(pathToFileURL(process.argv[1]));
        const result = await submitCalendarReview(JSON.parse(fs.readFileSync(0,'utf8')));
        process.stdout.write(JSON.stringify({stage:result.stage,refresh:result.refresh}));
    "#,
        ])
        .arg(module)
        .env("RICHOS_APP_STATE", state)
        .stdin(Stdio::piped())
        .stdout(Stdio::piped())
        .stderr(Stdio::null())
        .spawn()
        .ok()?;
    let sent = child.stdin.take()?.write_all(bytes);
    let output = child.wait_with_output().ok()?;
    sent.ok()?;
    serde_json::from_slice(&output.stdout).ok()
}

fn review(
    m: &Meetings,
    thread: &str,
    id: &str,
    action: &str,
    revision: Option<&str>,
) -> Result<Value, String> {
    if id.len() != 64
        || !id.bytes().all(|c| c.is_ascii_hexdigit())
        || !matches!(action, "show" | "approve" | "decline" | "calendar")
    {
        return Err(CLOSED.into());
    }
    let (entity, _) = source::bound(m, thread)?;
    let state = m.marker.parent().ok_or(CLOSED)?.join("engine-state");
    let dir = state.join("calendar-reviews");
    // The blocking worker can wait on this proposal alone. A simultaneous
    // render or a second click then reads the first result. A crashed worker
    // releases the lock but leaves its empty receipt, correctly uncertain.
    let mut file = fs::File::open(dir.join(format!("{id}.json"))).map_err(|_| CLOSED)?;
    file.lock().map_err(|_| CLOSED)?;
    let mut bytes = Vec::new();
    file.read_to_end(&mut bytes).map_err(|_| CLOSED)?;
    if format!("{:x}", Sha256::digest(&bytes)) != id {
        return Err(CLOSED.into());
    }
    let record: Value = serde_json::from_slice(&bytes).map_err(|_| CLOSED)?;
    let binding = &record["binding"];
    if binding["entity_id"] != entity
        || binding["thread_id"] != thread
        || binding["audience"] != "ceo"
    {
        return Err(CLOSED.into());
    }
    let turn = binding["turn_id"].as_str().ok_or(CLOSED)?;
    let reader = m.app.state::<crate::AppState>().reader.snapshot();
    if !bound_card(reader.ledger(), thread, &entity, turn, id, &record["instruction"]) {
        return Err(CLOSED.into());
    }
    let mut key = id.to_owned();
    let mut current = record.clone();
    let mut attempted = false;
    loop {
        let result = dir.join(format!("{key}.result"));
        let mut response = json!({"proposal":current["proposal"],"revision":key,
            "stage":if key == id { "review" } else { "stale" }});
        let recorded = result.exists();
        let outcome = if recorded {
            fs::read_to_string(result)
                .ok()
                .and_then(|s| serde_json::from_str::<Value>(&s).ok())
                .unwrap_or(json!({"stage":"uncertain"}))
        } else {
            // A delayed click on the old card must never approve the new one.
            if attempted || matches!(action, "show" | "calendar") || revision.unwrap_or(id) != key {
                return Ok(response);
            }
            attempted = true;
            let mut receipt = fs::OpenOptions::new()
                .create_new(true)
                .write(true)
                .mode(0o600)
                .open(result)
                .map_err(|_| CLOSED)?;
            receipt.sync_all().map_err(|_| CLOSED)?;
            let outcome = if action == "decline" {
                json!({"stage":"declined"})
            } else if source::bound(m, thread).is_err() {
                json!({"stage":"inactive"})
            } else {
                approve(m, &current["proposal"], &bytes, &state)
            };
            receipt
                .write_all(outcome.to_string().as_bytes())
                .map_err(|_| CLOSED)?;
            outcome
        };
        if outcome["stage"] != "stale" {
            if outcome["stage"] == "ready"
                && current["proposal"]["vendor"] == "apple"
                && current["proposal"]["inviteInCalendar"].is_array()
            {
                // Keep the approval receipt immutable. Reopening the conversation
                // or returning from Calendar only reads the saved appointment.
                let status = if recorded {
                    super::apple::check_guests(m, &current, &outcome)
                } else {
                    Some(json!({"listed":[],"hasGuests":false}))
                };
                let total = current["proposal"]["inviteInCalendar"].as_array().unwrap().len();
                let state = match status.as_ref().and_then(|s| s["listed"].as_array()) {
                    None => "unavailable",
                    Some(list) if list.len() == total => "listed",
                    Some(list) if list.is_empty() => "pending",
                    _ => "partial",
                };
                crate::launch_timing::keep(&format!("[richos] RichBrief Apple guests: {state}"));
                response["guestStatus"] = json!(status);
                if (!recorded && action == "approve") || (action == "calendar"
                    // Even if access changed, a deliberate click can still
                    // open the local item from the original receipt.
                    && revision == Some(key.as_str()) && state != "listed")
                {
                    response["opened"] = json!(super::apple::show_item(&outcome));
                }
            }
            response["stage"] = outcome["stage"].clone();
            response["account"] = outcome["account"].clone();
            return Ok(response);
        }
        // Only the trusted service can return a refresh. Keep its exact bytes
        // for revalidation and bind the next receipt to this chain of versions.
        bytes = outcome["refresh"]
            .as_str()
            .ok_or(CLOSED)?
            .as_bytes()
            .to_vec();
        current = serde_json::from_slice(&bytes).map_err(|_| CLOSED)?;
        if current["binding"] != *binding
            || current["instruction"] != record["instruction"]
            || current["zone"] != record["zone"]
            || current["clientId"] != record["clientId"]
            || current["proposal"]["account"] != record["proposal"]["account"]
            || current["request"]["id"] != record["request"]["id"]
            || current["request"]["action"] != record["request"]["action"]
        {
            return Err(CLOSED.into());
        }
        key = format!(
            "{:x}",
            Sha256::new()
                .chain_update(key)
                .chain_update(&bytes)
                .finalize()
        );
    }
}

fn approve(m: &Meetings, proposal: &Value, bytes: &[u8], state: &Path) -> Value {
    {
        let inner = m.inner.lock().unwrap();
        if inner.help.calendar_off || inner.calendar_accounts.is_empty() {
            return json!({"stage":"inactive"});
        }
        let account = &inner.calendar_accounts[0];
        if proposal["account"].as_str() != Some(account.as_str()) {
            return json!({"stage":"otheracct","account":account});
        }
        if !inner.help.calendar_can_edit {
            return json!({"stage":"read-only"});
        }
    }
    apply_review(proposal, || submit(bytes, state), || super::apple::apply(m, bytes))
}

// Only the original, claimed approval reaches this point. Linked Apple
// changes need the same call-first check as Google and Outlook, followed
// by the native EventKit write. An empty receipt must never cause a replay.
fn apply_review(
    proposal: &Value,
    submit: impl FnOnce() -> Option<Value>,
    apple: impl FnOnce() -> Option<Value>,
) -> Value {
    let native = proposal["vendor"] == "apple";
    if native && proposal.get("richmeet").is_none() {
        return apple().unwrap_or(json!({"stage":"inactive"}));
    }
    let result = submit().unwrap_or(json!({"stage":"uncertain"}));
    if !native || result["stage"] != "apply-apple" {
        return result;
    }
    let receipt = apple().unwrap_or(json!({"stage":"uncertain"}));
    match receipt["stage"].as_str() {
        Some("ready") => receipt,
        Some("uncertain") | None => json!({"stage":"calendar-unconfirmed"}),
        _ => json!({"stage":"calendar-failed"}),
    }
}

#[richos_command::command]
pub async fn meeting_calendar_review(
    app: AppHandle,
    window: tauri::WebviewWindow,
    thread: String,
    id: String,
    action: String,
    revision: Option<String>,
) -> Result<Value, String> {
    if window.label() != "main" {
        return Err(CLOSED.into());
    }
    let m = meetings(&app)?;
    tauri::async_runtime::spawn_blocking(move || {
        review(&m, &thread, &id, &action, revision.as_deref())
    })
    .await
    .map_err(|_| CLOSED.to_string())?
}

fn bound_card(
    ledger: &richos_core::ledger::Ledger,
    thread: &str,
    company: &str,
    turn: &str,
    id: &str,
    digest: &Value,
) -> bool {
    let Ok(binding) = ledger.thread_binding(thread) else { return false };
    if binding.entity_id().as_str() != company { return false; }
    let Ok(messages) = ledger.messages_scoped(&binding) else { return false };
    if in_conversation(&messages, turn, id, digest) {
        return true;
    }

    // A button press has no user row. Permit only the specific calendar return
    // attached to the originating, still-visible request and reply.
    // Showing the card is separate from claiming it with an explicit click.
    let Some(at) = messages.iter().position(|r| r.turn_id == turn && r.role == "assistant") else {
        return false;
    };
    let Some(pressed) = ledger.turn(turn) else { return false };
    let Some(source) = pressed.user_text
        .strip_prefix("RichBrief connected the calendar (changes require separate approval). Continue the calendar request from this conversation. Connecting is not approval to send invitations or change events. Do not repeat completed steps. [")
        .and_then(|value| value.strip_suffix(']'))
    else { return false };
    if !pressed.pressed || pressed.source != richos_core::ledger::Source::Text
        || *digest != format!("{:x}", Sha256::digest(pressed.user_text.as_bytes()))
        || !messages[at].text.contains(&format!("`brief-calendar {id}`"))
    {
        return false;
    }

    // The user can press an earlier settings button. Find the exact source
    // in the scoped history, even when other turns arrived in the meantime.
    messages[..at].windows(2).any(|pair| {
        let (request, reply) = (&pair[0], &pair[1]);
        request.turn_id == source && request.role == "user"
            && reply.turn_id == source && reply.role == "assistant"
            && reply.text.split("`brief-calendar ").skip(1).any(|part| {
                let Some((kind, _)) = part.split_once('`') else { return false };
                matches!(kind, "settings" | "disconnected" | "read-only")
                    || (kind.len() == 64 && kind.bytes().all(|b| b.is_ascii_hexdigit()))
            })
    })
}

fn in_conversation(
    messages: &[richos_core::ledger::Message],
    turn: &str,
    id: &str,
    digest: &Value,
) -> bool {
    let token = format!("`brief-calendar {id}`");
    messages
        .iter()
        .any(|r| r.turn_id == turn && r.role == "assistant" && r.text.contains(&token))
        && messages.iter().any(|r| {
            r.turn_id == turn
                && r.role == "user"
                && *digest == format!("{:x}", Sha256::digest(r.text.as_bytes()))
        })
}

#[cfg(test)]
mod tests {
    use super::*;
    use richos_core::ledger::Message;

    #[test]
    fn apple_changes_only_after_the_linked_call_succeeds() {
        let linked = json!({"vendor":"apple","richmeet":{"link":"test"}});
        let refused = apply_review(&linked, || Some(json!({"stage":"call-unconfirmed"})),
            || panic!("refused call must not reach Calendar"));
        assert_eq!(refused["stage"], "call-unconfirmed");
        let changed = || Some(json!({"stage":"apply-apple"}));
        for (reply, stage) in [
            (Some(json!({"stage":"ready"})), "ready"),
            (Some(json!({"stage":"changed"})), "calendar-failed"),
            (None, "calendar-unconfirmed"),
        ] {
            assert_eq!(apply_review(&linked, changed, || reply)["stage"], stage);
        }
        let local = apply_review(&json!({"vendor":"apple"}), || panic!("calendar alone"),
            || Some(json!({"stage":"ready"})));
        assert_eq!(local["stage"], "ready");
        let cloud = apply_review(&json!({"richmeet":{"link":"test"}}), || None,
            || panic!("no EventKit write for cloud calendars"));
        assert_eq!(cloud["stage"], "uncertain");
    }

    #[test]
    fn calendar_return_belongs_to_one_real_user_request() {
        use richos_core::{
            cognition::MockCognition,
            entity::{Entity, EntityId, EntityRegistry},
            ledger::{Ledger, Source},
            spine::Spine,
        };

        let dir = tempfile::tempdir().unwrap();
        let path = dir.path().join("events.jsonl");
        let mut initial = Ledger::open(&path).unwrap();
        let other = initial.create_thread("Other chat", &EntityId::parse("company").unwrap()).unwrap();
        let foreign = initial.record_prompt_received(
            &initial.thread_binding(&other).unwrap(), "A separate request", Source::Text
        ).unwrap();
        initial.mark_turn_started(&foreign, "other-session").unwrap();
        initial.append_assistant_delta(&foreign, "`brief-calendar settings`", 0).unwrap();
        initial.complete_turn(&foreign, "end_turn").unwrap();
        let mut spine = Spine::new(initial);
        spine.set_entity_registry(EntityRegistry::new(vec![
            Entity::new("company", "Company", &["/fixture/company"]).unwrap(),
        ]).unwrap());
        let thread = spine.create_thread("Planning", &EntityId::parse("company").unwrap()).unwrap();
        let id = "a".repeat(64);
        let card = format!("`brief-calendar {id}`");
        let previous = format!("`brief-calendar {}`", "b".repeat(64));
        spine.attach_lease(Box::new(MockCognition::new("calendar", vec![
            "`brief-calendar settings`", "An unrelated answer.", &card, &card, &previous, &card, &card,
        ])));
        let prior = spine.submit_prompt_to(&thread, "Move planning to 3 PM", Source::Text).unwrap();
        let text = format!("RichBrief connected the calendar (changes require separate approval). Continue the calendar request from this conversation. Connecting is not approval to send invitations or change events. Do not repeat completed steps. [{prior}]");
        spine.submit_prompt_to(&thread, "Another question", Source::Text).unwrap();
        let turn = spine.submit_pressed_prompt_to(&thread, &text).unwrap();
        let unrelated = spine.submit_pressed_prompt_to(&thread, "Start onboarding").unwrap();
        let lost = spine.submit_prompt_to(&thread, "Change the location", Source::Text).unwrap();
        let reconnect = text.replace(&prior, &lost);
        let second = spine.submit_pressed_prompt_to(&thread, &reconnect).unwrap();
        let wrong = text.replace(&prior, &foreign);
        let crossing = spine.submit_pressed_prompt_to(&thread, &wrong).unwrap();
        drop(spine);
        let ledger = Ledger::open(&path).unwrap();
        let digest = |s: &str| json!(format!("{:x}", Sha256::digest(s.as_bytes())));
        let rows = ledger.messages(&thread).unwrap();
        assert!(rows.iter().any(|r| r.turn_id == prior && r.role == "user"));
        assert!(rows.iter().any(|r| r.turn_id == turn && r.role == "assistant" && r.text == card));
        assert!(!rows.iter().any(|r| r.turn_id == turn && r.role == "user"));
        assert!(!bound_card(&ledger, &thread, "other", &turn, &id, &digest(&text)));
        assert!(!bound_card(&ledger, "other", "company", &turn, &id, &digest(&text)));
        assert!(!bound_card(&ledger, &thread, "company", &turn, "other", &digest(&text)));
        assert!(!bound_card(&ledger, &thread, "company", &turn, &id, &digest("another")));
        assert!(!bound_card(&ledger, &thread, "company", &unrelated, &id, &digest("Start onboarding")));
        assert!(ledger.messages(&other).unwrap().iter().any(|r| r.turn_id == foreign && r.role == "user"));
        assert!(rows.iter().any(|r| r.turn_id == crossing && r.text == card));
        assert!(!bound_card(&ledger, &thread, "company", &crossing, &id, &digest(&wrong)));
        assert!(bound_card(&ledger, &thread, "company", &turn, &id, &digest(&text)));
        assert!(bound_card(&ledger, &thread, "company", &second, &id, &digest(&reconnect)));
    }

    #[test]
    fn calendar_review_needs_the_original_request_and_its_completed_reply() {
        let row = |role: &str, text: &str| Message {
            at: 1,
            turn_id: "t".into(),
            role: role.into(),
            text: text.into(),
        };
        let digest = json!(format!("{:x}", Sha256::digest("move the meeting")));
        let mut messages = vec![row("user", "move the meeting")];
        assert!(!in_conversation(&messages, "t", "id", &digest));
        messages.push(row("assistant", "`brief-calendar id`"));
        assert!(in_conversation(&messages, "t", "id", &digest));
        assert!(!in_conversation(&messages, "t", "other", &digest));
        messages[0].text = "do something else".into();
        assert!(!in_conversation(&messages, "t", "id", &digest));
        messages[0].text = "move the meeting".into();
        messages[1].turn_id = "other".into();
        assert!(!in_conversation(&messages, "t", "id", &digest));
    }
}
