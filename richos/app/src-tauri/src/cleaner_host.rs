//! RichCleaner's desktop owner. One active capture/filing operation and one personal catalog.
use crate::{
    cleaner_native::Native,
    dictation::ipc::{AppMessage, ToolMessage},
    AppState,
};
use richos_core::cleaner::{self, choice::{FolderContext, Prepared}, Catalog, Entry, Files, FilingChoice, Identity, MoveTime, Phase};
use serde_json::{json, Value};
use std::{
    path::{Path, PathBuf},
    sync::{
        atomic::{AtomicBool, AtomicU64, Ordering},
        Arc, Mutex,
    },
    time::{Duration, Instant},
};
use tauri::{AppHandle, Emitter, Manager};
mod batch;
mod folders;
mod schedule;
const EVENT: &str = "rich://cleaner";
pub(crate) const PANEL: &str = "cleaner-panel";
struct Active {
    id: String,
    target: Option<Value>,
    entry: Option<String>,
    batch: Option<batch::ActiveBatch>,
    stage: String,
    cancel: Arc<AtomicBool>,
    chooser: Option<Arc<Prepared>>,
    timings: FilingTimings,
    move_time: MoveTime,
    finished_at: u64,
    cleaned: bool,
}
struct FilingTimings {
    checking: Instant,
    listening: Option<Instant>,
    writing: Option<Instant>,
    saved: Option<Instant>,
    inbox: Option<Instant>,
    choosing: Option<Instant>,
    filing: Option<Instant>,
}
impl Default for FilingTimings {
    fn default() -> Self {
        Self {
            checking: Instant::now(),
            listening: None,
            writing: None,
            saved: None,
            inbox: None,
            choosing: None,
            filing: None,
        }
    }
}
impl FilingTimings {
    fn stage(&mut self, name: &str, at: Instant) {
        let slot = match name {
            "listening" => &mut self.listening,
            "writing" => &mut self.writing,
            "saved" => &mut self.saved,
            "inbox-pending" => &mut self.inbox,
            "choosing" => &mut self.choosing,
            "filing" => &mut self.filing,
            _ => return,
        };
        slot.get_or_insert(at);
    }

