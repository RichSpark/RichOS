//! The only live handle stays on one blocking worker. The main window
//! can request a selection, never supply a point, draft or approval.
pub(crate) mod computer;
use crate::AppState;
use richos_core::{
    assignment::chart::Job,
    engine_profile::EngineProfile,
    read_view::SpineView,
    runtime::verify_engine,
    vision::{Proposal, Review},
};
use serde_json::{json, Value};
use std::ffi::{c_char, c_void, CStr, CString};
use std::sync::OnceLock;
use tauri::{AppHandle, Emitter, Manager};

type Handle = *mut c_void;
type Check = extern "C" fn(Handle) -> bool;
extern "C" {
    fn rv_begin(
        company: *const c_char,
        task: *const c_char,
        screen: bool,
        light: bool,
        icon: *const u8,
        len: usize,
    ) -> Handle;
    fn rv_form_select(job: Handle, proposal: *const c_char, check: Check, data: Handle) -> *mut c_char;
    fn rv_form_review(job: Handle, check: Check, data: Handle) -> i32;
    fn rv_enter_field(job: Handle, index: u32, check: Check, data: Handle) -> i32;
    fn rv_stop() -> bool;
    fn rv_setup(saved: *const c_char, save: extern "C" fn(*const c_char) -> bool);
    fn rv_allowed() -> *mut c_char;
    fn rv_ask_each_job() -> bool;
    fn rv_show(what: *const c_char) -> bool;
    fn rv_end(job: Handle);
    fn rv_live(job: Handle) -> bool;
    fn rv_destination(job: Handle) -> i32;
    fn rv_select(job: Handle, check: Check, data: Handle) -> *mut c_char;
    fn rv_confirm(
        job: Handle,
        x: u32,
        y: u32,
        line: *const c_char,
        amount: *const c_char,
        quote: *mut bool,
    ) -> bool;
    fn rv_unclear(job: Handle, png: *const c_char, check: Check, data: Handle);
    fn rv_review(job: Handle, subject: *const c_char, check: Check, data: Handle) -> i32;
    fn rv_read(job: Handle, x: u32, y: u32, check: Check, data: Handle) -> *mut c_char;
    fn rv_open_draft(turn: *const c_char) -> bool;
    fn rv_create(
        job: Handle,
        turn: *const c_char,
        text: *const c_char,
        check: Check,
        data: Handle,
    ) -> bool;
}

static APP: OnceLock<AppHandle> = OnceLock::new();

// What the person allowed is kept in RichOS's settings, so a restart or an
// update of RichOS changes nothing. Only a press on the Mac's own card gives it.
extern "C" fn keep(text: *const c_char) -> bool {
    let text = unsafe { CStr::from_ptr(text) }.to_string_lossy();
    let (Some(app), Ok(kept)) = (APP.get(), serde_json::from_str::<Value>(&text)) else {
        return false;
    };
    let saved = app.state::<AppState>().config.lock().is_ok_and(|mut c| c.set_richvision(kept).is_ok());
    if !saved {
        eprintln!("[richvision] what was allowed could not be saved");
    }
    drop(app.emit_to("main", "rich://vision-allowed", ()));
    saved
}

pub(crate) fn setup(app: &AppHandle) {
    let saved = app.state::<AppState>().config.lock().ok()
        .and_then(|c| c.richvision().map(Value::to_string))
        .and_then(|text| CString::new(text).ok());
    if APP.set(app.clone()).is_ok() {
        unsafe { rv_setup(saved.as_ref().map_or(std::ptr::null(), |s| s.as_ptr()), keep) }
        computer::tell_cards();
    }
}

// The Mac's cards follow the theme chosen in RichOS.
fn light() -> bool {
    use richos_core::config::Theme;
    let Some(app) = APP.get() else { return false };
    let theme = app.state::<AppState>().config.lock().map_or(Theme::Dark, |c| c.theme());
    theme == Theme::Light
        || (theme == Theme::System
            && app.get_webview_window("main").and_then(|w| w.theme().ok()) == Some(tauri::Theme::Light))
}

struct Native(Handle);
impl Drop for Native {
    fn drop(&mut self) {
        unsafe { rv_end(self.0) }
    }
}

