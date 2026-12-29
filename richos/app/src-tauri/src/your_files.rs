//! Files on user messages. The renderer supplies conversation and turn IDs and a
//! position in the saved block. It never supplies a path or receives the source path.
use crate::{
    mac_attachments::{AttachedView, Wanted},
    opener::{FILE_GONE, FILE_REFUSED, NOT_ATTACHED},
    phone::{attachments, hex, sha256},
    AppState,
};
use richos_core::{ledger::Source, read_view::SpineView};
use serde::{Deserialize, Serialize};
use std::{
    collections::HashMap,
    fs,
    io::{self, Read, Write},
    path::{Path, PathBuf},
    sync::Mutex,
};

#[derive(PartialEq, Clone, Copy)]
enum Kind {
    Copy,
    Folder,
    Recording,
}

struct Entry {
    path: PathBuf,
    kind: Kind,
    image: bool,
}

fn entry(line: &str, kind: Kind) -> Option<Entry> {
    let (raw, details) = line
        .strip_prefix("- ")?
        .strip_suffix(')')?
        .rsplit_once(" (")?;
    let path = if kind == Kind::Recording {
        PathBuf::from(serde_json::from_str::<String>(raw).ok()?)
    } else {
        PathBuf::from(raw)
    };
    if !path.is_absolute()
        || path.file_name().is_none()
        || path.to_str()?.ends_with('/')
        || path
            .components()
            .any(|c| c == std::path::Component::ParentDir)
    {
        return None;
    }
    let image = match kind {
        Kind::Folder => {
            let items = details.strip_prefix("folder, ")?;
            let count = items.split_once(' ')?.0.parse::<u64>().ok()?;
            if items != format!("{count} item{}", if count == 1 { "" } else { "s" }) {
                return None;
            }
            false
        }
        Kind::Copy | Kind::Recording => {
            let (mime, size) = details.strip_suffix(" bytes")?.split_once(", ")?;
            let bytes = size.parse::<u64>().ok()?;
            if bytes == 0 || bytes.to_string() != size {
                return None;
            }
            if kind == Kind::Recording {
                if !(mime.starts_with("audio/") || mime.starts_with("video/"))
                    || crate::output_files::mime_of(&path) != mime
                {
                    return None;
                }
            } else {
                let allowed = attachments::kind_of(mime)?;
                if allowed.media_type != mime
                    || !allowed
                        .extensions
                        .contains(&path.extension()?.to_str()?.to_ascii_lowercase().as_str())
                    || path.ancestors().nth(3)?.file_name()? != "attachments"
                {
                    return None;
                }
            }
            mime.starts_with("image/")
        }
    };
    Some(Entry { path, kind, image })
}

// Match the writers, including agreement and counts. A partial match stays prose.
fn block(text: &str) -> Option<Vec<Entry>> {
    let (head, lines) = text.split_once('\n')?;
    let n = lines.split('\n').count();
    if n > attachments::MAX_FILES_PER_MESSAGE {
        return None;
    }
    let s = if n == 1 { "" } else { "s" };
    let kind = if head == format!("Attached on this Mac ({n} file{s}, saved by RichOS):")
        || head == format!("Attached from the phone ({n} file{s}, saved on this Mac):")
    {
        Kind::Copy
    } else if head
        == format!("Folders on this Mac ({n} folder{s}, not copied; read them where they are):")
    {
        Kind::Folder
    } else if head == format!("Attached on this Mac ({n} recording{s}, read where it is):")
        || (n > 1 && head == format!("Attached on this Mac ({n} recordings, read where they are):"))
    {
        Kind::Recording
    } else {
        return None;
    };
    lines.split('\n').map(|line| entry(line, kind)).collect()
}

fn read(mut text: &str) -> (&str, Vec<Entry>) {
    let mut entries = Vec::new();
    while !text.is_empty() {
        let (words, tail) = text.rsplit_once("\n\n").unwrap_or(("", text));
        if !tail.starts_with("Attached ") && !tail.starts_with("Folders ") {
            break;
        }
        let Some(files) = block(tail) else { break };
        // The desk limits each draft. A returned queue may contain more than one.
        entries.extend(files.into_iter().rev());
        text = words;
    }
    entries.reverse();
    (text, entries)
}

pub fn search_text(text: &str) -> String {
    let (words, files) = read(text);
    let mut visible = words.to_owned();
    for file in files {
        if !visible.is_empty() {
            visible.push('\n');
        }
        visible.push_str(&file.path.file_name().unwrap().to_string_lossy());
    }
    visible
}

// A separate private record outside the phone desk, conversation read roots,
// serialized chips and report inputs. Draft paths live only as long as the tray.
#[derive(Serialize, Deserialize)]
struct Local {
    #[serde(default)]
    digest: Option<String>,
    source: Option<PathBuf>,
    position: usize,
}

pub struct Origins {
    root: PathBuf,
    staged: Mutex<HashMap<(String, String), (String, PathBuf)>>,
}

fn record(root: &Path, thread: &str, text: &str) -> PathBuf {
    root.join("attachment-origins")
        .join(attachments::segment(thread))
        .join(hex(&sha256(text.as_bytes())))
}

impl Origins {
    pub fn new(root: &Path) -> Self {
        Self {
            root: root.to_owned(),
            staged: Mutex::default(),
        }
    }

