//! **SCREENSHOTS AND FILES INTO THE MAC COMPOSER** — CEO ruling §86 (2026-09-24, "his
//! daily-driver app runs his existing team"), and the one thing the terminal gives him that the
//! Mac window did not: `richos-hq/docs/plans/2026-09-24-daily-driver-readiness.md` §4 X3
//! ("Screenshots and files he hands over") and §6 step 3 ("drop and paste onto the composer,
//! stored and described exactly as the phone's are").
//!
//! # One storage path, not two
//!
//! Everything that decides what a file IS — the accepted types, the byte sniffing, the 25 MiB
//! ceiling, ten files and 100 MiB per message, the name sanitizing, the private modes, the
//! atomic writes and the block Rich reads — is `phone/attachments.rs`, called unchanged. This
//! file only answers the two questions the phone never had: how bytes get from the window to
//! that desk, and what the window may name.
//!
//! * **Staged** under device `mac` ([`MAC_DEVICE`]), with the composer's draft id as the
//!   message id. A phone's device id is always `dev_…` (`phone/device.rs`), so the folders
//!   can never meet.
//! * **Committed** into `<app data>/attachments/<conversation>/<draft id>/` at Send, and
//!   described by [`attachments::describe_from`] with [`Origin::Mac`]. The words Rich reads
//!   are the phone's shape, headed `Attached on this Mac (…)`.
//!
//! # How bytes reach it
//!
//! * **A drop never hands the window a path it can choose.** Tauri's drag-and-drop handler is
//!   on (the default). Native code receives the files instead of WebKit opening them.
//!   [`listen_for_drops`] records each drop's paths on a shelf here and tells the page
//!   only a drop number and each file's display name (`rich://file-drop`). The page asks for
//!   `(drop, index)`, and this file reads the path it recorded. A page that asks for a path
//!   the OS never dropped gets nothing: there is no command that takes a path.
//! * **A paste** (a screenshot on the clipboard, an image copied from Preview) arrives in the
//!   page as a `File`, and its bytes cross the IPC once, as a raw body
//!   ([`attach_pasted_file`]), never base64 in JSON.
//! * **A file the thread produced** (*Add to chat* in the Output panel, richos-hq
//!   `docs/prds/2026-10-05-output-side-panel.md` §5.4 and slice S7, §12.7). The page names an
//!   OUTPUT ID, never a path: [`output_attach`] resolves it against the active thread's record
//!   through `output_files.rs` (§5.1), runs its checks (§5.2: no link, no swapped file, a regular
//!   file), and reads the canonical path with `O_NOFOLLOW`. From there it is the drop's road
//!   exactly — the same kind by name, the same size refusal before the read, the same
//!   [`AttachmentDesk::stage_from`] and the same sentences. There is no second desk.
//!
//! * **The plus** (round 50/51) opens macOS's own picker for files and folders
//!   ([`attach_pick_files`]); what he picks is shelved like a drop and takes the drop's road.
//! * **A folder or recording** goes on the tray by reference. Send names it to Rich by its real
//!   path ([`LocalRef`]), where he reads it. Recordings stay on the Mac and can exceed the
//!   upload limit because the composer does not read their bytes into memory.
//!
//! # What this does NOT do, said rather than left to be discovered
//!
//! * **No thumbnails from disk.** A pasted image is previewed from the bytes the page already
//!   holds; a dropped one is shown as a named chip, because reading it back to the page would
//!   be a second copy of up to 25 MiB for a picture.
//! * Thread deletion does not reach these files, for the reason the phone's module gives.

use crate::output_files::{self, OutputFiles};
use crate::phone::attachments::{self, AttachmentDesk, Origin, Upload};
use richos_core::media_moments::FileVersion;
use serde::{Deserialize, Serialize};
use std::collections::{HashMap, VecDeque};
use std::path::{Path, PathBuf};
use std::sync::Mutex;
use std::time::{Duration, Instant};
use tauri::{Emitter, Manager, State};

/// The staging "device" for the Mac's own composer. See the module doc.
pub const MAC_DEVICE: &str = "mac";

/// While a drag is over the window, and when it leaves or lands: `{ "phase": "enter" |
/// "leave", "count": n }`. The page uses it only to show where a drop will go.
pub const EVENT_FILE_DRAG: &str = "rich://file-drag";
/// A drop landed: `{ "drop": n, "files": [{ "index": i, "name": "…" }] }`.
pub const EVENT_FILE_DROP: &str = "rich://file-drop";

/// A drop is kept long enough for the page to ask for every file in it, one after another,
/// and not for ever. 25 MiB off an SSD is milliseconds; ten of them is well under a second.
/// Ten minutes is far past that and still bounded.
const DROP_TTL: Duration = Duration::from_secs(10 * 60);
/// At most this many drops are remembered; the oldest is forgotten first.
const DROPS_KEPT: usize = 16;

enum DropItem {
    Path(PathBuf),
    Picture { name: &'static str, bytes: Vec<u8> },
}

impl DropItem {
    fn name(&self) -> String {
        match self {
            Self::Path(path) => display_name(path),
            Self::Picture { name, .. } => (*name).into(),
        }
    }
}

struct Dropped {
    id: u64,
    at: Instant,
    /// `None` once the page has taken that file: a drop is read once.
    items: Vec<Option<DropItem>>,
}

#[derive(Default)]
struct DropShelf {
    next: u64,
    drops: VecDeque<Dropped>,
}

pub struct MacAttachments {
    desk: AttachmentDesk,
    origins: crate::your_files::Origins,
    shelf: Mutex<DropShelf>,
    /// Paths on composers' trays, by (draft, attachment id). In memory like the tray itself.
    references: Mutex<HashMap<(String, String), LocalRef>>,
}

/// A folder or recording the user selected. The tray holds its display details and Send names
/// the original path so Rich can read it with the tools available in the conversation.
#[derive(Clone, Debug)]
struct LocalRef {
    path: PathBuf,
    view: AttachedView,
    /// A recording must still be the same file when Send is pressed. Folders can change contents.
    version: Option<FileVersion>,
}

impl LocalRef {
    fn available(&self) -> bool {
        self.version.as_ref().map_or_else(|| self.path.is_dir(), |v| v.still_at(&self.path))
    }
}

/// One file as the composer shows it before Send.
#[derive(Clone, Debug, Serialize, PartialEq)]
#[serde(rename_all = "camelCase")]
pub struct AttachedView {
    pub id: String,
    pub name: String,
    pub media_type: String,
    /// "PDF", "PNG image": the accepted kind's own label, so the chip and the refusals use
    /// one vocabulary.
    pub label: String,
    pub size: u64,
    pub sha256: String,
    /// A FOLDER only: how many things are directly inside it, for the chip's "Folder · 12
    /// items". A folder is never copied, so it has no size and no bytes to hash; its `sha256`
    /// is the hash of its real path, which is what Send checks it against.
    #[serde(skip_serializing_if = "Option::is_none")]
    pub items: Option<u64>,
}

#[derive(Clone, Debug, Serialize, PartialEq)]
pub struct DroppedFile {
    pub index: usize,
    pub name: String,
}

#[derive(Clone, Debug, Serialize, PartialEq)]
pub struct DropView {
    pub drop: u64,
    pub files: Vec<DroppedFile>,
}

#[derive(Clone, Debug, Serialize)]
struct DragView {
    phase: &'static str,
    count: usize,
}

#[derive(Clone, Debug, Deserialize)]
pub struct Wanted {
    pub id: String,
    pub sha256: String,
}

/// What Send gets back. `text` is what goes to Rich; `missing` names files this Mac no longer
/// holds (the seven-day sweep, or room made for newer files), and when it is not empty
/// NOTHING was committed and `text` is `None`.
#[derive(Clone, Debug, Serialize, PartialEq)]
pub struct Committed {
    pub text: Option<String>,
    pub files: Vec<AttachedView>,
    pub missing: Vec<String>,
    #[serde(flatten)]
    pub authorship: richos_core::swearmeter::Authorship,
}

/// The picker could not be shown or did not answer. Nothing was attached and nothing changed.
const PICKER_FAILED: &str = "The file picker did not open. Nothing was attached; try the plus again or drop the files on the window.";
const UNREADABLE: &str = "RichOS couldn't read this file. Nothing was attached.";
const FOLDER_UNREADABLE: &str = "RichOS couldn't open this folder. Nothing was attached.";
/// A folder's kind on its chip and in what Send returns. Not a kind the desk knows: a folder never
/// reaches the desk.
pub const FOLDER_MEDIA_TYPE: &str = "inode/directory";
const FOLDER_LABEL: &str = "Folder";
const DROP_GONE: &str = "That drop is no longer available. Drop the file again.";
const NOT_SAVED: &str = "RichOS couldn't save this file just now. Nothing was attached; try again.";

fn label_of(media_type: &str) -> String {
    attachments::kind_of(media_type).map(|k| k.label.to_string()).unwrap_or_default()
}

/// The last path component, for display only. The stored name is `sanitize_name`'s.
fn display_name(path: &Path) -> String {
    path.file_name().map(|n| n.to_string_lossy().into_owned()).unwrap_or_default()
}

/// A recorded file's bytes, never through a link at the last component, whatever happened
/// since the §5.2 checks (Output side panel PRD §5.2 step 5). At most one byte over the desk's
/// ceiling is read, which is enough to refuse a file that grew.
pub(crate) fn read_nofollow(path: &Path) -> std::io::Result<Vec<u8>> {
    use std::io::Read;
    use std::os::unix::fs::OpenOptionsExt;
    let file = std::fs::OpenOptions::new().read(true).custom_flags(libc::O_NOFOLLOW | libc::O_CLOEXEC).open(path)?;
    let mut out = Vec::new();
    file.take(attachments::MAX_FILE_BYTES as u64 + 1).read_to_end(&mut out)?;
    Ok(out)
}

/// `%XX` decoding for the one header that carries a name. Refuses a malformed escape and
/// anything that does not decode to UTF-8, rather than guessing.
fn percent_decode(value: &str) -> Option<String> {
    let bytes = value.as_bytes();
    let mut out = Vec::with_capacity(bytes.len());
    let mut i = 0;
    while i < bytes.len() {
        if bytes[i] == b'%' {
            let hex = value.get(i + 1..i + 3)?;
            out.push(u8::from_str_radix(hex, 16).ok()?);
            i += 3;
        } else {
            out.push(bytes[i]);
            i += 1;
        }
    }
    String::from_utf8(out).ok()
}

impl MacAttachments {
    /// No I/O, like the desk it wraps.
    pub fn open(data_dir: &Path) -> Self {
        MacAttachments { origins: crate::your_files::Origins::new(data_dir), desk: AttachmentDesk::open(data_dir), shelf: Mutex::new(DropShelf::default()), references: Mutex::new(HashMap::new()) }
    }

