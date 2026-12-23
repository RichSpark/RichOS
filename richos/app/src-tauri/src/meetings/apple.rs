//! The signed host is the only EventKit caller. The service can read the
//! selected snapshot and propose an edit. It cannot reach the write callback.
use super::*;
use serde_json::{json, Value};
use std::ffi::{CStr, CString};

pub(super) fn permission() -> &'static str {
    unsafe extern "C" {
        fn richbrief_calendar_access() -> libc::c_int;
    }
    // SAFETY: No pointers or borrowed state. No event store is created.
    match unsafe { richbrief_calendar_access() } {
        0 => "notyet",
        1 => "addonly",
        2 => "full",
        _ => "off",
    }
}

fn request(value: &Value) -> Option<Value> {
    unsafe extern "C" {
        fn richbrief_calendar(input: *const libc::c_char) -> *mut libc::c_char;
    }
    let input = CString::new(value.to_string()).ok()?;
    // SAFETY: input outlives the call. The bridge returns NULL or a newly
    // allocated UTF-8 JSON buffer. Parse into owned data before freeing.
    unsafe {
        let raw = richbrief_calendar(input.as_ptr());
        if raw.is_null() {
            return None;
        }
        let result = serde_json::from_slice(CStr::from_ptr(raw).to_bytes()).ok();
        libc::free(raw.cast());
        result
    }
}

fn selection(zone: &Path) -> Option<Value> {
    let old = meeting_calendar::apple_snapshot(zone)?;
    Some(json!({"target":old["target"].as_str()?, "account":old["accountId"].as_str()?}))
}

pub(super) fn refresh(zone: &Path, connect: bool, manage: bool, prompt: bool) -> Value {
    let mut input = if connect {
        json!({})
    } else {
        let Some(saved) = selection(zone) else {
            return json!({"stage":"failed"});
        };
        saved
    };
    // A fresh selection after a restart has no existing snapshot, but must never
    // show another permission prompt, even if the OS permission was reset.
    input["connect"] = json!(connect && prompt);
    input["manage"] = json!(manage);
    let mut result = request(&input).unwrap_or(json!({"stage":"failed"}));
    if result["stage"] == "ready" {
        if meeting_calendar::replace_apple_snapshot(zone, &result).is_err() {
            return json!({"stage":"failed"});
        }
    } else if !connect
        && matches!(
            result["stage"].as_str(),
            Some("denied" | "changed" | "empty" | "readonly")
        )
    {
        // Revoke the cached view used by preparation as well as reminders.
        result = json!({"stage":"expired","accountId":input["account"],"target":input["target"],"events":[]});
        if meeting_calendar::replace_apple_snapshot(zone, &result).is_err() {
            return json!({"stage":"failed"});
        }
    }
    result
}

pub(super) fn current(zone: &Path, invite: &meeting_calendar::Invite) -> bool {
    let Some(selected) = selection(zone) else {
        return false;
    };
    let Some(snapshot) = request(&selected) else {
        return false;
    };
    snapshot["events"].as_array().is_some_and(|rows| {
        rows.iter().any(|event| {
            event["id"]
                .as_str()
                .is_some_and(|id| invite.id == format!("apple:calendar:mac:{id}"))
                && event["etag"] == invite.revision
        })
    })
}

// Only called after the original CEO message, exact review hash and one-shot
// receipt have been checked. Apply precisely what was shown, never an
// independent second set of parameters supplied by the conversation.
pub(super) fn apply(m: &Meetings, bytes: &[u8]) -> Option<Value> {
    let review: Value = serde_json::from_slice(bytes).ok()?;
    let (slot, zone) = m.selected_zone()?;
    let mut input = selection(&zone)?;
    let proposal = &review["proposal"];
    if slot == 0
        || review["zone"].as_str()? != zone.to_str()?
        || proposal["account"] != input["account"]
        || review["clientId"] != input["target"]
        || proposal["vendor"] != "apple"
        || !proposal["guests"].as_array()?.is_empty()
    {
        return None;
    }
    let mut change = json!({"action":proposal["action"]});
    if proposal["inviteInCalendar"].is_array() {
        if proposal["action"] != "create"
            || review["request"]["guests"] != proposal["inviteInCalendar"]
            || proposal["inviteInCalendar"].as_array()?.is_empty()
        {
            return None;
        }
        change["inviteInCalendar"] = json!(true);
    }
    if proposal["action"] != "create" {
        change["id"] = json!(proposal["before"]["id"].as_str()?);
        change["etag"] = json!(proposal["before"]["etag"].as_str()?);
    }
    if proposal["action"] != "cancel" {
        let event = &proposal["event"];
        change["title"] = json!(event["title"].as_str()?);
        change["location"] = json!(event["location"].as_str()?);
        for field in ["start", "end"] {
            change[field] = json!(chrono::DateTime::parse_from_rfc3339(event[field].as_str()?)
                .ok()?
                .timestamp_millis());
        }
    }
    input["apply"] = change;
    let inner = m.inner.lock().ok()?;
    if inner.help.calendar_off || !inner.help.calendar_can_edit || inner.help.calendar_slot != slot
    {
        return None;
    }
    drop(inner);
    let result = request(&input).unwrap_or(json!({"stage":"uncertain"}));
    let _wake = m.calendar_requests.send(None);
    Some(result)
}

