//! **Correct once and carry it forward** (richos-hq `docs/prds/2026-12-14-richbrief-everyday-meetings.md`
//! section 2; technical review B1). The one app-owned write for a correction to a meeting's notes
//! and for closing an item in them on the CEO's word, with Undo.
//!
//! Both entrances, the call page and Rich (his `change_call_notes` tool, served by the app like
//! `file_call`), reach the same three operations here: [`correct`], [`done`] and [`undo`]. Rich
//! never edits `brief.md` himself; his instruction file says so, and the app is the only writer.
//!
//! # Where it is kept
//!
//! `brief.md` in the meeting's first recording folder stays the current, corrected notes that
//! every conversation and every search reads. Beside it, [`CHANGES_FILE`] keeps a small history
//! of confirmed changes: the text before, the text after, where it came from, his words and the
//! time. An undone change stays in the history with the time it was undone. The file moves with
//! the call's folder and goes with it.
//!
//! # Confirmed only after the durable write, and an interrupted save recovered
//!
//! A change is written in three steps: the history records the save in progress (with the exact
//! notes it will leave), `brief.md` is replaced atomically, then the history commits the change.
//! Every operation first finishes or drops a save a quit interrupted ([`recover`]): the notes on
//! disk say which. Success is returned only after the commit.
//!
//! # Serialized with regeneration
//!
//! A rejoin or a Retry writes the meeting's notes again. That write goes through
//! [`write_regenerated`], under the same lock as a change: each confirmed change is reapplied
//! where its earlier text appears exactly once, and a change that matches nothing, or more than
//! one place, refuses the rewrite. The confirmed notes stay on disk and the rewrite counts as a
//! failed attempt, so the existing Try again offers it again.

use serde::{Deserialize, Serialize};
use std::path::{Path, PathBuf};
use std::sync::Mutex;

use crate::meeting_notes::{self, BRIEF_FILE, MEETING_FILE};

/// The history of confirmed changes, beside `brief.md` in the first recording folder.
pub const CHANGES_FILE: &str = "brief-changes.json";
/// Rich's tool: correct the notes, mark an item done, or undo a change.
pub const TOOL: &str = "change_call_notes";

const MAX_TEXT: usize = 4000;
const MAX_SAID: usize = 600;
const MAX_ON: usize = 60;

/// One writer of any meeting's notes at a time: a change, an undo and a rewrite never interleave.
static LOCK: Mutex<()> = Mutex::new(());

#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub enum Kind {
    Correct,
    Done,
}

/// Which entrance asked.
#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub enum Source {
    CallPage,
    Rich,
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct Change {
    /// `c1`, `c2`, ...: stable for the meeting's life.
    pub id: String,
    pub kind: Kind,
    /// The exact text the notes held, which this change replaced.
    pub before: String,
    pub after: String,
    pub source: Source,
    /// His own words, when Rich made the change from them.
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub said: Option<String>,
    pub at: u64,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub undone_at: Option<u64>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub undone_by: Option<Source>,
}

impl Change {
    pub fn active(&self) -> bool {
        self.undone_at.is_none()
    }
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase", tag = "op")]
enum Op {
    Add { change: Change },
    Undo { id: String, at: u64, by: Source },
}

/// A save in progress: what it does, and the notes it leaves when `brief.md` was replaced.
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
struct Saving {
    #[serde(flatten)]
    op: Op,
    notes: String,
}

#[derive(Debug, Clone, PartialEq, Eq, Default, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct History {
    #[serde(default)]
    pub changes: Vec<Change>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    saving: Option<Saving>,
}

impl History {
    /// Confirmed and not undone, oldest first: what the current notes carry.
    pub fn active(&self) -> impl Iterator<Item = &Change> {
        self.changes.iter().filter(|c| c.active())
    }
    fn next_id(&self) -> String {
        let n = self.changes.iter().filter_map(|c| c.id.strip_prefix('c')?.parse::<u64>().ok()).max().unwrap_or(0);
        format!("c{}", n + 1)
    }
    fn commit(&mut self, op: Op) {
        match op {
            Op::Add { change } => self.changes.push(change),
            Op::Undo { id, at, by } => {
                if let Some(c) = self.changes.iter_mut().find(|c| c.id == id) {
                    c.undone_at = Some(at);
                    c.undone_by = Some(by);
                }
            }
        }
    }
}

