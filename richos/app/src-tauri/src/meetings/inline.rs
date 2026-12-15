//! An explicit question in the recording panel. The recording owns the
//! destination, even when the CEO is editing something else in the main window.
use super::*;
use richos_core::ledger::Message;
use richos_core::read_view::SpineView;

const CHANGED: &str = "This recording or its company changed. Ask again on the current call.";

fn live(inner: &Inner, at: u64) -> Result<&CaptureRun, String> {
    inner
        .capture
        .as_ref()
        .filter(|r| r.recording && r.started_at == at && r.stop.is_none())
        .ok_or_else(|| CHANGED.into())
}

pub(super) fn check(m: &Meetings, at: u64, company: &str, thread: &str) -> Result<(), String> {
    let state = m.app.state::<crate::AppState>();
    let binding = state
        .reader
        .snapshot()
        .ledger()
        .thread_binding(thread)
        .map_err(|_| CHANGED)?;
    let inner = m.inner.lock().unwrap();
    let run = live(&inner, at)?;
    if company != binding.entity_id().as_str()
        || run.entity.as_deref() != Some(company)
        || run.thread.as_deref() != Some(thread)
    {
        return Err(CHANGED.into());
    }
    Ok(())
}

// Allow typing only on the user's press. No activation of the main window.
#[richos_command::command]
pub fn meeting_question_focus(app: AppHandle, started_at: u64, open: bool) -> Result<(), String> {
    let m = meetings(&app)?;
    let window = app.get_webview_window(PANEL).ok_or(CHANGED)?;
    app.run_on_main_thread(move || question_focus_on_main(&m, &window, started_at, open))
        .map_err(|_| CHANGED.into())
}

// Main thread only. Recheck the recording here after the dispatch delay.
fn question_focus_on_main(m: &Meetings, window: &tauri::WebviewWindow, started_at: u64, open: bool) {
    if open && live(&m.inner.lock().unwrap(), started_at).is_err() {
        return;
    }
    let Ok(ns) = window.ns_window() else { return };
    let win = Win(ns as *mut _);
    if !open {
        win.hide();
    }
    match win.make_panel(open) {
        Ok(_) if open => win.show_key(),
        Ok(_) if !matches!(m.inner.lock().unwrap().view, PanelView::Hidden) => win.show(),
        Ok(_) => (),
        Err(e) => logged("question panel", window.emit("meeting-panel-error", e)),
    }
}

fn reply<'a>(rows: &'a [Message], before: &[Message], text: &str) -> Option<&'a str> {
    // A different turn (including one from the phone) can finish at the same time.
    let mut sent = rows.iter().filter(|r| {
        r.role == "user" && r.text == text && !before.iter().any(|old| old.turn_id == r.turn_id)
    });
    let turn = &sent.next()?.turn_id;
    if sent.next().is_some() {
        return None;
    }
    rows.iter()
        .find(|r| r.role == "assistant" && &r.turn_id == turn && !r.text.trim().is_empty())
        .map(|r| r.text.as_str())
}

#[richos_command::command]
pub fn meeting_question_send(
    app: AppHandle,
    started_at: u64,
    company: String,
    text: String,
) -> Result<serde_json::Value, String> {
    let m = meetings(&app)?;
    let text = text.trim();
    if text.is_empty() || company.is_empty() {
        return Err("Pick where this call goes first, then ask Rich.".into());
    }
    {
        let inner = m.inner.lock().unwrap();
        if live(&inner, started_at)?.entity.as_deref() != Some(&company) {
            return Err(CHANGED.into());
        }
    }
    m.ensure_conversation(started_at, Some(&company))?;
    let thread = live(&m.inner.lock().unwrap(), started_at)?
        .thread
        .clone()
        .ok_or(CHANGED)?;
    let state = app.state::<crate::AppState>();
    let prior = state
        .reader
        .snapshot()
        .ledger()
        .messages(&thread)
        .map_err(|_| CHANGED)?;
    check(&m, started_at, &company, &thread)?;
    m.publish_state();
    let coverage = crate::call_filing_host::get(&app).and_then(|c| c.panel_counts(&company));
    check(&m, started_at, &company, &thread)?;
    let rows = crate::send_message(
        app.clone(),
        state,
        app.state(),
        text.into(),
        thread.clone(),
        None,
        None,
    )?;
    check(&m, started_at, &company, &thread)?;
    let answer = reply(&rows, &prior, text);
    Ok(serde_json::json!({"answer":answer, "thread":thread, "coverage":coverage}))
}

#[derive(Deserialize)]
pub struct Citation {
    session: String,
    line: usize,
    stamp: String,
}

#[richos_command::command]
pub fn meeting_question_passage(
    app: AppHandle,
    started_at: u64,
    company: String,
    thread: String,
    citation: Citation,
    open: bool,
) -> Result<serde_json::Value, String> {
    let m = meetings(&app)?;
    check(&m, started_at, &company, &thread)?;
    let Citation {
        session,
        line,
        stamp,
    } = citation;
    let zone = meeting_zone(&m.corpus_root(), Some(&company));
    let value = source::verified(&app, &company, &zone, &session, line, &stamp)?;
    check(&m, started_at, &company, &thread)?;
    if open {
        open_call_window(
            app,
            "recording-passage",
            serde_json::json!({
                "id":value["call"],"companyId":company,"passage":{"session":session,"line":line,"stamp":stamp}
            }),
        )?;
    }
    Ok(value)
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn only_the_new_question_can_supply_the_inline_reply() {
        let row = |id: &str, role: &str, text: &str| Message {
            turn_id: id.into(),
            role: role.into(),
            text: text.into(),
            at: 1,
        };
        let rows = [
            row("1", "user", "When?"),
            row("1", "assistant", "Old"),
            row("2", "user", "When?"),
            row("3", "user", "Other"),
            row("2", "assistant", "Tuesday"),
            row("3", "assistant", "Wrong"),
            row("4", "user", "When?"),
        ];
        let before = &rows[..2];
        assert_eq!(reply(&rows[..4], before, "When?"), None);
        assert_eq!(reply(&rows[..6], before, "When?"), Some("Tuesday"));
        assert_eq!(reply(&rows, before, "When?"), None);
    }
}
