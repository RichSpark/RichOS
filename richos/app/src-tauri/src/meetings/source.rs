use super::*;
use richos_core::media_moments::FileVersion;
use serde_json::{json, Value};

pub(super) fn bound(m: &Meetings, thread: &str) -> Result<(String, PathBuf), String> {
    let (entity, current) = m.active_scope();
    let entity = entity
        .filter(|_| current.as_deref() == Some(thread))
        .ok_or("Open the original company conversation to review this.")?;
    let zone = meeting_zone(&m.corpus_root(), Some(&entity));
    Ok((entity, zone))
}

pub(super) fn seconds(stamp: &str) -> Option<u64> {
    let parts = stamp
        .split(':')
        .map(str::parse::<u64>)
        .collect::<Result<Vec<_>, _>>()
        .ok()?;
    match parts.as_slice() {
        [m, s] if *s < 60 && *m < 100 => Some(m * 60 + s),
        [h, m, s] if *h < 100 && *m < 60 && *s < 60 => Some(h * 3600 + m * 60 + s),
        _ => None,
    }
}

pub(super) fn passage(text: &str, line: usize, stamp: &str) -> Option<(String, String, u64)> {
    passage_line(text.lines().nth(line.checked_sub(1)?)?, stamp)
}

fn passage_line(raw: &str, stamp: &str) -> Option<(String, String, u64)> {
    let (speaker, words) = raw
        .strip_prefix(&format!("**[{stamp}] "))?
        .split_once(":**")?;
    let start = seconds(stamp)?;
    let speaker = match speaker {
        "Me" => "Microphone · speaker not identified",
        "Them" | "Unknown" | "" => "Speaker not identified",
        other => other,
    };
    Some((speaker.to_owned(), words.trim().to_owned(), start * 1000))
}

// The line numbers and times belong to exactly one rendered transcript.
// Never infer a speaker's end from another speaker starting to talk.
fn measured_clip(dir: &Path, text: &str, line: usize, second_ms: u64) -> Option<(u64, u64)> {
    use sha2::{Digest, Sha256};
    let path = dir.join("verification.json");
    let metadata = std::fs::symlink_metadata(&path).ok()?;
    if !metadata.is_file() || metadata.len() > 16_000_000 {
        return None;
    }
    let record: Value = serde_json::from_slice(&std::fs::read(path).ok()?).ok()?;
    let timing = &record["passageTiming"];
    if timing["transcriptSha256"] != format!("{:x}", Sha256::digest(text)) {
        return None;
    }
    let pair = &timing["intervals"][line.to_string()];
    let (start, end) = (pair[0].as_u64()?, pair[1].as_u64()?);
    (start / 1000 == second_ms / 1000 && end > start).then_some((start, end))
}

// Bind quoted words to their original second without keeping a second transcript.
fn fingerprint(second: u64, words: &str) -> String {
    use sha2::{Digest, Sha256};
    let words = words.split_whitespace().collect::<Vec<_>>().join(" ");
    format!("{:x}", Sha256::digest(format!("{second}:{words}")))
}

fn fingerprints(excerpt: &Value) -> std::collections::BTreeSet<String> {
    excerpt["passages"]
        .as_array()
        .into_iter()
        .flatten()
        .filter_map(|p| {
            let at = p["atMs"].as_f64()?;
            let hash = fingerprint((at / 1000.) as u64, p["text"].as_str()?);
            Some(match p["recording"].as_str() {
                Some(name) => format!("{name}/{hash}"),
                None => hash,
            })
        })
        .collect()
}

// Save the measured intervals and fingerprints. Rich quotes this
// short reference. Reopening a conversation draws the original gaps even when
// the live checkpoints have since been reclaimed.
pub(super) fn coverage(dir: &Path, excerpt: &Value) -> Option<String> {
    use sha2::{Digest, Sha256};
    use std::io::Write;
    use std::os::unix::fs::OpenOptionsExt;
    let mut facts = json!({});
    for key in [
        "fromMs",
        "throughMs",
        "gaps",
        "requestedSeconds",
        "limited",
        "beforeRecording",
    ] {
        facts[key] = excerpt.get(key)?.clone();
    }
    if excerpt["segments"].is_array() {
        facts["segments"] = excerpt["segments"].clone();
    }
    facts["quotes"] = json!(fingerprints(excerpt));
    let bytes = serde_json::to_vec(&facts).ok()?;
    let id = format!("{:x}", Sha256::digest(&bytes))[..20].to_owned();
    let path = dir.join(format!("coverage-{id}.json"));
    match std::fs::OpenOptions::new()
        .write(true)
        .create_new(true)
        .mode(0o600)
        .open(&path)
    {
        Ok(mut file) => file.write_all(&bytes).ok()?,
        Err(e)
            if e.kind() == std::io::ErrorKind::AlreadyExists
                && std::fs::symlink_metadata(&path).ok()?.is_file()
                && std::fs::read(&path).ok()? == bytes => {}
        Err(_) => return None,
    }
    Some(format!(
        "brief-coverage {} {id}",
        dir.file_name()?.to_str()?
    ))
}