// Native calls are synchronous and never retain the borrowed predicate.
// A panic cannot unwind across the C boundary.
fn checked<T>(live: &dyn Fn() -> bool, call: impl FnOnce(Check, Handle) -> T) -> T {
    extern "C" fn check(data: Handle) -> bool {
        let current = unsafe { &*data.cast::<&dyn Fn() -> bool>() };
        std::panic::catch_unwind(std::panic::AssertUnwindSafe(current)).unwrap_or(false)
    }
    call(check, std::ptr::from_ref(&live).cast_mut().cast())
}

// A bit per row determines which controls need input.
// Preserve the original row number for entry and the receipt. The job
// counts only possible side effects, including after an interruption.
fn edited_rows(mask: i32, count: usize) -> Option<Vec<usize>> {
    (mask >= 0 && mask >> count == 0)
        .then(|| (0..count).filter(|i| mask & (1 << i) != 0).collect())
}

fn take<T: serde::de::DeserializeOwned>(p: *mut c_char) -> Option<T> {
    if p.is_null() {
        return None;
    }
    unsafe {
        let result = serde_json::from_slice(CStr::from_ptr(p).to_bytes()).ok();
        libc::free(p.cast());
        result
    }
}

#[derive(serde::Deserialize)]
struct Crop {
    png: String,
    width: u32,
    height: u32,
    site: String,
}

#[derive(serde::Deserialize)]
struct Sample {
    png: String,
}

const STOPPED: &str =
    "I stopped before creating a draft. Select the chart again when you’re ready.";
const PROVIDER: &str =
    "I couldn’t prepare Claude for that chart. Check your account and try again.";

