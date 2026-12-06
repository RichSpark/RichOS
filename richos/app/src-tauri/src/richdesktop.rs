use std::path::PathBuf;
use std::collections::HashMap;
use std::sync::{mpsc, Mutex};
use serde::{Deserialize, Serialize};
use tauri::{AppHandle, Manager, State, WebviewWindow};

pub const MENU_OPEN: &str = "open-richdesktop";

#[derive(Clone, Deserialize, Serialize)]
#[serde(rename_all = "camelCase")]
pub struct ChatState {
    thread: String,
    output: Option<String>,
    start_ms: Option<u64>,
}

#[derive(Deserialize, Serialize)]
#[serde(rename_all = "camelCase")]
pub struct ChatReply {
    accepted: bool,
    needs_confirmation: bool,
    state: Option<ChatState>,
    #[serde(default)]
    window_number: Option<u32>,
}

#[derive(Default)]
pub struct DeskBridge(Mutex<HashMap<String, mpsc::SyncSender<ChatReply>>>);

#[richos_command::command]
pub fn richdesktop_chat_reply(bridge: State<'_, DeskBridge>, id: String, result: ChatReply) {
    if let Some(reply) = bridge.0.lock().unwrap().remove(&id) {
        let _sent = reply.send(result);
    }
}

#[cfg(target_os = "macos")]
pub(super) fn chat(app: &AppHandle, target: Option<ChatState>, explicit: bool) -> serde_json::Value {
    use crate::AppState;
    use richos_core::read_view::SpineView;
    use ring::rand::{SecureRandom, SystemRandom};
    use serde_json::json;
    use std::time::{Duration, SystemTime, UNIX_EPOCH};
    use tauri::Emitter;

    let fail = json!({"accepted": false});
    let Some(window) = crate::conversation_window(app) else { return fail };
    let state = app.state::<AppState>();
    let accessible = |thread: &str| state.reader.snapshot().ledger().thread_binding(thread).is_ok();
    if target.as_ref().is_some_and(|target| !accessible(&target.thread)
        || target.output.as_ref().is_some_and(|id| id.len() > 512)
        || target.start_ms.is_some_and(|time| time > 86_400_000)) {
        return fail;
    }
    let mut entropy = [0u8; 16];
    if SystemRandom::new().fill(&mut entropy).is_err() { return fail; }
    let id: String = entropy.iter().map(|byte| format!("{byte:02x}")).collect();
    let (reply, result) = mpsc::sync_channel(1);
    let host = app.state::<DeskBridge>();
    host.0.lock().unwrap().insert(id.clone(), reply);
    let deadline = SystemTime::now().duration_since(UNIX_EPOCH).map_or(0, |now| now.as_millis() + 2_500);
    let notified = window.emit("rich://richdesktop-chat", json!({
        "id": id, "target": target, "explicit": explicit, "expiresAt": deadline
    }));
    let result = notified.ok().and_then(|_| result.recv_timeout(Duration::from_millis(2_650)).ok());
    host.0.lock().unwrap().remove(&id);
    let Some(mut result) = result else { return fail };
    if result.state.as_ref().is_some_and(|snapshot| !accessible(&snapshot.thread)) { return fail; }
    if result.accepted {
        let (send, receive) = mpsc::sync_channel(1);
        let native = window.clone();
        let reveal = target.is_some();
        let _queued = window.run_on_main_thread(move || {
            if reveal {
                let _shown = native.show();
                let _unminimized = native.unminimize();
            }
            let number = native.ns_window().ok().and_then(|ptr| {
                // Tauri supplied this NSWindow on AppKit's main thread.
                let number: isize = unsafe { objc2::msg_send![ptr.cast::<objc2::runtime::AnyObject>(), windowNumber] };
                u32::try_from(number).ok().filter(|number| *number > 0)
            });
            let _sent = send.send(number);
        });
        result.window_number = receive.recv_timeout(Duration::from_millis(450)).ok().flatten();
    }
    serde_json::to_value(result).unwrap_or(fail)
}