#[richos_command::command]
pub fn meeting_coverage(
    app: AppHandle,
    thread: String,
    session: String,
    id: String,
    quotes: Option<Vec<(String, String, String)>>,
) -> Result<Value, String> {
    let why = "The original coverage is unavailable.";
    let m = meetings(&app)?;
    let (entity, _) = bound(&m, &thread)?;
    if !valid_name(&session) || id.len() != 20 || !id.bytes().all(|c| c.is_ascii_hexdigit()) {
        return Err(why.into());
    }
    let current = || richos_core::call_history::recording(&m.corpus_root(), Some(&entity), &session)
        .filter(|(_, facts)| facts.thread.as_ref() == Some(&thread)).ok_or(why);
    let (dir, facts) = current()?;
    let path = dir.join(format!("coverage-{id}.json"));
    if !std::fs::symlink_metadata(&path).is_ok_and(|m| m.is_file() && m.len() < 512 * 1024) {
        return Err(why.into());
    }
    let bytes = std::fs::read(path).map_err(|_| why)?;
    use sha2::{Digest, Sha256};
    if !format!("{:x}", Sha256::digest(&bytes)).starts_with(&id) {
        return Err(why.into());
    }
    let mut value: Value = serde_json::from_slice(&bytes).map_err(|_| why)?;
    let known: std::collections::BTreeSet<String> =
        serde_json::from_value(value["quotes"].take()).unwrap_or_default();
    let multiple = value["segments"].is_array();
    value["matched"] = json!(quotes
        .unwrap_or_default()
        .iter()
        .map(
            |(stamp, words, recording)| seconds(stamp).is_some_and(|at| {
                let hash = fingerprint(at, words);
                if multiple {
                    known.contains(&format!("{recording}/{hash}"))
                } else {
                    recording == &session && known.contains(&hash)
                }
            })
        )
        .collect::<Vec<_>>());
    value["meeting"] = json!(format!(
        "{} · {}",
        facts.title.unwrap_or_else(|| "Meeting".into()),
        facts.date_line
    ));
    value["rejoined"] = json!(facts.continues.is_some());
    if current()?.0 != dir { return Err(why.into()); }
    Ok(value)
}

fn valid_name(session: &str) -> bool {
    !session.is_empty()
        && !session.starts_with('.')
        && session.len() <= 160
        && session
            .bytes()
            .all(|c| c.is_ascii_alphanumeric() || b"._:-".contains(&c))
}

// A different owned company may supply a read-only quote on a sent
// capture. The webview never chooses a company, a path or a recording zone.
// Require the saved reply to name the source and cite the exact passage.
fn capture_source(
    app:&AppHandle, thread:&str, turn:&str, session:&str, line:usize, stamp:&str,
) -> Option<(String,String)> {
    use richos_core::{read_view::SpineView,entity::EntityStatus};
    let state = app.state::<crate::AppState>();
    let view = state.reader.snapshot();
    let binding = view.active_binding().filter(|b|b.thread_id()==thread)?;
    let row = view.ledger().thread_turn_scoped(binding,turn).ok()??;
    if row.pressed || row.quarantined || row.superseded_by.is_some() ||
        row.stop_requested_at.is_some() || !valid_name(session) ||
        !row.assistant_text.contains(&format!("`brief-source {session} {line} {stamp}`")) { return None; }
    crate::your_files::sent_picture(&state.data_dir,thread,&row.user_text).ok()?;
    let corpus = meetings(app).ok()?.corpus_root();
    let mut sources = view.entity_registry().entities().iter().filter(|company|
        company.status == EntityStatus::Active &&
        !company.display_name.trim().is_empty() && row.assistant_text.contains(&company.display_name) &&
        richos_core::call_history::recording(&corpus,Some(company.id.as_str()),session).is_some());
    let only = sources.next()?;
    if sources.next().is_some() {return None;}
    Some((only.id.as_str().to_owned(),only.display_name.clone()))
}