    fn record(&self, id: &str, build: &str, outcome: &str, published: Instant) -> Value {
        let span = |from: Option<Instant>, to: Option<Instant>| {
            from.zip(to)
                .and_then(|(from, to)| to.checked_duration_since(from))
                .map(|duration| duration.as_millis() as u64)
        };
        json!({
            "id": id,
            "build": build,
            "outcome": outcome,
            "checking_to_listening_ms": span(Some(self.checking), self.listening),
            "writing_to_note_saved_ms": span(self.writing, self.saved),
            "note_saved_to_inbox_ms": span(self.saved, self.inbox),
            "choosing_to_filing_ms": span(self.choosing, self.filing),
            "filing_to_result_ms": span(self.filing, Some(published)),
            "writing_to_result_ms": span(self.writing, Some(published)),
        })
    }
}
pub struct Host {
    active: Mutex<Option<Active>>,
    view: Mutex<Value>,
    mutation: Mutex<()>,
    /// Counts every panel view put on screen; a dismissal names the one it is for.
    shown: AtomicU64,
    /// Counts every request to let a finished panel leave, so only the latest timer acts.
    leave: AtomicU64,
    /// Whether RichScribe's key tap is listening for Escape on the panel's behalf.
    escape: AtomicBool,
}
impl Default for Host {
    fn default() -> Self {
        Self {
            active: Mutex::new(None),
            view: Mutex::new(json!({"stage":"idle"})),
            mutation: Mutex::new(()),
            shown: AtomicU64::new(0),
            leave: AtomicU64::new(0),
            escape: AtomicBool::new(false),
        }
    }
}
fn catalog(app: &AppHandle) -> Result<Catalog, String> {
    Catalog::open(
        &app.state::<AppState>()
            .data_dir
            .join("RichCleaner/library.sqlite"),
    )
}
fn settings(app: &AppHandle) -> Result<(bool, Option<PathBuf>), String> {
    let state = app.state::<AppState>();
    let config = state
        .config
        .lock()
        .map_err(|_| "Settings are unavailable")?;
    let (on, root) = config.cleaner();
    Ok((on, root.map(PathBuf::from)))
}
fn link(app: &AppHandle, id: &str, action: &str, payload: Value) -> Result<(), String> {
    let link = app
        .try_state::<Arc<crate::dictation_app::Link>>()
        .ok_or("RichScribe is starting. Try again when it is ready")?;
    if !link.send(&AppMessage::Cleaner {
        id: id.into(),
        action: action.into(),
        payload,
    }) {
        return Err("RichScribe is not connected. Open its settings".into());
    }
    Ok(())
}
fn host(app: &AppHandle) -> Arc<Host> {
    app.state::<Arc<Host>>().inner().clone()
}
/// Round 140.1 rule 0: while a finished panel is on screen, Escape closes it even though the
/// panel never takes the keyboard. RichScribe's key tap hears it, as it hears the RichScribe key.
fn escape_watch(app: &AppHandle, h: &Host, on: bool) {
    if h.escape.swap(on, Ordering::AcqRel) == on {
        return;
    }
    if let Err(e) = link(app, "panel", "escape", json!({"on":on})) {
        eprintln!("[richos] RichCleaner Escape: {e}");
    }
}
/// The pointer is resting on the capture panel (it holds a finished panel on screen).
fn pointer_on_panel(app: &AppHandle) -> bool {
    let Some(panel) = app.get_webview_window(PANEL) else { return false };
    let (Ok(pointer), Ok(at), Ok(size)) = (app.cursor_position(), panel.outer_position(), panel.outer_size()) else {
        return false;
    };
    pointer.x >= at.x as f64
        && pointer.y >= at.y as f64
        && pointer.x < at.x as f64 + size.width as f64
        && pointer.y < at.y as f64 + size.height as f64
}
/// Takes a finished panel off the screen. Nothing about the file changes. `shown` names the
/// view the user dismissed; a newer view on screen by then stays.
fn dismiss(app: &AppHandle, shown: u64) {
    let h = host(app);
    if h.shown.load(Ordering::Acquire) != shown {
        return;
    }
    h.leave.fetch_add(1, Ordering::AcqRel);
    escape_watch(app, &h, false);
    drop(app.emit_to(PANEL, "cleaner-leave", json!({"shown":shown})));
    let app = app.clone();
    std::thread::spawn(move || {
        // The panel fades for 220 ms (`.kd-leaving`) before it is ordered out.
        std::thread::sleep(Duration::from_millis(240));
        let h = host(&app);
        {
            let mut view = h.view.lock().unwrap_or_else(|p| p.into_inner());
            if h.shown.load(Ordering::Acquire) != shown {
                return;
            }
            *view = json!({"stage":"idle","shown":shown});
        }
        let handle = app.clone();
        if let Err(e) = app.run_on_main_thread(move || {
            if host(&handle).shown.load(Ordering::Acquire) != shown {
                return;
            }
            if let Some(window) = handle.get_webview_window(PANEL) {
                if let Ok(ns) = window.ns_window() {
                    crate::dictation::appkit::Win(ns as *mut _).hide();
                }
            }
            drop(handle.emit_to(PANEL, EVENT, json!({"stage":"idle","shown":shown})));
        }) {
            eprintln!("[richos] RichCleaner panel: {e}");
        }
    });
}
fn show(app: &AppHandle, mut value: Value) {
    let h = host(app);
    let previous = h.view.lock().unwrap_or_else(|p| p.into_inner()).clone();
    let fast = app
        .state::<AppState>()
        .config
        .lock()
        .map(|c| c.cleaner_inbox_first())
        .unwrap_or(false);
    let same = previous["id"] == value["id"];
    let quiet = value["force"] != true
        && fast
        && !matches!(value["moveTime"].as_str(), Some("hours" | "day" | "week" | "month" | "never"))
        && value["noteSaved"] == true
        && (matches!(value["stage"].as_str(), Some("choosing" | "filing"))
            || same && previous["quiet"] == true);
    value["quiet"] = json!(quiet);
    value["shown"] = json!(h.shown.fetch_add(1, Ordering::AcqRel) + 1);
    h.leave.fetch_add(1, Ordering::AcqRel);
    escape_watch(app, &h, false);
    *h.view.lock().unwrap_or_else(|p| p.into_inner()) = value.clone();
    if let Err(e) = app.emit(EVENT, &value) {
        eprintln!("[richos] RichCleaner state: {e}");
    }
    let app2 = app.clone();
    if let Err(e) = app.run_on_main_thread(move || {
        if app2.get_webview_window("main").is_none() {
            return;
        }
        if let Err(e) = build_panel(&app2) {
            eprintln!("[richos] RichCleaner panel: {e}");
            return;
        }
        if let Some(window) = app2.get_webview_window(PANEL) {
            if let Ok(ns) = window.ns_window() {
                let win = crate::dictation::appkit::Win(ns as *mut _);
                if quiet {
                    win.hide();
                } else {
                    win.show();
                }
            }
        }
    }) {
        eprintln!("[richos] RichCleaner panel: {e}");
    }
}
fn stage(app: &AppHandle, id: &str, name: &str, extra: Value) {
    let h = host(app);
    let mut active = h.active.lock().unwrap_or_else(|p| p.into_inner());
    if id != "recovery" {
        let Some(operation) = active.as_mut().filter(|a| a.id == id) else { return };
        operation.timings.stage(name, Instant::now());
    }
    let mut value = h.view.lock().unwrap_or_else(|p| p.into_inner()).clone();
    value["id"] = json!(id);
    value["stage"] = json!(name);
    if let Some(fields) = extra.as_object() {
        for (k, v) in fields {
            value[k] = v.clone();
        }
    }
    show(app, value);
}
fn finish(app: &AppHandle, id: &str, mut value: Value) {
    let h = host(app);
    let mut active = h.active.lock().unwrap_or_else(|p| p.into_inner());
    let Some(done) = active.take_if(|op| op.id == id) else {
        return;
    };
    done.cancel.store(true, Ordering::Release);
    if let Some(chooser) = &done.chooser {
        chooser.cancel();
    }
    if let Err(e) = link(app, id, "release", json!({})) {
        eprintln!("[richos] RichCleaner release: {e}");
    }
    let outcome = value["stage"].as_str().unwrap_or("unknown").to_string();
    value["cleaned"] = json!(done.cleaned);
    show(app, value);
    let published = Instant::now();
    drop(active);
    let record = done.timings.record(id, &app.package_info().version.to_string(), &outcome, published);
    crate::dictation::log::line(&format!("RichCleaner filing {record}"));
}
fn error(app: &AppHandle, id: &str, message: String) {
    capture_error(app, id, message, Value::Null);
}
/// `input`: the sound input listened to, for the problem that nothing was heard.
fn capture_error(app: &AppHandle, id: &str, message: String, input: Value) {
    let h = host(app);
    let value = h.view.lock().unwrap_or_else(|p| p.into_inner()).clone();
    finish(
        app,
        id,
        json!({"id":id,"stage":"error","message":message,"input":input,"file":value["file"],
            "noteSaved":value["noteSaved"],"entry":value["entry"],"batch":value["batch"],
            "batchNote":value["batchNote"],"force":value["batch"].is_object()}),
    );
}
fn located(app: &AppHandle, entry: &mut Entry, path: PathBuf) {
    if entry.path != path {
        if entry.path.parent() != path.parent() {
            entry.scheduled = None;
        }
        // Found again, somewhere: it is no longer a file RichCleaner could not find.
        entry.not_moved = None;
        if let Some(parent) = path.parent() {
            entry.folder = settings(app)
                .ok()
                .and_then(|(_, root)| root)
                .and_then(|root| {
                    parent
                        .strip_prefix(root)
                        .ok()
                        .map(|p| p.to_string_lossy().to_string())
                })
                .unwrap_or_else(|| parent.to_string_lossy().to_string());
            entry.inbox = entry.folder == "Inbox";
        }
        entry.path = path;
    }
}
fn profile(
    app: &AppHandle,
) -> Result<(PathBuf, richos_core::engine_profile::EngineProfile), String> {
    let state = app.state::<AppState>();
    let engine = state
        .engine_dir
        .lock()
        .map_err(|_| "The model connection is unavailable")?
        .clone();
    let runtime = richos_core::runtime::verify_engine(&engine).map_err(|e| e.to_string())?;
    let mut profile =
        richos_core::engine_profile::EngineProfile::prepare(&engine, &state.data_dir, runtime)
            .map_err(|e| e.0)?;
    profile.claude_account = Some(state.quota.lease_account());
    profile.token_sink = Some(state.quota.token_sink());
    let bin = state
        .claude_bin
        .lock()
        .map_err(|_| "The model is unavailable")?
        .clone();
    Ok((bin, profile))
}
fn start_chooser(app: &AppHandle, id: &str) -> Arc<Prepared> {
    let app = app.clone();
    let id = id.to_owned();
    Arc::new(Prepared::start(move || {
        let began = Instant::now();
        let result = profile(&app).map_err(|_| "The model connection is unavailable".to_string());
        let record = json!({
            "id":id,
            "build":app.package_info().version.to_string(),
            "profile_ms":began.elapsed().as_millis() as u64,
            "outcome":if result.is_ok() {"ready"} else {"unavailable"},
        });
        crate::dictation::log::line(&format!("RichCleaner profile {record}"));
        result
    }))
}
fn folder_context(db: &Catalog, root: &Path, id: &str) -> Result<FolderContext, String> {
    let began = Instant::now();
    let recent = db.recent_filed_paths()?;
    let context = folders::scan(root, &recent);
    let record = json!({"id":id,"scan_ms":began.elapsed().as_millis() as u64,
        "labels":context.labels.len(),"scan_complete":context.complete});
    crate::dictation::log::line(&format!("RichCleaner folders {record}"));
    Ok(context)
}
fn validated_filing_root(app: &AppHandle, native: &Native) -> Result<PathBuf, String> {
    let root = settings(app)?.1.ok_or("Choose your filing folder in RichCleaner settings")?;
    native.request(json!({"action":"validate-root","path":root}))?;
    Ok(root)
}
fn folder_request_context(id: &str, wire_labels: usize, wire_complete: bool) {
    let record = json!({"id":id,"wire_labels":wire_labels,"wire_complete":wire_complete});
    crate::dictation::log::line(&format!("RichCleaner folder request context {record}"));
}
pub fn start(app: &AppHandle, _main: objc2::MainThreadMarker) -> Result<(), String> {
    crate::dictation::log::init(&app.state::<AppState>().data_dir);
    app.manage(Arc::new(Host::default()));
    if settings(app)?.0 {
        build_panel(app)?;
        eprintln!("[richos] RichCleaner: startup panel ready");
        let app = app.clone();
        std::thread::spawn(move || {
            if let Err(e) = Native::bundled().and_then(|native| {
                catalog(&app).and_then(|mut db| recover_idle(&app, &mut db, &native))
            }) {
                stage(
                    &app,
                    "recovery",
                    "error",
                    json!({"message":format!("The library needs attention: {e}")}),
                );
            }
        });
    }
    schedule::start(app.clone());
    Ok(())
}
fn recover_idle(app: &AppHandle, db: &mut Catalog, native: &Native) -> Result<(), String> {
    let h = host(app);
    let _mutation = h.mutation.lock().map_err(|_| "File operations unavailable")?;
    let active = h.active.lock().map_err(|_| "Operation state unavailable")?;
    if active.is_none() {
        cleaner::recover(db, native)?;
    }
    Ok(())
}
/// [`build_panel`] from a window command. A command's body runs on a tokio worker
/// (`#[richos_command::command]`), and `build_panel`'s AppKit calls (`make_panel`'s
/// `object_setClass` and `setStyleMask:`) are main-thread only: made from the worker, they raced
/// the main thread setting the new webview up, and pressing the RichCleaner switch quit RichOS
/// with no panic line. So the build runs on the main thread and is waited for.
/// If the main thread does not answer in time the panel is still built there when it gets to
/// it, and `show` builds it on demand in any case, so enabling does not fail for that.
fn build_panel_on_main(app: &AppHandle) -> Result<(), String> {
    let handle = app.clone();
    match crate::dictation::bar::ask_main(app, move || build_panel(&handle)) {
        Some(built) => built,
        None => {
            eprintln!("[richos] RichCleaner panel: the main thread did not answer in time; it is built when first shown");
            Ok(())
        }
    }
}
/// Main thread only (AppKit): from `start` in setup, from `show`'s main-thread closure, and from
/// a command only through [`build_panel_on_main`].
fn build_panel(app: &AppHandle) -> Result<(), String> {
    if app.get_webview_window(PANEL).is_some() {
        return Ok(());
    }
    let panel = tauri::WebviewWindowBuilder::new(
        app,
        PANEL,
        tauri::WebviewUrl::App("cleaner.html?panel=1".into()),
    )
    .title("RichCleaner")
    .decorations(false)
    .transparent(true)
    .shadow(false)
    .visible(false)
    .focused(false)
    .focusable(true)
    .skip_taskbar(true)
    .always_on_top(true)
    .visible_on_all_workspaces(true)
    .accept_first_mouse(true)
    .inner_size(728., 340.)
    .build()
    .map_err(|e| e.to_string())?;
    let ns = crate::dictation::appkit::Win(panel.ns_window().map_err(|e| e.to_string())? as *mut _);
    ns.make_panel(true)?;
    ns.float_everywhere();
    // Position with the existing dictation screen convention. No window activation.
    if let Some(monitor) = panel.current_monitor().map_err(|e| e.to_string())? {
        let scale = monitor.scale_factor();
        let size = monitor.size();
        let pos = monitor.position();
        panel
            .set_position(tauri::LogicalPosition::new(
                pos.x as f64 / scale + (size.width as f64 / scale - 728.) / 2.,
                pos.y as f64 / scale + size.height as f64 / scale - 430.,
            ))
            .map_err(|e| e.to_string())?;
    }
    Ok(())
}
/// Hidden feature panels must not keep the application alive after its main window closes.
/// Called once the main window has been ordered off screen.
pub fn main_window_closing(app: &AppHandle) {
    if let Some(h) = app.try_state::<Arc<Host>>() {
        if let Ok(active) = h.active.lock() {
            if let Some(a) = active.as_ref() {
                if a.stage != "filing" {
                    a.cancel.store(true, Ordering::Release);
                    if let Some(chooser) = &a.chooser {
                        chooser.cancel();
                    }
                    if let Err(e) = link(app, &a.id, "cancel", json!({})) {
                        eprintln!("[richos] RichCleaner close: {e}");
                    }
                }
            }
        }
    }
    if let Some(feature) = app.get_webview_window("cleaner") {
        if let Err(e) = feature.destroy() {
            eprintln!("[richos] RichCleaner window close: {e}");
        }
    }
    // The panel is destroyed as the window it was built as (`Win::retire_panel`): destroyed as a
    // panel, its webview's removal throws into the event loop and ends RichOS.
    if let Some(panel) = app.get_webview_window(PANEL) {
        let closing = panel.clone();
        if let Err(e) = panel.run_on_main_thread(move || {
            let retired = closing
                .ns_window()
                .map_err(|e| e.to_string())
                .and_then(|ns| crate::dictation::appkit::Win(ns as *mut _).retire_panel());
            match retired {
                Ok(()) => {
                    if let Err(e) = closing.destroy() {
                        eprintln!("[richos] RichCleaner window close: {e}");
                    }
                }
                Err(e) => eprintln!("[richos] RichCleaner panel stays, hidden: {e}"),
            }
        }) {
            eprintln!("[richos] RichCleaner window close: {e}");
        }
    }
}
pub fn on_message(app: &AppHandle, message: Option<&ToolMessage>) {
    let Some(message) = message else { return };
    if matches!(message, ToolMessage::State { .. }) {
        if let Ok((enabled, _)) = settings(app) {
            if let Err(e) = link(app, "settings", "mode", json!({"enabled":enabled})) {
                eprintln!("[richos] RichCleaner mode: {e}");
            }
        }
        return;
    }
    let ToolMessage::Cleaner {
        id,
        action,
        payload,
    } = message
    else {
        return;
    };
    match action.as_str() {
        "passthrough" => {
            let h = host(app);
            let mut active = h.active.lock().unwrap_or_else(|p| p.into_inner());
            if active.as_ref().is_some_and(|a| a.id == *id) {
                active.take();
                drop(active);
                *h.view.lock().unwrap_or_else(|p| p.into_inner()) = json!({"stage":"idle"});
                if let Some(window) = app.get_webview_window(PANEL) {
                    if let Err(e) = window.hide() {
                        eprintln!("[richos] RichCleaner panel: {e}");
                    }
                }
            }
        }
        "checking" => {
            let h = host(app);
            let mut active = h.active.lock().unwrap_or_else(|p| p.into_inner());
            if active.is_some() {
                drop(active);
                let mut busy = h.view.lock().unwrap_or_else(|p| p.into_inner()).clone();
                busy["stage"] = json!("busy");
                busy["force"] = json!(true);
                busy["message"]=json!("Still sorting the previous file. Open Recent files for its location or Undo, then try again");
                show(app, busy);
                if let Err(e) = link(
                    app,
                    id,
                    "cancel",
                    json!({"message":"RichCleaner is still sorting the previous file. Try again when it finishes"}),
                ) {
                    eprintln!("[richos] RichCleaner busy: {e}");
                }
                return;
            }
            *active = Some(Active {
                id: id.clone(),
                target: None,
                entry: None,
                batch: None,
                stage: "checking".into(),
                cancel: Arc::new(AtomicBool::new(false)),
                chooser: None,
                timings: FilingTimings::default(),
                move_time: MoveTime::Now,
                finished_at: 0,
                cleaned: false,
            });
            drop(active);
            show(
                app,
                json!({"id":id,"stage":"checking","key":payload["key"],"noteSaved":false}),
            );
        }
        "target" => {
            if !target_is_pending(&host(app), id) {
                return;
            }
            let app = app.clone();
            let id = id.clone();
            let payload = payload.clone();
            std::thread::spawn(move || {
                if let Err(e) = begin_target(&app, &id, payload) {
                    error(&app, &id, e);
                }
            });
        }
        "listening" | "writing" => {
            let h = host(app);
            let mut active = h.active.lock().unwrap_or_else(|p| p.into_inner());
            if let Some(a) = active.as_mut().filter(|a| a.id == *id && !a.cancel.load(Ordering::Acquire)) {
                a.stage = action.clone();
                if action == "writing" {
                    a.finished_at = payload["finishedAt"].as_u64().unwrap_or_else(richos_core::util::now_millis);
                }
                let move_time = a.move_time;
                drop(active);
                stage(
                    app,
                    id,
                    action,
                    json!({"key":payload["key"],"started":richos_core::util::now_millis(),"moveTime":move_time}),
                );
            }
        }
        "move-step" => {
            if let Err(error) = select_move_time(app, id, |time| time.step(payload["backward"] == true)) {
                eprintln!("[richos] RichCleaner timing selection: {error}");
            }
        }
        "preview" => {
            let h = host(app);
            let active = h.active.lock().unwrap_or_else(|p| p.into_inner());
            if active.as_ref().is_some_and(|a| a.id == *id && a.stage == "listening") {
                if let Err(error) = app.emit_to(PANEL, "cleaner-preview", json!({"id":id,"preview":payload})) {
                    eprintln!("[richos] RichCleaner preview: {error}");
                }
            }
        }
        "transcript" => {
            let app = app.clone();
            let id = id.clone();
            let note = payload["note"].as_str().unwrap_or_default().to_string();
            let cleaned = payload["cleaned"] == true;
            std::thread::spawn(move || {
                if let Err(e) = accept(&app, &id, note, cleaned) {
                    error(&app, &id, e);
                }
            });
        }
        "level" => {
            if host(app)
                .active
                .lock()
                .unwrap_or_else(|p| p.into_inner())
                .as_ref()
                .is_none_or(|a| a.id != *id)
            {
                return;
            }
            if let Err(e) = app.emit_to(PANEL, "cleaner-level", payload["level"].clone()) {
                eprintln!("[richos] RichCleaner meter: {e}");
            }
        }
        "canceled" => canceled(app, id),
        "dismiss" => dismiss(app, host(app).shown.load(Ordering::Acquire)),
        "error" => capture_error(
            app,
            id,
            payload["message"]
                .as_str()
                .unwrap_or("Capture could not start")
                .into(),
            payload["input"].clone(),
        ),
        _ => {}
    }
}
fn target_is_pending(h: &Host, id: &str) -> bool {
    h.active.lock().unwrap_or_else(|error| error.into_inner()).as_ref()
        .is_some_and(|op| op.id == id && !op.cancel.load(Ordering::Acquire))
}
fn begin_target(app: &AppHandle, id: &str, target: Value) -> Result<(), String> {
    if target.get("targets").is_some() {
        return batch::begin(app, id, target);
    }
    let native = Native::bundled()?;
    let path = PathBuf::from(target["path"].as_str().ok_or("No file was selected")?);
    let identity: Identity =
        serde_json::from_value(target["identity"].clone()).map_err(|e| e.to_string())?;
    // Describing a file never waits for its contents (round 140.1 rule 1).
    let (_, current, remote) = native.resolve_move(&path, &identity)?;
    if !identity.still(&current, remote) {
        return Err("The selected file changed. Try again".into());
    }
    let h = host(app);
    let mutation = h.mutation.lock().map_err(|_| "File operations unavailable")?;
    let db = catalog(app)?;
    if let Some(mut entry) = db.by_identity(identity.volume, identity.object)? {
        if matches!(entry.phase, Phase::Draft | Phase::Filed) {
            entry.path = path.clone();
            let on_desktop = path.parent()
                == Some(
                    PathBuf::from(
                        native.request(json!({"action":"directories"}))?["desktop"]
                            .as_str()
                            .ok_or("Desktop unavailable")?,
                    )
                    .as_path(),
                );
            if on_desktop {
                entry.phase = Phase::Draft;
                entry.folder.clear();
                entry.inbox = false;
                entry.pending_sort = false;
            }
            let mut db = db;
            db.save(&entry)?;
            finish(app, id, key_view(id, &entry, on_desktop));
            return Ok(());
        }
        return Err("This file has an operation to recover first".into());
    }
    drop(mutation);
    start_target(app, id, target, json!({"file":{"name":path.file_name().map(|v|v.to_string_lossy()),"path":path}}))
}
/// Round 140.1 rule 10: the key on a file already described says so, with its time and the six
/// choices. A note on the Desktop without a time (back there after Undo filing, or never filed)
/// is a described file too: it stays on the Desktop until one of the six choices is picked.
fn key_view(id: &str, entry: &Entry, on_desktop: bool) -> Value {
    let waiting = entry.scheduled.is_some();
    let stage = if waiting { "scheduled" } else if entry.phase == Phase::Filed { "filed" } else { "draft" };
    json!({"id":id,"stage":stage,"entry":entry,"noteSaved":true,
        "already":waiting || on_desktop && entry.phase == Phase::Draft,
        "file":{"path":entry.path,"name":entry.path.file_name().map(|v|v.to_string_lossy())}})
}
fn start_target(app: &AppHandle, id: &str, target: Value, preview: Value) -> Result<(), String> {
    let h = host(app);
    let mut active = h.active.lock().map_err(|_| "The capture was canceled")?;
    let a = active
        .as_mut()
        .filter(|a| a.id == id && !a.cancel.load(Ordering::Acquire))
        .ok_or("The capture was canceled")?;
    a.target = Some(target);
    a.chooser = Some(start_chooser(app, id));
    a.stage = "starting".into();
    drop(active);
    stage(app, id, "checking", preview);
    link(app, id, "record", json!({}))
}
fn accept(app: &AppHandle, id: &str, note: String, cleaned: bool) -> Result<(), String> {
    let h = host(app);
    let mut active = h.active.lock().map_err(|_| "Capture state unavailable")?;
    let Some(a) = active
        .as_mut()
        .filter(|a| a.id == id && a.stage == "writing")
    else {
        return Ok(());
    };
    if a.cancel.load(Ordering::Acquire) {
        return Ok(());
    }
    a.cleaned = cleaned;
    let target = a.target.clone().ok_or("The recording has no target")?;
    if target.get("targets").is_some() {
        drop(active);
        return batch::accept(app, id, &target, note);
    }
    let path = PathBuf::from(target["path"].as_str().ok_or("Missing target")?);
    let identity = serde_json::from_value(target["identity"].clone()).map_err(|e| e.to_string())?;
    let mut db = catalog(app)?;
    let entry = Entry::new(path, identity, note)?;
    db.save(&entry)?;
    a.entry = Some(entry.id.clone());
    a.stage = "choosing".into();
    let move_time = a.move_time;
    let chooser = a.chooser.clone();
    let cancel = a.cancel.clone();
    drop(active);
    stage(app, id, "saved", json!({"entry":entry,"noteSaved":true}));
    let fast = app
        .state::<AppState>()
        .config
        .lock()
        .map_err(|_| "Settings unavailable")?
        .cleaner_inbox_first();
    if fast && move_time == MoveTime::Now {
        let _mutation = h
            .mutation
            .lock()
            .map_err(|_| "File operations unavailable")?;
        if !cancel.load(Ordering::Acquire) {
            let (native, root) = match Native::bundled().and_then(|native| {
                validated_filing_root(app, &native).map(|root| (native, root))
            }) {
                Ok(ready) => ready,
                Err(problem) => return settle_filing_error(app, id, &mut db, &entry.id, problem),
            };
            let stored = match cleaner::store_inbox(&mut db, &native, &entry.id, &root) {
                Ok(stored) => stored,
                Err(error) => {
                    cleaner::recover(&mut db, &native)?;
                    let current = db.get(&entry.id)?;
                    finish(
                        app,
                        id,
                        json!({"id":id,"stage":"error","message":error,"entry":current,"noteSaved":true}),
                    );
                    return Ok(());
                }
            };
            stage(
                app,
                id,
                "inbox-pending",
                json!({"entry":stored,"noteSaved":true}),
            );
        }
    }
    file_saved(app, id, &entry.id, chooser, cancel)
}
// Caller holds the mutation lock, so Undo and an edited note cannot be overwritten
// by the late completion of a canceled folder request.
fn settle_canceled(
    app: &AppHandle,
    id: &str,
    db: &mut Catalog,
    entry_id: &str,
) -> Result<(), String> {
    let entry = cleaner::cancel_sort(db, entry_id)?;
    let stage = if entry.phase != Phase::Filed { "draft" } else if entry.inbox { "inbox" } else { "filed" };
    finish(
        app,
        id,
        json!({"id":id,"stage":stage,"entry":entry,"noteSaved":true}),
    );
    Ok(())
}
fn settle_filing_error(
    app: &AppHandle, id: &str, db: &mut Catalog, entry_id: &str, problem: String,
) -> Result<(), String> {
    let entry = cleaner::stop_sort(db, entry_id, Some(problem))?;
    finish(app, id, json!({"id":id,"stage":"error","message":entry.problem,
        "entry":entry,"noteSaved":true,"force":true,"needsFilingFolder":true}));
    Ok(())
}
fn file_saved(
    app: &AppHandle,
    id: &str,
    entry_id: &str,
    chooser: Option<Arc<Prepared>>,
    cancel: Arc<AtomicBool>,
) -> Result<(), String> {
    stage(app, id, "choosing", json!({"noteSaved":true}));
    let h = host(app);
    let mut db = catalog(app)?;
    // The saved record remains Draft or Filed while the panel says Choosing.
    // A canceled refile must leave the previous filing and its Undo intact.
    let entry = db.get(entry_id)?;
    let (native, root) = match Native::bundled().and_then(|native| {
        validated_filing_root(app, &native).map(|root| (native, root))
    }) {
        Ok(ready) => ready,
        Err(problem) => {
            let _mutation = h.mutation.lock().map_err(|_| "File operations are unavailable")?;
            if cancel.load(Ordering::Acquire) {
                return settle_canceled(app, id, &mut db, entry_id);
            }
            return settle_filing_error(app, id, &mut db, entry_id, problem);
        }
    };
    let choice_started = Instant::now();
    let choice = folder_context(&db, &root, id).and_then(|folders| {
        chooser
            .as_ref()
            .ok_or("The model connection is unavailable".to_string())?
            .choose(
                &entry.path.file_name().unwrap_or_default().to_string_lossy(),
                &entry.note,
                &folders,
                |count, complete| folder_request_context(id, count, complete),
            )
    });
    let choice = folder_outcome(choice);
    let record = json!({"id":id,"choice_ms":choice_started.elapsed().as_millis() as u64,
        "decision":if cancel.load(Ordering::Acquire) { "canceled" } else { cleaner::choice::outcome(&choice) }});
    crate::dictation::log::line(&format!("RichCleaner folder result {record}"));
    let _mutation = h
        .mutation
        .lock()
        .map_err(|_| "File operations are unavailable")?;
    if cancel.load(Ordering::Acquire) {
        return settle_canceled(app, id, &mut db, entry_id);
    }
    let (move_time, finished_at) = {
        let mut active = h.active.lock().map_err(|_| "Operation state unavailable")?;
        let a = active
            .as_mut()
            .filter(|a| a.id == id)
            .ok_or("The operation was canceled")?;
        if a.cancel.load(Ordering::Acquire) {
            drop(active);
            return settle_canceled(app, id, &mut db, entry_id);
        }
        a.stage = "filing".into();
        (a.move_time, a.finished_at)
    };
    stage(app, id, "filing", json!({"folder":choice.folder(),"noteSaved":true}));
    match schedule::save_or_file(&mut db, &native, entry_id, &root, &choice, move_time, finished_at) {
        Ok(entry) => {
            if entry.inbox && !matches!(choice, FilingChoice::Inbox { .. }) {
                crate::dictation::log::line(&format!("RichCleaner folder result {}", json!({"id":id,"decision":"destination_unavailable"})));
            }
            finish(app, id, json!({"id":id,"stage":if entry.scheduled.is_some(){"scheduled"}else if entry.inbox{"inbox"}else{"filed"},
                "entry":entry,"noteSaved":true,"message":entry.problem}));
        }
        Err(error) => {
            cleaner::recover(&mut db, &native)?;
            let entry = db.get(entry_id)?;
            finish(
                app,
                id,
                json!({"id":id,"stage":"error","message":error,"entry":entry,"noteSaved":true}),
            );
        }
    }
    Ok(())
}
fn folder_outcome(choice: Result<FilingChoice, String>) -> FilingChoice {
    choice.unwrap_or_else(|error| cleaner::choice::fallback(&error))
}
fn canceled(app: &AppHandle, id: &str) {
    let h = host(app);
    let (entry, chooser) = {
        let mut active = h.active.lock().unwrap_or_else(|p| p.into_inner());
        let Some(a) = active.as_mut().filter(|a| a.id == id) else {
            return;
        };
        if a.stage == "filing" {
            return;
        }
        a.cancel.store(true, Ordering::Release);
        (a.entry.is_some() || a.batch.is_some(), a.chooser.clone())
    };
    if let Some(chooser) = chooser {
        chooser.cancel();
    }
    // The choice worker owns settling an accepted draft. Before acceptance nothing was saved.
    if !entry {
        finish(
            app,
            id,
            json!({"id":id,"stage":"canceled","message":"Nothing was saved. The file was left in place","noteSaved":false}),
        );
    }
}
/// Where files go, as the user reads it: inside the home folder, without it ("Documents/RichCleaner").
fn short_folder(root: &Path, home: Option<&Path>) -> String {
    match home.and_then(|home| root.strip_prefix(home).ok()) {
        Some(rest) if !rest.as_os_str().is_empty() => rest.to_string_lossy().into_owned(),
        _ => root.to_string_lossy().into_owned(),
    }
}
/// The RichCleaner folder: `ok`, or `missing` once a chosen folder is no longer there (moved,
/// renamed, deleted or on a disk that is not connected). Before the first turn-on there is no folder
/// yet and nothing is missing: turning on makes Documents/RichCleaner.
fn folder_state(root: Option<&Path>) -> &'static str {
    match root {
        Some(root) if !root.is_dir() => "missing",
        _ => "ok",
    }
}
/// RichScribe has a voice to listen with: one of its two models is on this Mac. While neither is,
/// its one-time download is still running and RichCleaner starts listening when it is done
/// (round 145 rule 7). A file check only; the tool verifies the model before it uses one.
fn voice_ready() -> bool {
    [richos_voice::dictation::MORE_ACCURATE, richos_voice::dictation::FASTER]
        .iter()
        .any(|id| richos_voice::stt::resolve_model(id).is_ok())
}
/// RichCleaner's own window and the RichOS window (its rail dot and Settings row) read the state
/// again when it changes.
fn changed(app: &AppHandle) {
    drop(app.emit("rich://cleaner-status", json!({})));
}
#[richos_command::command]
pub fn cleaner_status(app: AppHandle) -> Result<Value, String> {
    let (enabled, root) = settings(&app)?;
    let state = app.state::<AppState>();
    let look = crate::dictation::bar::look(&state.data_dir);
    let scribe = crate::dictation::store::read(&state.data_dir)?;
    let (inbox_first, set_up) = {
        let config = state.config.lock().map_err(|_| "Settings unavailable")?;
        (config.cleaner_inbox_first(), config.cleaner_set_up())
    };
    let home = std::env::var_os("HOME").map(PathBuf::from);
    let folder = root.as_deref().map_or_else(|| "Documents/RichCleaner".into(), |root| short_folder(root, home.as_deref()));
    Ok(
        json!({"enabled":enabled,"root":root,"folderName":folder,"folder":folder_state(root.as_deref()),"setUp":set_up,"voiceReady":voice_ready(),"scribeOn":scribe.on,"key":scribe.key(),"theme":look.theme,"fontScale":look.font_scale,"inboxFirst":inbox_first,"operation":*host(&app).view.lock().map_err(|_|"Operation state unavailable")?}),
    )
}
#[richos_command::command]
pub fn cleaner_set_enabled(app: AppHandle, enabled: bool) -> Result<Value, String> {
    let (_, existing) = settings(&app)?;
    let state = app.state::<AppState>();
    let scribe = crate::dictation::store::read(&state.data_dir)?;
    if enabled && !scribe.on {
        return Err("Turn on RichScribe first".into());
    }
    if enabled {
        build_panel_on_main(&app)?;
    }
    if !enabled {
        let h = host(&app);
        let active = h.active.lock().map_err(|_| "Capture state unavailable")?;
        if let Some(a) = active.as_ref().filter(|a| a.stage != "filing") {
            a.cancel.store(true, Ordering::Release);
            if let Some(chooser) = &a.chooser {
                chooser.cancel();
            }
            link(&app, &a.id, "cancel", json!({}))?;
        }
    }
    let root = if enabled {
        let native = Native::bundled()?;
        let directories = native.request(json!({"action":"directories"}))?;
        let root = existing.unwrap_or_else(|| {
            PathBuf::from(directories["documents"].as_str().unwrap_or_default()).join("RichCleaner")
        });
        native.request(json!({"action":"root","path":root}))?;
        let mut db = catalog(&app)?;
        recover_idle(&app, &mut db, &native)?;
        Some(root.to_string_lossy().to_string())
    } else {
        None
    };
    state
        .config
        .lock()
        .map_err(|_| "Settings unavailable")?
        .set_cleaner(enabled, root)
        .map_err(|e| e.to_string())?;
    link(&app, "settings", "mode", json!({"enabled":enabled}))?;
    changed(&app);
    cleaner_status(app)
}
#[richos_command::command]
pub fn cleaner_choose_root(app: AppHandle) -> Result<Value, String> {
    use tauri_plugin_dialog::DialogExt;
    let chosen = app
        .dialog()
        .file()
        .set_title("Where RichCleaner files your originals")
        .blocking_pick_folder();
    if let Some(path) = chosen.and_then(|p| p.into_path().ok()) {
        let native = Native::bundled()?;
        if let Err(why) = native.request(json!({"action":"root","path":path})) {
            // Round 145 rule 10: a folder on another disk would mean copying, so it is refused in the
            // folder row itself, naming the disk the Desktop is on. The chosen folder stays as it was.
            if !why.contains("same disk") {
                return Err(why);
            }
            let disk = native
                .request(json!({"action":"directories"}))
                .ok()
                .and_then(|d| d["desktopDisk"].as_str().filter(|name| !name.is_empty()).map(str::to_owned));
            let home = std::env::var_os("HOME").map(PathBuf::from);
            let mut status = cleaner_status(app)?;
            status["refused"] = json!({"folderName":short_folder(&path, home.as_deref()),"disk":disk});
            return Ok(status);
        }
        let (on, _) = settings(&app)?;
        app.state::<AppState>()
            .config
            .lock()
            .map_err(|_| "Settings unavailable")?
            .set_cleaner(on, Some(path.to_string_lossy().to_string()))
            .map_err(|e| e.to_string())?;
        changed(&app);
    }
    cleaner_status(app)
}
#[richos_command::command]
pub fn cleaner_list(app: AppHandle, query: String, offset: u64) -> Result<Value, String> {
    let db = catalog(&app)?;
    let waiting = if query.trim().is_empty() && offset == 0 { db.waiting(None)? } else { vec![] };
    let page = db.search(&query, offset, 512 * 1024)?;
    let mut result = serde_json::to_value(page).map_err(|e| e.to_string())?;
    result["waiting"] = json!(waiting);
    Ok(result)
}
/// RichCleaner's own window, in front. `sheet` opens its setup or settings sheet in it (round 145
/// rule 1: every way to RichCleaner's setup and settings leads here, never to the RichOS window).
#[richos_command::command]
pub fn cleaner_open_window(app: AppHandle, id: Option<String>, sheet: Option<bool>) -> Result<(), String> {
    let sheet = sheet.unwrap_or(false);
    let id = id.as_deref();
    if id.is_some_and(|id| id.len() != 36 || !id.bytes().all(|c| c.is_ascii_hexdigit() || c == b'-')) {
        return Err("Invalid RichCleaner file ID".into());
    }
    let already_open = app.get_webview_window("cleaner");
    let window = if let Some(window) = &already_open {
        window.show().map_err(|e| e.to_string())?;
        window.clone()
    } else {
        let page = match (id, sheet) {
            (Some(id), _) => format!("cleaner.html?edit={id}"),
            (None, true) => "cleaner.html?sheet=1".into(),
            (None, false) => "cleaner.html".into(),
        };
        let window = tauri::WebviewWindowBuilder::new(
            &app,
            "cleaner",
            tauri::WebviewUrl::App(page.into()),
        )
        .title("RichCleaner")
        .inner_size(900., 580.)
        .min_inner_size(650., 480.)
        .focused(false)
        .build()
        .map_err(|e| e.to_string())?;
        #[cfg(target_os = "macos")]
        window.on_window_event(move |event| {
            let focused = match event {
                tauri::WindowEvent::Focused(focused) => *focused,
                tauri::WindowEvent::Destroyed => false,
                _ => return,
            };
            let _ignored = app.emit_to("main", "rich://cleaner-recording-focus", focused);
        });
        window
    };
    window.set_focus().map_err(|e| e.to_string())?;
    // The recording listener needs to be installed before the window gets focus.
    // Focusing the window alone leaves its initially unfocused webview without Escape.
    window.as_ref().set_focus().map_err(|e| e.to_string())?;
    if let (Some(_), Some(id)) = (&already_open, id) {
        window.emit_to("cleaner", "rich://cleaner-edit", id).map_err(|e| e.to_string())?;
    }
    if already_open.is_some() && sheet && id.is_none() {
        window.emit_to("cleaner", "rich://cleaner-sheet", json!({})).map_err(|e| e.to_string())?;
    }
    Ok(())
}
fn select_move_time(app: &AppHandle, id: &str, select: impl FnOnce(MoveTime) -> MoveTime) -> Result<(), String> {
    let h = host(app);
    let mut active = h.active.lock().map_err(|_| "Capture state unavailable")?;
    if let Some(operation) = active.as_mut().filter(|a| a.id == id && a.stage == "listening") {
        operation.move_time = select(operation.move_time);
        let mut view = h.view.lock().map_err(|_| "Capture state unavailable")?;
        view["moveTime"] = json!(operation.move_time);
        view["moveAt"] = json!(schedule::deadline(operation.move_time, richos_core::util::now_millis()));
        app.emit_to(PANEL, "cleaner-move-time", json!({"id":id,"choice":view["moveTime"],"dueAt":view["moveAt"]}))
            .map_err(|e| e.to_string())?;
    }
    Ok(())
}