fn run(
    app: &AppHandle,
    thread: &str,
    turn: &str,
    form: bool,
    light: bool,
) -> Result<Value, String> {
    let state = app.state::<AppState>();
    let view = state.reader.snapshot();
    let binding = view
        .active_binding()
        .filter(|b| b.thread_id() == thread)
        .ok_or(STOPPED)?
        .clone();
    let original = view
        .ledger()
        .thread_turn_scoped(&binding, turn)
        .ok()
        .flatten()
        .filter(|t| {
            !t.pressed
                && !t.voice_note
                && !t.quarantined
                && t.superseded_by.is_none()
                && t.stop_requested_at.is_none()
                && !t.user_text.trim().is_empty()
                && t.user_text.len() <= 4096
        })
        .ok_or(STOPPED)?;
    // Resolve the same last public offer as the visible lane. The webview
    // supplies only the identity of the original Mac turn, never the tool
    // parameters or a setting that could escalate into a live action.
    use richos_core::timeline::{TimelineItem, ViewMode};
    let timeline = view.timeline(thread).map_err(|_| STOPPED)?;
    let visible = timeline.view(ViewMode::Ceo);
    let offer = visible
        .items()
        .iter()
        .rev()
        .find_map(|item| match item {
            TimelineItem::Activity {
                show_control: Some(target),
                ..
            } if item.turn_id() == turn => Some(target),
            _ => None,
        })
        .ok_or(STOPPED)?;
    if offer.panel != (if form { "form" } else { "chart" }) {
        return Err(STOPPED.into());
    }
    let task = original.user_text.as_str();
    let company = &view
        .entity_registry()
        .get(binding.entity_id())
        .ok_or(STOPPED)?
        .display_name;
    let name = CString::new(company.as_str()).map_err(|_| STOPPED)?;
    let token = CString::new(turn).map_err(|_| STOPPED)?;
    let text = CString::new(task).map_err(|_| STOPPED)?;
    let icon = include_bytes!("../../ui/assets/app-icons/richvision-128.png");
    let handle = unsafe {
        rv_begin(
            name.as_ptr(),
            text.as_ptr(),
            !form,
            light,
            icon.as_ptr(),
            icon.len(),
        )
    };
    if form && handle.is_null() {
        return Err("I couldn’t start the review. Finish other visual work and check Accessibility for RichOS.".into());
    }
    if handle.is_null() {
        return Err("No chart shared. Finish any other visual task and check the permissions for RichOS. Choose the chart again when you’re ready.".into());
    }
    let native = Native(handle);
    // The conversation can report a grant, never supply one. Keep all
    // page data and field values off the progress channel.
    let progress = |phase: &str| {
        drop(app.emit_to(
            "main",
            "rich://vision-progress",
            json!({
                "thread":thread, "turn":turn, "phase":phase,
            }),
        ));
    };
    if form {
        let proposal = offer
            .form
            .as_ref()
            .filter(|f| f.matches(task))
            .ok_or("Name each field and its new value in one message.")?;
        let encoded = CString::new(serde_json::to_string(proposal).map_err(|_| STOPPED)?)
            .map_err(|_| STOPPED)?;
        let root = state.data_dir.join("engine-state");
        // A missed drag has no effect and spends no grant. Only register
        // the job once all controls have been identified, before review.
        let selecting = || {
            (unsafe { rv_live(native.0) })
                && state.reader.snapshot().active_binding() == Some(&binding)
        };
        let (mask, record) = checked(&selecting, |c, p| unsafe {
            take::<(i32, String)>(rv_form_select(native.0, encoded.as_ptr(), c, p))
        })
        .unwrap_or((-1, String::new()));
        let Some(edits) = edited_rows(mask, proposal.count()) else {
            return Err("Nothing entered. Select the labeled text fields for one record. I can’t set menus or checkboxes yet.".into());
        };
        let total = edits.len();
        if total == 0 {
            return Ok(json!({"form":proposal,"edits":edits,"record":record,"detail":"Nothing entered."}));
        }
        let mut job = Job::register_form(
            &root,
            state.reader.snapshot().ledger(),
            &binding,
            turn,
            total,
        )
        .map_err(|e| e.0)?;
        let mut apply = || -> Result<Option<String>, String> {
            let current = |job: &Job| {
                let now = state.reader.snapshot();
                (unsafe { rv_live(native.0) })
                    && now.active_binding() == Some(&binding)
                    && job.live(now.ledger())
            };
            job.form_review(state.reader.snapshot().ledger())
                .map_err(|e| e.0)?;
            let choice = checked(&|| current(&job), |c, p| unsafe {
                rv_form_review(native.0, c, p)
            });
            match choice {
                1 => progress("filling"),
                3 => return Ok(Some(proposal.draft())),
                2 => return Err("Send the corrected request. I haven’t entered anything.".into()),
                _ => return Err("I haven’t entered anything.".into()),
            }
            for (index, &row) in edits.iter().enumerate() {
                if !current(&job) {
                    return Err(if index == 0 {
                        "Stopped before editing.".into()
                    } else {
                        format!("Stopped after verifying {index} of {total} changes.")
                    });
                }
                job.before_field(state.reader.snapshot().ledger(), index)
                    .map_err(|e| e.0)?;
                let verified = checked(&|| current(&job), |c, p| unsafe {
                    rv_enter_field(native.0, row as u32, c, p)
                });
                match verified {
                    1 => {}
                    2 => return Err(format!("I verified {} of {total} changes. A later field changed on the page, so I stopped.", index+1)),
                    0 if index==0 => return Err("I stopped before editing. Check the record before trying again.".into()),
                    0 => return Err(format!("I verified {index} of {total} changes. I stopped before editing “{}”.",proposal.label(row))),
                    _ => return Err(format!("I verified {index} of {total} changes. Check “{}” before continuing.",proposal.label(row))),
                }
            }
            Ok(None)
        };
        match apply() {
            Ok(Some(draft)) => {
                job.keep_draft(state.reader.snapshot().ledger(), &draft)
                    .map_err(|e| e.0)?;
                return Ok(json!({"form":proposal,"kept":true,"detail":draft}));
            }
            Ok(None) => {}
            Err(reason) => {
                job.interrupted().map_err(|e| e.0)?;
                return Err(reason);
            }
        }
        return job
            .form_complete(state.reader.snapshot().ledger())
            .map(|detail| json!({"form":proposal,"kept":false,"edits":edits,"detail":detail}))
            .map_err(|e| e.0);
    }
    match unsafe { rv_destination(native.0) } {
        1 => {}
        -1 => return Err("Canceled. No chart shared or draft started.".into()),
        -2 => return Err("TextEdit Automation access is off. No chart shared or draft started.".into()),
        _ => return Err("Open TextEdit and close any dialogs, then select the chart again. No draft was started.".into()),
    }
    let account = state.quota.billing_account();
    let bin = state.claude_bin.lock().unwrap().clone();
    let dir = state.engine_dir.lock().unwrap().clone();
    let current=||unsafe {rv_live(native.0)}
        && state.reader.snapshot().active_binding()==Some(&binding)
        && state.quota.billing_account().id==account.id;
    // Warm an empty, tool-free process while the person chooses a region.
    // A canceled selection drops the receiver immediately, including on a cold launch.
    let (send, ready) = std::sync::mpsc::sync_channel(1);
    let owner = app.clone();
    let scope = binding.clone();
    let billing = account.clone();
    std::thread::spawn(move || {
        let state = owner.state::<AppState>();
        let prepare = || {
            let runtime = verify_engine(&dir).map_err(|_| PROVIDER)?;
            let mut profile =
                EngineProfile::prepare(&dir, &state.data_dir, runtime).map_err(|_| PROVIDER)?;
            profile
                .scope_to_chat(&scope, state.reader.snapshot().ledger())
                .map_err(|_| PROVIDER)?;
            profile.claude_account = Some(billing);
            profile.billing = Some(std::sync::Arc::downgrade(&state.quota));
            profile.token_sink = Some(state.quota.token_sink());
            Proposal::prepare(&bin, &profile)
                .map(|locator| (locator, bin, profile))
                .map_err(|_| PROVIDER)
        };
        drop(send.send(prepare()));
    });
    let crop:Crop=checked(&current,|c,p|take(unsafe {rv_select(native.0,c,p)}))
        .ok_or("No chart shared. If macOS asked for screen access, check that choice first. Try the chart again on a secure page in Safari or Chrome. You can also send a cropped picture.")?;
    let root = state.data_dir.join("engine-state");
    let started = std::time::Instant::now();
    let (provider, bin, profile) = loop {
        if !current() {
            return Err(STOPPED.into());
        }
        match ready.recv_timeout(std::time::Duration::from_millis(100)) {
            Ok(result) => break result?,
            Err(std::sync::mpsc::RecvTimeoutError::Timeout) if started.elapsed().as_secs() < 20 => {
                continue
            }
            _ => return Err(PROVIDER.into()),
        }
    };
    // The reader warms without an image during location and review. No
    // provider conversation, turn history or requested label is reused.
    let reader = provider.reader(&bin, &profile).map_err(|_| PROVIDER)?;
    let work = || -> Result<Value, String> {
        let job = Job::register(&root, state.reader.snapshot().ledger(), &binding, turn)
            .map_err(|e| e.0)?;
        let point = provider.locate(
            task,
            &crop.png,
            (crop.width, crop.height),
            || !current() || !job.live(state.reader.snapshot().ledger()),
            || Proposal::prepare(&bin, &profile),
        );
        let point = match point {
            Ok(p) => p,
            Err(e) => {
                job.interrupted().map_err(|e| e.0)?;
                return Err(e.into());
            }
        };
        let review = Review::new(job, state.reader.snapshot().ledger(), point, crop.site)
            .map_err(|e| e.0)?;
        let subject = CString::new(review.subject()).map_err(|_| STOPPED)?;
        eprintln!(
            "[richvision] chart proposal ready in {} ms",
            started.elapsed().as_millis()
        );
        let choice = checked(
            &|| current() && review.job().live(state.reader.snapshot().ledger()),
            |c, p| unsafe { rv_review(native.0, subject.as_ptr(), c, p) },
        );
        if choice != 1 {
            review.cancel().map_err(|e| e.0)?;
            return Err(match choice {
                -2=>"Open TextEdit and close any dialogs, then select the chart again. No draft was started.",
                2=>"Change the request or select a different chart. No draft was started.",
                _=>STOPPED
            }.into());
        }
        let site = review.site().to_owned();
        let mut quote = false;
        progress("pointer");
        review
            .allow_once(
                current,
                &state.reader,
                |point, live| {
                    let tip: Sample = reader.sample(|| {
                        checked(live, |c, p| {
                            take(unsafe { rv_read(native.0, point.x, point.y, c, p) })
                        })
                    })?;
                    progress("checking");
                    let reading = reader.read(
                        point,
                        &tip.png,
                        (crop.width, crop.height),
                        || !live(),
                        |x, y, line, amount| {
                            let (Ok(row), Ok(text)) = (CString::new(line), CString::new(amount))
                            else {
                                return false;
                            };
                            live()
                                && unsafe {
                                    rv_confirm(
                                        native.0,
                                        x,
                                        y,
                                        row.as_ptr(),
                                        text.as_ptr(),
                                        &mut quote,
                                    )
                                }
                        },
                        || Proposal::prepare(&bin, &profile),
                    );
                    if reading.is_none() && live() {
                        let png = CString::new(tip.png).ok()?;
                        checked(live, |c, p| unsafe {
                            rv_unclear(native.0, png.as_ptr(), c, p)
                        });
                    }
                    reading
                },
                |s, live| {
                    progress("writing");
                    CString::new(s).is_ok_and(|text| {
                        checked(live, |c, p| unsafe {
                            rv_create(native.0, token.as_ptr(), text.as_ptr(), c, p)
                        })
                    })
                },
            )
            .map(|(value, read)| {
                json!({
                    "detail":value, "series":read.series, "period":read.period,
                    "line":quote.then_some(read.line), "displayed":read.displayed, "site":site
                })
            })
            .map_err(|e| e.0)
    };
    work()
}