    pub fn stage(&self, draft: &str, file: &AttachedView, path: &Path) {
        if let Ok(real) = path.canonicalize() {
            self.staged
                .lock()
                .unwrap()
                .insert((draft.into(), file.id.clone()), (file.sha256.clone(), real));
        }
    }

    pub fn discard(&self, draft: &str, id: &str) {
        self.staged
            .lock()
            .unwrap()
            .remove(&(draft.into(), id.into()));
    }

    pub fn save(
        &self,
        thread: &str,
        draft: &str,
        prior: &str,
        text: &str,
        files: &[AttachedView],
        wanted: &[Wanted],
    ) {
        // Canceling two queued sends returns two staging folders to one
        // composer. Each commit appends a block to the previous result.
        let offset = read(prior).1.len();
        let mut local = if offset == 0 {
            Vec::new()
        } else {
            local(&self.root, thread, prior)
        };
        if local.len() != offset {
            local = (0..offset)
                .map(|position| Local {
                    source: None,
                    digest: None,
                    position,
                })
                .collect();
        }
        let mut paths = self.staged.lock().unwrap();
        local.extend(files.iter().enumerate().map(|(i, file)| {
            let source = paths
                .remove(&(draft.into(), file.id.clone()))
                .filter(|(digest, _)| digest == &file.sha256)
                .map(|(_, path)| path);
            let position = offset + wanted.iter().position(|w| w.id == file.id).unwrap_or(i);
            Local { source, position, digest: file.media_type.starts_with("image/").then(||file.sha256.clone()) }
        }));
        drop(paths);
        if local.iter().enumerate().all(|(i,l)|l.source.is_none() && l.position==i && l.digest.is_none()) { return; }
        let save = || -> io::Result<()> {
            let path = record(&self.root, thread, text);
            let parent = path.parent().unwrap();
            let mut builder = fs::DirBuilder::new();
            #[cfg(unix)]
            {
                use std::os::unix::fs::DirBuilderExt;
                builder.mode(0o700);
            }
            builder.recursive(true).create(parent)?;
            let mut tmp = tempfile::NamedTempFile::new_in(parent)?;
            tmp.write_all(&serde_json::to_vec(&local)?)?;
            tmp.as_file().sync_all()?;
            tmp.persist(path)?;
            Ok(())
        };
        if save().is_err() {
            eprintln!("[richos] attachment origins unavailable, using saved copies");
        }
    }
}

fn local(root: &Path, thread: &str, text: &str) -> Vec<Local> {
    fs::File::open(record(root, thread, text))
        .ok()
        .and_then(|file| serde_json::from_reader(file.take(128 * 1024)).ok())
        .unwrap_or_default()
}

fn checked(path: &Path, kind: Kind) -> Result<PathBuf, String> {
    let meta = fs::symlink_metadata(path).map_err(|e| {
        if e.kind() == io::ErrorKind::NotFound {
            FILE_GONE
        } else {
            FILE_REFUSED
        }
    })?;
    if path.canonicalize().ok().as_deref() != Some(path)
        || (kind == Kind::Folder && !meta.is_dir())
        || (kind != Kind::Folder && !meta.is_file())
    {
        return Err(FILE_REFUSED.into());
    }
    Ok(path.to_owned())
}

fn target(
    root: &Path,
    thread: &str,
    file: &Entry,
    info: Option<&Local>,
) -> Result<PathBuf, String> {
    if file.kind == Kind::Copy {
        let dir = richos_core::attachments::conversation_folder(root, thread);
        if file.path.ancestors().nth(2) != Some(dir.as_path()) {
            return Err(NOT_ATTACHED.into());
        }
        if let Some(source) = info.and_then(|l| l.source.as_deref()) {
            match checked(source, file.kind) {
                Err(e) if e == FILE_GONE => (),
                result => return result,
            }
        }
    }
    checked(&file.path, file.kind)
}

fn resolve(root: &Path, thread: &str, text: &str, index: usize) -> Result<PathBuf, String> {
    let (_, files) = read(text);
    target(
        root,
        thread,
        files.get(index).ok_or(NOT_ATTACHED)?,
        local(root, thread, text).get(index),
    )
}

fn message<'a>(
    ledger: &'a richos_core::ledger::Ledger,
    thread: &str,
    turn: &str,
) -> Option<&'a str> {
    let binding = ledger.thread_binding(thread).ok()?;
    let row = ledger.thread_turn_scoped(&binding, turn).ok()??;
    user_message(row)
}

fn user_message(row: &richos_core::ledger::Turn) -> Option<&str> {
    if row.pressed
        || row.superseded_by.is_some()
        || !matches!(row.source, Source::Text | Source::Jam)
        || row.id.starts_with("question-answer:")
    {
        return None;
    }
    Some(&row.user_text)
}

fn authorized(state: &AppState, thread: &str, turn: &str) -> Result<String, String> {
    let view = state.reader.snapshot();
    if view.active_thread() != Some(thread) {
        return Err(NOT_ATTACHED.into());
    }
    message(view.ledger(), thread, turn)
        .map(str::to_owned)
        .ok_or_else(|| NOT_ATTACHED.into())
}

#[derive(Serialize)]
pub struct Status {
    position: usize,
    missing: bool,
    refused: bool,
}