#[derive(serde::Deserialize)]
#[serde(rename_all="camelCase")]
pub struct PassageContext {
    source_turn: Option<String>,
    shown: Option<ShownPassage>,
}

#[derive(serde::Deserialize)]
struct ShownPassage {
    company: String,
    call: String,
    words: String,
    speaker: String,
}

impl ShownPassage {
    fn matches(&self, value:&Value)->bool {
        value["companyId"] == self.company && value["call"] == self.call &&
            value["words"] == self.words && value["speaker"] == self.speaker
    }
}

// Resolve again on Play. A changed filing or quote invalidates the card.
#[richos_command::command]
pub fn meeting_passage(
    app: AppHandle,
    thread: String,
    session: String,
    line: usize,
    stamp: String,
    play: bool,
    context: Option<PassageContext>,
) -> Result<Value, String> {
    let PassageContext{source_turn,shown}=context.unwrap_or(PassageContext{source_turn:None,shown:None});
    let m = meetings(&app)?;
    let (original, _) = bound(&m, &thread)?;
    let corpus=m.corpus_root();
    let foreign = source_turn.as_deref().filter(|_| valid_name(&session) &&
        richos_core::call_history::recording(&corpus,Some(&original),&session).is_none())
        .and_then(|turn| capture_source(&app,&thread,turn,&session,line,&stamp));
    let entity=foreign.as_ref().map(|pair|&pair.0).unwrap_or(&original);
    let (mut value, dir) = verified(&app, entity, &corpus, &session, line, &stamp)?;
    if let Some((_,name))=&foreign {value["sourceCompany"]=json!(name);}
    if play && (shown.as_ref().is_some_and(|card|!card.matches(&value)) ||
        (foreign.is_some() && shown.is_none())) {
        return Err("The source changed. Reopen the conversation to check the quote.".into());
    }
    if foreign.is_none() && !play && value["partial"] == false {
        if let Some(action) = crate::call_filing_host::get(&app).and_then(|calls| {
            calls.sourced_action(entity, value["call"].as_str()?,
                &format!("`meeting-source {session} {line} {stamp}`"))
        }) {
            value["action"] = action;
        }
    }
    bound(&m, &thread)?;
    if play {
        let (path, version) = FileVersion::capture_recording(&meeting_notes::recording_file(&dir))
            .ok().ok_or("Recording unavailable. The quote is still here.")?;
        bound(&m, &thread)?;
        if richos_core::call_history::recording(&m.corpus_root(), Some(entity), &session)
            .is_none_or(|(path, _)| path != dir) { return Err("Recording unavailable.".into()); }
        let inner = m.inner.lock().unwrap();
        if inner.audio_busy() {
            return Err("Playback available after recording.".into());
        }
        value["id"] = json!(app
            .state::<crate::output_files::OutputFiles>()
            .meeting_clip(thread, path, version)?);
    }
    Ok(value)
}

// Caller verifies the conversation before and after reading. A live question
// is scoped to the recording even when a different document stays in front.
pub(super) fn verified(app: &AppHandle, entity: &str, corpus: &Path, session: &str, line: usize, stamp: &str) -> Result<(Value, PathBuf), String> {
    let missing = "The source is unavailable. Check the original meeting record.";
    if !valid_name(session) {
        return Err(missing.into());
    }
    let current = || richos_core::call_history::recording(corpus, Some(entity), session).ok_or(missing);
    let (dir, facts) = current()?;
    let text = transcript(&dir).map_err(|_| missing)?;
    let (speaker, words, second) = passage(&text, line, stamp).ok_or(missing)?;
    let measured = measured_clip(&dir, &text, line, second);
    let (start, end) = measured.unwrap_or((second, second + 30_000));
    let audio = FileVersion::capture_recording(&meeting_notes::recording_file(&dir)).ok();
    // Use the recording facts, never a model-supplied date or company.
    // Opening the transcript will check the current list and home again.
    let value = json!({"title":facts.title.unwrap_or_else(|| "Meeting".into()), "date":facts.date_line,
        "call":facts.continues.as_deref().unwrap_or(session),"companyId":entity,"startsAt":facts.started_at,
        "speaker":speaker,"words":words,"startMs":start,"endMs":end,"approximate":measured.is_none(),"partial":!facts.warnings.is_empty(),
        "available":audio.is_some(),"recording":capturing(app)});
    if current()?.0 != dir { return Err(missing.into()); }
    Ok((value, dir))
}