fn parse_move_time(value: &str) -> Result<MoveTime, String> {
    serde_json::from_value(json!(value)).map_err(|_| "Unknown move time".into())
}

#[richos_command::command]
pub fn cleaner_capture_control(app: AppHandle, id: String, action: String) -> Result<(), String> {
    if let Some(choice) = action.strip_prefix("move-time:") {
        let choice = parse_move_time(choice)?;
        return select_move_time(&app, &id, |_| choice);
    }
    if action == "cancel" {
        let h = host(&app);
        let active = h.active.lock().map_err(|_| "Capture state unavailable")?;
        let Some(a) = active.as_ref().filter(|a| a.id == id) else {
            return Ok(());
        };
        if a.stage == "filing" {
            return Ok(());
        }
        a.cancel.store(true, Ordering::Release);
        if let Some(chooser) = &a.chooser {
            chooser.cancel();
        }
        let note_accepted = a.entry.is_some() || a.batch.is_some();
        drop(active);
        if !note_accepted {
            if let Err(error) = link(&app, &id, "cancel", json!({})) {
                eprintln!("[richos] RichCleaner cancel before note acceptance: {error}");
            }
            canceled(&app, &id);
        }
        return Ok(());
    }
    match action.as_str() {
        "finish" => link(&app, &id, &action, json!({})),
        _ => Err("Unknown capture action".into()),
    }
}
#[richos_command::command]
pub async fn cleaner_action(
    app: AppHandle,
    id: String,
    action: String,
    note: Option<String>,
) -> Result<Value, String> {
    tauri::async_runtime::spawn_blocking(move || run_action(app, id, action, note))
        .await
        .map_err(|e| e.to_string())?
}