#[richos_command::command]
pub fn user_files(
    state: tauri::State<'_, AppState>,
    thread_id: String,
    turn_id: String,
) -> Result<Vec<Status>, String> {
    let text = authorized(&state, &thread_id, &turn_id)?;
    let root = state.data_dir.clone();
    let info = local(&root, &thread_id, &text);
    Ok(read(&text)
        .1
        .iter()
        .enumerate()
        .map(|(i, f)| {
            let result = target(&root, &thread_id, f, info.get(i));
            let missing = result.as_deref().err().is_some_and(|e| e == FILE_GONE);
            Status {
                position: info.get(i).map_or(i, |l| l.position),
                missing,
                refused: result.is_err() && !missing,
            }
        })
        .collect())
}

#[derive(Deserialize)]
#[serde(rename_all = "lowercase")]
pub enum Action {
    Open,
    Reveal,
    Preview,
}

// FAT and shared volumes can mark every document executable. Inspect the
// current file on Open, including originals replaced since Send. Never
// launch a script, a native executable or a target outside the document list.
fn finder_only(path: &Path, kind: Kind) -> bool {
    use std::os::unix::fs::OpenOptionsExt;
    if kind == Kind::Folder
        || (kind == Kind::Copy && path.to_str().and_then(attachments::kind_for_name).is_none())
    {
        return true;
    }
    let Ok(file) = fs::OpenOptions::new()
        .read(true)
        .custom_flags(libc::O_NOFOLLOW | libc::O_NONBLOCK)
        .open(path)
    else {
        return true;
    };
    let mut header = Vec::with_capacity(4);
    if file.take(4).read_to_end(&mut header).is_err() {
        return true;
    }
    matches!(
        header.as_slice(),
        [b'#', b'!', ..] | [0x7f, b'E', b'L', b'F']
            // Mach-O and universal binaries, both byte orders.
            | [0xfe, 0xed, 0xfa, 0xce | 0xcf]
            | [0xce | 0xcf, 0xfa, 0xed, 0xfe]
            | [0xca, 0xfe, 0xba, 0xbe | 0xbf]
            | [0xbe | 0xbf, 0xba, 0xfe, 0xca]
    )
}

fn act(
    root: &Path,
    thread: &str,
    text: &str,
    index: usize,
    action: Action,
    run: &dyn Fn(&[&str]) -> Result<(), String>,
) -> Result<Vec<u8>, String> {
    let path = resolve(root, thread, text, index)?;
    let name = path.to_str().ok_or(FILE_REFUSED)?;
    let files = read(text).1;
    let file = &files[index];
    match action {
        Action::Preview => {
            if !file.image {
                return Err(FILE_REFUSED.into());
            }
            let kind = attachments::kind_for_name(name)
                .filter(|k| k.media_type.starts_with("image/"))
                .ok_or(FILE_REFUSED)?;
            let bytes = crate::mac_attachments::read_nofollow(&path).map_err(|_| FILE_REFUSED)?;
            if bytes.len() > attachments::MAX_FILE_BYTES
                || !attachments::content_matches(kind, &bytes)
            {
                return Err(FILE_REFUSED.into());
            }
            return Ok(bytes);
        }
        Action::Reveal => run(&["/usr/bin/open", "-R", name])?,
        Action::Open if finder_only(&path, file.kind) => run(&["/usr/bin/open", "-R", name])?,
        Action::Open => {
            let result = run(&["/usr/bin/open", name]);
            if result.is_err() && richos_core::output::kind_of(name) == "md" {
                let current = resolve(root, thread, text, index)?;
                run(&["/usr/bin/open", "-t", current.to_str().ok_or(FILE_REFUSED)?])?;
            } else {
                result?;
            }
        }
    }
    Ok(Vec::new())
}

#[richos_command::command]
pub fn user_file(
    state: tauri::State<'_, AppState>,
    thread_id: String,
    turn_id: String,
    index: usize,
    action: Action,
) -> Result<tauri::ipc::Response, String> {
    let text = authorized(&state, &thread_id, &turn_id)?;
    let root = state.data_dir.clone();
    act(&root, &thread_id, &text, index, action, &crate::opener::run).map(tauri::ipc::Response::new)
}

/// Use the actual sent bytes even if an original file now points elsewhere.
/// Older origin records do not carry a digest and cannot authorize a mark.
pub(crate) fn sent_picture(root:&Path,thread:&str,text:&str) -> Result<Vec<u8>,String> {
    let entries=read(text).1;
    let [file]=entries.as_slice() else {return Err(NOT_ATTACHED.into())};
    if file.kind!=Kind::Copy || !file.image {return Err(FILE_REFUSED.into())}
    let records=local(root,thread,text);
    let [origin]=records.as_slice() else {return Err(FILE_REFUSED.into())};
    let digest=origin.digest.as_ref().ok_or(FILE_REFUSED)?;
    let path=target(root,thread,file,None)?;
    let bytes=crate::mac_attachments::read_nofollow(&path).map_err(|_|FILE_REFUSED)?;
    if bytes.len()>attachments::MAX_FILE_BYTES || hex(&sha256(&bytes))!=*digest {
        return Err(FILE_REFUSED.into());
    }
    Ok(bytes)
}