const SOURCE_MISSING: &str = "This passage is no longer available. Reopen the call.";

pub(super) fn transcript(dir: &Path) -> Result<String, String> {
    let path = dir.join(meeting_notes::TRANSCRIPT_FILE);
    if !std::fs::symlink_metadata(&path).is_ok_and(|m| m.is_file() && m.len() <= 16_000_000) {
        return Err(SOURCE_MISSING.into());
    }
    std::fs::read_to_string(path).map_err(|_| SOURCE_MISSING.into())
}

fn transcript_rows(text: &str) -> Vec<Value> {
    text.lines()
        .enumerate()
        .filter_map(|(i, raw)| {
            if raw.trim().is_empty() {
                return None;
            }
            let parsed = raw
                .strip_prefix("**[")
                .and_then(|s| s.split_once("] "))
                .and_then(|(stamp, _)| {
                    passage_line(raw, stamp).map(|(speaker, words, _)| {
                json!({"line": i+1, "stamp": stamp, "speaker": speaker, "words": words})
            })
                });
            Some(parsed.unwrap_or_else(|| json!({"line": i+1, "words": raw})))
        })
        .collect()
}

#[richos_command::command]
pub fn call_history_transcript(
    app: AppHandle,
    call: String,
    company: Option<String>,
) -> Result<Value, String> {
    use crate::call_filing_host::{get, measured_history};
    measured_history("RichBrief transcript", || {
        get(&app).ok_or(SOURCE_MISSING)?.with_history(&call, company.as_deref(), |row, corpus, filed| {
            let mut parts = Vec::new();
            for session in &row.recordings {
                let dir = row.source_folder(corpus, filed, session).map_err(|_| SOURCE_MISSING)?;
                let facts = meeting_notes::read_facts(&dir).ok_or(SOURCE_MISSING)?;
                let lines = transcript(&dir).map(|text| transcript_rows(&text)).unwrap_or_default();
                parts.push(json!({"session": session, "date": facts.date_line, "startsAt": facts.started_at,
                    "available": FileVersion::capture_recording(&meeting_notes::recording_file(&dir)).is_ok(),
                    "lines": lines}));
            }
            Ok(json!(parts))
        })
    })
}

#[richos_command::command]
pub fn call_history_play(
    app: AppHandle,
    call: String,
    company: Option<String>,
    session: String,
    line: usize,
    stamp: String,
) -> Result<Value, String> {
    use crate::call_filing_host::{get, measured_history};
    measured_history("RichBrief playback", || {
        let host = get(&app).ok_or(SOURCE_MISSING)?;
        let (path, version, measured, second) =
            host.with_history(&call, company.as_deref(), |row, corpus, filed| {
                let dir = row
                    .source_folder(corpus, filed, &session)
                    .map_err(|_| SOURCE_MISSING)?;
                let text = transcript(&dir)?;
                let (_, _, second) = passage(&text, line, &stamp).ok_or(SOURCE_MISSING)?;
                let (path, version) =
                    FileVersion::capture_recording(&meeting_notes::recording_file(&dir))
                        .ok().ok_or("Recording unavailable. The quote is still here.")?;
                Ok((
                    path,
                    version,
                    measured_clip(&dir, &text, line, second),
                    second,
                ))
            })?;
        let (start, end) = measured.unwrap_or((second, second + 30_000));
        let expected = path.clone();
        let weak = Arc::downgrade(&host);
        let current = Arc::new(move || {
            let Some(host) = weak.upgrade() else {
                return false;
            };
            host.with_history(&call, company.as_deref(), |row, corpus, filed| {
                let dir = row
                    .source_folder(corpus, filed, &session)
                    .map_err(|_| SOURCE_MISSING)?;
                Ok(meeting_notes::recording_file(&dir)
                    .canonicalize()
                    .ok()
                    .as_ref()
                    == Some(&expected))
            })
            .unwrap_or(false)
        });
        let m = meetings(&app)?;
        let inner = m.inner.lock().unwrap();
        if inner.audio_busy() {
            return Err("Playback available after recording.".into());
        }
        let id = app
            .state::<crate::output_files::OutputFiles>()
            .history_clip(path, version, current);
        Ok(json!({"id":id,"startMs":start,"endMs":end,"approximate":measured.is_none()}))
    })
}