    /// Remember a drop's paths and say what the page may know about them.
    pub fn record_drop(&self, paths: Vec<PathBuf>) -> DropView {
        self.shelve(paths.into_iter().map(DropItem::Path).collect())
    }

    fn shelve(&self, items: Vec<DropItem>) -> DropView {
        let mut shelf = self.shelf.lock().unwrap();
        // A drop outside chat may never be claimed. Retain at most one
        // unclaimed picture in memory, alongside the inexpensive path lists.
        let picture = matches!(items.first(), Some(DropItem::Picture { .. }));
        shelf.drops.retain(|d| {
            let unclaimed = matches!(d.items.first(), Some(Some(DropItem::Picture { .. })));
            d.at.elapsed() < DROP_TTL && !(picture && unclaimed)
        });
        while shelf.drops.len() >= DROPS_KEPT {
            shelf.drops.pop_front();
        }
        shelf.next += 1;
        let id = shelf.next;
        let files = items.iter().enumerate().map(|(index, item)| DroppedFile { index, name: item.name() }).collect();
        shelf.drops.push_back(Dropped { id, at: Instant::now(), items: items.into_iter().map(Some).collect() });
        DropView { drop: id, files }
    }

    /// The file or picture the OS dropped at `(drop, index)`, once.
    fn take_dropped(&self, drop: u64, index: usize) -> Option<DropItem> {
        let mut shelf = self.shelf.lock().unwrap();
        let found = shelf.drops.iter_mut().find(|d| d.id == drop && d.at.elapsed() < DROP_TTL)?;
        found.items.get_mut(index)?.take()
    }

    pub(crate) fn attach_drop(&self, draft: &str, id: &str, drop: u64, index: usize) -> Result<AttachedView, String> {
        let result = match self.take_dropped(drop, index) {
            Some(DropItem::Path(path)) => self.attach_path(draft, id, &path),
            Some(DropItem::Picture { name, bytes }) => self.attach_bytes(draft, id, name, "", &bytes),
            None => Err(DROP_GONE.into()),
        };
        crate::chat_list::record("composer attachment", if result.is_ok() { "staged" } else { "refused" }, None);
        result
    }

    fn answer(&self, upload: Upload) -> Result<AttachedView, String> {
        match upload {
            Upload::Stored(s) | Upload::Duplicate(s) => Ok(AttachedView {
                label: label_of(&s.media_type),
                id: s.id,
                name: s.name,
                media_type: s.media_type,
                size: s.size,
                sha256: s.sha256,
                items: None,
            }),
            Upload::Refused(sentence) | Upload::Limit(sentence) => Err(sentence),
            // The page mints a fresh id for every file, so this is not a state it can reach;
            // it is answered as a save failure rather than trusted.
            Upload::Conflict => Err(NOT_SAVED.into()),
        }
    }

    fn check_ids(draft: &str, id: &str) -> Result<(), String> {
        if attachments::valid_id(draft) && attachments::valid_id(id) {
            Ok(())
        } else {
            Err(NOT_SAVED.into())
        }
    }

    /// **Attach what is at a path the OS dropped or the picker returned.** A file is typed by its
    /// name and checked by its bytes. Folders and recordings go on the tray by reference.
    pub fn attach_path(&self, draft: &str, id: &str, path: &Path) -> Result<AttachedView, String> {
        Self::check_ids(draft, id)?;
        let meta = std::fs::metadata(path).map_err(|_| UNREADABLE.to_string())?;
        if meta.is_dir() {
            return self.attach_folder(draft, id, path);
        }
        if Self::recording(path) {
            return self.attach_recording(draft, id, path);
        }
        let file = self.stage_file(draft, id, &display_name(path), meta.len(), || std::fs::read(path))?;
        self.origins.stage(draft, &file, path);
        Ok(file)
    }

    /// **A folder goes on the tray as itself** ([`LocalRef`]): its real path (links resolved, so
    /// Rich is told where it actually is), the number of things directly inside it, and nothing
    /// copied. Send names it to Rich ([`Self::commit`]).
    fn attach_folder(&self, draft: &str, id: &str, path: &Path) -> Result<AttachedView, String> {
        let real = std::fs::canonicalize(path).map_err(|_| FOLDER_UNREADABLE.to_string())?;
        let items = std::fs::read_dir(&real).map_err(|_| FOLDER_UNREADABLE.to_string())?.count() as u64;
        let view = AttachedView {
            id: id.to_string(),
            name: display_name(path),
            media_type: FOLDER_MEDIA_TYPE.to_string(),
            label: FOLDER_LABEL.to_string(),
            size: 0,
            sha256: crate::phone::hex(&crate::phone::sha256(real.as_os_str().as_encoded_bytes())),
            items: Some(items),
        };
        self.references.lock().unwrap().insert((draft.to_string(), id.to_string()), LocalRef {
            path: real, view: view.clone(), version: None,
        });
        Ok(view)
    }

    fn recording(path: &Path) -> bool {
        let mime = output_files::mime_of(path);
        mime.starts_with("audio/") || mime.starts_with("video/")
    }

    fn attach_recording(&self, draft: &str, id: &str, path: &Path) -> Result<AttachedView, String> {
        let (real, version) = FileVersion::capture_recording(path)?;
        let real_name = real.to_str().ok_or(UNREADABLE)?;
        let media_type = output_files::mime_of(&real);
        let label = if media_type.starts_with("audio/") { "Audio" } else { "Video" };
        let identity = serde_json::to_vec(&(real_name, &version)).map_err(|_| NOT_SAVED.to_string())?;
        let view = AttachedView {
            id: id.to_string(),
            name: display_name(path),
            media_type: media_type.into(),
            label: label.into(),
            size: version.size(),
            sha256: crate::phone::hex(&crate::phone::sha256(&identity)),
            items: None,
        };
        self.references.lock().unwrap().insert((draft.to_string(), id.to_string()), LocalRef {
            path: real, view: view.clone(), version: Some(version),
        });
        Ok(view)
    }

    /// **The one road from a file on this Mac to the desk**, for a drop and for a recorded file
    /// alike: the kind from the name, the size refused BEFORE the read, then the desk's own
    /// `stage_from`. `len` is what `stat` said; `read` reads the bytes.
    fn stage_file(
        &self,
        draft: &str,
        id: &str,
        name: &str,
        len: u64,
        read: impl FnOnce() -> std::io::Result<Vec<u8>>,
    ) -> Result<AttachedView, String> {
        let Some(kind) = attachments::kind_for_name(name) else {
            return Err(Origin::Mac.unknown_type());
        };
        // Refused BEFORE it is read: a 4 GB video dropped by mistake must not be pulled into
        // memory just to be told it is too big.
        if len > attachments::MAX_FILE_BYTES as u64 {
            return Err(Origin::Mac.too_large());
        }
        let bytes = read().map_err(|_| UNREADABLE.to_string())?;
        // A file that grew between the `stat` and the read is held to the same ceiling.
        if bytes.len() > attachments::MAX_FILE_BYTES {
            return Err(Origin::Mac.too_large());
        }
        let upload = self
            .desk
            .stage_from(Origin::Mac, MAC_DEVICE, draft, id, Some(name), kind.media_type, &bytes)
            .map_err(|e| {
                eprintln!("[richos] a file for the composer could not be staged: {e}");
                NOT_SAVED.to_string()
            })?;
        self.answer(upload)
    }

    /// **Attach a file this thread produced, by its output id** (Output side panel PRD §5.4,
    /// slice S7). The id is resolved against the ACTIVE thread's record by `output_files.rs`
    /// (§5.1: an id it does not hold is *"I don't have that file in this thread's output."*),
    /// the §5.2 checks run (a link, a swapped file, a folder or a missing file is refused with
    /// that file's own sentence), and the canonical path is read with `O_NOFOLLOW`. Everything
    /// after that is [`Self::stage_file`], the drop's road: the desk decides, in its words.
    pub fn attach_recorded(&self, files: &OutputFiles, draft: &str, id: &str, output_id: &str) -> Result<AttachedView, String> {
        Self::check_ids(draft, id)?;
        let located = files.locate(output_id)?;
        let checked = output_files::check(&located).map_err(|problem| problem.sentence())?;
        // The name he sees in the panel is the recorded path's last component; the canonical
        // path differs from it only by the folders above it.
        let name = display_name(&located.path);
        let path = checked.path.clone();
        let file = self.stage_file(draft, id, &name, checked.bytes, || read_nofollow(&path))?;
        self.origins.stage(draft, &file, &path);
        Ok(file)
    }

    /// **Attach bytes the page already holds** (a paste). The declared type is used when it is
    /// one this Mac takes; otherwise the name's extension chooses; otherwise it is refused by
    /// the desk with the unknown-type sentence.
    pub fn attach_bytes(&self, draft: &str, id: &str, name: &str, declared: &str, bytes: &[u8]) -> Result<AttachedView, String> {
        Self::check_ids(draft, id)?;
        let media_type = attachments::kind_of(declared)
            .or_else(|| attachments::kind_for_name(name))
            .map(|k| k.media_type)
            .unwrap_or(declared);
        let upload = self
            .desk
            .stage_from(Origin::Mac, MAC_DEVICE, draft, id, Some(name), media_type, bytes)
            .map_err(|e| {
                eprintln!("[richos] a file pasted into the composer could not be staged: {e}");
                NOT_SAVED.to_string()
            })?;
        self.answer(upload)
    }