#[cfg(target_os="macos")]
#[richos_command::command]
pub fn capture_mark(
    state:tauri::State<'_,AppState>, window:tauri::WebviewWindow, thread_id:String,
    turn_id:String, line:String
) -> Result<serde_json::Value,String> {
    use base64::Engine as _;
    if window.label()!="main" || line.len()>1280 || line.trim().is_empty() {return Err(FILE_REFUSED.into())}
    let text=authorized(&state,&thread_id,&turn_id).inspect_err(|_|eprintln!("[richvision] no current sent message"))?;
    let bytes=sent_picture(&state.data_dir,&thread_id,&text).inspect_err(|_|eprintln!("[richvision] no verified copy"))?;
    let mime = attachments::kind_for_name(read(&text).1[0].path.to_str().ok_or(FILE_REFUSED)?).filter(|k| attachments::content_matches(k,&bytes)).ok_or(FILE_REFUSED)?.media_type;
    // Streaming replies can rebuild the same lane repeatedly. Serialize
    // Vision and retain one geometry result, never a picture or transcript.
    // Every request still checks the turn, file digest and format above.
    struct Match {
        image: Vec<u8>,
        phrase: Vec<u8>,
        // Each place the phrase stands, as the boxes of its lines.
        bounds: Vec<Vec<[f64; 4]>>,
    }
    static LAST: Mutex<Option<Match>> = Mutex::new(None);
    let image = sha256(&bytes);
    let phrase = sha256(line.as_bytes());
    let mut last = LAST.lock().map_err(|_|FILE_REFUSED)?;
    if !last.as_ref().is_some_and(|hit|hit.image==image && hit.phrase==phrase) {
        let words = std::ffi::CString::new(line).map_err(|_|FILE_REFUSED)?;
        const LINES: usize = 24; // RVLines in Mark.m
        let mut boxes = [[0f64;4];2*LINES];
        let mut lines = [0i32;2];
        extern "C" {
            fn rv_find_phrase(p:*const u8,n:usize,s:*const std::ffi::c_char,rects:*mut f64,lines:*mut i32)->i32;
        }
        // Native function writes at most two places of LINES rectangles and retains no bytes.
        let count = unsafe {rv_find_phrase(bytes.as_ptr(),bytes.len(),words.as_ptr(),boxes.as_mut_ptr().cast(),lines.as_mut_ptr())};
        if !(1..=2).contains(&count) {return Err(FILE_REFUSED.into());}
        let mut rest = &boxes[..];
        let bounds = lines[..count as usize].iter().map(|n| {
            let (place, after) = rest.split_at(*n as usize);
            rest = after;
            place.to_vec()
        }).collect();
        *last = Some(Match{image,phrase,bounds});
    }
    let bounds = last.as_ref().ok_or(FILE_REFUSED)?.bounds.clone();
    drop(last);
    if authorized(&state,&thread_id,&turn_id)?!=text {return Err(FILE_REFUSED.into());}
    Ok(serde_json::json!({"mime":mime,"boxes":bounds,"picture":base64::engine::general_purpose::STANDARD.encode(bytes)}))
}

// Some pastes are just image bytes. Only associate an actual Finder file
// if the pasteboard still has the same name and the same bytes.
pub fn pasted(paths: Vec<PathBuf>, name: &str, bytes: &[u8]) -> Option<PathBuf> {
    paths.into_iter().find(|path| {
        path.file_name().and_then(|n| n.to_str()) == Some(name)
            && path
                .symlink_metadata()
                .is_ok_and(|m| m.is_file() && m.len() == bytes.len() as u64)
            && crate::mac_attachments::read_nofollow(path).is_ok_and(|b| b == bytes)
    })
}
// Small single images can travel with the existing prompt. Leave
// other messages on their normal attachment path. Never use the original.
fn inline_picture(root:&Path,thread:&str,text:&str)->Option<richos_core::bug_report::Picture>{
    use base64::Engine as _;
    let files = read(text).1;
    let [file] = files.as_slice() else {return None};
    if !file.image || file.kind!=Kind::Copy {return None;}
    let kind = attachments::kind_for_name(file.path.to_str()?)?;
    if !matches!(kind.media_type,"image/png"|"image/jpeg") {return None;}
    const LIMIT:usize=1024*1024;
    if target(root,thread,file,None).ok()?.symlink_metadata().ok()?.len()>LIMIT as u64 {return None;}
    let bytes=sent_picture(root,thread,text).ok()?;
    if bytes.len()>LIMIT || !attachments::content_matches(kind,&bytes) {return None;}
    Some(richos_core::bug_report::Picture{
        media_type:kind.media_type.into(),
        base64:base64::engine::general_purpose::STANDARD.encode(bytes),
    })
}