#[richos_command::command]
pub fn call_history_close(app: AppHandle, id: String) {
    app.state::<crate::output_files::OutputFiles>()
        .close_history_clip(&id);
}

#[cfg(test)]
mod tests {
    #[test]
    fn playback_declines_a_moved_or_revised_passage() {
        let value=serde_json::json!({"companyId":"atlas","call":"session","speaker":"A","words":"Net 30"});
        let card=super::ShownPassage{company:"atlas".into(),call:"session".into(),speaker:"A".into(),words:"Net 30".into()};
        assert!(card.matches(&value));
        for key in ["companyId","call","speaker","words"] {
            let mut changed=value.clone();
            changed[key]=serde_json::json!("other");
            assert!(!card.matches(&changed));
        }
    }

    use super::*;
    #[test]
    fn call_history_transcript_preserves_original_lines_times_and_unattributed_words() {
        let text = "Earlier words\n\n**[01:21] Them:** No approval yet.\n**[01:21] Me:** Agreed.\n**[00:99] Them:** Later.";
        let rows = transcript_rows(text);
        assert_eq!(rows.len(), 4);
        assert_eq!(rows[0]["words"], "Earlier words");
        assert_eq!(rows[1]["line"], 3);
        assert_eq!(rows[1]["stamp"], "01:21");
        assert_eq!(rows[1]["speaker"], "Speaker not identified");
        assert_eq!(rows[2]["speaker"], "Microphone · speaker not identified");
        assert_eq!(rows[2]["words"], "Agreed.");
        assert!(rows[3]["stamp"].is_null());
        assert!(transcript_rows("\n ").is_empty());
    }

    #[test]
    fn live_quotes_are_bound_to_the_words_and_second_without_storing_speech() {
        let words = "We would consider it.";
        let known = fingerprints(&json!({"passages":[{"atMs":73009.5,"text":words}]}));
        assert!(known.contains(&fingerprint(73, " We would   consider it. ")));
        assert!(!known.contains(&fingerprint(74, words)));
        assert!(!known.contains(&fingerprint(73, "We granted it.")));
        assert!(!json!(known).to_string().contains(words));
    }

    #[test]
    fn rejoined_quotes_are_bound_to_their_own_recording_clock() {
        let known = fingerprints(
            &json!({"passages":[{"recording":"first","atMs":16000,"text":"Approved."}]}),
        );
        let hash = fingerprint(16, "Approved.");
        assert!(known.contains(&format!("first/{hash}")));
        assert!(!known.contains(&format!("second/{hash}")));
    }

    #[test]
    fn playback_uses_the_cited_end_across_an_interruption_only_for_the_same_transcript() {
        use sha2::{Digest, Sha256};
        let dir = std::env::temp_dir().join(format!("meeting-clip-{}", std::process::id()));
        std::fs::create_dir_all(&dir).unwrap();
        let text = "**[00:10] Them:** Only if you commit.\n**[00:12] Me:** Right.";
        assert!(measured_clip(&dir, text, 1, 10000).is_none());
        let timing = json!({"transcriptSha256":format!("{:x}",Sha256::digest(text)),
            "intervals":{"1":[10120,15020],"2":[12000,12800]}});
        std::fs::write(
            dir.join("verification.json"),
            json!({"passageTiming":timing}).to_string(),
        )
        .unwrap();
        assert_eq!(measured_clip(&dir, text, 1, 10000), Some((10120, 15020)));
        assert!(measured_clip(&dir, "edited", 1, 10000).is_none());
        assert!(measured_clip(&dir, text, 2, 10000).is_none());
        std::fs::remove_dir_all(dir).unwrap();
    }

    #[test]
    fn exact_words_require_both_the_line_and_the_time() {
        let text =
            "# Transcript\n**[21:18] Them:** We would consider it.\n\n**[21:24] Me:** Thanks.";
        let (who, words, start) = passage(text, 2, "21:18").unwrap();
        assert_eq!(who, "Speaker not identified");
        assert_eq!(words, "We would consider it.");
        assert_eq!(start, 1278000);
        assert!(passage(text, 0, "21:18").is_none());
        assert!(passage(text, 2, "21:24").is_none());
    }
}