    pub fn discard(&self, draft: &str, id: &str) -> Result<bool, String> {
        if !attachments::valid_id(draft) {
            return Ok(false);
        }
        self.origins.discard(draft, id);
        if self.references.lock().unwrap().remove(&(draft.to_string(), id.to_string())).is_some() {
            return Ok(true);
        }
        self.desk.discard(MAC_DEVICE, draft, id).map_err(|e| {
            eprintln!("[richos] a removed attachment could not be deleted: {e}");
            "RichOS couldn't remove this file just now.".to_string()
        })
    }

    /// **Send's half.** Every named file must be here with the bytes it was attached with;
    /// then they move into the conversation's folder and the words Rich reads are built. Every
    /// named folder must still be the folder it was (the same real path) and still be there; it is
    /// named to Rich under the files, by its path. Anything missing means NOTHING is committed.
    #[cfg(test)]
    pub fn commit(&self, thread: &str, draft: &str, text: &str, wanted: &[Wanted]) -> Result<Committed, String> {
        self.commit_authored(thread, draft, text, wanted, richos_core::swearmeter::Authorship::all(text))
    }

    pub fn commit_authored(&self, thread: &str, draft: &str, text: &str, wanted: &[Wanted],
        authorship: richos_core::swearmeter::Authorship) -> Result<Committed, String> {
        if thread.is_empty() || !attachments::valid_id(draft) || wanted.is_empty() || wanted.len() > attachments::MAX_FILES_PER_MESSAGE {
            return Err(NOT_SAVED.into());
        }
        let held: Vec<Option<LocalRef>> = {
            let references = self.references.lock().unwrap();
            wanted.iter().map(|w| references.get(&(draft.to_string(), w.id.clone())).cloned()).collect()
        };
        let mut folders = Vec::new();
        let mut recordings = Vec::new();
        let mut missing = Vec::new();
        let mut pairs = Vec::new();
        for (w, reference) in wanted.iter().zip(held) {
            match reference {
                Some(f) if f.view.sha256 == w.sha256 && f.available() => {
                    if f.version.is_some() { recordings.push(f); } else { folders.push(f); }
                }
                Some(_) => missing.push(w.id.clone()),
                None => pairs.push((w.id.clone(), w.sha256.clone())),
            }
        }
        let staged = if pairs.is_empty() {
            Vec::new()
        } else {
            match self.desk.staged(MAC_DEVICE, draft, &pairs) {
                Ok(files) => files,
                Err(attachments::Missing(gone)) => {
                    missing.extend(gone);
                    Vec::new()
                }
            }
        };
        if !missing.is_empty() {
            return Ok(Committed { text: None, files: Vec::new(), missing, authorship: Default::default() });
        }
        let stored = if staged.is_empty() {
            Vec::new()
        } else {
            self.desk.commit(MAC_DEVICE, draft, thread, &staged).map_err(|e| {
                eprintln!("[richos] attached files could not be moved into the conversation: {e}");
                "RichOS couldn't save your files into this conversation just now. They are still attached; try Send again.".to_string()
            })?
        };
        let mut described =
            if stored.is_empty() { text.trim().to_string() } else { attachments::describe_from(Origin::Mac, text.trim(), &stored) };
        if !folders.is_empty() {
            if !described.is_empty() {
                described.push_str("\n\n");
            }
            described.push_str(&describe_folders(&folders));
        }
        if !recordings.is_empty() {
            if !described.is_empty() {
                described.push_str("\n\n");
            }
            let word = if recordings.len() == 1 { "recording" } else { "recordings" };
            described.push_str(&format!("{RECORDING_HEADING}{} {word}{RECORDING_TAIL}", recordings.len()));
            for recording in &recordings {
                let path = serde_json::Value::String(recording.path.to_string_lossy().into_owned());
                described.push_str(&format!("\n- {path} ({}, {} bytes)", recording.view.media_type, recording.view.size));
            }
        }
        let mut files: Vec<AttachedView> = stored
            .iter()
            .zip(staged.iter())
            .map(|(s, staged)| AttachedView {
                id: s.id.clone(),
                name: s.name.clone(),
                media_type: s.media_type.clone(),
                label: label_of(&s.media_type),
                size: s.size,
                sha256: staged.sha256.clone(),
                items: None,
            })
            .collect();
        let mut held = self.references.lock().unwrap();
        for f in folders.into_iter().chain(recordings) {
            held.remove(&(draft.to_string(), f.view.id.clone()));
            files.push(f.view);
        }
        drop(held);
        self.origins.save(thread, draft, text.trim(), &described, &files, wanted);
        let authorship = authorship.trimmed(text).unwrap_or_else(|| richos_core::swearmeter::Authorship::prefix(Some(described.len().saturating_add(1))));
        Ok(Committed { text: Some(described), files, missing: Vec::new(), authorship })
    }
}

const RECORDING_HEADING: &str = "Attached on this Mac (";
const RECORDING_TAIL: &str = ", read where it is):";

/// The phone gets the attachment count. Rich's input on the Mac keeps the original paths.
pub(crate) fn phone_recording_summary(text: &str) -> Option<String> {
    let summary = recording_summary(text);
    if summary.is_none() && text.contains("Folders on this Mac (") {
        let words = crate::your_files::search_text(text);
        return (words != text).then_some(words);
    }
    summary
}

fn recording_summary(text: &str) -> Option<String> {
    let (message, block) = text.rsplit_once("\n\n").unwrap_or(("", text));
    let (heading, entries) = block.split_once('\n')?;
    let (count, word) = heading.strip_prefix(RECORDING_HEADING)?.strip_suffix(RECORDING_TAIL)?.split_once(' ')?;
    let count: usize = count.parse().ok()?;
    if !(1..=attachments::MAX_FILES_PER_MESSAGE).contains(&count)
        || word != if count == 1 { "recording" } else { "recordings" }
        || entries.lines().count() != count
    {
        return None;
    }
    for entry in entries.lines() {
        let (path, details) = entry.strip_prefix("- ")?.rsplit_once(" (")?;
        let path: String = serde_json::from_str(path).ok()?;
        let (media, bytes) = details.strip_suffix(" bytes)")?.split_once(", ")?;
        if !Path::new(&path).is_absolute() || !(media.starts_with("audio/") || media.starts_with("video/"))
            || bytes.parse::<u64>().is_err()
        {
            return None;
        }
    }
    let summary = format!("{count} {word} attached on your Mac.");
    Some(if message.is_empty() { summary } else { format!("{}\n\n{summary}", crate::your_files::search_text(message)) })
}

/// The words Rich reads for the folders of one message, under the files' block when there is one:
/// each folder's real path, where he reads it, and how much is directly inside it.
fn describe_folders(folders: &[LocalRef]) -> String {
    let count = if folders.len() == 1 { "1 folder".to_string() } else { format!("{} folders", folders.len()) };
    let mut out = format!("Folders on this Mac ({count}, not copied; read them where they are):");
    for f in folders {
        let items = f.view.items.unwrap_or(0);
        let word = if items == 1 { "item" } else { "items" };
        out.push_str(&format!("\n- {} (folder, {items} {word})", f.path.display()));
    }
    out
}

/// Emit to the window, and say so in the log when it could not be delivered: a drop that
/// never reached the page is otherwise a file he dropped and nothing happened.
fn tell<S: Serialize + Clone>(app: &tauri::AppHandle, event: &str, payload: S) {
    if let Err(e) = app.emit(event, payload) {
        eprintln!("[richos] {event} could not reach the window: {e}");
    }
}

#[cfg(target_os = "macos")]
const DRAG_PICTURES: &[(&std::ffi::CStr, &str)] = &[
    (c"public.png", "Picture.png"),
    (c"public.jpeg", "Picture.jpg"),
    (c"com.compuserve.gif", "Picture.gif"),
    (c"org.webmproject.webp", "Picture.webp"),
    (c"public.heic", "Picture.heic"),
    (c"public.heif", "Picture.heif"),
    (c"public.tiff", "Picture.png"),
];

/// Modern file promises need registration on the view even when the sender
/// supplies no URL or image alongside them. Keep WebKit's existing types.
#[cfg(target_os = "macos")]
const PROMISE_TYPES: &[&str] = &[
    "com.apple.pasteboard.promised-file-url",
    "com.apple.pasteboard.promised-file-content-type",
    "com.apple.pasteboard.promised-file-name",
    "com.apple.pasteboard.promised-suggested-file-name",
    "com.apple.pasteboard.NSFilePromiseID",
    "com.apple.NSFilePromiseItemMetaData",
    "Apple files promise pasteboard type",
    "NSPromiseContentsPboardType",
];

#[cfg(target_os = "macos")]
fn register_attachment_types(window: &tauri::WebviewWindow) {
    use core_foundation::{base::TCFType, string::CFString};
    use objc2::{msg_send, runtime::{AnyClass, AnyObject}};

    if window.with_webview(|webview| {
        // SAFETY: with_webview gives us the live WKWebView on the AppKit thread.
        // The arrays are borrowed here, and AppKit copies the registered types.
        unsafe {
            let view = webview.inner().cast::<AnyObject>();
            let previous: *mut AnyObject = msg_send![view, registeredDraggedTypes];
            let receiver = AnyClass::get(c"NSFilePromiseReceiver").unwrap();
            let readable: *mut AnyObject = msg_send![receiver, readableDraggedTypes];
            let array = AnyClass::get(c"NSMutableArray").unwrap();
            let types: *mut AnyObject = msg_send![array, arrayWithArray: readable];
            if !previous.is_null() {
                let _: () = msg_send![types, addObjectsFromArray: previous];
            }
            for ty in PROMISE_TYPES.iter().copied().chain(["public.image"]) {
                let name = CFString::new(ty);
                let object = name.as_CFTypeRef().cast_mut().cast::<AnyObject>();
                let _: () = msg_send![types, addObject: object];
            }
            let _: () = msg_send![view, registerForDraggedTypes: types];
        }
    }).is_err() {
        crate::chat_list::record("composer drag registration", "unavailable", None);
    }
}

/// Suppress text and link drags, including their browser metadata. A file or
/// image takes precedence over any accompanying URL. Recognition is separate
/// from decoding: an unsupported offer must still reach the refusal line.
#[cfg(target_os = "macos")]
fn attachment_offer(types: &core_foundation::array::CFArray<core_foundation::string::CFString>) -> bool {
    use core_foundation::{base::TCFType, string::{CFString, CFStringRef}};
    #[link(name = "CoreServices", kind = "framework")]
    extern "C" {
        fn UTTypeConformsTo(uti: CFStringRef, parent: CFStringRef) -> u8;
    }
    let image = CFString::new("public.image");
    let text = CFString::new("public.text");
    let url = CFString::new("public.url");
    let mut text_or_link = false;
    for ty in types.iter() {
        // SAFETY: both strings are live throughout this synchronous query.
        let conforms = |parent: &CFString| unsafe {
            UTTypeConformsTo(ty.as_concrete_TypeRef(), parent.as_concrete_TypeRef()) != 0
        };
        let name = ty.to_string();
        if matches!(name.as_str(), "public.file-url" | "NSFilenamesPboardType")
            || PROMISE_TYPES.contains(&name.as_str())
            || conforms(&image)
            || DRAG_PICTURES.iter().any(|(known, _)| known.to_bytes() == name.as_bytes())
        {
            return true;
        }
        text_or_link |= conforms(&text) || conforms(&url)
            || matches!(name.as_str(), "NSStringPboardType" | "Apple URL pasteboard type" | "public.url-name");
    }
    !types.is_empty() && !text_or_link
}

#[cfg(target_os = "macos")]
fn drag_offers_attachment(paths: &[PathBuf]) -> bool {
    use core_foundation::{array::CFArray, base::TCFType};
    use objc2::{msg_send, runtime::{AnyClass, AnyObject}};
    if !paths.is_empty() {
        return true;
    }
    // SAFETY: the drag callback runs on the AppKit thread. NSPasteboard.types
    // is an NSArray of NSString, toll-free bridged to CFArray of CFString.
    unsafe {
        let pb: *mut AnyObject = msg_send![AnyClass::get(c"NSPasteboard").unwrap(), pasteboardWithName: NSPasteboardNameDrag];
        if pb.is_null() {
            return false;
        }
        let types: *mut AnyObject = msg_send![pb, types];
        !types.is_null() && attachment_offer(&CFArray::wrap_under_get_rule(types.cast()))
    }
}

#[cfg(target_os = "macos")]
extern "C" {
    static NSPasteboardNameDrag: *mut objc2::runtime::AnyObject;
}

/// Wry reports only NSFilenamesPboardType. Safari and Screenshot can instead
/// offer pixels on the drag pasteboard. Read only image representations at
/// drop time. Never fetch a URL or fall back to the user's general clipboard.
#[cfg(target_os = "macos")]
fn drag_picture() -> Option<DropItem> {
    use objc2::msg_send;
    use objc2::runtime::{AnyClass, AnyObject};

    objc2::rc::autoreleasepool(|_| {
        let board = AnyClass::get(c"NSPasteboard")?;
        let string = AnyClass::get(c"NSString")?;
        // SAFETY: these AppKit/Foundation calls run in the main event callback.
        // Their borrowed objects stay in this pool. Copy the bounded NSData
        // before it drains and let the usual attachment desk verify the bytes.
        unsafe {
            let pb: *mut AnyObject = msg_send![board, pasteboardWithName: NSPasteboardNameDrag];
            if pb.is_null() {
                return None;
            }
            for &(uti, name) in DRAG_PICTURES {
                let ty: *mut AnyObject = msg_send![string, stringWithUTF8String: uti.as_ptr()];
                let mut data: *mut AnyObject = msg_send![pb, dataForType: ty];
                if data.is_null() {
                    continue;
                }
                if uti == c"public.tiff" {
                    // The attachment desk accepts PNG, not TIFF.
                    let bitmap = AnyClass::get(c"NSBitmapImageRep")?;
                    let rep: *mut AnyObject = msg_send![bitmap, imageRepWithData: data];
                    if rep.is_null() {
                        continue;
                    }
                    let dict = AnyClass::get(c"NSDictionary")?;
                    let properties: *mut AnyObject = msg_send![dict, dictionary];
                    const PNG: usize = 4;
                    data = msg_send![rep, representationUsingType: PNG, properties: properties];
                    if data.is_null() {
                        continue;
                    }
                }
                let len: usize = msg_send![data, length];
                let bytes: *const u8 = msg_send![data, bytes];
                if !bytes.is_null() && (1..=attachments::MAX_FILE_BYTES).contains(&len) {
                    return Some(DropItem::Picture { name, bytes: std::slice::from_raw_parts(bytes, len).to_vec() });
                }
            }
            None
        }
    })
}

/// All three conversation window builders call this once. With Tauri's macOS
/// `unstable` feature, even WebviewWindowBuilder builds a WindowChild.
/// tauri-runtime-wry dispatches each drag to exactly one of these two streams.
pub fn listen_for_drops(window: &tauri::WebviewWindow) {
    let app = window.app_handle().clone();
    #[cfg(target_os = "macos")]
    {
        use std::sync::atomic::{AtomicBool, Ordering};
        // Keep the decision for this window until drop. The source can clear
        // its pasteboard on mouse-up. A lost picture still needs a refusal.
        register_attachment_types(window);
        let offered = AtomicBool::new(false);
        window.on_webview_event(move |event| {
            let tauri::WebviewEvent::DragDrop(drag) = event else { return };
            let accepted = match drag {
                tauri::DragDropEvent::Enter { paths, .. } => {
                    let accept = drag_offers_attachment(paths);
                    offered.store(accept, Ordering::Relaxed);
                    accept
                }
                tauri::DragDropEvent::Leave => offered.swap(false, Ordering::Relaxed),
                tauri::DragDropEvent::Drop { paths, .. } => offered.swap(false, Ordering::Relaxed) || !paths.is_empty(),
                _ => false,
            };
            if accepted {
                handle_drag(&app, drag);
            }
        });
    }
    #[cfg(not(target_os = "macos"))]
    window.on_window_event(move |event| {
        if let tauri::WindowEvent::DragDrop(drag) = event {
            handle_drag(&app, drag);
        }
    });
}

fn handle_drag(app: &tauri::AppHandle, drag: &tauri::DragDropEvent) {
    match drag {
        tauri::DragDropEvent::Enter { paths, .. } => {
            crate::chat_list::record("composer drag", "entered", None);
            tell(app, EVENT_FILE_DRAG, DragView { phase: "enter", count: paths.len() });
        }
        tauri::DragDropEvent::Leave => {
            crate::chat_list::record("composer drag", "left", None);
            tell(app, EVENT_FILE_DRAG, DragView { phase: "leave", count: 0 });
        }
        tauri::DragDropEvent::Drop { paths, .. } => {
            tell(app, EVENT_FILE_DRAG, DragView { phase: "leave", count: 0 });
            let view = app.try_state::<MacAttachments>()
                .map(|state| {
                    #[cfg(target_os = "macos")]
                    if paths.is_empty() {
                        return state.shelve(drag_picture().into_iter().collect());
                    }
                    state.record_drop(paths.clone())
                })
                .unwrap_or(DropView { drop: 0, files: Vec::new() });
            let outcome = match (view.files.is_empty(), paths.is_empty()) {
                (true, _) => "unavailable",
                (false, true) => "picture",
                (false, false) => "files",
            };
            crate::chat_list::record("composer drop", outcome, None);
            tell(app, EVENT_FILE_DROP, view);
        }
        _ => {}
    }
}

// ---- the commands ----------------------------------------------------------------------

#[richos_command::command]
pub fn attachment_thumbnail(
    state: State<'_, MacAttachments>,
    draft_id: String,
    attachment_id: String,
    digest: String,
) -> Result<tauri::ipc::Response, String> {
    state.desk.tray_picture(MAC_DEVICE, &draft_id, &attachment_id, &digest, read_nofollow)
        .map(tauri::ipc::Response::new).ok_or_else(|| UNREADABLE.to_owned())
}

#[richos_command::command]
pub fn attach_dropped_file(
    state: State<'_, MacAttachments>,
    draft_id: String,
    attachment_id: String,
    drop: u64,
    index: usize,
) -> Result<AttachedView, String> {
    state.attach_drop(&draft_id, &attachment_id, drop, index)
}

/// **The composer's plus (round 50/51): macOS's own picker, files AND folders, directly.** His
/// words (2026-11-01): "keep the plus button … just add files and folders". A sheet on the asking
/// window that lets him choose files, folders or both, several at once ([`panel::pick`]). What he
/// picks is shelved exactly as a drop is ([`MacAttachments::record_drop`]), so the page gets a drop
/// number and the names, takes each with [`attach_dropped_file`], and never names a path; a
/// folder there takes the folder road ([`MacAttachments::attach_folder`]), as a dropped folder
/// does. `None` when he cancels.
///
/// `NSOpenPanel` directly, not the dialog plugin: the plugin's picker (rfd 0.16,
/// `panel_ffi.rs` `build_pick_files`) sets `canChooseDirectories` to NO and its folder picker sets
/// `canChooseFiles` to NO, so neither offers both in one panel. None of this is reachable from the
/// page except through this command.
#[richos_command::command]
pub async fn attach_pick_files(app: tauri::AppHandle, window: tauri::WebviewWindow) -> Result<Option<DropView>, String> {
    let paths = panel::pick(&app, &window, false).await?;
    if paths.is_empty() {
        return Ok(None);
    }
    let Some(state) = app.try_state::<MacAttachments>() else { return Err(PICKER_FAILED.into()) };
    Ok(Some(state.record_drop(paths)))
}

/// The plus's panel. Empty when he cancels; [`PICKER_FAILED`] when it could not be shown.
#[cfg(target_os = "macos")]
pub(crate) mod panel {
    use super::PICKER_FAILED;
    use objc2::msg_send;
    use objc2::rc::Retained;
    use objc2::runtime::{AnyClass, AnyObject, Bool};
    use std::ffi::{c_char, CStr};
    use std::path::PathBuf;
    use std::sync::mpsc::Sender;
    use std::sync::Mutex;