fn bundle() -> Option<PathBuf> {
    #[cfg(target_os = "macos")]
    {
        let executable = std::env::current_exe().ok()?;
        let contents = executable.parent()?.parent()?;
        let desktop = contents.join("Applications/RichDesktop.app");
        (contents.file_name()? == "Contents" && desktop.is_dir()).then_some(desktop)
    }
    #[cfg(not(target_os = "macos"))]
    None
}

pub fn available() -> bool {
    bundle().is_some()
}

pub(super) fn start_for_suite() {
    let Some(bundle) = bundle() else { return };
    let mut command = std::process::Command::new(bundle.join("Contents/MacOS/RichDesktop"));
    command.arg("--start-for-suite");
    #[cfg(target_os = "macos")]
    if let Some(previous) = suite_predecessor() {
        command.arg(previous);
    }
    let launched = command.status()
        .is_ok_and(|status| status.success());
    if !launched { eprintln!("[richos] RichDesktop background launch unavailable"); }
}

#[cfg(target_os = "macos")]
fn suite_predecessor() -> Option<PathBuf> {
    // The publisher retains the displaced bundle until a later quit. Use the
    // verified launch receipt to identify that exact image, even if LaunchServices
    // still reports its original Applications URL.
    let arrival = crate::update_startup::launch_report().update_arrival?;
    let home = PathBuf::from(std::env::var_os("HOME")?);
    let (activation, identity) = richos_user_update::last_activation_with_id(&home).ok()??;
    if identity != arrival {
        return None;
    }
    Some(home.join("Applications/.richos-updater")
        .join(activation.entered.archive_sha256)
        .join("incoming.app/Contents/Applications/RichDesktop.app/Contents/MacOS/RichDesktop"))
}

pub fn open() -> Result<(), String> {
    open_destination("richdesktop-workspace://overview")
}

fn open_destination(destination: &str) -> Result<(), String> {
    let desktop = bundle().ok_or("This build does not contain RichDesktop.")?;
    std::process::Command::new("/usr/bin/open")
        .arg("-a")
        .arg(desktop)
        .arg(destination)
        .status()
        .ok()
        .filter(std::process::ExitStatus::success)
        .map(|_| ())
        .ok_or_else(|| "RichDesktop could not open.".to_string())
}

#[richos_command::command]
pub fn richdesktop_available(window: WebviewWindow) -> bool {
    window.label() == "main" && available()
}

#[richos_command::command]
pub async fn richdesktop_open(window: WebviewWindow, settings: bool) -> Result<(), String> {
    if window.label() != "main" {
        return Err("RichDesktop is unavailable in this window.".into());
    }
    tauri::async_runtime::spawn_blocking(move || {
        if settings { open_destination("richdesktop-workspace://settings") } else { open() }
    }).await.map_err(|_| "RichDesktop could not open.".to_string())?
}

#[derive(Deserialize, Serialize)]
#[serde(rename_all = "camelCase")]
pub enum WheelSensitivity {
    Less,
    Standard,
    More,
}

#[derive(Deserialize)]
#[serde(tag = "option", content = "value", rename_all = "camelCase")]
pub enum PreferenceChange {
    AlwaysOn(bool),
    StartAtLogin(bool),
    WindowPreviews(bool),
    WheelSensitivity(WheelSensitivity),
    ReverseWheel(bool),
    ShowButtonNames(bool),
    SeeThroughPanels(bool),
}