fn open_original(app: &AppHandle, native: &Native, id: &str, reveal: bool) -> Result<Entry, String> {
    use std::os::unix::fs::MetadataExt;
    let entry = catalog(app)?.get(id)?;
    let path = native.open_location(&entry.path, &entry.identity, reveal, || {
        drop(app.emit("rich://cleaner-download", json!({"id":id})));
    })?;
    // The native helper may have waited for macOS to fetch the contents. Recheck the catalog and path
    // under the same lock as file changes before handing the path to macOS.
    let h = host(app);
    let _guard = h.mutation.lock().map_err(|_| "File operations unavailable")?;
    let mut db = catalog(app)?;
    let mut current = db.get(id)?;
    if !entry.identity.same_object(&current.identity) {
        return Err("The original changed while opening. Try again".into());
    }
    if !std::fs::symlink_metadata(&path).is_ok_and(|meta| {
        meta.is_file()
            && meta.ino() == current.identity.object
            && u64::from(meta.dev() as u32) == current.identity.volume
    }) {
        return Err("The original moved while opening. Try again".into());
    }
    if current.path != path {
        located(app, &mut current, path);
        db.save(&current)?;
        drop(app.emit(EVENT, json!({"stage":"library-changed"})));
    }
    let mut command = std::process::Command::new("/usr/bin/open");
    if reveal {
        command.arg("-R");
    }
    if !command.arg(&current.path).status().map_err(|e| e.to_string())?.success() {
        return Err("macOS could not open the file".into());
    }
    Ok(current)
}