    /// `NSModalResponseOK`.
    const OK: isize = 1;
    /// The panel's own line above its file list, in the plus's words.
    const MESSAGE: &CStr = c"Add files and folders";

    /// A raw `NSWindow *`, only touched on the main thread.
    struct Win(*mut AnyObject);
    // SAFETY: dereferenced only inside the `run_on_main_thread` closure below.
    unsafe impl Send for Win {}

    pub async fn pick(app: &tauri::AppHandle, window: &tauri::WebviewWindow, one_draft: bool) -> Result<Vec<PathBuf>, String> {
        let parent = Win(window.ns_window().map_err(|e| {
            eprintln!("[richos] attachments: the window for the picker sheet is not available: {e}");
            PICKER_FAILED.to_string()
        })? as *mut AnyObject);
        let (tx, rx) = std::sync::mpsc::channel::<Option<Vec<PathBuf>>>();
        app.run_on_main_thread(move || {
            let parent = parent;
            begin(parent.0, tx, one_draft);
        })
        .map_err(|e| {
            eprintln!("[richos] attachments: the picker could not be put on the main thread: {e}");
            PICKER_FAILED.to_string()
        })?;
        // The answer comes when he presses Open or Cancel, however long that takes.
        let answer = tauri::async_runtime::spawn_blocking(move || rx.recv().ok().flatten()).await.map_err(|e| {
            eprintln!("[richos] attachments: the picker's task did not finish: {e}");
            PICKER_FAILED.to_string()
        })?;
        answer.ok_or_else(|| PICKER_FAILED.to_string())
    }