// Revocation only. Stop never needs a live account, company or model.
#[richos_command::command]
pub fn vision_stop(window: tauri::WebviewWindow) -> bool {
    window.label() == "main" && unsafe { rv_stop() }
}

// Settings reads what is allowed, ends it and chooses what shows. No command
// gives it: a page cannot.
#[richos_command::command]
pub fn vision_allowed(window: tauri::WebviewWindow) -> Option<Value> {
    (window.label() == "main").then(|| take(unsafe { rv_allowed() })).flatten()
}

#[richos_command::command]
pub fn vision_ask_each_job(window: tauri::WebviewWindow) -> Result<(), String> {
    if window.label() == "main" && unsafe { rv_ask_each_job() } {
        return Ok(());
    }
    Err("RichOS couldn’t save this, so Rich still uses your Mac without asking. Press it once more.".into())
}

#[richos_command::command]
pub fn vision_show(window: tauri::WebviewWindow, what: String) -> bool {
    CString::new(what).is_ok_and(|what| window.label() == "main" && unsafe { rv_show(what.as_ptr()) })
}

#[richos_command::command]
pub fn vision_chart(
    app: AppHandle,
    window: tauri::WebviewWindow,
    thread_id: String,
    turn_id: String,
    light: bool,
) -> Result<Value, String> {
    if window.label() != "main" || turn_id.is_empty() {
        return Err(STOPPED.into());
    }
    run(&app, &thread_id, &turn_id, false, light)
}