/// What a change did, for the reply and the page: the exact item, before and after.
#[derive(Debug, Clone, PartialEq, Eq, Serialize)]
#[serde(rename_all = "camelCase")]
pub struct Saved {
    pub change: Change,
    /// The notes as they are now.
    pub notes: String,
}

/// Why nothing was changed. The notes on disk are exactly as they were.
#[derive(Debug, Clone, PartialEq, Eq)]
pub enum Refused {
    /// The notes are not written yet (or not readable).
    NoNotes,
    /// The text to change is not in the notes.
    NotFound,
    /// The text to change is in the notes more than once: say which item first.
    Ambiguous(usize),
    /// The arguments cannot make a change (empty, too long, no difference).
    Invalid(&'static str),
    /// The item already carries a Done mark.
    AlreadyDone,
    /// No such change, or it was already undone.
    NoChange,
    /// The notes changed there since: the change's text is no longer exactly once in them.
    Conflict,
    /// The write failed; the notes are as they were.
    Failed(String),
    /// No meeting with that recording in this company (a company is a privacy boundary).
    NoMeeting,
    /// The call is being moved now.
    Moving,
}

impl Refused {
    /// What the asker is told. Every line says the notes did not change.
    pub fn say(&self) -> String {
        match self {
            Refused::NoNotes => "Nothing changed: this meeting has no notes yet.".into(),
            Refused::NotFound => "Nothing changed: that text is not in the notes. Quote it exactly as the notes have it.".into(),
            Refused::Ambiguous(n) => format!("Nothing changed: that text is in the notes {n} times. Ask which item he means and quote more of it."),
            Refused::Invalid(why) => format!("Nothing changed: {why}"),
            Refused::AlreadyDone => "Nothing changed: that item is already marked done.".into(),
            Refused::NoChange => "Nothing changed: there is no such change to undo.".into(),
            Refused::Conflict => "Nothing changed: the notes were changed there since, so this can't be undone safely. The confirmed notes are kept.".into(),
            Refused::Failed(why) => format!("Nothing changed: the notes could not be saved ({why})."),
            Refused::NoMeeting => "Nothing changed: no meeting in this company has that recording. Name its recording folder.".into(),
            Refused::Moving => "Nothing changed: the call is being moved. Try again in a moment.".into(),
        }
    }
}

/// The mark a closed item carries in the notes: on his word, with the date he gave.
pub fn done_mark(item: &str, on: &str) -> String {
    format!("{} (Done {}.)", item.trim_end(), on.trim().trim_end_matches('.'))
}

fn is_done(item: &str) -> bool {
    item.trim_end().ends_with(".)") && item.contains(" (Done ")
}

fn read_notes(first: &Path) -> Result<String, Refused> {
    std::fs::read_to_string(first.join(BRIEF_FILE)).map_err(|_| Refused::NoNotes)
}

/// The history beside the notes. An unreadable history is an empty one only when there is none.
pub fn read(first: &Path) -> std::io::Result<History> {
    match std::fs::read(first.join(CHANGES_FILE)) {
        Ok(bytes) => serde_json::from_slice(&bytes).map_err(std::io::Error::other),
        Err(e) if e.kind() == std::io::ErrorKind::NotFound => Ok(History::default()),
        Err(e) => Err(e),
    }
}

fn write(first: &Path, history: &History) -> std::io::Result<()> {
    use std::io::Write;
    let pending = first.join(".brief-changes.json.pending");
    {
        let mut f = std::fs::File::create(&pending)?;
        f.write_all(&serde_json::to_vec_pretty(history).map_err(std::io::Error::other)?)?;
        f.sync_all()?;
    }
    std::fs::rename(pending, first.join(CHANGES_FILE))
}

/// Replace `brief.md` with exactly `notes` (a sibling temporary file, flushed, renamed over).
fn write_notes(first: &Path, notes: &str) -> std::io::Result<()> {
    meeting_notes::write_brief(first, notes.strip_suffix('\n').unwrap_or(notes)).map(|_| ())
}

fn same_notes(a: &str, b: &str) -> bool {
    a.trim_end() == b.trim_end()
}

/// Finish or drop a save that a quit interrupted. The notes on disk decide: if they are what
/// the save would leave, it is committed; otherwise it never happened and is dropped (nobody was
/// told it succeeded). Called under the lock at the start of every operation.
fn recover_locked(first: &Path) -> std::io::Result<History> {
    let mut history = read(first)?;
    if let Some(saving) = history.saving.take() {
        let on_disk = std::fs::read_to_string(first.join(BRIEF_FILE)).unwrap_or_default();
        if same_notes(&on_disk, &saving.notes) {
            history.commit(saving.op);
        }
        write(first, &history)?;
    }
    Ok(history)
}

/// The history, with any interrupted save finished first: what the call page shows for Undo.
pub fn recover(first: &Path) -> std::io::Result<History> {
    let _one = LOCK.lock().unwrap_or_else(|p| p.into_inner());
    recover_locked(first)
}

fn occurrences(text: &str, part: &str) -> usize {
    if part.is_empty() { 0 } else { text.matches(part).count() }
}

/// Save one operation: record it, replace the notes, commit. On a failed step the notes are put
/// back as they were and the save is dropped.
fn save(first: &Path, mut history: History, old: &str, new: String, op: Op) -> Result<History, Refused> {
    history.saving = Some(Saving { op: op.clone(), notes: new.clone() });
    write(first, &history).map_err(|e| Refused::Failed(e.to_string()))?;
    let undo_save = |history: &mut History, why: String| -> Refused {
        history.saving = None;
        if write_notes(first, old).is_ok() {
            drop(write(first, history));
        }
        Refused::Failed(why)
    };
    if let Err(e) = write_notes(first, &new) {
        return Err(undo_save(&mut history, e.to_string()));
    }
    history.saving = None;
    history.commit(op);
    if let Err(e) = write(first, &history) {
        // Put the notes back and leave the save recorded on disk: recovery compares the notes
        // with it and drops it, so nothing nobody was told about is ever committed.
        drop(write_notes(first, old));
        return Err(Refused::Failed(e.to_string()));
    }
    Ok(history)
}

fn text(value: &str, what: &'static str) -> Result<String, Refused> {
    if value.trim().is_empty() {
        return Err(Refused::Invalid(what));
    }
    if value.len() > MAX_TEXT {
        return Err(Refused::Invalid("the text is too long; quote only the passage that changes."));
    }
    Ok(value.to_string())
}

fn said(value: Option<&str>) -> Option<String> {
    value.map(str::trim).filter(|s| !s.is_empty()).map(|s| s.chars().take(MAX_SAID).collect())
}

/// **Correct** the notes: `before`, exactly as the notes have it and exactly once, becomes `after`.
pub fn correct(first: &Path, before: &str, after: &str, source: Source, words: Option<&str>, now: u64) -> Result<Saved, Refused> {
    let before = text(before, "say which text in the notes changes.")?;
    let after = text(after, "say what the notes should say instead.")?;
    if before == after {
        return Err(Refused::Invalid("the new text is the same as the old."));
    }
    change(first, Kind::Correct, before, after, source, words, now)
}

/// **Done**: the item, exactly as the notes have it, is closed on his word with the date he gave.
pub fn done(first: &Path, item: &str, on: &str, source: Source, words: Option<&str>, now: u64) -> Result<Saved, Refused> {
    let item = text(item, "say which item is done.")?;
    let on = on.trim();
    if on.is_empty() || on.len() > MAX_ON {
        return Err(Refused::Invalid("say the date it was done."));
    }
    if is_done(&item) {
        return Err(Refused::AlreadyDone);
    }
    let after = done_mark(&item, on);
    change(first, Kind::Done, item, after, source, words, now)
}

fn change(first: &Path, kind: Kind, before: String, after: String, source: Source, words: Option<&str>, now: u64) -> Result<Saved, Refused> {
    let _one = LOCK.lock().unwrap_or_else(|p| p.into_inner());
    let history = recover_locked(first).map_err(|e| Refused::Failed(e.to_string()))?;
    let old = read_notes(first)?;
    match occurrences(&old, &before) {
        0 => return Err(Refused::NotFound),
        1 => {}
        n => return Err(Refused::Ambiguous(n)),
    }
    if kind == Kind::Done && old.contains(&format!("{} (Done ", before.trim_end())) {
        return Err(Refused::AlreadyDone);
    }
    let new = old.replacen(&before, &after, 1);
    let change = Change { id: history.next_id(), kind, before, after, source, said: said(words), at: now, undone_at: None, undone_by: None };
    save(first, history, &old, new.clone(), Op::Add { change: change.clone() })?;
    Ok(Saved { change, notes: new })
}

/// **Undo** a change, now or later (a Done undone reopens its item): its `after` text, exactly
/// once in the notes, becomes its `before` text again.
pub fn undo(first: &Path, id: &str, by: Source, now: u64) -> Result<Saved, Refused> {
    let _one = LOCK.lock().unwrap_or_else(|p| p.into_inner());
    let history = recover_locked(first).map_err(|e| Refused::Failed(e.to_string()))?;
    let change = history.changes.iter().find(|c| c.id == id && c.active()).cloned().ok_or(Refused::NoChange)?;
    let old = read_notes(first)?;
    if occurrences(&old, &change.after) != 1 {
        return Err(Refused::Conflict);
    }
    let new = old.replacen(&change.after, &change.before, 1);
    let saved = save(first, history, &old, new.clone(), Op::Undo { id: id.to_string(), at: now, by })?;
    let change = saved.changes.iter().find(|c| c.id == id).cloned().unwrap_or(change);
    Ok(Saved { change, notes: new })
}

/// Reapply one confirmed change to rewritten notes. Its `after` text already there (the writer
/// was told the change) carries it; otherwise its `before` text must appear exactly once outside
/// any `after` text, and is replaced. Anything else is ambiguous and refuses.
fn reapply(text: &str, change: &Change) -> Option<String> {
    let pieces: Vec<&str> = text.split(change.after.as_str()).collect();
    let found: usize = pieces.iter().map(|p| occurrences(p, &change.before)).sum();
    match found {
        1 => Some(pieces.iter().map(|p| p.replacen(&change.before, &change.after, 1)).collect::<Vec<_>>().join(&change.after)),
        0 if pieces.len() > 1 => Some(text.to_string()),
        _ => None,
    }
}

/// Every confirmed change carried onto rewritten notes, in the order they were made, or `None`
/// when one cannot be carried unambiguously.
pub fn carry(history: &History, rewritten: &str) -> Option<String> {
    history.active().try_fold(rewritten.to_string(), |text, change| reapply(&text, change))
}

/// What the meeting writer is told was confirmed, so a rewrite keeps it: `(before, after)`.
pub fn confirmed(first: &Path) -> Vec<(String, String)> {
    recover(first).map(|h| h.active().map(|c| (c.before.clone(), c.after.clone())).collect()).unwrap_or_default()
}

/// Said as a failed rewrite: the confirmed notes are kept and Try again offers the rewrite again.
pub const CONFLICT: &str = "a confirmed correction does not match the rewritten notes, so the confirmed notes are kept";

/// **The one way a rewrite reaches `brief.md`** (a rejoin's or a Retry's notes, and the first
/// notes too). Under the change lock: an interrupted save is finished, every confirmed change is
/// reapplied, then the notes are written. A change that cannot be carried keeps the confirmed
/// notes on disk and fails the attempt.
pub fn write_regenerated(first: &Path, brief: &str) -> Result<PathBuf, String> {
    let _one = LOCK.lock().unwrap_or_else(|p| p.into_inner());
    let history = recover_locked(first).map_err(|e| format!("the notes' change history could not be read: {e}"))?;
    let carried = carry(&history, brief).ok_or_else(|| CONFLICT.to_string())?;
    meeting_notes::write_brief(first, carried.trim_end_matches('\n')).map_err(|e| format!("brief.md could not be written: {e}"))
}

/// The meeting's first recording folder, from any of its recording folders' names, inside
/// `zone` only. A name is a folder name, never a path; a link is never followed.
pub fn first_recording(zone: &Path, name: &str) -> Option<PathBuf> {
    let plain = |n: &str| !n.is_empty() && n.len() <= 160 && n.bytes().all(|c| c.is_ascii_alphanumeric() || b"._:-".contains(&c)) && !n.starts_with('.');
    if !plain(name) {
        return None;
    }
    let folder = |n: &str| {
        let dir = zone.join(n);
        std::fs::symlink_metadata(&dir).is_ok_and(|m| m.is_dir()).then_some(dir).filter(|d| d.join(MEETING_FILE).is_file())
    };
    let dir = folder(name)?;
    match meeting_notes::read_facts(&dir)?.continues {
        Some(first) if plain(&first) => folder(&first),
        Some(_) => None,
        None => Some(dir),
    }
}

/// Rich's arguments, checked before the request reaches the app. The company and the
/// conversation are the host's, never an argument.
pub fn check_arguments(arguments: &serde_json::Value) -> Result<(), String> {
    const ALLOWED: &[&str] = &["action", "recording", "before", "after", "item", "on", "change", "said"];
    let Some(fields) = arguments.as_object() else { return Err(format!("{TOOL} takes an object.")) };
    if fields.keys().any(|k| !ALLOWED.contains(&k.as_str())) {
        return Err(format!("{TOOL} takes only {}.", ALLOWED.join(", ")));
    }
    let has = |k: &str| fields.get(k).and_then(|v| v.as_str()).is_some_and(|s| !s.trim().is_empty());
    match fields.get("action").and_then(|v| v.as_str()) {
        Some("correct") if has("before") && has("after") => Ok(()),
        Some("correct") => Err("A correction needs before (exactly as the notes have it) and after.".into()),
        Some("done") if has("item") => Ok(()),
        Some("done") => Err("Done needs item, exactly as the notes have it.".into()),
        Some("undo") if has("change") => Ok(()),
        Some("undo") => Err("Undo needs the change id.".into()),
        _ => Err("action is correct, done or undo.".into()),
    }
}

/// Carry out one checked request against `first`.
pub fn apply(first: &Path, arguments: &serde_json::Value, source: Source, today: &str, now: u64) -> Result<Saved, Refused> {
    let s = |k: &str| arguments[k].as_str().unwrap_or("");
    let words = arguments["said"].as_str();
    match s("action") {
        "correct" => correct(first, s("before"), s("after"), source, words, now),
        "done" => done(first, s("item"), if s("on").trim().is_empty() { today } else { s("on") }, source, words, now),
        "undo" => undo(first, s("change"), source, now),
        _ => Err(Refused::Invalid("action is correct, done or undo.")),
    }
}

/// What the tool returns: the exact change, saved, and how to undo it.
pub fn answer(result: &Result<Saved, Refused>) -> serde_json::Value {
    match result {
        Ok(saved) => serde_json::json!({
            "status": "saved",
            "change": saved.change.id,
            "kind": saved.change.kind,
            "undone": !saved.change.active(),
            "before": saved.change.before,
            "after": saved.change.after,
        }),
        Err(refused) => serde_json::json!({"status": "refused", "say": refused.say()}),
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    const NOTES: &str = "**Supplier terms · 1 March 2027**\n\n**Decisions:** Keep the pilot at ten seats.\n\n**Your actions:**\n- Send the written terms by March 2.\n- Book the review.\n\n**Other commitments:** None recorded.\n\n**Open questions:** None recorded.\n";

    fn meeting(tag: &str) -> PathBuf {
        let dir = std::env::temp_dir().join(format!("richos-brief-changes-{tag}-{}", std::process::id())).join("2027-03-01T10-00-00Z--system--call");
        if dir.exists() {
            std::fs::remove_dir_all(&dir).unwrap();
        }
        std::fs::create_dir_all(&dir).unwrap();
        meeting_notes::write_facts(&dir, &meeting_notes::MeetingFacts { title: Some("Supplier terms".into()), ended_at: 2, ..Default::default() }).unwrap();
        meeting_notes::write_brief(&dir, NOTES.trim_end()).unwrap();
        dir
    }

    fn notes(dir: &Path) -> String {
        std::fs::read_to_string(dir.join(BRIEF_FILE)).unwrap()
    }

    fn cleanup(dir: &Path) {
        std::fs::remove_dir_all(dir.parent().unwrap()).unwrap();
    }

    #[test]
    fn a_correction_is_written_once_kept_with_its_earlier_text_and_undone() {
        let dir = meeting("correct");
        let saved = correct(&dir, "by March 2", "by March 9", Source::Rich, Some("the deadline is the 9th"), 100).unwrap();
        assert_eq!(saved.change.id, "c1");
        assert!(notes(&dir).contains("Send the written terms by March 9.") && !notes(&dir).contains("March 2."));
        let history = read(&dir).unwrap();
        assert_eq!(history.changes.len(), 1);
        let c = &history.changes[0];
        assert_eq!((c.before.as_str(), c.after.as_str(), c.source, c.at, c.said.as_deref()), ("by March 2", "by March 9", Source::Rich, 100, Some("the deadline is the 9th")));
        assert!(history.saving.is_none(), "committed");
        // The same operation from the call page undoes it, and the history keeps both.
        let undone = undo(&dir, "c1", Source::CallPage, 200).unwrap();
        assert_eq!(notes(&dir), NOTES);
        assert_eq!((undone.change.undone_at, undone.change.undone_by), (Some(200), Some(Source::CallPage)));
        assert_eq!(read(&dir).unwrap().active().count(), 0);
        assert_eq!(undo(&dir, "c1", Source::Rich, 300), Err(Refused::NoChange), "an undone change cannot be undone twice");
        cleanup(&dir);
    }

    #[test]
    fn nothing_changes_unless_the_item_is_exactly_one_place_in_the_notes() {
        let dir = meeting("refuse");
        assert_eq!(correct(&dir, "April 5", "April 15", Source::Rich, None, 1), Err(Refused::NotFound));
        assert_eq!(correct(&dir, "None recorded.", "Maya sends the list.", Source::Rich, None, 1), Err(Refused::Ambiguous(2)));
        assert!(matches!(correct(&dir, "by March 2", "by March 2", Source::Rich, None, 1), Err(Refused::Invalid(_))));
        assert_eq!(notes(&dir), NOTES, "every refusal leaves the notes as they were");
        assert!(!dir.join(CHANGES_FILE).exists(), "and records nothing");
        std::fs::remove_file(dir.join(BRIEF_FILE)).unwrap();
        assert_eq!(correct(&dir, "a", "b", Source::Rich, None, 1), Err(Refused::NoNotes));
        cleanup(&dir);
    }

    #[test]
    fn done_closes_the_item_on_his_word_and_undo_reopens_it_later() {
        let dir = meeting("done");
        let saved = done(&dir, "Send the written terms by March 2.", "10 March 2027", Source::CallPage, None, 10).unwrap();
        assert!(notes(&dir).contains("- Send the written terms by March 2. (Done 10 March 2027.)\n"));
        assert_eq!(saved.change.kind, Kind::Done);
        assert_eq!(done(&dir, "Send the written terms by March 2.", "11 March 2027", Source::Rich, None, 11), Err(Refused::AlreadyDone));
        // A later correction elsewhere, then the Done is reopened: only the mark goes.
        correct(&dir, "ten seats", "twelve seats", Source::Rich, None, 12).unwrap();
        undo(&dir, &saved.change.id, Source::Rich, 13).unwrap();
        assert_eq!(notes(&dir), NOTES.replace("ten seats", "twelve seats"));
        cleanup(&dir);
    }

    #[test]
    fn an_interrupted_save_is_finished_or_dropped_from_what_the_notes_say() {
        let dir = meeting("recover");
        let change = Change { id: "c1".into(), kind: Kind::Correct, before: "ten".into(), after: "twelve".into(), source: Source::Rich, said: None, at: 5, undone_at: None, undone_by: None };
        let corrected = NOTES.replace("ten", "twelve");
        // Quit after the history said "saving" and before the notes were replaced: dropped.
        write(&dir, &History { changes: vec![], saving: Some(Saving { op: Op::Add { change: change.clone() }, notes: corrected.clone() }) }).unwrap();
        assert!(recover(&dir).unwrap().changes.is_empty());
        assert!(read(&dir).unwrap().saving.is_none());
        // Quit after the notes were replaced and before the commit: committed.
        write(&dir, &History { changes: vec![], saving: Some(Saving { op: Op::Add { change }, notes: corrected.clone() }) }).unwrap();
        write_notes(&dir, &corrected).unwrap();
        assert_eq!(recover(&dir).unwrap().changes.len(), 1);
        assert_eq!(confirmed(&dir), vec![("ten".to_string(), "twelve".to_string())]);
        cleanup(&dir);
    }

    #[test]
    fn a_rewrite_carries_every_confirmed_change_or_keeps_the_confirmed_notes() {
        let dir = meeting("rewrite");
        correct(&dir, "by March 2", "by March 9", Source::Rich, None, 1).unwrap();
        done(&dir, "Book the review.", "4 March 2027", Source::CallPage, None, 2).unwrap();
        let confirmed_notes = notes(&dir);
        // A rejoin's rewrite from every recording: the writer said the old date again, in the
        // same words, and the new recording added a line.
        let rewritten = NOTES.replace("- Book the review.\n", "- Book the review.\n- Call the bank.\n");
        write_regenerated(&dir, rewritten.trim_end()).unwrap();
        let carried = notes(&dir);
        assert!(carried.contains("by March 9.") && !carried.contains("by March 2."));
        assert!(carried.contains("- Book the review. (Done 4 March 2027.)\n- Call the bank.\n"));
        // A rewrite that already carries a change (the writer was told it) keeps it once.
        write_regenerated(&dir, &carried).unwrap();
        assert_eq!(notes(&dir), carried);
        // A rewrite where a change matches nothing keeps the confirmed notes and fails.
        let lost = "**Supplier terms · 1 March 2027**\n\n**Decisions:** None recorded.\n";
        assert_eq!(write_regenerated(&dir, lost), Err(CONFLICT.to_string()));
        assert_eq!(notes(&dir), carried, "the confirmed version stays");
        // Or more than one place.
        let twice = format!("{rewritten}\nAgain by March 2.\n");
        assert_eq!(write_regenerated(&dir, &twice), Err(CONFLICT.to_string()));
        assert_eq!(notes(&dir), carried);
        let _ = confirmed_notes;
        cleanup(&dir);
    }

    #[test]
    fn a_meeting_is_found_by_any_of_its_recordings_inside_its_own_folder_only() {
        let dir = meeting("first");
        let zone = dir.parent().unwrap().to_path_buf();
        let name = dir.file_name().unwrap().to_str().unwrap().to_string();
        let rejoin = zone.join("2027-03-01T10-30-00Z--system--call");
        std::fs::create_dir_all(&rejoin).unwrap();
        meeting_notes::write_facts(&rejoin, &meeting_notes::MeetingFacts { continues: Some(name.clone()), ..Default::default() }).unwrap();
        assert_eq!(first_recording(&zone, &name), Some(dir.clone()));
        assert_eq!(first_recording(&zone, "2027-03-01T10-30-00Z--system--call"), Some(dir.clone()));
        for bad in ["../x", "", ".hidden", "a/b", "missing"] {
            assert_eq!(first_recording(&zone, bad), None, "{bad}");
        }
        cleanup(&dir);
    }

    #[test]
    fn richs_arguments_name_one_action_and_never_a_path_or_a_company() {
        use serde_json::json;
        assert!(check_arguments(&json!({"action": "correct", "before": "a", "after": "b", "recording": "r"})).is_ok());
        assert!(check_arguments(&json!({"action": "done", "item": "a", "on": "10 March 2027"})).is_ok());
        assert!(check_arguments(&json!({"action": "done", "item": "a"})).is_ok(), "the app dates it today");
        assert!(check_arguments(&json!({"action": "undo", "change": "c1"})).is_ok());
        for bad in [json!({"action": "correct", "before": "a"}), json!({"action": "done"}), json!({"action": "undo"}), json!({"action": "erase"}), json!({"action": "undo", "change": "c1", "path": "/x"}), json!({"action": "undo", "change": "c1", "company": "x"}), json!("undo")] {
            assert!(check_arguments(&bad).is_err(), "{bad}");
        }
    }
}