fn run_action(app: AppHandle, id: String, action: String, note: Option<String>) -> Result<Value, String> {
    let native = Native::bundled()?;
    if matches!(action.as_str(), "open" | "reveal") {
        let start = std::time::Instant::now();
        let result = open_original(&app, &native, &id, action == "reveal");
        crate::dictation::log::line(&format!("RichCleaner original {}", json!({
            "action":action, "elapsed_ms":start.elapsed().as_millis() as u64, "success":result.is_ok()
        })));
        let entry = result?;
        return serde_json::to_value(entry).map_err(|e| e.to_string());
    }
    let h = host(&app);
    let _guard = h
        .mutation
        .lock()
        .map_err(|_| "File operations unavailable")?;
    let mut db = catalog(&app)?;
    if action == "move-batch-now" {
        let mut filed = 0;
        let mut inbox = 0;
        let mut waiting = 0;
        let mut failed = 0;
        for entry in db.waiting(None)?.into_iter().filter(|entry| entry.batch_id.as_deref() == Some(id.as_str())) {
            let entry_id = entry.id.clone();
            match schedule::change(&mut db, &native, entry, MoveTime::Now) {
                Ok(saved) if saved.not_moved.is_some() => failed += 1,
                Ok(saved) if saved.scheduled.is_some() => waiting += 1,
                Ok(saved) if saved.inbox => inbox += 1,
                Ok(_) => filed += 1,
                Err(_) => {
                    cleaner::recover_entry(&mut db, &native, &entry_id)?;
                    failed += 1;
                }
            }
        }
        schedule::changed(&app);
        return Ok(json!({"filed":filed,"inbox":inbox,"scheduled":waiting,"failed":failed}));
    }
    let mut entry = db.get(&id)?;
    if let Some(choice) = action.strip_prefix("move-time:") {
        let choice = parse_move_time(choice)?;
        if entry.phase == Phase::Draft && entry.scheduled.is_none() {
            // A note on the Desktop without a time has no folder yet: one is chosen from the note,
            // as when the file was first described, and the choice counts from this press.
            let active = h.active.lock().map_err(|_| "Capture state unavailable")?;
            if active.is_some() {
                return Err("Finish the current RichCleaner operation first".into());
            }
            let file = json!({"path":entry.path,"name":entry.path.file_name().map(|v|v.to_string_lossy())});
            let panel = json!({"entry":entry,"file":file,"noteSaved":true,"force":true});
            return Ok(refile(&app, active, &id, choice, richos_core::util::now_millis(), Some(panel)));
        }
        let result = schedule::change(&mut db, &native, entry, choice);
        if result.is_err() {
            cleaner::recover_entry(&mut db, &native, &id)?;
        }
        schedule::changed(&app);
        return serde_json::to_value(result?).map_err(|e| e.to_string());
    }
    match action.as_str() {
        // Show on Desktop for a file RichCleaner left alone (a different file has its name now):
        // its place on the Desktop, never a check that it is the file that was described.
        "show-place" => {
            let mut command = std::process::Command::new("/usr/bin/open");
            if entry.path.exists() {
                command.arg("-R").arg(&entry.path);
            } else {
                command.arg(entry.path.parent().ok_or("Desktop unavailable")?);
            }
            if !command.status().map_err(|e| e.to_string())?.success() {
                return Err("macOS could not show the file".into());
            }
            return serde_json::to_value(entry).map_err(|e| e.to_string());
        }
        "locate" => {
            use tauri_plugin_dialog::DialogExt;
            if let Some(path) = app
                .dialog()
                .file()
                .set_title("Locate the original file")
                .blocking_pick_file()
                .and_then(|p| p.into_path().ok())
            {
                let actual = native.inspect(&path)?;
                if !entry.identity.same_object(&actual) {
                    return Err("This is a different file. Select the original; its saved note has not changed".into());
                }
                located(&app, &mut entry, path);
                entry.identity = actual;
                entry.problem = None;
                entry.not_moved = None;
                db.save(&entry)?;
                if batch::skip(&h, &id) {
                    entry = cleaner::cancel_sort(&mut db, &id)?;
                }
            } else {
                return Ok(json!({}));
            }
        }
        "undo" => {
            let mut active = h.active.lock().map_err(|_| "Operation state unavailable")?;
            if let Some(a) = active
                .as_mut()
                .filter(|a| a.entry.as_deref() == Some(id.as_str()))
            {
                a.cancel.store(true, Ordering::Release);
                if let Some(chooser) = &a.chooser {
                    chooser.cancel();
                }
            }
            drop(active);
            entry = cleaner::undo(&mut db, &native, &id)?;
            batch::skip(&h, &id);
        }
        "edit" => {
            {
                let active = h.active.lock().map_err(|_| "Operation state unavailable")?;
                if let Some(a) = active
                    .as_ref()
                    .filter(|a| a.entry.as_deref() == Some(id.as_str()))
                {
                    a.cancel.store(true, Ordering::Release);
                    if let Some(chooser) = &a.chooser {
                        chooser.cancel();
                    }
                    cleaner::cancel_sort(&mut db, &id)?;
                }
            }
            entry = cleaner::edit(&mut db, &native, &id, note.ok_or("Missing note")?)?;
            if batch::skip(&h, &id) {
                entry = cleaner::cancel_sort(&mut db, &id)?;
            }
        }
        "remove" => {
            if h.active
                .lock()
                .map_err(|_| "Operation state unavailable")?
                .as_ref()
                .is_some_and(|a| a.entry.as_deref() == Some(id.as_str()) || a.batch.as_ref().is_some_and(|batch| batch.contains(&id)))
            {
                return Err("Finish or undo this filing before removing its saved note".into());
            }
            db.remove(&id)?;
            return Ok(json!({"removed":true}));
        }
        "file-again" => {
            let active = h.active.lock().map_err(|_| "Capture state unavailable")?;
            if active.is_some() {
                return Err("Finish the current RichCleaner operation first".into());
            }
            let resolved = native
                .resolve(&entry.path, &entry.identity)
                .or_else(|error| {
                    if let Some(staged) = entry
                        .staged
                        .as_ref()
                        .filter(|s| !s.path.exists() && s.projection.mode == "embedded")
                    {
                        native.resolve(&entry.path, &staged.identity)
                    } else {
                        Err(error)
                    }
                })?;
            let actual = native.inspect(&resolved)?;
            let replaced = entry
                .staged
                .as_ref()
                .is_some_and(|s| !s.path.exists() && s.identity.same_object(&actual));
            if !entry.identity.same_object(&actual) && !replaced {
                return Err("Locate the original file".into());
            }
            if entry.phase == Phase::Unresolved {
                if let Some(staged) = entry.staged.take() {
                    native.cleanup(&staged)?;
                    if replaced {
                        entry.projection = staged.projection;
                    }
                }
                entry.intended = None;
                entry.intended_folder = None;
                entry.return_phase = None;
                entry.pending_sort = false;
                entry.phase = if entry.undo.is_some() {
                    Phase::Filed
                } else {
                    Phase::Draft
                };
            }
            located(&app, &mut entry, resolved);
            entry.identity = actual;
            entry.scheduled = None;
            db.save(&entry)?;
            return Ok(refile(&app, active, &id, MoveTime::Now, 0, None));
        }
        _ => return Err("Unknown file action".into()),
    }
    app.emit(EVENT, json!({"stage":"library-changed"}))
        .map_err(|e| e.to_string())?;
    serde_json::to_value(entry).map_err(|e| e.to_string())
}