#[richos_command::command]
pub fn vision_form(
    app: AppHandle,
    window: tauri::WebviewWindow,
    thread_id: String,
    turn_id: String,
    light: bool,
) -> Result<Value, String> {
    if window.label() != "main" || turn_id.is_empty() {
        return Err(STOPPED.into());
    }
    run(&app, &thread_id, &turn_id, true, light)
}

#[richos_command::command]
pub fn vision_open_draft(
    app: AppHandle,
    window: tauri::WebviewWindow,
    thread_id: String,
    turn_id: String,
) -> bool {
    let state = app.state::<AppState>();
    let view = state.reader.snapshot();
    if window.label() != "main"
        || !view.active_binding().is_some_and(|binding| {
            binding.thread_id() == thread_id
                && view
                    .ledger()
                    .thread_turn_scoped(binding, &turn_id)
                    .ok()
                    .flatten()
                    .is_some_and(|t| !t.quarantined && t.superseded_by.is_none())
        })
    {
        return false;
    }
    CString::new(turn_id).is_ok_and(|id| unsafe { rv_open_draft(id.as_ptr()) })
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn native_callback_checks_the_owner_again_and_refuses_after_stop() {
        let live = std::cell::Cell::new(true);
        checked(&|| live.get(), |check, context| {
            assert!(check(context));
            live.set(false);
            assert!(!check(context));
        });
    }

    #[test]
    fn only_changed_rows_may_receive_input() {
        assert_eq!(edited_rows(-1, 3), None);
        assert_eq!(edited_rows(8, 3), None);
        assert_eq!(edited_rows(0, 3), Some(vec![]));
        assert_eq!(edited_rows(0b101010, 6), Some(vec![1, 3, 5]));
        assert_eq!(edited_rows(0b010, 3), Some(vec![1]));
    }

    #[test]
    fn missing_or_malformed_selection_never_becomes_an_empty_crop() {
        assert!(take::<Crop>(std::ptr::null_mut()).is_none());
        let empty = CString::new("{}").unwrap();
        assert!(take::<Crop>(unsafe { libc::strdup(empty.as_ptr()) }).is_none());
    }
}
