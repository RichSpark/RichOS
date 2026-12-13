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

fn passage(text: &str, line: usize, stamp: &str) -> Option<(String, String, u64)> {
    let mut lines = text.lines().skip(line.checked_sub(1)?);
    let (speaker, words) = lines
        .next()?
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
    let (entity, zone) = bound(&m, &thread)?;
    if !valid_name(&session) || id.len() != 20 || !id.bytes().all(|c| c.is_ascii_hexdigit()) {
        return Err(why.into());
    }
    let dir = zone.join(&session);
    if !std::fs::symlink_metadata(&dir).is_ok_and(|m| m.is_dir()) {
        return Err(why.into());
    }
    let facts = meeting_notes::read_facts(&dir).ok_or(why)?;
    if facts.entity.as_ref() != Some(&entity) || facts.thread.as_ref() != Some(&thread) {
        return Err(why.into());
    }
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

// Resolve the transcript again on Play. Only the app chooses the recording and
// only the currently active company may supply it, including for a rejoin.
#[richos_command::command]
pub fn meeting_passage(
    app: AppHandle,
    thread: String,
    session: String,
    line: usize,
    stamp: String,
    play: bool,
) -> Result<Value, String> {
    let missing = "The source is unavailable. Check the original meeting record.";
    let m = meetings(&app)?;
    let (entity, zone) = bound(&m, &thread)?;
    if !valid_name(&session) {
        return Err(missing.into());
    }
    let dir = zone.join(&session);
    if !std::fs::symlink_metadata(&dir).is_ok_and(|m| m.is_dir()) {
        return Err(missing.into());
    }
    let facts = meeting_notes::read_facts(&dir)
        .filter(|f| f.entity.as_ref() == Some(&entity))
        .ok_or(missing)?;
    let transcript = dir.join(meeting_notes::TRANSCRIPT_FILE);
    if !std::fs::symlink_metadata(&transcript).is_ok_and(|m| m.is_file() && m.len() <= 16_000_000) {
        return Err(missing.into());
    }
    let text = std::fs::read_to_string(transcript).map_err(|_| missing)?;
    let (speaker, words, second) = passage(&text, line, &stamp).ok_or(missing)?;
    let measured = measured_clip(&dir, &text, line, second);
    let (start, end) = measured.unwrap_or((second, second + 30_000));
    let audio = FileVersion::capture_recording(&meeting_notes::recording_file(&dir)).ok();
    let mut value = json!({"title":facts.title.unwrap_or_else(|| "Meeting".into()), "date":facts.date_line,
        "speaker":speaker,"words":words,"startMs":start,"endMs":end,"approximate":measured.is_none(),"partial":!facts.warnings.is_empty(),
        "available":audio.is_some(),"recording":capturing(&app)});
    if play {
        let (path, version) = audio.ok_or("Recording unavailable. The quote is still here.")?;
        bound(&m, &thread)?;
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

#[cfg(test)]
mod tests {
    use super::*;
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