/// An open or prepared session can predate the chat that receives the file.
/// Only a saved copy on a user message counts. Never follow the original on the Mac.
pub fn bind_sent_files(
    session: &richos_core::native::NativeCognition,
    reader: richos_core::read_view::SpineReader,
    nav: std::sync::Arc<Mutex<crate::nav::NavStore>>,
    root: PathBuf,
    binding: richos_core::ThreadBinding,
) {
    let (view,folder,chat)=(reader.clone(),root.clone(),binding.thread_id().to_owned());
    session.set_sent_picture_reader(move |turn,text| {
        if !text.contains("Attached on this Mac (") {return None;}
        if message(view.snapshot().ledger(),&chat,turn)? != text {return None;}
        inline_picture(&folder,&chat,text)
    });
    session.set_sent_files_reader(move || {
        let view = reader.snapshot();
        let mut chats = std::collections::BTreeMap::new();
        view.ledger().visit_person_turns(binding.person_id(), Some(binding.entity_id()), |chat, title, turn| {
            let id = chat.thread_id();
            if id == binding.thread_id() || chats.contains_key(id) {
                return true;
            }
            let Some(text) = user_message(turn) else { return true };
            if read(text).1.iter().any(|file| file.kind == Kind::Copy && target(&root, id, file, None).is_ok()) {
                chats.insert(id.to_owned(), title.to_owned());
            }
            true
        });
        if chats.is_empty() { return Vec::new(); }
        let nav = nav.lock().unwrap();
        chats.into_iter().map(|(id, title)| serde_json::json!({
            "chat": nav.state().display_title(&id, &title),
            "folder": richos_core::attachments::conversation_folder(&root, &id),
        })).collect()
    });
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::mac_attachments::{MacAttachments, Wanted};
    use crate::opener::{FILE_GONE, FILE_REFUSED};
    use std::fs;

    #[test]
    fn sent_files_before_opening_catalog() { catalog_files(true); }

    #[test]
    fn sent_files_after_opening_catalog() { catalog_files(false); }

    fn catalog_files(file_first: bool) {
        use richos_core::{Cognition, EntityId, EntityRegistry, Ledger, Spine, cognition::MockLeaseFactory, native::NativeCognition};
        use std::{os::unix::fs::PermissionsExt, sync::Arc};
        let dir = tempfile::tempdir().unwrap();
        let root = dir.path().canonicalize().unwrap();
        let nav = Arc::new(Mutex::new(crate::nav::NavStore::open(root.join("navigation.json"))));
        let mut spine = Spine::new(Ledger::open(root.join("ledger")).unwrap());
        let company = EntityId::parse("alder").unwrap();
        let other = EntityId::parse("other").unwrap();
        spine.set_entity_registry(EntityRegistry::from_existing_ids(&[company.clone(), other.clone()]));
        spine.set_lease_factory(Box::new(MockLeaseFactory::new(vec!["Saved.", "Saved."])));
        let folder = |id: &str| richos_core::attachments::conversation_folder(&root, id);
        let empty = spine.create_thread("No files", &company).unwrap();
        fs::create_dir_all(folder(&empty)).unwrap();
        let send = |spine: &mut Spine, owner: &EntityId| {
            let prices = spine.create_thread("New chat", owner).unwrap();
            let saved = folder(&prices).join("draft/Price list.csv");
            fs::create_dir_all(saved.parent().unwrap()).unwrap();
            fs::write(&saved, "Harbor,98").unwrap();
            let text = format!("Attached on this Mac (1 file, saved by RichOS):\n- {} (text/csv, 9 bytes)", saved.display());
            spine.submit_prompt_to_authored(&prices, &text, 0).unwrap();
            prices
        };
        send(&mut spine, &other);
        let prices = file_first.then(|| send(&mut spine, &company));
        let catalog = spine.create_thread("Catalog", &company).unwrap();
        let binding = spine.ledger().thread_binding(&catalog).unwrap();
        // Echo what the native client actually gives the provider, separately from the request.
        let script = root.join("provider");
        fs::write(&script, r#"#!/usr/bin/env python3
import json,sys
def emit(**frame): print(json.dumps(frame),flush=True)
def read(): return json.loads(sys.stdin.readline())
read()
emit(type="control_response",response=dict(subtype="success",request_id="req_init",response={}))
for line in sys.stdin:
    cmd=json.loads(line)
    if cmd["type"]!="user": break
    prompt=cmd["message"]["content"][0]["text"]
    emit(type="command_lifecycle",state="started",command_uuid=cmd["uuid"])
    emit(type="control_request",request_id=cmd["uuid"],request=dict(subtype="hook_callback",callback_id="richos-input-context",input=dict(hook_event_name="UserPromptSubmit",prompt=prompt)))
    context=read()["response"]["response"].get("hookSpecificOutput",{}).get("additionalContext","")
    with open("received","w") as f: f.write(context)
    emit(type="assistant",message=dict(content=[dict(type="text",text="Received.")]))
    emit(type="result",stop_reason="end_turn")
"#).unwrap();
        fs::set_permissions(&script, fs::Permissions::from_mode(0o700)).unwrap();
        let app = Path::new(env!("CARGO_MANIFEST_DIR")).join("../../engine/app");
        let mut session = NativeCognition::start(&script, &root, &app.join("agents/rich.md"), &app).unwrap();
        bind_sent_files(&session, spine.reader(), nav.clone(), root.clone(), binding);
        session.prompt("Draft a catalog.", &mut |_| {}).unwrap();
        let prices = prices.unwrap_or_else(|| send(&mut spine, &company));
        nav.lock().unwrap().rename_thread(&prices, "Wholesale prices").unwrap();
        let check = |title: &str| {
            let context = fs::read_to_string(root.join("received")).unwrap();
            let fact = context.lines().filter_map(|line| serde_json::from_str::<serde_json::Value>(line).ok())
                .find(|v| v.get("sent_files").is_some()).unwrap_or_default();
            assert_eq!(fact["sent_files"], serde_json::json!([{"chat":title,"folder":folder(&prices)}]));
        };
        session.prompt("Use our prices.", &mut |_| {}).unwrap();
        check("Wholesale prices");
        nav.lock().unwrap().rename_thread(&prices, "Latest prices").unwrap();
        let (tx, rx) = std::sync::mpsc::channel();
        assert!(session.cancel_handle().unwrap().send_input("live", r#"{"handoff":true,"from":"rich","text":"Use our prices."}"#,
            Box::new(move |outcome| tx.send(outcome.result).unwrap())).unwrap());
        rx.recv_timeout(std::time::Duration::from_secs(10)).unwrap().unwrap();
        check("Latest prices");
    }

    #[test]
    fn sent_files_follow_the_person_and_company_across_chats() {
        use richos_core::{engine_profile::EngineProfile, entity::{EntityId, PersonId}, ledger::Ledger, runtime::EngineRuntime};
        let dir = tempfile::tempdir().unwrap();
        let root = dir.path().canonicalize().unwrap();
        let path = root.join("ledger");
        let mac = MacAttachments::open(&root);
        let attach = |thread: &str, draft: &str, price: &str| {
            let original = root.join("Price list.csv");
            fs::write(&original, format!("Lamp,Price\nHarbor,{price}\n")).unwrap();
            let drop = mac.record_drop(vec![original]);
            let file = mac.attach_drop(draft, "csv", drop.drop, 0).unwrap();
            mac.commit(thread, draft, "", &[Wanted { id: file.id, sha256: file.sha256 }]).unwrap().text.unwrap()
        };
        let old = attach("old", "old-send", "45");
        fs::write(&path, format!("{}\n{}\n",
            serde_json::json!({"event":"ThreadCreated","thread_id":"old","title":"Old","at":1}),
            serde_json::json!({"event":"PromptReceived","thread_id":"old","turn_id":"legacy","text":old,"source":"text","at":2})
        )).unwrap();
        let mut ledger = Ledger::open(&path).unwrap();
        let a = EntityId::parse("alder").unwrap();
        let b = EntityId::parse("other").unwrap();
        let source = ledger.create_thread("Prices", &a).unwrap();
        let catalog = ledger.create_thread("Catalog", &a).unwrap();
        let redirect = ledger.create_thread("Redirect", &a).unwrap();
        let empty = ledger.create_thread("Empty", &a).unwrap();
        let other = ledger.create_thread("Prices", &b).unwrap();
        let peer = ledger.create_thread_for(&PersonId::new("other"), "Other", &a).unwrap();
        for (chat, price) in [(&source, "98"), (&other, "999"), (&peer, "777")] {
            ledger.record_prompt_received(&ledger.thread_binding(chat).unwrap(),
                &attach(chat, "sent", price), Source::Text).unwrap();
        }
        drop(ledger);
        let mut ledger = Ledger::open(&path).unwrap();
        let engine = Path::new(env!("CARGO_MANIFEST_DIR")).join("../../engine");
        let runtime = EngineRuntime { root:root.clone(), python:"/usr/bin/python3".into(), node:"/usr/bin/node".into(), git:"/usr/bin/git".into(), versions:Default::default() };
        let mut profile = EngineProfile::prepare_with_settings(&engine, &root, runtime, Default::default()).unwrap();
        let mut grant = |ledger: &Ledger, chat: &str, role: &str| {
            profile.scope_to_chat(&ledger.thread_binding(chat).unwrap(), ledger).unwrap();
            profile.meetings_corpus = (role == "rich").then(|| root.join("corpus"));
            let mut cmd = std::process::Command::new("claude");
            profile.configure(&mut cmd, Path::new("claude"), role, &root.join("scope"));
            let roots = cmd.get_envs().find(|(k,_)| *k == "RICHOS_APP_READ_ROOTS").unwrap().1.unwrap();
            let roots: Vec<PathBuf> = serde_json::from_str(roots.to_str().unwrap()).unwrap();
            let args: Vec<_> = cmd.get_args().map(|a| a.to_string_lossy()).collect();
            let dirs = args.iter().skip_while(|a| *a != "--add-dir").skip(1).take_while(|a| !a.starts_with("--"));
            assert_eq!(dirs.map(|d| PathBuf::from(d.as_ref())).collect::<Vec<_>>(), roots);
            assert!(!roots.contains(&root.join("attachments")));
            if chat == catalog && root.join("attachments").join(&source).exists() {
                assert!(!args.windows(2).any(|pair| pair[0] == "--append-system-prompt" && pair[1].contains(&source)));
                assert!(args.iter().all(|s| !s.contains(&other) && !s.contains(&peer)));
            }
            roots.into_iter().filter(|p| p.starts_with(root.join("attachments"))).collect::<Vec<_>>()
        };
        let folder = |id: &str| richos_core::attachments::conversation_folder(&root, id);
        fs::create_dir_all(folder(&empty)).unwrap();
        std::os::unix::fs::symlink(folder(&other), folder(&redirect)).unwrap();
        for role in ["rich", "stu"] {
            let roots = grant(&ledger, &catalog, role);
            let prices: Vec<_> = roots.iter().filter_map(|p| fs::read_to_string(p.join("sent/Price list.csv")).ok()).collect();
            assert_eq!(prices, ["Lamp,Price\nHarbor,98\n"], "{role} should find only Alder's price list");
            assert!(!roots.contains(&folder("old")));
            assert!(!roots.contains(&folder(&empty)));
        }
        assert_eq!(grant(&ledger, &other, "stu"), [folder(&other)]);
        ledger.adopt_unbound_thread("old", &a, "test").unwrap();
        assert!(grant(&ledger, &catalog, "rich").contains(&folder("old")));
        attachments::AttachmentDesk::open(&root).delete_thread(&source).unwrap();
        assert!(!grant(&ledger, &catalog, "stu").contains(&folder(&source)));
    }

    #[test]
    fn held_drops_keep_the_original_and_order_when_another_draft_joins() {
        let dir = tempfile::tempdir().unwrap();
        let root = dir.path().canonicalize().unwrap();
        let mac = MacAttachments::open(&root);
        let folder = root.join("plans");
        fs::create_dir(&folder).unwrap();
        let mut text = "first".to_owned();
        for (draft, name) in [("alpha", "first.pdf"), ("beta", "second.pdf")] {
            let original = root.join(name);
            fs::write(&original, b"%PDF-1.7").unwrap();
            let drop = mac.record_drop(vec![folder.clone(), original]);
            let files = [
                mac.attach_drop(draft, "folder", drop.drop, 0).unwrap(),
                mac.attach_drop(draft, "doc", drop.drop, 1).unwrap(),
            ];
            let wanted = files.map(|f| Wanted {
                id: f.id,
                sha256: f.sha256,
            });
            text = mac
                .commit("chat", draft, &text, &wanted)
                .unwrap()
                .text
                .unwrap();
        }
        assert_eq!(
            local(&root, "chat", &text)
                .iter()
                .map(|l| l.position)
                .collect::<Vec<_>>(),
            [1, 0, 3, 2]
        );
        for (index, name) in [(0, "first.pdf"), (2, "second.pdf")] {
            act(&root, "chat", &text, index, Action::Open, &|args| {
                assert_eq!(args, ["/usr/bin/open", root.join(name).to_str().unwrap()]);
                Ok(())
            })
            .unwrap();
        }
    }

    #[test]
    fn original_is_private_and_survives_restart_then_copy_then_gone() {
        let dir = tempfile::tempdir().unwrap();
        let root = dir.path().canonicalize().unwrap();
        let mac = MacAttachments::open(&root);
        let origin_folder = "richos-original-only-7fd4c92b";
        let original = root.join(origin_folder).join("notes.txt");
        fs::create_dir(original.parent().unwrap()).unwrap();
        fs::write(&original, "hello").unwrap();
        let file = mac.attach_path("draft", "a", &original).unwrap();
        let done = mac
            .commit(
                "chat",
                "draft",
                "read",
                &[Wanted {
                    id: file.id,
                    sha256: file.sha256,
                }],
            )
            .unwrap();
        let text = done.text.as_ref().unwrap();
        assert!(!serde_json::to_string(&done).unwrap().contains(origin_folder));
        drop(mac);
        let copy = root.join("attachments/chat/draft/notes.txt");
        assert_eq!(resolve(&root, "chat", text, 0), Ok(original.clone()));
        assert_eq!(resolve(&root, "other", text, 0), Err(NOT_ATTACHED.into()));
        assert_eq!(resolve(&root, "chat", text, 1), Err(NOT_ATTACHED.into()));
        fs::remove_file(&original).unwrap();
        assert_eq!(resolve(&root, "chat", text, 0), Ok(copy.clone()));
        fs::remove_file(&copy).unwrap();
        assert_eq!(resolve(&root, "chat", text, 0), Err(FILE_GONE.into()));
        #[cfg(unix)]
        {
            std::os::unix::fs::symlink(&root, &copy).unwrap();
            assert_eq!(resolve(&root, "chat", text, 0), Err(FILE_REFUSED.into()));
        }
    }

    #[test]
    fn search_only_projects_complete_written_blocks() {
        let block = "Attached from the phone (1 file, saved on this Mac):\n- /data/attachments/t/d/a.pdf (application/pdf, 4 bytes)";
        assert_eq!(search_text(&format!("Hello\n\n{block}")), "Hello\na.pdf");
        for words in [
            block.replace("1 file", "2 files"),
            block.replace("a.pdf", "a.app"),
            block.replace("/data/", "data/"),
            format!("{block}\nafter"),
        ] {
            assert_eq!(search_text(&words), words);
        }
    }

    #[test]
    fn only_the_scoped_user_turn_can_authorize_a_card() {
        use richos_core::{entity::EntityId, ledger::Ledger};
        let dir = tempfile::tempdir().unwrap();
        let mut ledger = Ledger::open(dir.path().join("ledger")).unwrap();
        let entity = EntityId::parse("fixture").unwrap();
        let chat = ledger.create_thread("Notes", &entity).unwrap();
        let other = ledger.create_thread("Other", &entity).unwrap();
        let binding = ledger.thread_binding(&chat).unwrap();
        let turn = ledger
            .record_prompt_received(&binding, "no files", Source::Text)
            .unwrap();
        let block = "Folders on this Mac (1 folder, not copied; read them where they are):\n- /Documents (folder, 2 items)";
        ledger.append_assistant_delta(&turn, block, 1).unwrap();
        ledger.complete_turn(&turn, "done").unwrap();
        assert!(read(message(&ledger, &chat, &turn).unwrap()).1.is_empty());
        let user = ledger
            .record_prompt_received(&binding, block, Source::Text)
            .unwrap();
        assert_eq!(message(&ledger, &chat, &user), Some(block));
        assert!(message(&ledger, &other, &user).is_none());
        assert!(message(&ledger, &chat, "invented").is_none());
    }

    #[test]
    fn mark_uses_the_frozen_picture_and_rejects_replacement_or_another_chat() {
        let dir = tempfile::tempdir().unwrap();
        let root = dir.path().canonicalize().unwrap();
        let photo = root.join("clause.png");
        let png = b"\x89PNG\r\n\x1a\ncopy";
        fs::write(&photo,png).unwrap();
        let host = MacAttachments::open(&root);
        let f=host.attach_path("draft","photo",&photo).unwrap();
        let text=host.commit("t","draft","Terms",&[Wanted{id:f.id,sha256:f.sha256}]).unwrap().text.unwrap();
        fs::write(&photo,b"revised").unwrap();
        assert_eq!(sent_picture(&root,"t",&text).unwrap(),png);
        let image = inline_picture(&root,"t",&text).unwrap();
        assert_eq!(image.media_type,"image/png");
        assert_eq!(image.base64,"iVBORw0KGgpjb3B5");
        assert!(inline_picture(&root,"other",&text).is_none());
        assert!(inline_picture(&root,"t",&format!("forged {text}")).is_none());
        assert!(sent_picture(&root,"other",&text).is_err());
        fs::write(&read(&text).1[0].path,b"\x89PNG\r\n\x1a\nedit").unwrap();
        assert!(sent_picture(&root,"t",&text).is_err());
        assert!(inline_picture(&root,"t",&text).is_none());
    }

    #[test]
    fn mixed_order_paste_preview_and_finder_never_accept_a_command() {
        let dir = tempfile::tempdir().unwrap();
        let root = dir.path().canonicalize().unwrap();
        let folder = root.join("album.app");
        fs::create_dir(&folder).unwrap();
        let photo = root.join("oak.png");
        let png = b"\x89PNG\r\n\x1a\nphoto";
        fs::write(&photo, png).unwrap();
        assert!(pasted(vec![photo.clone()], "oak.png", b"other").is_none());
        let source = pasted(vec![photo.clone()], "oak.png", png).unwrap();
        let mac = MacAttachments::open(&root);
        let items = [
            mac.attach_path("draft", "b", &folder).unwrap(),
            mac.attach_path("draft", "a", &source).unwrap(),
        ];
        let wanted = items.map(|f| Wanted {
            id: f.id,
            sha256: f.sha256,
        });
        let text = mac.commit("t", "draft", "", &wanted).unwrap().text.unwrap();
        assert_eq!(
            local(&root, "t", &text)
                .iter()
                .map(|l| l.position)
                .collect::<Vec<_>>(),
            [1, 0]
        );
        assert_eq!(
            crate::mac_attachments::phone_recording_summary(&text).as_deref(),
            Some("oak.png\nalbum.app")
        );
        let never = |_: &[&str]| -> Result<(), String> { panic!("must not launch") };
        assert_eq!(
            act(&root, "t", &text, 0, Action::Preview, &never).unwrap(),
            png
        );
        assert!(act(&root, "t", &text, 1, Action::Preview, &never).is_err());
        assert!(act(&root, "t", &text, 4, Action::Open, &never).is_err());
        act(&root, "t", &text, 1, Action::Open, &|args| {
            assert_eq!(args, ["/usr/bin/open", "-R", folder.to_str().unwrap()]);
            Ok(())
        })
        .unwrap();
        act(&root, "t", &text, 0, Action::Reveal, &|args| {
            assert_eq!(args, ["/usr/bin/open", "-R", photo.to_str().unwrap()]);
            Ok(())
        })
        .unwrap();
        act(&root, "t", &text, 0, Action::Open, &|args| {
            assert_eq!(args, ["/usr/bin/open", photo.to_str().unwrap()]);
            Ok(())
        })
        .unwrap();
        use std::os::unix::fs::PermissionsExt;
        for mode in [0o700, 0o755, 0o777] {
            fs::set_permissions(&photo, fs::Permissions::from_mode(mode)).unwrap();
            assert_eq!(
                act(&root, "t", &text, 0, Action::Preview, &never).unwrap(),
                png
            );
            act(&root, "t", &text, 0, Action::Open, &|args| {
                assert_eq!(args, ["/usr/bin/open", photo.to_str().unwrap()]);
                Ok(())
            })
            .unwrap();
        }
        // Even a previously checked original can be replaced after Send.
        for program in [b"#!/bin/sh\n".as_slice(), b"\xcf\xfa\xed\xfe", b"\x7fELF"] {
            fs::write(&photo, program).unwrap();
            assert!(act(&root, "t", &text, 0, Action::Preview, &never).is_err());
            act(&root, "t", &text, 0, Action::Open, &|args| {
                assert_eq!(args, ["/usr/bin/open", "-R", photo.to_str().unwrap()]);
                Ok(())
            })
            .unwrap();
        }
    }

    #[test]
    fn documents_and_recordings_from_volumes_with_execute_bits_open_the_original() {
        use std::os::unix::fs::PermissionsExt;
        let dir = tempfile::tempdir().unwrap();
        let root = dir.path().canonicalize().unwrap();
        let mac = MacAttachments::open(&root);
        for (draft, name, data) in [
            ("pdf", "contract.pdf", b"%PDF-1.7".as_slice()),
            ("mov", "call.mov", b"movie"),
        ] {
            let source = root.join(name);
            fs::write(&source, data).unwrap();
            fs::set_permissions(&source, fs::Permissions::from_mode(0o755)).unwrap();
            let file = mac.attach_path(draft, "a", &source).unwrap();
            let text = mac
                .commit(
                    "chat",
                    draft,
                    "",
                    &[Wanted {
                        id: file.id,
                        sha256: file.sha256,
                    }],
                )
                .unwrap()
                .text
                .unwrap();
            act(&root, "chat", &text, 0, Action::Open, &|args| {
                assert_eq!(args, ["/usr/bin/open", source.to_str().unwrap()]);
                Ok(())
            })
            .unwrap();
        }
    }
}