/// Chooses a folder for a saved note, then files it or keeps it on the Desktop until `move_time`
/// (counted from `finished_at`), as after describing it. The caller holds the mutation lock and
/// passes the empty operation slot. `panel` puts the panel's own progress on screen at once.
fn refile(
    app: &AppHandle,
    mut active: std::sync::MutexGuard<'_, Option<Active>>,
    id: &str,
    move_time: MoveTime,
    finished_at: u64,
    panel: Option<Value>,
) -> Value {
    let request = cleaner::capture_id();
    let cancel = Arc::new(AtomicBool::new(false));
    let chooser = Some(start_chooser(app, &request));
    *active = Some(Active {
        id: request.clone(),
        target: None,
        entry: Some(id.to_owned()),
        batch: None,
        stage: "choosing".into(),
        cancel: cancel.clone(),
        chooser: chooser.clone(),
        timings: FilingTimings::default(),
        move_time,
        finished_at,
        cleaned: false,
    });
    drop(active);
    if let Some(panel) = panel {
        stage(app, &request, "choosing", panel);
    }
    let app = app.clone();
    let id = id.to_owned();
    std::thread::spawn(move || {
        if let Err(e) = file_saved(&app, &request, &id, chooser, cancel) {
            error(&app, &request, e);
        }
    });
    json!({"started":true})
}