// Only return addresses from the original request. An unavailable event is
// different from an event that Calendar confirms still has no guests.
fn guest_status(requested: &Value, event: &Value) -> Option<Value> {
    let addresses = event["addresses"].as_array()?;
    let found: Vec<_> = requested.as_array()?.iter().filter(|guest| {
        guest.as_str().is_some_and(|wanted| addresses.iter().any(|a| {
            a.as_str().is_some_and(|email| wanted.eq_ignore_ascii_case(email))
        }))
    }).collect();
    Some(json!({"listed":found,"hasGuests":event["hasGuests"].as_bool()?}))
}

pub(super) fn check_guests(m: &Meetings, review: &Value, receipt: &Value) -> Option<Value> {
    let (slot, zone) = m.selected_zone()?;
    let proposal = &review["proposal"];
    if slot == 0 || review["zone"].as_str()? != zone.to_str()? || proposal["action"] != "create" {
        return None;
    }
    let active = || {
        m.inner.lock().is_ok_and(|inner| {
            !inner.help.calendar_off && inner.help.calendar_slot == slot
                && inner.calendar_vendor.as_deref() == Some("apple")
        })
    };
    if !active() { return None; }
    let item = receipt["calendarItem"].as_str().filter(|id| !id.is_empty())?;
    let input = json!({"calendarItem":item, "target":review["clientId"].as_str()?,
        "account":proposal["account"].as_str()?});
    let event = request(&input)?;
    if !active() { return None; }
    guest_status(&proposal["inviteInCalendar"], &event)
}

// The receipt contains EventKit's local identifier. Never take a URL, an
// application or an event identifier from the conversation or webview.
pub(super) fn show_item(receipt: &Value) -> bool {
    let Some(item) = receipt["calendarItem"].as_str() else { return false };
    if item.is_empty() || item.len() > 1024 || !item.bytes().all(|c| c.is_ascii_alphanumeric() || c == b'-') {
        return false;
    }
    Command::new("/usr/bin/open")
        .args(["-b", "com.apple.iCal", &format!("ical://ekevent/{item}?method=show&options=more")])
        .status()
        .is_ok_and(|status| status.success())
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn guest_check_only_reports_requested_addresses_and_distinguishes_unavailable() {
        let requested = json!(["Dana@example.test", "lee@example.test"]);
        assert_eq!(guest_status(&requested, &json!({"addresses":["dana@EXAMPLE.test", "other@example.test"],"hasGuests":true})),
            Some(json!({"listed":["Dana@example.test"],"hasGuests":true})));
        assert_eq!(guest_status(&requested, &json!({"addresses":[],"hasGuests":false})),
            Some(json!({"listed":[],"hasGuests":false})));
        for stage in ["missing", "denied", "changed"] {
            assert_eq!(guest_status(&requested, &json!({"stage":stage})), None);
        }
    }

    #[test]
    fn missing_selection_never_calls_eventkit_and_target_is_bound_to_saved_calendar() {
        let zone = std::env::temp_dir().join(richos_core::util::new_id("calendar"));
        assert!(selection(&zone).is_none());
        assert_eq!(refresh(&zone, false, true, false)["stage"], "failed");
        let snapshot = json!({"accountId":"iCloud · Work","target":"work-id",
            "events":[{"title":"Do not pass to EventKit"}]});
        meeting_calendar::replace_apple_snapshot(&zone, &snapshot).unwrap();
        assert_eq!(
            selection(&zone),
            Some(json!({"account":"iCloud · Work","target":"work-id"}))
        );
        meeting_calendar::replace_apple_snapshot(&zone, &json!({"accountId":"Work"})).unwrap();
        assert!(selection(&zone).is_none());
        std::fs::remove_dir_all(zone).unwrap();
    }
}