impl PreferenceChange {
    fn arguments(&self) -> [&'static str; 2] {
        let toggle = |enabled| if enabled { "true" } else { "false" };
        match self {
            Self::AlwaysOn(enabled) => ["AlwaysOn", toggle(*enabled)],
            Self::StartAtLogin(enabled) => ["StartAtLogin", toggle(*enabled)],
            Self::WindowPreviews(enabled) => ["WindowPreviews", toggle(*enabled)],
            Self::WheelSensitivity(level) => ["WheelSensitivity", match level {
                WheelSensitivity::Less => "less",
                WheelSensitivity::Standard => "standard",
                WheelSensitivity::More => "more",
            }],
            Self::ReverseWheel(enabled) => ["InvertWheel", toggle(*enabled)],
            Self::ShowButtonNames(enabled) => ["ShowPanelLabels", toggle(*enabled)],
            Self::SeeThroughPanels(enabled) => ["SeeThroughPanels", toggle(*enabled)],
        }
    }
}

#[derive(Deserialize, Serialize)]
#[serde(rename_all = "camelCase")]
enum LoginStatus {
    Enabled,
    RequiresApproval,
    Off,
    Unavailable,
}

#[derive(Deserialize, Serialize)]
#[serde(rename_all = "camelCase")]
pub struct Preferences {
    always_on: bool,
    login_status: LoginStatus,
    window_previews: bool,
    wheel_sensitivity: WheelSensitivity,
    reverse_wheel: bool,
    show_button_names: bool,
    see_through_panels: bool,
}

#[richos_command::command]
pub async fn richdesktop_settings(
    window: WebviewWindow,
    change: Option<PreferenceChange>,
) -> Result<Preferences, String> {
    if window.label() != "main" {
        return Err("RichDesktop settings are unavailable in this window.".into());
    }
    let error = if change.is_some() { "RichDesktop settings could not be saved." }
        else { "RichDesktop settings could not be read." };
    tauri::async_runtime::spawn_blocking(move || {
        let desktop = bundle().ok_or("This build does not contain RichDesktop.")?;
        let mut command = std::process::Command::new(desktop.join("Contents/MacOS/RichDesktop"));
        command.arg("--settings");
        if let Some(change) = change { command.args(change.arguments()); }
        let output = command.output().map_err(|_| error)?;
        if !output.status.success() { return Err(error); }
        serde_json::from_slice(&output.stdout).map_err(|_| error)
    }).await.map_err(|_| error.to_string())?.map_err(str::to_string)
}

#[derive(serde::Deserialize)]
#[serde(rename_all = "camelCase")]
struct Library {
    version: u32,
    workspaces: Vec<SavedWorkspace>,
    #[serde(default)]
    saved_places: Vec<NamedView>,
    #[serde(default)]
    desktop_views: Vec<DesktopFraming>,
}

#[derive(serde::Deserialize)]
struct DesktopFraming {
    view: NamedView,
}

#[derive(serde::Deserialize)]
#[serde(rename_all = "camelCase")]
struct SavedWorkspace {
    id: String,
    name: String,
    saved_views: Vec<NamedView>,
}

#[derive(serde::Deserialize)]
struct NamedView {
    id: String,
    name: String,
}

#[derive(serde::Serialize)]
pub struct SearchHit {
    id: String,
    name: String,
    workspace: String,
    kind: SearchKind,
}

#[derive(serde::Serialize)]
#[serde(rename_all = "snake_case")]
enum SearchKind {
    Workspace,
    SavedView,
    SavedPlace,
}

#[cfg(target_os = "macos")]
fn library_path() -> Option<PathBuf> {
    use std::{ffi::CStr, os::unix::ffi::OsStrExt};

    // RichDesktop uses FileManager.homeDirectoryForCurrentUser. A shell or test HOME
    // override must still resolve to the same native workspaces inside RichFinder.
    let mut record = std::mem::MaybeUninit::<libc::passwd>::uninit();
    let mut found = std::ptr::null_mut();
    let mut buffer = [0u8; 16384];
    // getpwuid_r fills caller-owned storage. The C string is used while that storage lives.
    let status = unsafe {
        libc::getpwuid_r(
            libc::getuid(), record.as_mut_ptr(), buffer.as_mut_ptr().cast(), buffer.len(), &mut found,
        )
    };
    if status != 0 || found.is_null() { return None; }
    let directory = unsafe { (*found).pw_dir };
    if directory.is_null() { return None; }
    let bytes = unsafe { CStr::from_ptr(directory) }.to_bytes();
    let home = std::path::Path::new(std::ffi::OsStr::from_bytes(bytes));
    home.is_absolute().then(|| home.join("Library/Application Support/RichDesktop/Workspaces.json"))
}