    /// On the main thread: an `NSOpenPanel` that takes files and folders, several at once, as a
    /// sheet on `parent`. `done` hears the chosen paths (empty on Cancel), or `None` when the
    /// panel could not be made.
    fn begin(parent: *mut AnyObject, done: Sender<Option<Vec<PathBuf>>>, one_draft: bool) {
        let send = |v: Option<Vec<PathBuf>>, done: &Sender<Option<Vec<PathBuf>>>| {
            if done.send(v).is_err() {
                eprintln!("[richos] attachments: the picker answered after nobody was waiting for it");
            }
        };
        let Some(class) = AnyClass::get(c"NSOpenPanel") else { return send(None, &done) };
        let Some(string_class) = AnyClass::get(c"NSString") else { return send(None, &done) };
        if parent.is_null() {
            return send(None, &done);
        }
        // SAFETY: documented AppKit methods on the main thread. `openPanel` returns an autoreleased
        // panel; it is retained here and moved into the completion block, so it lives until the
        // block has read its URLs. AppKit copies the block it is given.
        unsafe {
            let raw: *mut AnyObject = msg_send![class, openPanel];
            let Some(panel) = Retained::retain(raw) else { return send(None, &done) };
            let _: () = msg_send![&*panel, setCanChooseFiles: Bool::YES];
            let multiple = Bool::new(!one_draft);
            let _: () = msg_send![&*panel, setCanChooseDirectories: multiple];
            let _: () = msg_send![&*panel, setAllowsMultipleSelection: multiple];
            let _: () = msg_send![&*panel, setResolvesAliases: Bool::YES];
            let title = if one_draft { c"Choose one plain text or Markdown draft" } else { MESSAGE };
            let message: *mut AnyObject = msg_send![string_class, stringWithUTF8String: title.as_ptr()];
            let _: () = msg_send![&*panel, setMessage: message];
            let once = Mutex::new(Some(done));
            let held = panel.clone();
            let block = block2::RcBlock::new(move |response: isize| {
                let paths = if response == OK { urls(&held) } else { Vec::new() };
                if let Some(done) = once.lock().unwrap_or_else(|p| p.into_inner()).take() {
                    send(Some(paths), &done);
                }
            });
            let _: () = msg_send![&*panel, beginSheetModalForWindow: parent, completionHandler: &*block];
        }
    }

    /// The panel's chosen URLs as paths, in the order he chose them.
    fn urls(panel: &AnyObject) -> Vec<PathBuf> {
        let mut out = Vec::new();
        // SAFETY: documented NSOpenPanel / NSArray / NSURL / NSString methods, inside the panel's
        // completion handler on the main thread; each C string is copied before the pool drains.
        objc2::rc::autoreleasepool(|_| unsafe {
            let list: *mut AnyObject = msg_send![panel, URLs];
            if list.is_null() {
                return;
            }
            let count: usize = msg_send![list, count];
            for i in 0..count {
                let url: *mut AnyObject = msg_send![list, objectAtIndex: i];
                if url.is_null() {
                    continue;
                }
                let path: *mut AnyObject = msg_send![url, path];
                if path.is_null() {
                    continue;
                }
                let utf8: *const c_char = msg_send![path, UTF8String];
                if !utf8.is_null() {
                    out.push(PathBuf::from(CStr::from_ptr(utf8).to_string_lossy().into_owned()));
                }
            }
        });
        out
    }
}

/// Off macOS the plugin's file picker is the nearest thing: it offers files only (rfd has no
/// files-and-folders mode), and folders still arrive by drop.
#[cfg(not(target_os = "macos"))]
pub(crate) mod panel {
    use super::PICKER_FAILED;
    use std::path::PathBuf;

    pub async fn pick(app: &tauri::AppHandle, window: &tauri::WebviewWindow, one_draft: bool) -> Result<Vec<PathBuf>, String> {
        let (app, window) = (app.clone(), window.clone());
        tauri::async_runtime::spawn_blocking(move || {
            use tauri_plugin_dialog::DialogExt;
            let dialog = app.dialog().file().set_parent(&window);
            let files = if one_draft {
                dialog.set_title("Choose a draft").blocking_pick_file().map(|file| vec![file])
            } else {
                dialog.set_title("Add files").blocking_pick_files()
            };
            files
                .map(|files| files.into_iter().filter_map(|f| f.into_path().ok()).collect())
                .unwrap_or_default()
        })
        .await
        .map_err(|e| {
            eprintln!("[richos] attachments: the file picker's task did not finish: {e}");
            PICKER_FAILED.to_string()
        })
    }
}

/// The body is the file's raw bytes. Headers: `x-richos-draft`, `x-richos-attachment`,
/// `x-richos-name` (percent-encoded) and `x-richos-type`.
#[richos_command::command]
pub fn attach_pasted_file(state: State<'_, MacAttachments>, request: tauri::ipc::Request<'_>) -> Result<AttachedView, String> {
    let tauri::ipc::InvokeBody::Raw(bytes) = request.body() else { return Err(NOT_SAVED.into()) };
    let header = |name: &str| request.headers().get(name).and_then(|v| v.to_str().ok()).unwrap_or("").to_string();
    let name = percent_decode(&header("x-richos-name")).unwrap_or_default();
    if name.len() > attachments::MAX_RAW_NAME_BYTES {
        return Err(NOT_SAVED.into());
    }
    let draft = header("x-richos-draft");
    let file = state.attach_bytes(&draft, &header("x-richos-attachment"), &name, &header("x-richos-type"), bytes)?;
    #[cfg(target_os = "macos")]
    if let Some(path) = crate::your_files::pasted(crate::cleaner_service::pasted_files(), &name, bytes) {
        state.origins.stage(&draft, &file, &path);
    }
    Ok(file)
}

/// *Add to chat* from the Output panel (Output side panel PRD §5.4, slice S7). The page names
/// its draft, the attachment id it minted for the chip (as for a drop or a paste) and an
/// output id — never a path.
#[richos_command::command]
pub fn output_attach(
    state: State<'_, MacAttachments>,
    files: State<'_, OutputFiles>,
    draft_id: String,
    attachment_id: String,
    output_id: String,
) -> Result<AttachedView, String> {
    state.attach_recorded(&files, &draft_id, &attachment_id, &output_id)
}

#[richos_command::command]
pub fn discard_attachment(state: State<'_, MacAttachments>, draft_id: String, attachment_id: String) -> Result<bool, String> {
    state.discard(&draft_id, &attachment_id)
}

#[richos_command::command]
pub fn commit_attachments(
    state: State<'_, MacAttachments>,
    thread_id: String,
    draft_id: String,
    text: String,
    attachments: Vec<Wanted>,
    authorship: Option<richos_core::swearmeter::Authorship>,
) -> Result<Committed, String> {
    let authorship = authorship.unwrap_or_else(|| richos_core::swearmeter::Authorship::all(&text));
    state.commit_authored(&thread_id, &draft_id, &text, &attachments, authorship)
}

#[cfg(test)]
mod tests {
    use super::*;

    struct Scratch(PathBuf);
    impl Scratch {
        fn new(tag: &str) -> Self {
            let p = std::env::temp_dir().join(format!("mac-attachments-{tag}-{}-{}", std::process::id(), crate::phone::hex(&crate::phone::random_bytes(6).unwrap())));
            std::fs::create_dir_all(&p).unwrap();
            Scratch(p)
        }
    }
    impl Drop for Scratch {
        fn drop(&mut self) {
            if let Err(e) = std::fs::remove_dir_all(&self.0) {
                eprintln!("test scratch {} was not removed: {e}", self.0.display());
            }
        }
    }

    const PNG: &[u8] = b"\x89PNG\r\n\x1a\n\0\0\0\rIHDR";
    const PDF: &[u8] = b"%PDF-1.7\n%\xE2\xE3\xCF\xD3\n1 0 obj\n";

    fn write(dir: &Path, name: &str, bytes: &[u8]) -> PathBuf {
        let p = dir.join(name);
        std::fs::write(&p, bytes).unwrap();
        p
    }