#[richos_command::command]
pub fn cleaner_set_inbox_first(app: AppHandle, on: bool) -> Result<Value, String> {
    app.state::<AppState>()
        .config
        .lock()
        .map_err(|_| "Settings unavailable")?
        .set_cleaner_inbox_first(on)
        .map_err(|e| e.to_string())?;
    changed(&app);
    cleaner_status(app)
}
#[richos_command::command]
pub fn cleaner_panel_size(app: AppHandle, w: f64, h: f64) -> Result<(), String> {
    if !w.is_finite() || !h.is_finite() {
        return Err("Invalid panel dimensions".into());
    }
    let panel = app
        .get_webview_window(PANEL)
        .ok_or("Capture panel unavailable")?;
    if let Some(monitor) = panel.current_monitor().map_err(|e| e.to_string())? {
        let scale = monitor.scale_factor();
        let size = monitor.size();
        let pos = monitor.position();
        let width = w.clamp(360., (size.width as f64 / scale - 40.).min(900.));
        let height = h.clamp(100., size.height as f64 / scale - 140.);
        panel
            .set_size(tauri::LogicalSize::new(width, height))
            .map_err(|e| e.to_string())?;
        panel
            .set_position(tauri::LogicalPosition::new(
                pos.x as f64 / scale + (size.width as f64 / scale - width) / 2.,
                pos.y as f64 / scale + size.height as f64 / scale - height - 100.,
            ))
            .map_err(|e| e.to_string())?;
    }
    Ok(())
}
/// A finished panel was painted (`shown` names it): it leaves by itself after `seconds` (5, or
/// 10 for a problem) unless the pointer rests on it, and Escape closes it (round 140.1 rule 0).
#[richos_command::command]
pub fn cleaner_panel_leave(app: AppHandle, shown: u64, seconds: u64) -> Result<(), String> {
    let h = host(&app);
    if h.shown.load(Ordering::Acquire) != shown {
        return Ok(());
    }
    let token = h.leave.fetch_add(1, Ordering::AcqRel) + 1;
    escape_watch(&app, &h, true);
    let wait = Duration::from_secs(seconds.clamp(1, 30));
    std::thread::spawn(move || {
        let mut away = Instant::now();
        loop {
            std::thread::sleep(Duration::from_millis(200));
            let h = host(&app);
            if h.leave.load(Ordering::Acquire) != token || h.shown.load(Ordering::Acquire) != shown {
                return;
            }
            if pointer_on_panel(&app) {
                away = Instant::now();
            } else if away.elapsed() >= wait {
                dismiss(&app, shown);
                return;
            }
        }
    });
    Ok(())
}
/// The panel is at work again (Move it now shows Filing to … while the file moves): a finished
/// panel's timer and Escape stop, so a slow move keeps its progress and then its result on screen.
#[richos_command::command]
pub fn cleaner_panel_busy(app: AppHandle, shown: u64) -> Result<(), String> {
    let h = host(&app);
    if h.shown.load(Ordering::Acquire) == shown {
        h.leave.fetch_add(1, Ordering::AcqRel);
        escape_watch(&app, &h, false);
    }
    Ok(())
}
/// The panel's close button (or Escape in the panel itself).
#[richos_command::command]
pub fn cleaner_panel_dismiss(app: AppHandle, shown: u64) -> Result<(), String> {
    dismiss(&app, shown);
    Ok(())
}
/// RichCleaner shows this file (a finished panel, a row selected in the window): ask macOS for
/// its contents now, so Open is usually instant (round 140.1 rule 2). Never waits for them.
#[richos_command::command]
pub fn cleaner_prefetch(app: AppHandle, id: String) -> Result<(), String> {
    let entry = catalog(&app)?.get(&id)?;
    Native::bundled()?.prefetch(&entry.path, &entry.identity).map(|_| ())
}
/// Sound settings, on its Input tab: the one button that fixes "I can't hear anything".
#[richos_command::command]
pub fn cleaner_open_sound() -> Result<(), String> {
    let status = std::process::Command::new("/usr/bin/open")
        .arg("x-apple.systempreferences:com.apple.preference.sound?input")
        .status()
        .map_err(|e| e.to_string())?;
    if status.success() { Ok(()) } else { Err("Sound settings did not open".into()) }
}
#[richos_command::command]
pub fn cleaner_details(app: AppHandle, id: String, batch: Option<bool>) -> Result<Value, String> {
    let h = host(&app);
    let _mutation = h.mutation.lock().map_err(|_| "File operations unavailable")?;
    let mut db = catalog(&app)?;
    if batch == Some(true) {
        return Ok(json!({"entries": db.batch_entries(&id)?}));
    }
    let mut e = db.get(&id)?;
    let native = Native::bundled()?;
    match native.resolve(&e.path, &e.identity) {
        Ok(path) => {
            if path != e.path {
                located(&app, &mut e, path);
                db.save(&e)?;
                // The list beside these details shows the file where it was found too.
                drop(app.emit(EVENT, json!({"stage":"library-changed"})));
            }
            Ok(json!({"entry":e,"available":true}))
        }
        Err(message) => Ok(json!({"entry":e,"available":false,"message":message})),
    }
}
/// Explicit URL entry, also available when the global key cannot be watched.
pub fn service(app: AppHandle, paths: Vec<PathBuf>) -> Result<(), String> {
    if !settings(&app)?.0 {
        return Err("Turn on RichCleaner in RichOS Settings first".into());
    }
    let scribe = crate::dictation::store::read(&app.state::<AppState>().data_dir)?;
    if !scribe.on {
        return Err("Turn on RichScribe first".into());
    }
    let id = cleaner::capture_id();
    on_message(
        &app,
        Some(&ToolMessage::Cleaner {
            id: id.clone(),
            action: "checking".into(),
            payload: json!({"key":scribe.key()}),
        }),
    );
    if host(&app)
        .active
        .lock()
        .map_err(|_| "Capture state unavailable")?
        .as_ref()
        .is_none_or(|a| a.id != id)
    {
        return Err("Finish the current RichCleaner operation first".into());
    }
    std::thread::spawn(move || {
        let result = (|| -> Result<(), String> {
            let native = Native::bundled()?;
            let target = native.request(json!({"action":"service-context","paths":paths}))?;
            let h = host(&app);
            let active = h.active.lock().map_err(|_| "Capture state unavailable")?;
            if active.as_ref().is_some_and(|op| op.id == id && !op.cancel.load(Ordering::Acquire)) {
                link(&app, &id, "service-target", target)?;
            }
            Ok(())
        })();
        if let Err(e) = result {
            error(&app, &id, e);
        }
    });
    Ok(())
}
/// Personal-library cards use the attachment renderer's visual contract, with their own
/// catalog IDs and resolver. They are not conversation attachment copies or phone downloads.
pub fn cards(
    app_data: &Path,
    entity: Option<&str>,
    thread: Option<&str>,
) -> Result<Vec<Value>, String> {
    let path = app_data.join("RichCleaner/library.sqlite");
    if !path.is_file() {
        return Ok(vec![]);
    }
    let db = Catalog::open(&path)?;
    let mut items = vec![];
    for card in db.cards()? {
        if entity.is_some_and(|e| e != card.entity) || thread.is_some_and(|t| t != card.thread) {
            continue;
        }
        let e = db.get(&card.file)?;
        let name = e.path.file_name().unwrap_or_default().to_string_lossy();
        let ext = e
            .path
            .extension()
            .unwrap_or_default()
            .to_string_lossy()
            .to_uppercase();
        items.push(json!({"id":card.id,"kind":"rich_file","entityId":card.entity,"threadId":card.thread,"turnId":card.turn,"visibility":"ceo","createdAt":card.at,"sequence":card.at,"text":name,"file":{"id":e.id,"library":true,"name":name,"ext":ext,"meta":e.folder,"folder":e.folder,"note":e.note}}));
    }
    Ok(items)
}