#[cfg(not(target_os = "macos"))]
fn library_path() -> Option<PathBuf> { None }

fn list() -> Option<Library> {
    use std::io::Read;
    const MAX: u64 = 8 * 1024 * 1024;
    let path = library_path()?;
    let mut reader = std::fs::File::open(path).ok()?.take(MAX + 1);
    let mut data = Vec::new();
    reader.read_to_end(&mut data).ok()?;
    if data.len() as u64 > MAX {
        return None;
    }
    read_library(&data)
}

fn read_library(data: &[u8]) -> Option<Library> {
    let library: Library = serde_json::from_slice(data).ok()?;
    matches!(library.version, 1 | 2).then_some(library)
}

fn contains(library: &Library, id: &str) -> bool {
    library.workspaces.iter().any(|workspace| workspace.id.eq_ignore_ascii_case(id)
        || workspace.saved_views.iter().any(|view| view.id.eq_ignore_ascii_case(id)))
        || library.saved_places.iter().any(|place| place.id.eq_ignore_ascii_case(id))
        || library.desktop_views.iter().any(|entry| entry.view.id.eq_ignore_ascii_case(id))
}

fn view_id(id: &str) -> bool {
    id.len() == 36 && id.bytes().enumerate().all(|(index, byte)| match index {
        8 | 13 | 18 | 23 => byte == b'-',
        _ => byte.is_ascii_hexdigit(),
    })
}

fn search_library(library: Library, query: &str) -> Vec<SearchHit> {
    const LIMIT: usize = 20;
    let needle = query.trim().to_lowercase();
    if needle.is_empty() {
        return Vec::new();
    }

    let mut exact = Vec::new();
    let mut other = Vec::new();
    let mut push = |matches_exactly, hit| {
        let hits = if matches_exactly { &mut exact } else { &mut other };
        if hits.len() < LIMIT {
            hits.push(hit);
        }
    };
    for workspace in library.workspaces {
        let name = workspace.name.to_lowercase();
        let matches_workspace = name.contains(&needle);
        for view in workspace.saved_views {
            let view_name = view.name.to_lowercase();
            if view_id(&view.id) && (matches_workspace || view_name.contains(&needle)) {
                push(view_name == needle, SearchHit {
                    id: view.id, name: view.name, workspace: workspace.name.clone(), kind: SearchKind::SavedView,
                });
            }
        }
        if matches_workspace && view_id(&workspace.id) {
            push(name == needle, SearchHit {
                id: workspace.id, name: workspace.name, workspace: String::new(), kind: SearchKind::Workspace,
            });
        }
    }
    for DesktopFraming { view } in library.desktop_views {
        let name = view.name.to_lowercase();
        if view_id(&view.id) && (name.contains(&needle) || "desktop".contains(&needle)) {
            push(name == needle, SearchHit {
                id: view.id, name: view.name, workspace: "Desktop".into(), kind: SearchKind::SavedView,
            });
        }
    }
    for place in library.saved_places {
        let name = place.name.to_lowercase();
        if view_id(&place.id) && name.contains(&needle) {
            push(name == needle, SearchHit {
                id: place.id, name: place.name, workspace: String::new(), kind: SearchKind::SavedPlace,
            });
        }
    }
    exact.extend(other.into_iter().take(LIMIT - exact.len()));
    exact
}