    #[test]
    fn a_png_and_a_pdf_are_attached_committed_and_described_the_way_the_phone_does_it() {
        let data = Scratch::new("data");
        let desktop = Scratch::new("desktop");
        let mac = MacAttachments::open(&data.0);
        let shot = write(&desktop.0, "Screenshot 2026-09-24 at 10.02.11.png", PNG);
        let brief = write(&desktop.0, "brief.pdf", PDF);

        let drop = mac.record_drop(vec![shot.clone(), brief.clone()]);
        assert_eq!(drop.files.iter().map(|f| f.name.as_str()).collect::<Vec<_>>(), ["Screenshot 2026-09-24 at 10.02.11.png", "brief.pdf"]);
        let a = mac.attach_drop("draft-1", "a1", drop.drop, 0).unwrap();
        let b = mac.attach_bytes("draft-1", "b1", "brief.pdf", "application/pdf", PDF).unwrap();
        assert_eq!((a.media_type.as_str(), a.label.as_str(), a.size), ("image/png", "PNG image", PNG.len() as u64));
        assert_eq!((b.media_type.as_str(), b.label.as_str()), ("application/pdf", "PDF"));

        let wanted = vec![Wanted { id: a.id.clone(), sha256: a.sha256.clone() }, Wanted { id: b.id.clone(), sha256: b.sha256.clone() }];
        let done = mac.commit("thr_5c1e", "draft-1", "  What do you make of these?  ", &wanted).unwrap();
        assert!(done.missing.is_empty());
        let text = done.text.unwrap();
        let folder = data.0.join("attachments").join("thr_5c1e").join("draft-1");
        assert_eq!(
            text,
            format!(
                "What do you make of these?\n\nAttached on this Mac (2 files, saved by RichOS):\n\
                 - {} (image/png, {} bytes)\n\
                 - {} (application/pdf, {} bytes)",
                folder.join("Screenshot 2026-09-24 at 10.02.11.png").display(), PNG.len(),
                folder.join("brief.pdf").display(), PDF.len()
            )
        );
        // The folder the desk wrote is the folder the answering session is given to read
        // (`EngineProfile::attachments_folder`): one name, from one rule.
        assert_eq!(folder.parent().unwrap(), richos_core::attachments::conversation_folder(&data.0, "thr_5c1e"));
        // The bytes Rich will open are the bytes that were dropped, in the phone's folder shape.
        assert_eq!(std::fs::read(folder.join("brief.pdf")).unwrap(), PDF);
        assert_eq!(std::fs::read(folder.join("Screenshot 2026-09-24 at 10.02.11.png")).unwrap(), PNG);
        // The originals were read, never moved.
        assert!(shot.exists() && brief.exists());
        // Staging is empty again.
        assert!(!data.0.join("phone").join("attachment-staging").join("mac").join("draft-1").exists());
    }

    #[test]
    fn the_desk_and_the_session_name_every_conversation_folder_the_same_way() {
        // The desk writes `<data>/attachments/<segment(thread)>`; the answering session is given
        // `richos_core::attachments::conversation_folder` to read. Two copies of one rule (the
        // desk's is compiled into the conformance verifier without richos_core), so they are
        // held equal here, on safe ids, hostile ids and the pinned SHA-256 vector.
        for id in ["thr_6ac252bf8292433c918493055f4167d0", "0f8e1c2a-9b1d-4c3e-8a7f-1234567890ab", "..", "../x", "a/b", "", ".", "x.y", &"a".repeat(64), &"a".repeat(65), "Grüße"] {
            assert_eq!(attachments::segment(id), richos_core::attachments::segment(id), "{id:?}");
        }
        assert_eq!(attachments::segment("a/b"), "x.c14cddc033f64b9dea80ea675cf280a0");
        let data = Path::new("/data");
        assert_eq!(
            richos_core::attachments::conversation_folder(data, "thr_1"),
            data.join("attachments").join(attachments::segment("thr_1"))
        );
    }

    #[cfg(target_os = "macos")]
    #[test]
    fn drag_entry_requires_a_file_or_picture_offer() {
        use core_foundation::{array::CFArray, string::CFString};
        let offered = |names: &[&str]| {
            let types: Vec<_> = names.iter().map(|name| CFString::new(name)).collect();
            attachment_offer(&CFArray::from_CFTypes(&types))
        };
        assert!(!offered(&[]));
        assert!(!offered(&["public.url", "public.url-name", "public.utf8-plain-text", "WebURLsWithTitlesPboardType"]));
        assert!(!offered(&["public.html", "public.rtf", "public.utf8-plain-text", "com.apple.webarchive"]));
        for image in ["public.png", "public.tiff", "public.avif", "public.svg-image", "com.microsoft.bmp"] {
            assert!(offered(&["public.url", image]), "{image}");
        }
        assert!(offered(&["public.file-url"]));
        assert!(offered(&["public.url", "com.apple.pasteboard.promised-file-url"]));
        assert!(offered(&["com.apple.pasteboard.promised-file-content-type", "public.utf8-plain-text"]));
        assert!(offered(&["Apple files promise pasteboard type"]));
        assert!(offered(&["com.apple.NSFilePromiseItemMetaData", "com.apple.pasteboard.NSFilePromiseID"]));
        assert!(offered(&["com.adobe.pdf"]));
        assert!(drag_offers_attachment(&[PathBuf::from("Notes")]));
    }

    #[test]
    fn a_pathless_picture_is_consumed_once_and_uses_the_same_desk() {
        let data = Scratch::new("picture");
        let mac = MacAttachments::open(&data.0);
        let picture = |bytes: &[u8]| mac.shelve(vec![DropItem::Picture { name: "Picture.png", bytes: bytes.to_vec() }]);
        let stale = picture(PNG);
        let drop = picture(PNG);
        assert!(mac.take_dropped(stale.drop, 0).is_none());
        assert_eq!(drop.files, [DroppedFile { index: 0, name: "Picture.png".into() }]);
        let chip = mac.attach_drop("draft", "first", drop.drop, 0).unwrap();
        assert_eq!(chip.media_type, "image/png");
        assert_eq!(chip.size, PNG.len() as u64);
        assert_eq!(mac.attach_drop("draft", "again", drop.drop, 0).unwrap_err(), DROP_GONE);
        assert!(mac.attach_drop("draft", "wrong", picture(PDF).drop, 0).is_err());
        let report = crate::chat_list::recent_diagnostics().unwrap();
        assert!(report.contains("composer attachment · refused"));
        assert!(!report.contains("Picture.png"));
    }

    #[test]
    fn only_the_current_staged_picture_can_supply_a_thumbnail() {
        let dir = tempfile::tempdir().unwrap();
        let mac = MacAttachments::open(dir.path());
        let photo = mac.attach_bytes("tray", "p", "photo.png", "image/png", PNG).unwrap();
        let pdf = mac.attach_bytes("tray", "q", "quote.pdf", "application/pdf", PDF).unwrap();
        let view = |draft, id, sha| mac.desk.tray_picture(MAC_DEVICE, draft, id, sha, read_nofollow);
        assert_eq!(view("tray", "p", &photo.sha256).as_deref(), Some(PNG));
        assert!(view("other", "p", &photo.sha256).is_none());
        assert!(view("tray", "../p", &photo.sha256).is_none());
        assert!(view("tray", "p", &pdf.sha256).is_none());
        assert!(view("tray", "q", &pdf.sha256).is_none());
        mac.discard("tray", "p").unwrap();
        assert!(view("tray", "p", &photo.sha256).is_none());
    }

    #[test]
    fn a_drop_is_read_once_and_the_page_can_never_name_a_path() {
        let data = Scratch::new("data");
        let desktop = Scratch::new("desktop");
        let mac = MacAttachments::open(&data.0);
        let file = write(&desktop.0, "a.png", PNG);
        let drop = mac.record_drop(vec![file]);
        assert!(mac.take_dropped(drop.drop, 0).is_some());
        assert!(mac.take_dropped(drop.drop, 0).is_none(), "a dropped path was handed out twice");
        assert!(mac.take_dropped(drop.drop, 1).is_none());
        assert!(mac.take_dropped(drop.drop + 1, 0).is_none());
        // Only DROPS_KEPT drops are remembered; the oldest goes first.
        let first = mac.record_drop(vec![desktop.0.join("x.png")]);
        for _ in 0..DROPS_KEPT {
            mac.record_drop(vec![desktop.0.join("y.png")]);
        }
        assert!(mac.take_dropped(first.drop, 0).is_none());
    }

    #[test]
    fn swearmeter_capture_uses_native_trim_and_keeps_edited_draft_ranges() {
        use richos_core::swearmeter::{Authorship, count, count_ranges};
        let data = Scratch::new("swearmeter");
        let mac = MacAttachments::open(&data.0);
        let file = mac.attach_bytes("draft-word", "word-file", "wtf.png", "image/png", PNG).unwrap();
        let own = format!("{}Attached on this Mac (1 file, saved by RichOS):\n/quoted/wtf.png\nshit", "\u{85}".repeat(80));
        let done = mac.commit_authored("thr_word", "draft-word", &own,
            &[Wanted { id: file.id, sha256: file.sha256 }], Authorship::all(&own)).unwrap();
        let body = done.text.unwrap();
        let bytes = done.authorship.bytes.unwrap();
        assert_eq!(bytes, own.trim().len());
        assert_eq!(count(&body[..bytes]), 2, "the deliberately pasted header and filename are human text");
        assert!(count(&body) > 2, "the real attachment filename is outside that boundary");
        let edited = format!("{body}\n\nand damn");
        let captured = Authorship { bytes: None, ranges: Some(vec![(0, bytes), (body.len() + 2, edited.len())]) };
        let next = mac.attach_bytes("draft-next", "next-file", "wtf.png", "image/png", PNG).unwrap();
        let done = mac.commit_authored("thr_word", "draft-next", &edited,
            &[Wanted { id: next.id, sha256: next.sha256 }], captured).unwrap();
        let body = done.text.unwrap();
        assert_eq!(count_ranges(&body, done.authorship.ranges.as_deref().unwrap()), Some(3));
    }