#[richos_command::command]
pub fn cleaner_open_main(app: AppHandle, surface: String) -> Result<(), String> {
    // RichCleaner's own settings are in its window (round 145 rule 1), never here.
    if !matches!(surface.as_str(), "scribe" | "bug" | "idea") {
        return Err("Unknown Settings surface".into());
    }
    let main = app
        .get_webview_window("main")
        .ok_or("Reopen RichOS to reach Settings")?;
    main.show().map_err(|e| e.to_string())?;
    main.set_focus().map_err(|e| e.to_string())?;
    app.emit_to(
        "main",
        "rich://cleaner-settings",
        json!({"surface":surface}),
    )
    .map_err(|e| e.to_string())
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn the_folder_is_named_inside_the_home_folder_and_a_gone_one_is_missing() {
        let home = Path::new("/Users/dana");
        assert_eq!(short_folder(Path::new("/Users/dana/Documents/RichCleaner"), Some(home)), "Documents/RichCleaner");
        assert_eq!(short_folder(Path::new("/Volumes/Backup/Archive"), Some(home)), "/Volumes/Backup/Archive");
        assert_eq!(short_folder(home, Some(home)), "/Users/dana", "the home folder itself keeps its path");
        assert_eq!(short_folder(Path::new("/Users/dana/Filed"), None), "/Users/dana/Filed");
        let present = std::env::temp_dir();
        assert_eq!(folder_state(Some(&present)), "ok");
        assert_eq!(folder_state(Some(&present.join(format!("gone-{}", cleaner::capture_id())))), "missing");
        assert_eq!(folder_state(None), "ok", "before the first turn-on nothing is missing");
    }

    #[test]
    fn richdoctor_collects_filing_milestones_and_preserves_unmeasured_spans() {
        use richdoctor_core::{
            collect::{collect, Category, Scope, Window},
            evidence::Status,
            scrub::Context,
        };
        use std::time::Duration;
        let home = std::env::temp_dir().join(format!("richcleaner-timings-{}", cleaner::capture_id()));
        let data = home.join("Library/Application Support/com.richos.app");
        std::fs::create_dir_all(&data).unwrap();
        let mut timings = FilingTimings::default();
        let start = timings.checking;
        timings.stage("listening", start + Duration::from_millis(150));
        timings.stage("writing", start + Duration::from_millis(900));
        timings.stage("saved", start + Duration::from_millis(1_100));
        timings.stage("choosing", start + Duration::from_millis(1_110));
        timings.stage("filing", start + Duration::from_millis(1_310));
        let record = timings.record("fixture-op", "1.2.0", "filed", start + Duration::from_millis(1_550));
        let at = 1_798_784_000_000;
        std::fs::write(
            data.join("dictation.log"),
            format!("{stamp} RichCleaner filing {record}\n{stamp} RichCleaner schedule {{\"outcome\":\"moved\",\"late_ms\":25}}\n", stamp = richdoctor_core::util::utc_stamp(at)),
        ).unwrap();
        let scope = Scope { home: home.clone(), window: Window::around(at), claude_bin: None, diagnostics: true };
        let items = collect(Category::Richscribe, &scope, &Context::default(), 0);
        std::fs::remove_dir_all(home).unwrap();
        assert_eq!(items[0].status, Status::Collected);
        assert!(items[0].text.contains("RichCleaner schedule {\"outcome\":\"moved\",\"late_ms\":25}"));
        let raw = items[0].text.split_once("RichCleaner filing ").unwrap().1;
        let actual: Value = serde_json::from_str(raw.lines().next().unwrap()).unwrap();
        assert_eq!(actual, json!({
            "id":"fixture-op", "build":"1.2.0", "outcome":"filed",
            "checking_to_listening_ms":150, "writing_to_note_saved_ms":200,
            "note_saved_to_inbox_ms":null, "choosing_to_filing_ms":200,
            "filing_to_result_ms":240, "writing_to_result_ms":650
        }));
    }

    #[test]
    fn the_key_on_a_file_back_on_the_desktop_after_undo_filing_offers_the_six_choices() {
        // Described with Move now and filed (filing clears any time), then Undo filing: the file is
        // back on the Desktop as a draft with its note and no time.
        let identity = Identity {
            volume: 1, object: 2, size: 3,
            modified: "4".into(), changed: "5".into(), bookmark: String::new(),
        };
        let restored = Entry::new("/Users/me/Desktop/quote.png".into(), identity, "Kitchen quote".into()).unwrap();
        assert!(restored.scheduled.is_none());
        let view = key_view("k", &restored, true);
        assert_eq!(view["stage"], "draft");
        assert_eq!(view["already"], true, "a described file on the Desktop offers the six choices");
        // A draft somewhere other than the Desktop has nothing to move out of sight.
        assert_eq!(key_view("k", &restored, false)["already"], false);
        let mut filed = restored.clone();
        filed.phase = Phase::Filed;
        assert_eq!(key_view("k", &filed, false)["already"], false);
        let mut waiting = restored;
        waiting.scheduled = Some(cleaner::ScheduledMove {
            choice: MoveTime::Never, due_at: None, root: "/Users/me/Documents".into(),
            destination: FilingChoice::category("Home", vec![], true),
            failed: false, retry_at: None, note_prepared: false,
        });
        let view = key_view("k", &waiting, true);
        assert_eq!((view["stage"].as_str(), view["already"].as_bool()), (Some("scheduled"), Some(true)));
    }

    #[test]
    fn folders_are_browsable_categories_and_never_follow_linked_repositories() {
        let root =
            std::env::temp_dir().join(format!("richcleaner-folders-{}", cleaner::capture_id()));
        std::fs::create_dir_all(root.join("Company/Board")).unwrap();
        std::fs::create_dir_all(root.join("Personal/Medical")).unwrap();
        std::fs::create_dir_all(root.join(".hidden/Secret")).unwrap();
        std::os::unix::fs::symlink(root.join("Company"), root.join("Linked repository")).unwrap();
        std::fs::write(root.join("ordinary-file.txt"), "not a folder").unwrap();
        let recent = [
            root.join("Linked repository/Board/outside.txt"),
            root.join("Personal/Medical/recent.txt"),
            root.join("Company/Board/previous.txt"),
            root.join("Personal/Medical/previous.txt"),
            root.join("Vanished/file.txt"),
        ];
        let context = folders::scan(&root, &recent);
        assert!(context.complete);
        assert_eq!(&context.labels[..2], ["Personal/Medical", "Company/Board"]);
        assert!(!context.labels.iter().any(|label| label.contains("Secret")
            || label.contains("Linked")
            || label.contains("ordinary-file")
            || label.contains("Vanished")));
        std::fs::remove_dir_all(root).unwrap();
    }

    #[test]
    fn large_flat_root_retains_recent_folder_and_marks_context_incomplete() {
        let root =
            std::env::temp_dir().join(format!("richcleaner-folders-{}", cleaner::capture_id()));
        std::fs::create_dir_all(root.join("Recent/Board")).unwrap();
        for number in 0..1_001 {
            std::fs::create_dir(root.join(format!("Category {number}"))).unwrap();
        }
        let context = folders::scan(&root, &[root.join("Recent/Board/file.txt")]);
        assert_eq!(context.labels.first().unwrap(), "Recent/Board");
        assert_eq!(context.labels.len(), 1_000);
        assert!(!context.complete);
        std::fs::remove_dir_all(root).unwrap();
    }

    #[test]
    fn a_symlink_in_a_filing_root_ancestor_cannot_expose_folder_labels() {
        let fixture = std::env::temp_dir().join(format!("richcleaner-folders-{}", cleaner::capture_id()));
        std::fs::create_dir_all(fixture.join("Outside/Library/Private")).unwrap();
        std::os::unix::fs::symlink(fixture.join("Outside"), fixture.join("Redirected")).unwrap();
        let root = fixture.join("Redirected/Library");
        let context = folders::scan(&root, &[root.join("Private/report.pdf")]);
        assert!(context.labels.is_empty());
        assert!(!context.complete);
        std::fs::remove_dir_all(fixture).unwrap();
    }
}
