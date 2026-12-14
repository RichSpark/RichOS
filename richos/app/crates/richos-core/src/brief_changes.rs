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
    /// The whole line of the notes that holds this change now (a later change to the same line
    /// moves it): what Undo and a rewrite act on, so another item with the same words never is.
    #[serde(default)]
    pub line: String,
    /// Zero-based position in the saved notes. A correction may make two
    /// lines identical. The position identifies the edited one in that case.
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub line_index: Option<usize>,
    /// Where in `line` a correction's new words start (byte offset), so Undo puts back exactly
    /// those words even when the same words appear again in the item.
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub pos: Option<usize>,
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
    Add { change: Change, reline: (String, String) },
    Undo { id: String, at: u64, by: Source, reline: (String, String) },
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
        // Every confirmed change on the line that changed is on its new text now, and a
        // correction's recorded place moves with the words before it.
        let reline = |changes: &mut Vec<Change>, (from, to): &(String, String), index: Option<usize>| {
            for c in changes.iter_mut().filter(|c| c.active() && &c.line == from) {
                if c.line_index.is_some() && c.line_index != index { continue; }
                c.line_index = index;
                c.pos = c.pos.and_then(|at| moved_place(from, to, at, c.after.len()));
                c.line = to.clone();
            }
        };
        match op {
            Op::Add { change, reline: moved } => {
                reline(&mut self.changes, &moved, change.line_index);
                self.changes.push(change);
            }
            Op::Undo { id, at, by, reline: moved } => {
                if let Some(c) = self.changes.iter_mut().find(|c| c.id == id) {
                    c.undone_at = Some(at);
                    c.undone_by = Some(by);
                    let index = c.line_index;
                    reline(&mut self.changes, &moved, index);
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

/// An item's own words: a line without its list bullet or its inline heading.
fn item_text(line: &str) -> &str {
    let line = line.trim_start();
    let line = line.strip_prefix("- ").or_else(|| line.strip_prefix("* ")).unwrap_or(line);
    for heading in ["**Decisions:**", "**Your actions:**", "**Other commitments:**", "**Open questions:**"] {
        if let Some(rest) = line.strip_prefix(heading) {
            return rest.trim_start();
        }
    }
    line
}

/// The item as the notes have it, from the text the asker gave: that text itself when it is in
/// the notes once, else the one item that reads as it on the call page (its source marks shown
/// as "Source 02:04").
fn resolve_item(notes: &str, item: &str) -> Result<String, Refused> {
    let item = item.trim();
    if occurrences(notes, item) == 1 {
        return Ok(item.to_string());
    }
    let shown: Vec<&str> = notes.lines().map(item_text)
        .filter(|raw| !raw.is_empty() && meeting_notes::plain_brief_sources(raw).trim() == item).collect();
    match shown.as_slice() {
        [one] => Ok(one.to_string()),
        [] if occurrences(notes, item) == 0 => Err(Refused::NotFound),
        _ => Err(Refused::Ambiguous(shown.len().max(occurrences(notes, item)))),
    }
}

/// The words that changed between an item as it was shown and as he edited it, widened to whole
/// words so the earlier text is never empty, and a word further at a time while they are not
/// the only such words in `line` (the item as the notes have it).
fn changed_words(before: &str, after: &str, line: &str) -> Option<(String, String)> {
    let (b, a): (Vec<char>, Vec<char>) = (before.trim().chars().collect(), after.trim().chars().collect());
    if b == a {
        return None;
    }
    let mut start = b.iter().zip(&a).take_while(|(x, y)| x == y).count();
    let mut tail = b.iter().rev().zip(a.iter().rev()).take_while(|(x, y)| x == y).count().min(b.len() - start).min(a.len() - start);
    while start > 0 && !b[start - 1].is_whitespace() {
        start -= 1;
    }
    while tail > 0 && !b[b.len() - tail].is_whitespace() {
        tail -= 1;
    }
    let word_left = |mut at: usize, text: &[char]| {
        while at > 0 && text[at - 1].is_whitespace() { at -= 1; }
        while at > 0 && !text[at - 1].is_whitespace() { at -= 1; }
        at
    };
    loop {
        let old: String = b[start..b.len() - tail].iter().collect();
        if occurrences(line, &old) <= 1 || (start == 0 && tail == 0) {
            let new: String = a[start..a.len() - tail].iter().collect();
            return (!old.trim().is_empty()).then_some((old, new));
        }
        if start > 0 {
            start = word_left(start, &b);
        } else {
            let mut end = b.len() - tail;
            while end < b.len() && b[end].is_whitespace() { end += 1; }
            while end < b.len() && !b[end].is_whitespace() { end += 1; }
            tail = b.len() - end;
        }
    }
}

fn occurrences(text: &str, part: &str) -> usize {
    if part.is_empty() { 0 } else { text.matches(part).count() }
}

/// The whole line that holds `part` (which is in `text` once).
fn same_lines(text: &str, line: &str) -> usize {
    text.lines().filter(|l| *l == line).count()
}

/// Validate the exact line at its recorded position and keep all other
/// bytes, including the line endings. Never guess between identical items.
fn replace_line(text: &str, index: usize, from: &str, to: &str) -> Result<String, Refused> {
    if text.lines().nth(index) != Some(from) {
        return Err(Refused::Conflict);
    }
    let start: usize = text.split_inclusive('\n').take(index).map(str::len).sum();
    let mut out = text.to_string();
    out.replace_range(start..start + from.len(), to);
    Ok(out)
}

/// Where words at `at` (of `len` bytes) in `from` are in `to`: the edit between them is the span
/// both lines do not share at their start and end. Words before it stay, words after it move by
/// the change in length, words it touched have no known place any more.
fn moved_place(from: &str, to: &str, at: usize, len: usize) -> Option<usize> {
    let (f, t) = (from.as_bytes(), to.as_bytes());
    let mut head = f.iter().zip(t).take_while(|(a, b)| a == b).count();
    while !from.is_char_boundary(head) || !to.is_char_boundary(head) {
        head -= 1;
    }
    let most = f.len().min(t.len()) - head;
    let mut tail = f.iter().rev().zip(t.iter().rev()).take_while(|(a, b)| a == b).count().min(most);
    while !from.is_char_boundary(f.len() - tail) || !to.is_char_boundary(t.len() - tail) {
        tail -= 1;
    }
    if at + len <= head {
        Some(at)
    } else if at >= f.len() - tail {
        Some(at + t.len() - f.len())
    } else {
        None
    }
}

/// What Undo puts back on the change's own line, or `None` when that line no longer carries it.
fn undone_line(change: &Change) -> Option<String> {
    let mark = match change.kind {
        // A Done is its mark at the item's end: Undo takes the mark away, whatever else changed.
        Kind::Done => change.after.get(change.before.trim_end().len()..)?,
        Kind::Correct => change.after.as_str(),
    };
    // The very place the correction wrote its words, while the line still has them there.
    if let (Kind::Correct, Some(at)) = (change.kind, change.pos) {
        if change.line.get(at..at + change.after.len()) == Some(change.after.as_str()) {
            return Some(format!("{}{}{}", &change.line[..at], change.before, &change.line[at + change.after.len()..]));
        }
    }
    if occurrences(&change.line, mark) != 1 {
        return None;
    }
    Some(match change.kind {
        Kind::Done => change.line.replacen(mark, "", 1),
        Kind::Correct => change.line.replacen(&change.after, &change.before, 1),
    })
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
    if before.contains('\n') || after.contains('\n') {
        return Err(Refused::Invalid("change one line of the notes at a time."));
    }
    if before == after {
        return Err(Refused::Invalid("the new text is the same as the old."));
    }
    change(first, Kind::Correct, before, after, None, source, words, now)
}

/// **Correct inside one item**: `item` is that item exactly as the notes have it (or as the call
/// page shows it); the changed words need to appear once in that item only.
pub fn correct_in(first: &Path, item: &str, before: &str, after: &str, source: Source, words: Option<&str>, now: u64) -> Result<Saved, Refused> {
    let item = text(item, "say which item changes.")?;
    let raw = resolve_item(&read_notes(first)?, &item)?;
    let (before, after) = changed_words(before, after, &raw).ok_or(Refused::Invalid("the new text is the same as the old."))?;
    if before.contains('\n') || after.contains('\n') {
        return Err(Refused::Invalid("change one line of the notes at a time."));
    }
    change(first, Kind::Correct, before, after, Some(raw), source, words, now)
}

/// **Done**: the item, exactly as the notes have it, is closed on his word with the date he gave.
pub fn done(first: &Path, item: &str, on: &str, source: Source, words: Option<&str>, now: u64) -> Result<Saved, Refused> {
    let item = text(item, "say which item is done.")?;
    if item.contains('\n') {
        return Err(Refused::Invalid("say one item of the notes."));
    }
    let on = on.trim();
    if on.is_empty() || on.len() > MAX_ON {
        return Err(Refused::Invalid("say the date it was done."));
    }
    if is_done(&item) {
        return Err(Refused::AlreadyDone);
    }
    let item = resolve_item(&read_notes(first)?, &item)?;
    let after = done_mark(&item, on);
    change(first, Kind::Done, item, after, None, source, words, now)
}

#[allow(clippy::too_many_arguments)]
fn change(first: &Path, kind: Kind, before: String, after: String, within: Option<String>, source: Source, words: Option<&str>, now: u64) -> Result<Saved, Refused> {
    let _one = LOCK.lock().unwrap_or_else(|p| p.into_inner());
    let history = recover_locked(first).map_err(|e| Refused::Failed(e.to_string()))?;
    let old = read_notes(first)?;
    // The item it is in: the one named, or the one holding the only place the text appears.
    let anchor = within.as_deref().unwrap_or(&before);
    match occurrences(&old, anchor) {
        0 => return Err(Refused::NotFound),
        1 => {}
        n => return Err(Refused::Ambiguous(n)),
    }
    if kind == Kind::Done && old.contains(&format!("{} (Done ", before.trim_end())) {
        return Err(Refused::AlreadyDone);
    }
    let (index, line) = old.lines().enumerate().find(|(_, l)| l.contains(anchor)).ok_or(Refused::NotFound)?;
    let line_before = line.to_string();
    match occurrences(&line_before, &before) {
        0 => return Err(Refused::NotFound),
        1 => {}
        n => return Err(Refused::Ambiguous(n)),
    }
    if same_lines(&old, &line_before) != 1 {
        return Err(Refused::Ambiguous(same_lines(&old, &line_before)));
    }
    let line_after = line_before.replacen(&before, &after, 1);
    let new = replace_line(&old, index, &line_before, &line_after)?;
    let pos = (kind == Kind::Correct).then(|| line_before.find(&before)).flatten();
    let change = Change { id: history.next_id(), kind, before, after, source, line: line_after.clone(), line_index: Some(index), pos, said: said(words), at: now, undone_at: None, undone_by: None };
    save(first, history, &old, new.clone(), Op::Add { change: change.clone(), reline: (line_before, line_after) })?;
    Ok(Saved { change, notes: new })
}

/// **Undo** a change, now or later (a Done undone reopens its item): its `after` text, exactly
/// once in the notes, becomes its `before` text again.
pub fn undo(first: &Path, id: &str, by: Source, now: u64) -> Result<Saved, Refused> {
    let _one = LOCK.lock().unwrap_or_else(|p| p.into_inner());
    let history = recover_locked(first).map_err(|e| Refused::Failed(e.to_string()))?;
    let change = history.changes.iter().find(|c| c.id == id && c.active()).cloned().ok_or(Refused::NoChange)?;
    let old = read_notes(first)?;
    // Undo acts on the change's own line, never on the same words elsewhere in the notes.
    let index = match change.line_index {
        Some(index) => index,
        None if same_lines(&old, &change.line) == 1 =>
            old.lines().position(|l| l == change.line).ok_or(Refused::Conflict)?,
        None => return Err(Refused::Conflict),
    };
    let restored = undone_line(&change).ok_or(Refused::Conflict)?;
    let new = replace_line(&old, index, &change.line, &restored)?;
    let reline = (change.line.clone(), restored);
    let saved = save(first, history, &old, new.clone(), Op::Undo { id: id.to_string(), at: now, by, reline })?;
    let change = saved.changes.iter().find(|c| c.id == id).cloned().unwrap_or(change);
    Ok(Saved { change, notes: new })
}

/// A line as it reads, without its source marks: the writer links passages afresh on every
/// rewrite, so the same confirmed line can come back with a new or an unverified mark.
fn plain(line: &str) -> String {
    let mut out = String::with_capacity(line.len());
    let mut rest = item_text(line);
    while let Some(at) = rest.find('`') {
        let (before, after) = rest.split_at(at);
        out.push_str(before);
        match after[1..].find('`') {
            Some(close) if ["meeting-source ", "unverified source "].iter().any(|m| after[1..].starts_with(m)) => rest = &after[close + 2..],
            _ => {
                out.push('`');
                rest = &after[1..];
            }
        }
    }
    out.push_str(rest);
    let words: Vec<&str> = out.split_whitespace().collect();
    let mut joined = words.join(" ");
    for mark in [" .", " ,", " ;", " :", " )"] {
        joined = joined.replace(mark, &mark[1..]);
    }
    joined
}

/// The one line of `text` that is `line`: the same text, or the same once source marks are set
/// aside. More than one, or none, is no line.
fn find_line<'a>(text: &'a str, line: &str) -> Option<&'a str> {
    if line.is_empty() {
        return None;
    }
    if same_lines(text, line) == 1 {
        return text.lines().find(|l| *l == line);
    }
    let want = plain(line);
    let mut found = text.lines().filter(|l| plain(l) == want);
    match (found.next(), found.next()) {
        (Some(l), None) => Some(l),
        _ => None,
    }
}

/// Reapply one confirmed change to rewritten notes: the line that holds it there. Only the
/// change's own item counts, found by its words (its source marks, bullet or inline heading set
/// aside, since the writer may link and lay it out afresh). Its earlier or later words anywhere
/// else never do: they may be another item. No such line: the confirmed notes are kept.
fn reapply(text: &str, change: &Change) -> Option<String> {
    find_line(text, &change.line).map(str::to_string)
}

/// Every confirmed change carried onto rewritten notes, in the order they were made, with the
/// history pointing at each change's line in them (so Undo finds it), or `None` when one cannot
/// be carried unambiguously.
pub fn carry(history: &History, rewritten: &str) -> Option<(String, History)> {
    let mut history = history.clone();
    // A rewrite still carrying a change he undid (the writer was told it before the Undo) is
    // stale: it never brings the change back.
    let live: Vec<String> = history.active().map(|c| plain(&c.line)).collect();
    if history.changes.iter().any(|c| !c.active() && !live.contains(&plain(&c.line)) && find_line(rewritten, &c.line).is_some()) {
        return None;
    }
    for c in history.changes.iter_mut().filter(|c| c.active()) {
        c.line = reapply(rewritten, c)?;
        c.line_index = Some(rewritten.lines().position(|l| l == c.line)?);
    }
    Some((rewritten.to_string(), history))
}

/// What the meeting writer is told was confirmed, so a rewrite keeps it: each confirmed line,
/// once, as it reads (its source marks are the writer's to make again).
pub fn confirmed(first: &Path) -> Vec<String> {
    let mut lines: Vec<String> = Vec::new();
    for c in recover(first).map(|h| h.active().cloned().collect::<Vec<_>>()).unwrap_or_default() {
        let line = plain(&c.line);
        if !line.is_empty() && !lines.contains(&line) {
            lines.push(line);
        }
    }
    lines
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
    let (carried, moved) = carry(&history, brief).ok_or_else(|| CONFLICT.to_string())?;
    let written = meeting_notes::write_brief(first, carried.trim_end_matches('\n')).map_err(|e| format!("brief.md could not be written: {e}"))?;
    if moved != history {
        write(first, &moved).map_err(|e| format!("the notes' change history could not be saved: {e}"))?;
    }
    Ok(written)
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
        "correct" if !s("item").trim().is_empty() => correct_in(first, s("item"), s("before"), s("after"), source, words, now),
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
        let line = "**Decisions:** Keep the pilot at twelve seats.".to_string();
        let change = Change { id: "c1".into(), kind: Kind::Correct, before: "ten".into(), after: "twelve".into(), source: Source::Rich, line: line.clone(), line_index: None, pos: None, said: None, at: 5, undone_at: None, undone_by: None };
        let reline = ("**Decisions:** Keep the pilot at ten seats.".to_string(), line.clone());
        let corrected = NOTES.replace("ten", "twelve");
        // Quit after the history said "saving" and before the notes were replaced: dropped.
        write(&dir, &History { changes: vec![], saving: Some(Saving { op: Op::Add { change: change.clone(), reline: reline.clone() }, notes: corrected.clone() }) }).unwrap();
        assert!(recover(&dir).unwrap().changes.is_empty());
        assert!(read(&dir).unwrap().saving.is_none());
        // Quit after the notes were replaced and before the commit: committed.
        write(&dir, &History { changes: vec![], saving: Some(Saving { op: Op::Add { change, reline }, notes: corrected.clone() }) }).unwrap();
        write_notes(&dir, &corrected).unwrap();
        assert_eq!(recover(&dir).unwrap().changes.len(), 1);
        assert_eq!(confirmed(&dir), vec!["Keep the pilot at twelve seats.".to_string()]);
        let _ = line;
        cleanup(&dir);
    }

    #[test]
    fn a_rewrite_carries_every_confirmed_change_or_keeps_the_confirmed_notes() {
        let dir = meeting("rewrite");
        correct(&dir, "by March 2", "by March 9", Source::Rich, None, 1).unwrap();
        done(&dir, "Book the review.", "4 March 2027", Source::CallPage, None, 2).unwrap();
        let confirmed_notes = notes(&dir);
        // A rejoin's rewrite that copied the confirmed lines (as the writer is told to) and added
        // a new item: carried as it is.
        let rewritten = confirmed_notes.replace("- Book the review. (Done 4 March 2027.)\n", "- Book the review. (Done 4 March 2027.)\n- Call the bank.\n");
        write_regenerated(&dir, rewritten.trim_end()).unwrap();
        assert_eq!(notes(&dir), rewritten);
        // The old words again instead of the confirmed line: never placed by guesswork; the
        // confirmed notes stay and the attempt fails.
        let old_words = NOTES.replace("- Book the review.\n", "- Book the review.\n- Call the bank.\n");
        assert_eq!(write_regenerated(&dir, old_words.trim_end()), Err(CONFLICT.to_string()));
        assert_eq!(notes(&dir), rewritten, "the confirmed version stays");
        let lost = "**Supplier terms · 1 March 2027**\n\n**Decisions:** None recorded.\n";
        assert_eq!(write_regenerated(&dir, lost), Err(CONFLICT.to_string()));
        assert_eq!(notes(&dir), rewritten);
        cleanup(&dir);
    }

    /// Review rv-20261214T081719Z-d574f13a-cc36 #3: the new words already in another item must
    /// never count as the correction carried, or the corrected item quietly goes back.
    #[test]
    fn a_rewrite_never_takes_the_new_words_in_another_item_for_the_correction() {
        let dir = meeting("other-item");
        let text = "**Draft · 1 May 2027**\n\n**Decisions:** Budget review on May 14.\n\n**Your actions:**\n- Send the draft by May 4.\n";
        meeting_notes::write_brief(&dir, text.trim_end()).unwrap();
        correct(&dir, "by May 4", "by May 14", Source::Rich, None, 1).unwrap();
        let confirmed_notes = std::fs::read_to_string(dir.join(BRIEF_FILE)).unwrap();
        let rewritten = "**Draft · 1 May 2027**\n\n**Decisions:** Budget review on May 14.\n\n**Your actions:**\n- Send the draft by 4 May.\n";
        assert_eq!(write_regenerated(&dir, rewritten), Err(CONFLICT.to_string()));
        assert_eq!(std::fs::read_to_string(dir.join(BRIEF_FILE)).unwrap(), confirmed_notes, "the confirmed notes stay");
        // The writer copied the confirmed line: carried as it is.
        let copied = rewritten.replace("- Send the draft by 4 May.", "- Send the draft by May 14.");
        write_regenerated(&dir, &copied).unwrap();
        assert_eq!(std::fs::read_to_string(dir.join(BRIEF_FILE)).unwrap(), copied);
        cleanup(&dir);
    }

    /// Review rv-20261214T081719Z-d574f13a-cc36 #4: Undo reverses the change on its own item,
    /// whatever other items say, and a Done undone after its item was corrected reopens it with
    /// the corrected words.
    #[test]
    fn undo_acts_on_the_changed_item_only() {
        let dir = meeting("undo-item");
        let text = "**Draft · 1 May 2027**\n\n**Decisions:** Budget review on May 14.\n\n**Your actions:**\n- Send the draft by May 4.\n";
        meeting_notes::write_brief(&dir, text.trim_end()).unwrap();
        let fix = correct(&dir, "by May 4", "by May 14", Source::CallPage, None, 1).unwrap();
        undo(&dir, &fix.change.id, Source::CallPage, 2).unwrap();
        assert_eq!(notes(&dir), text);
        let closed = done(&dir, "Send the draft by May 4.", "3 May 2027", Source::Rich, None, 3).unwrap();
        correct(&dir, "by May 4", "by May 6", Source::Rich, None, 4).unwrap();
        assert!(notes(&dir).contains("- Send the draft by May 6. (Done 3 May 2027.)\n"));
        undo(&dir, &closed.change.id, Source::CallPage, 5).unwrap();
        assert!(notes(&dir).contains("- Send the draft by May 6.\n"), "reopened with the corrected date: {}", notes(&dir));
        assert!(notes(&dir).contains("Budget review on May 14."));
        cleanup(&dir);
    }

    /// Review rv-20261214T091746Z-add6cdc8-7fd4 #1 and rv-20261214T101934Z-147f9675-d98a #1 and
    /// #3: a confirmed item moved from its inline heading into a list (a rejoin added a second
    /// action) is still that item, and Undo works on it there; an item the rewrite changed into
    /// something else is not, and the confirmed notes stay.
    #[test]
    fn undo_follows_a_confirmed_item_into_a_rewritten_list() {
        let dir = meeting("carried-undo");
        let text = "**Draft · 1 May 2027**\n\n**Your actions:** Send the draft by May 4.\n";
        meeting_notes::write_brief(&dir, text.trim_end()).unwrap();
        let fix = correct(&dir, "by May 4", "by May 14", Source::Rich, None, 1).unwrap();
        let expanded = "**Draft · 1 May 2027**\n\n**Your actions:** Send the draft by May 4 and copy the team.";
        assert_eq!(write_regenerated(&dir, expanded), Err(CONFLICT.to_string()));
        let listed = "**Draft · 1 May 2027**\n\n**Your actions:**\n- Send the draft by May 14 `meeting-source 2027-05-01T10-30-00Z--system--call 2 00:42`.\n- Send the price list by May 4.";
        write_regenerated(&dir, listed).unwrap();
        assert_eq!(notes(&dir), format!("{listed}\n"), "the rejoin's new item is kept");
        undo(&dir, &fix.change.id, Source::CallPage, 2).unwrap();
        assert!(notes(&dir).contains("- Send the draft by May 4 `meeting-source"), "{}", notes(&dir));
        assert!(notes(&dir).contains("- Send the price list by May 4.\n"), "the other item is untouched");
        cleanup(&dir);
    }

    /// Review rv-20261214T101934Z-147f9675-d98a #2: an Undo made while the writer was running
    /// (it was told the change before) is never brought back by the rewrite.
    #[test]
    fn an_undo_made_during_a_rewrite_is_never_brought_back() {
        let dir = meeting("undo-during");
        let closed = done(&dir, "Book the review.", "4 March 2027", Source::CallPage, None, 1).unwrap();
        let told = confirmed(&dir);
        assert_eq!(told, vec!["Book the review. (Done 4 March 2027.)".to_string()]);
        let stale = notes(&dir);
        undo(&dir, &closed.change.id, Source::CallPage, 2).unwrap();
        assert_eq!(write_regenerated(&dir, stale.trim_end()), Err(CONFLICT.to_string()));
        assert_eq!(notes(&dir), NOTES, "the reopened item stays open");
        write_regenerated(&dir, NOTES.trim_end()).unwrap();
        cleanup(&dir);
    }

    /// Review rv-20261214T101934Z-147f9675-d98a #4: the call page shows an item's source as
    /// "Source 02:04"; Correct and Done from that text change the stored item.
    #[test]
    fn the_call_page_changes_an_item_from_the_text_it_shows() {
        let dir = meeting("shown");
        let text = "**Draft · 1 May 2027**\n\n**Your actions:**\n- Send the draft by May 4 `meeting-source 2027-05-01T10-00-00Z--system--call 3 02:04`.\n- Book the room.\n";
        meeting_notes::write_brief(&dir, text.trim_end()).unwrap();
        let shown = meeting_notes::plain_brief_sources("Send the draft by May 4 `meeting-source 2027-05-01T10-00-00Z--system--call 3 02:04`.");
        assert_eq!(shown, "Send the draft by May 4 Source 02:04.");
        assert_eq!(done(&dir, &shown, "3 May 2027", Source::CallPage, None, 1).map(|s| s.change.before),
                   Ok("Send the draft by May 4 `meeting-source 2027-05-01T10-00-00Z--system--call 3 02:04`.".to_string()));
        let fixed = correct_in(&dir, "Book the room.", "Book the room.", "Book the large room.", Source::CallPage, None, 2).unwrap();
        assert_eq!((fixed.change.before.as_str(), fixed.change.after.as_str()), ("room.", "large room."));
        let shown_done = meeting_notes::plain_brief_sources(item_text(notes(&dir).lines().find(|l| l.contains("(Done ")).unwrap()));
        let dated = correct_in(&dir, &shown_done, "Send the draft by May 4", "Send the draft by May 6", Source::CallPage, None, 3).unwrap();
        assert_eq!((dated.change.before.as_str(), dated.change.after.as_str()), ("May 4", "May 6"), "widened past the 4 in the source time");
        assert!(notes(&dir).contains("- Send the draft by May 6 `meeting-source 2027-05-01T10-00-00Z--system--call 3 02:04`. (Done 3 May 2027.)\n"), "{}", notes(&dir));
        cleanup(&dir);
    }

    /// Review rv-20261214T091746Z-add6cdc8-7fd4 #2: the writer copies a confirmed line, and its
    /// source mark comes back new or unverified; the line is still the confirmed one.
    #[test]
    fn a_copied_confirmed_line_is_carried_whatever_its_source_mark() {
        let dir = meeting("source-mark");
        let mark = "`meeting-source 2027-05-01T10-00-00Z--system--call 3 02:04`";
        let text = format!("**Draft · 1 May 2027**\n\n**Your actions:**\n- Send the draft by May 4 {mark}.\n");
        meeting_notes::write_brief(&dir, text.trim_end()).unwrap();
        let fix = correct(&dir, "by May 4", "by May 14", Source::Rich, None, 1).unwrap();
        assert_eq!(confirmed(&dir), vec!["Send the draft by May 14.".to_string()], "the writer gets the item's words, not the old mark");
        let unverified = "**Draft · 1 May 2027**\n\n**Your actions:**\n- Send the draft by May 14 `unverified source 2027-05-01T10-00-00Z--system--call 3 02:04`.";
        write_regenerated(&dir, unverified).unwrap();
        assert_eq!(notes(&dir), format!("{unverified}\n"));
        undo(&dir, &fix.change.id, Source::Rich, 2).unwrap();
        assert!(notes(&dir).contains("- Send the draft by May 4 `unverified source"), "{}", notes(&dir));
        cleanup(&dir);
    }

    /// Review rv-20261214T112032Z-467306d3-ebdf #1: a correction to a name the item already has
    /// elsewhere is undone right away, at the place it was made.
    #[test]
    fn undo_right_after_a_save_puts_back_the_very_words_it_changed() {
        let dir = meeting("same-name");
        let text = "**Draft · 1 May 2027**\n\n**Your actions:**\n- Send Maya the draft and Liam the agenda.\n";
        meeting_notes::write_brief(&dir, text.trim_end()).unwrap();
        let fix = correct(&dir, "Liam the agenda", "Maya the agenda", Source::CallPage, None, 1).unwrap();
        assert!(notes(&dir).contains("- Send Maya the draft and Maya the agenda.\n"));
        undo(&dir, &fix.change.id, Source::CallPage, 2).unwrap();
        assert_eq!(notes(&dir), text);
        let shown = correct_in(&dir, "Send Maya the draft and Liam the agenda.", "Send Maya the draft and Liam the agenda.", "Send Maya the draft and Maya the agenda.", Source::CallPage, None, 3).unwrap();
        undo(&dir, &shown.change.id, Source::CallPage, 4).unwrap();
        assert_eq!(notes(&dir), text, "from the page too");
        cleanup(&dir);
    }

    #[test]
    fn undo_uses_the_saved_line_even_when_two_actions_now_match() {
        let dir = meeting("duplicate-draft");
        let text = "**Draft · 1 May 2027**\n\n**Your actions:**\n- Email the signed draft\n- Email the revised draft\n";
        meeting_notes::write_brief(&dir, text.trim_end()).unwrap();
        let earlier = correct(&dir, "signed", "approved", Source::Rich, None, 1).unwrap();
        let item = "Email the revised draft";
        let edit = correct_in(&dir, item, item, "Email the approved draft", Source::CallPage, None, 2).unwrap();
        assert_eq!(notes(&dir).matches("- Email the approved draft").count(), 2);
        assert_eq!(recover(&dir).unwrap().changes[1].line_index, Some(4));
        undo(&dir, &edit.change.id, Source::CallPage, 3).unwrap();
        assert_eq!(notes(&dir), text.replace("signed", "approved"));
        undo(&dir, &earlier.change.id, Source::Rich, 4).unwrap();
        assert_eq!(notes(&dir), text);

        let edit = correct(&dir, "revised", "signed", Source::Rich, None, 5).unwrap();
        let other = text.replace("revised", "different");
        meeting_notes::write_brief(&dir, other.trim_end()).unwrap();
        assert_eq!(undo(&dir, &edit.change.id, Source::CallPage, 6), Err(Refused::Conflict));
        assert_eq!(notes(&dir), other);
        cleanup(&dir);
    }

    /// Review rv-20261214T122121Z-7470d072-e572 #1: a second correction earlier in the same item
    /// moves the first one's recorded place, so its Undo puts back the very words it changed.
    #[test]
    fn undo_finds_its_words_after_an_earlier_part_of_the_item_changed() {
        let dir = meeting("moved-place");
        let text = "**Draft · 1 May 2027**\n\n**Your actions:**\n- Email Maya first and Liam later.\n";
        meeting_notes::write_brief(&dir, text.trim_end()).unwrap();
        let name = correct(&dir, "Liam later", "Maya later", Source::CallPage, None, 1).unwrap();
        correct(&dir, "Email Maya", "Send the contract to Maya", Source::CallPage, None, 2).unwrap();
        assert!(notes(&dir).contains("- Send the contract to Maya first and Maya later.\n"));
        undo(&dir, &name.change.id, Source::CallPage, 3).unwrap();
        assert!(notes(&dir).contains("- Send the contract to Maya first and Liam later.\n"), "{}", notes(&dir));
        assert_eq!(moved_place("ab", "ab!", 0, 2), Some(0));
        assert_eq!(moved_place("Email X", "Send to X", 6, 1), Some(8));
        assert_eq!(moved_place("a X b", "a Y b", 2, 1), None);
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