    #[test]
    fn refusals_are_sentences_and_nothing_refused_is_staged() {
        let data = Scratch::new("data");
        let desktop = Scratch::new("desktop");
        let mac = MacAttachments::open(&data.0);
        let zip = write(&desktop.0, "archive.zip", b"PK\x03\x04");
        let fake = write(&desktop.0, "not-really.pdf", PNG);
        let empty = write(&desktop.0, "empty.txt", b"");
        std::fs::create_dir(desktop.0.join("Folder.pdf")).unwrap();
        assert_eq!(mac.attach_path("d", "z", &zip).unwrap_err(), Origin::Mac.unknown_type());
        assert_eq!(mac.attach_path("d", "f", &fake).unwrap_err(), "This file does not look like a PDF. Nothing was attached.");
        assert_eq!(mac.attach_path("d", "e", &empty).unwrap_err(), "This file is empty. Nothing was attached.");
        // A folder whose name looks like a file is still a folder, and is never typed by its name.
        assert_eq!(mac.attach_path("d", "g", &desktop.0.join("Folder.pdf")).unwrap().media_type, FOLDER_MEDIA_TYPE);
        assert_eq!(mac.attach_path("d", "m", &desktop.0.join("missing.pdf")).unwrap_err(), UNREADABLE);
        // A file over the ceiling is refused from its size, before it is read.
        let big = desktop.0.join("big.pdf");
        let handle = std::fs::File::create(&big).unwrap();
        handle.set_len(attachments::MAX_FILE_BYTES as u64 + 1).unwrap();
        assert_eq!(mac.attach_path("d", "b", &big).unwrap_err(), Origin::Mac.too_large());
        // Hostile ids never reach the file system.
        assert!(mac.attach_bytes("../d", "a", "a.png", "image/png", PNG).is_err());
        assert!(mac.attach_bytes("d", "a/b", "a.png", "image/png", PNG).is_err());
        assert!(!data.0.join("phone").join("attachment-staging").join("mac").join("d").exists(), "a refused file left something behind");
    }

    #[test]
    fn a_pasted_screenshot_with_no_declared_type_is_typed_by_its_name() {
        let data = Scratch::new("data");
        let mac = MacAttachments::open(&data.0);
        assert_eq!(mac.attach_bytes("d", "p", "image.png", "", PNG).unwrap().media_type, "image/png");
        // An unknown declared type does not override a known extension...
        assert_eq!(mac.attach_bytes("d", "q", "scan.pdf", "application/octet-stream", PDF).unwrap().media_type, "application/pdf");
        // ...and neither can make a disguised file acceptable.
        assert!(mac.attach_bytes("d", "r", "evil.png", "image/png", b"#!/bin/sh").is_err());
        assert_eq!(mac.attach_bytes("d", "s", "tool", "application/x-sh", b"#!/bin/sh").unwrap_err(), Origin::Mac.unknown_type());
    }

    #[test]
    fn a_file_removed_before_send_is_reported_missing_and_nothing_is_committed() {
        let data = Scratch::new("data");
        let mac = MacAttachments::open(&data.0);
        let a = mac.attach_bytes("draft-2", "a", "a.png", "image/png", PNG).unwrap();
        let b = mac.attach_bytes("draft-2", "b", "b.pdf", "application/pdf", PDF).unwrap();
        assert!(mac.discard("draft-2", "b").unwrap());
        let wanted = vec![Wanted { id: a.id.clone(), sha256: a.sha256.clone() }, Wanted { id: b.id, sha256: b.sha256 }];
        let answer = mac.commit("thr_1", "draft-2", "hi", &wanted).unwrap();
        assert_eq!(answer, Committed { text: None, files: Vec::new(), missing: vec!["b".into()], authorship: Default::default() });
        // The file that was still there was NOT moved: a partial send is never made.
        assert!(!data.0.join("attachments").join("thr_1").exists());
        let again = mac.commit("thr_1", "draft-2", "", &wanted[..1]).unwrap();
        assert_eq!(again.text.unwrap().lines().next().unwrap(), "Attached on this Mac (1 file, saved by RichOS):");
    }

    #[test]
    fn dropped_recordings_reach_rich_at_the_original_path_without_a_copy() {
        let data = Scratch::new("data");
        let desktop = canonical_scratch("recordings");
        let video = desktop.0.join("Founder interview.mp4");
        let size = 32 * 1024 * 1024;
        std::fs::File::create(&video).unwrap().set_len(size).unwrap();
        let audio = write(&desktop.0, "Interview audio.m4a", b"audio");
        let mac = MacAttachments::open(&data.0);
        let drop = mac.record_drop(vec![video.clone(), audio.clone()]);
        let video_chip = mac.attach_drop("draft-r", "v", drop.drop, 0).unwrap();
        let audio_chip = mac.attach_drop("draft-r", "a", drop.drop, 1).unwrap();
        assert_eq!((video_chip.media_type.as_str(), video_chip.size), ("video/mp4", size));
        assert_eq!(audio_chip.media_type, "audio/mp4");
        let wanted = [video_chip, audio_chip].map(|chip| Wanted { id: chip.id, sha256: chip.sha256 });
        let done = mac.commit("thr_rec", "draft-r", "Find the best moment.", &wanted).unwrap();
        let text = done.text.unwrap();
        assert!(text.starts_with("Find the best moment.\n\nAttached on this Mac (2 recordings, read where it is):"));
        assert!(text.contains(&format!("{:?} (video/mp4, {size} bytes)", video)));
        assert!(text.contains(&format!("{:?} (audio/mp4, 5 bytes)", audio)));
        let expected = "Find the best moment.\n\n2 recordings attached on your Mac.";
        let snapshot = serde_json::json!({"kind":"user_message","id":"turn:user","threadId":"thr_rec",
            "source":"text","text":text});
        assert_eq!(crate::phone::rows::row_from_item(&snapshot).unwrap()["text"], expected);
        let live = serde_json::json!({"messageId":"turn:user","threadId":"thr_rec","source":"text","text":text});
        assert_eq!(crate::phone::rows::event_from_live("rich://ceo-message", &live, 1).unwrap().1["text"], expected);
        let attachment_only = text.split_once("\n\n").unwrap().1;
        assert_eq!(super::phone_recording_summary(attachment_only).as_deref(), Some("2 recordings attached on your Mac."));
        let quotation = format!("{text}\n\nThat was only an example.");
        assert!(super::phone_recording_summary(&quotation).is_none());
        assert!(staged_nothing(&data.0, "draft-r"));
        assert!(!data.0.join("attachments").exists());

        let chip = mac.attach_path("draft-r2", "v", &video).unwrap();
        std::fs::rename(&video, desktop.0.join("previous.mp4")).unwrap();
        std::fs::File::create(&video).unwrap().set_len(size).unwrap();
        let done = mac.commit("thr_rec", "draft-r2", "Find it again.", &[Wanted { id: chip.id, sha256: chip.sha256 }]).unwrap();
        assert!(done.text.is_none());
        assert_eq!(done.missing, ["v"]);
    }

    // ---- a folder: picked with the plus or dropped (round 51, "just add files and folders") ----

    #[test]
    fn a_folder_is_attached_as_itself_and_send_names_it_to_rich_by_its_real_path_under_the_files() {
        let data = Scratch::new("data");
        let desktop = canonical_scratch("desktop");
        let comps = desktop.0.join("Comps 2026");
        std::fs::create_dir(&comps).unwrap();
        write(&comps, "october.csv", b"a,b\n1,2");
        write(&comps, "november.csv", b"a,b\n3,4");
        std::fs::create_dir(comps.join("old")).unwrap();
        let mac = MacAttachments::open(&data.0);

        // Picked or dropped, it is one shelf and one road.
        let drop = mac.record_drop(vec![comps.clone(), write(&desktop.0, "brief.pdf", PDF)]);
        assert_eq!(drop.files.iter().map(|f| f.name.as_str()).collect::<Vec<_>>(), ["Comps 2026", "brief.pdf"]);
        let folder = mac.attach_drop("draft-f", "f1", drop.drop, 0).unwrap();
        assert_eq!(
            (folder.name.as_str(), folder.media_type.as_str(), folder.label.as_str(), folder.size, folder.items),
            ("Comps 2026", FOLDER_MEDIA_TYPE, "Folder", 0, Some(3))
        );
        let file = mac.attach_drop("draft-f", "p1", drop.drop, 1).unwrap();
        // Nothing of the folder was copied to the desk; only the file is staged.
        assert!(!data.0.join("phone").join("attachment-staging").join("mac").join("draft-f").join("f1.bin").exists());

        let wanted = vec![Wanted { id: file.id.clone(), sha256: file.sha256.clone() }, Wanted { id: folder.id.clone(), sha256: folder.sha256.clone() }];
        let done = mac.commit("thr_f", "draft-f", "Use these for the one-pager.", &wanted).unwrap();
        let saved = data.0.join("attachments").join("thr_f").join("draft-f");
        assert_eq!(
            done.text.unwrap(),
            format!(
                "Use these for the one-pager.\n\nAttached on this Mac (1 file, saved by RichOS):\n- {} (application/pdf, {} bytes)\n\n\
                 Folders on this Mac (1 folder, not copied; read them where they are):\n- {} (folder, 3 items)",
                saved.join("brief.pdf").display(),
                PDF.len(),
                comps.display()
            )
        );
        assert_eq!(done.files.iter().map(|f| f.name.as_str()).collect::<Vec<_>>(), ["brief.pdf", "Comps 2026"]);
        // The folder is where it was, untouched, and the tray's record of it is gone with the send.
        assert_eq!(std::fs::read_dir(&comps).unwrap().count(), 3);
        assert!(mac.commit("thr_f", "draft-f", "", &wanted[1..]).unwrap().text.is_none());
    }

    #[test]
    fn a_folder_alone_is_a_message_a_link_is_named_by_where_it_leads_and_a_removed_folder_sends_nothing() {
        let data = Scratch::new("data");
        let desktop = canonical_scratch("desktop");
        let notes = desktop.0.join("Board notes");
        std::fs::create_dir(&notes).unwrap();
        write(&notes, "one.md", b"# One");
        let link = desktop.0.join("notes-link");
        std::os::unix::fs::symlink(&notes, &link).unwrap();
        let mac = MacAttachments::open(&data.0);

        let a = mac.attach_path("draft-g", "a", &link).unwrap();
        assert_eq!((a.name.as_str(), a.items), ("notes-link", Some(1)));
        let done = mac.commit("thr_g", "draft-g", "  ", &[Wanted { id: a.id.clone(), sha256: a.sha256.clone() }]).unwrap();
        assert_eq!(done.text.unwrap(), format!("Folders on this Mac (1 folder, not copied; read them where they are):\n- {} (folder, 1 item)", notes.display()));

        // Removed from the tray: Send no longer has it.
        let b = mac.attach_path("draft-h", "b", &notes).unwrap();
        assert!(mac.discard("draft-h", "b").unwrap());
        let gone = mac.commit("thr_g", "draft-h", "hi", &[Wanted { id: b.id.clone(), sha256: b.sha256.clone() }]).unwrap();
        assert_eq!(gone.missing, vec!["b".to_string()]);

        // Deleted on disk before Send: reported missing, and nothing else in the message is sent.
        let c = mac.attach_path("draft-i", "c", &notes).unwrap();
        let f = mac.attach_bytes("draft-i", "f", "a.png", "image/png", PNG).unwrap();
        std::fs::remove_dir_all(&notes).unwrap();
        let wanted = vec![Wanted { id: f.id.clone(), sha256: f.sha256.clone() }, Wanted { id: c.id.clone(), sha256: c.sha256.clone() }];
        let answer = mac.commit("thr_g", "draft-i", "hi", &wanted).unwrap();
        assert_eq!(answer, Committed { text: None, files: Vec::new(), missing: vec!["c".into()], authorship: Default::default() });
        assert!(!data.0.join("attachments").join("thr_g").join("draft-i").exists(), "a partial send was made");
    }