#[richos_command::command]
pub async fn richdesktop_search(query: String) -> Vec<SearchHit> {
    if !available() || query.trim().is_empty() {
        return Vec::new();
    }
    tauri::async_runtime::spawn_blocking(move || {
        list().map_or_else(Vec::new, |library| search_library(library, &query))
    }).await.unwrap_or_default()
}

#[cfg(test)]
mod search_tests {
    use super::*;

    fn id(n: u32) -> String {
        format!("00000000-0000-0000-0000-{n:012x}")
    }

    #[test]
    fn desktop_layouts_use_the_same_search_and_open_ids_without_a_workspace() {
        let mut data = serde_json::json!({
            "version": 2, "workspaces": [],
            "desktopViews": [
                {"view": {"id": id(1), "name": "Desk pair"}, "windows": []},
                {"view": {"id": id(2), "name": "Desk pair"}},
                {"view": {"id": "bad", "name": "Desk pair"}}
            ]
        });
        let parse = |value: &serde_json::Value| read_library(value.to_string().as_bytes());
        let library = parse(&data).unwrap();
        assert!(contains(&library, &id(1)));
        assert!(!contains(&library, &id(3)));
        let hits = search_library(library, "desk pair");
        assert_eq!(hits.len(), 2);
        assert_eq!(hits[1].id, id(2));
        assert_eq!(hits[0].workspace, "Desktop");
        assert!(matches!(hits[0].kind, SearchKind::SavedView));
        assert_eq!(search_library(parse(&data).unwrap(), "desktop").len(), 2);
        data["version"] = 3.into();
        assert!(parse(&data).is_none());
        assert!(read_library(br#"{"version":1,"workspaces":[]}"#).is_some());
    }

    #[test]
    fn exact_names_survive_the_cap_and_leave_room_for_inherited_views() {
        let library = Library {
            version: 1,
            desktop_views: Vec::new(),
            workspaces: vec![
                SavedWorkspace {
                    id: id(1),
                    name: "Studio".into(),
                    saved_views: (10..35).map(|n| NamedView {
                        id: id(n), name: format!("Layout {n}"),
                    }).collect(),
                },
                SavedWorkspace {
                    id: id(2),
                    name: "Archive".into(),
                    saved_views: vec![NamedView { id: id(3), name: "studio".into() }],
                },
            ],
            saved_places: vec![NamedView { id: id(4), name: "STUDIO".into() }],
        };

        let hits = search_library(library, "  StUdIo  ");
        assert_eq!(hits.len(), 20);
        assert_eq!(hits.iter().map(|hit| hit.id.clone()).collect::<Vec<_>>(),
            [1, 3, 4].into_iter().chain(10..27).map(id).collect::<Vec<_>>());
        assert!(matches!(hits[0].kind, SearchKind::Workspace));
        assert!(matches!(hits[1].kind, SearchKind::SavedView));
        assert!(matches!(hits[2].kind, SearchKind::SavedPlace));
        assert_eq!(hits[3].workspace, "Studio");
    }
}

#[richos_command::command]
pub async fn richdesktop_open_view(id: String) -> Result<(), String> {
    if !view_id(&id) { return Err("Saved view is unavailable.".into()); }
    tauri::async_runtime::spawn_blocking(move || {
        let desktop = bundle().ok_or("This build does not contain RichDesktop.")?;
        let exists = list().is_some_and(|library| contains(&library, &id));
        if !exists {
            return Err("Saved view is unavailable.".into());
        }
        open()?;
        std::process::Command::new(desktop.join("Contents/MacOS/RichDesktop"))
            .arg("--activate-saved-view")
            .arg(id)
            .status()
            .ok()
            .filter(std::process::ExitStatus::success)
            .map(|_| ())
            .ok_or_else(|| "RichDesktop could not open the saved view.".into())
    }).await.map_err(|_| "RichDesktop could not open.".to_string())?
}