    // ---- Add to chat: a recorded file through the same desk (Output side panel PRD §12.7) ----

    use richos_core::output::{entry_id, Actor, OutputStore, WriteRow, WriteSource};

    const THREAD: &str = "thr_s7";

    /// A scratch folder by its canonical name (`/var` is `/private/var` on macOS), so a recorded
    /// path and its canonical form agree the way they do for a file Rich wrote.
    fn canonical_scratch(tag: &str) -> Scratch {
        let mut s = Scratch::new(tag);
        s.0 = std::fs::canonicalize(&s.0).unwrap();
        s
    }

    /// Record each path as one witnessed write of [`THREAD`], and answer the file commands'
    /// state for that thread with each path's output id.
    fn recorded(data: &Path, paths: &[&Path]) -> (OutputFiles, Vec<String>) {
        let rows: Vec<WriteRow> = paths
            .iter()
            .enumerate()
            .map(|(i, p)| WriteRow::witnessed(format!("mach:s7-{i}"), THREAD, Some("turn_1"), &p.to_string_lossy(), Actor::Rich, WriteSource::Tool, 1))
            .collect();
        let ids = rows.iter().map(|r| entry_id(THREAD, r.canonical.as_deref().unwrap_or(&r.path))).collect();
        OutputStore::for_data_dir(data).append(THREAD, &rows).unwrap();
        (OutputFiles::for_thread(OutputStore::for_data_dir(data), THREAD, &data.join("cache")), ids)
    }

    fn staged_nothing(data: &Path, draft: &str) -> bool {
        !data.join("phone").join("attachment-staging").join("mac").join(draft).exists()
    }

    #[test]
    fn add_to_chat_stages_a_recorded_file_through_the_desk_and_send_carries_it() {
        let data = canonical_scratch("data");
        let acme = canonical_scratch("acme");
        let brief = write(&acme.0, "brief.md", b"# Brief\n\nHold at list minus 3%.\n");
        let (files, ids) = recorded(&data.0, &[&brief]);
        let mac = MacAttachments::open(&data.0);

        let chip = mac.attach_recorded(&files, "draft-7", "c1", &ids[0]).unwrap();
        assert_eq!(
            (chip.name.as_str(), chip.media_type.as_str(), chip.label.as_str(), chip.size),
            ("brief.md", "text/markdown", "Markdown file", std::fs::metadata(&brief).unwrap().len())
        );
        // Staged exactly where a drop or a paste is: device `mac`, the draft as the message.
        assert!(!staged_nothing(&data.0, "draft-7"));

        let done = mac.commit("thr_s7", "draft-7", "Send this brief to Priya.", &[Wanted { id: chip.id.clone(), sha256: chip.sha256.clone() }]).unwrap();
        let folder = data.0.join("attachments").join("thr_s7").join("draft-7");
        assert_eq!(
            done.text.unwrap(),
            format!(
                "Send this brief to Priya.\n\nAttached on this Mac (1 file, saved by RichOS):\n- {} (text/markdown, {} bytes)",
                folder.join("brief.md").display(),
                chip.size
            )
        );
        assert_eq!(std::fs::read(folder.join("brief.md")).unwrap(), std::fs::read(&brief).unwrap());
        // The thread's file was read, never moved: the panel still lists it where it was written.
        assert!(brief.exists());
    }

    #[test]
    fn add_to_chat_a_30_mib_recorded_file_is_refused_with_the_desks_sentence_verbatim() {
        let data = canonical_scratch("data");
        let acme = canonical_scratch("acme");
        let big = acme.0.join("board-pack.pdf");
        std::fs::File::create(&big).unwrap().set_len(30 * 1024 * 1024).unwrap();
        let (files, ids) = recorded(&data.0, &[&big]);
        let mac = MacAttachments::open(&data.0);
        let refused = mac.attach_recorded(&files, "draft-big", "c1", &ids[0]).unwrap_err();
        assert_eq!(refused, Origin::Mac.too_large());
        assert_eq!(refused, "This file is larger than 25 MB, the most RichOS takes in one file. Nothing was attached.");
        assert!(staged_nothing(&data.0, "draft-big"), "a refused file left something behind");
    }

    #[test]
    fn add_to_chat_a_kind_the_desk_does_not_take_is_refused_in_the_desks_own_words() {
        let data = canonical_scratch("data");
        let acme = canonical_scratch("acme");
        // Kinds the panel lists (an image family member, text by extension, a video) that the
        // desk has never taken; a disguised file and an empty one, which the desk also refuses.
        let svg = write(&acme.0, "chart.svg", b"<svg xmlns=\"http://www.w3.org/2000/svg\"/>");
        let json = write(&acme.0, "comps.json", b"{\"deals\":2}");
        let mp4 = write(&acme.0, "walkthrough.mp4", b"\0\0\0\x18ftypmp42");
        let fake = write(&acme.0, "counter.pdf", PNG);
        let empty = write(&acme.0, "empty.md", b"");
        let (files, ids) = recorded(&data.0, &[&svg, &json, &mp4, &fake, &empty]);
        let mac = MacAttachments::open(&data.0);
        let unknown = "RichOS can't take this kind of file yet. Photos, PDFs, text and Office documents work. Nothing was attached.";
        assert_eq!(Origin::Mac.unknown_type(), unknown);
        for id in &ids[..3] {
            assert_eq!(mac.attach_recorded(&files, "draft-kinds", "k", id).unwrap_err(), unknown);
        }
        assert_eq!(mac.attach_recorded(&files, "draft-kinds", "f", &ids[3]).unwrap_err(), "This file does not look like a PDF. Nothing was attached.");
        assert_eq!(mac.attach_recorded(&files, "draft-kinds", "e", &ids[4]).unwrap_err(), "This file is empty. Nothing was attached.");
        assert!(staged_nothing(&data.0, "draft-kinds"), "a refused file left something behind");
    }

    #[test]
    fn add_to_chat_takes_only_an_output_id_of_the_active_thread_and_never_through_a_link() {
        let data = canonical_scratch("data");
        let acme = canonical_scratch("acme");
        let gone = write(&acme.0, "gone.md", b"# Gone\n");
        let real = write(&acme.0, "real.md", b"# Real\n");
        let link = acme.0.join("link.md");
        std::os::unix::fs::symlink(&real, &link).unwrap();
        let swapped = write(&acme.0, "swapped.md", b"# Swapped\n");
        std::fs::create_dir(acme.0.join("Reports.md")).unwrap();
        let folder = acme.0.join("Reports.md");
        let (files, ids) = recorded(&data.0, &[&gone, &link, &swapped, &folder]);
        // After the witness: one deleted, one replaced by a link to another file.
        std::fs::remove_file(&gone).unwrap();
        std::fs::remove_file(&swapped).unwrap();
        std::os::unix::fs::symlink(&real, &swapped).unwrap();
        let mac = MacAttachments::open(&data.0);

        assert_eq!(mac.attach_recorded(&files, "d7", "a", &ids[0]).unwrap_err(), output_files::MISSING);
        assert_eq!(mac.attach_recorded(&files, "d7", "b", &ids[1]).unwrap_err(), output_files::LINKED);
        assert_eq!(mac.attach_recorded(&files, "d7", "c", &ids[2]).unwrap_err(), output_files::LINKED);
        assert_eq!(mac.attach_recorded(&files, "d7", "d", &ids[3]).unwrap_err(), output_files::NOT_A_FILE);
        // An id the record does not hold, a path where an id belongs, and another thread's id.
        assert_eq!(mac.attach_recorded(&files, "d7", "e", "out_0000000000000000").unwrap_err(), output_files::NOT_IN_RECORD);
        assert_eq!(mac.attach_recorded(&files, "d7", "f", &real.to_string_lossy()).unwrap_err(), output_files::NOT_IN_RECORD);
        let elsewhere = OutputFiles::for_thread(OutputStore::for_data_dir(&data.0), "thr_other", &data.0.join("cache"));
        assert_eq!(mac.attach_recorded(&elsewhere, "d7", "g", &ids[2]).unwrap_err(), output_files::NOT_IN_RECORD);
        // Hostile ids never reach the file system.
        assert_eq!(mac.attach_recorded(&files, "../d7", "h", &ids[1]).unwrap_err(), NOT_SAVED);
        assert_eq!(mac.attach_recorded(&files, "d7", "a/b", &ids[1]).unwrap_err(), NOT_SAVED);
        assert!(staged_nothing(&data.0, "d7"), "a refused file left something behind");
    }

    #[test]
    fn names_travel_percent_encoded_and_a_broken_escape_is_refused() {
        assert_eq!(percent_decode("Screenshot%202026-09-24%20at%2010.02.11.png").unwrap(), "Screenshot 2026-09-24 at 10.02.11.png");
        assert_eq!(percent_decode("Gr%C3%BC%C3%9Fe.pdf").unwrap(), "Grüße.pdf");
        assert!(percent_decode("bad%2").is_none());
        assert!(percent_decode("bad%zz.pdf").is_none());
        assert!(percent_decode("%C3%28").is_none());
    }
}
