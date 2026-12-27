//! Offer complete, short source texts for a requested comparison only when
//! the original message names their title. No cached search or partial quotes.
use crate::{
    call_filing,
    meeting_notes::{meeting_zone, MeetingFacts},
};
use serde_json::{json, Value};
use std::{
    fs,
    io::Read,
    path::Path,
    time::{Duration, Instant},
};

fn small(path: &Path, limit: u64) -> Option<String> {
    let meta = fs::symlink_metadata(path).ok()?;
    if !meta.is_file() || meta.len() > limit {
        return None;
    }
    let mut text = String::new();
    let mut options = fs::OpenOptions::new();
    #[cfg(unix)]
    {
        use std::os::unix::fs::OpenOptionsExt;
        options.custom_flags(libc::O_NOFOLLOW | libc::O_NONBLOCK);
    }
    options
        .read(true)
        .open(path)
        .ok()?
        .take(limit + 1)
        .read_to_string(&mut text)
        .ok()?;
    (text.len() as u64 == meta.len()).then_some(text)
}

fn mentioned(question: &str, title: &str) -> bool {
    title.split_whitespace().count() >= 2
        && question
            .match_indices(&title.to_lowercase())
            .any(|(i, name)| {
                !question[..i].ends_with(char::is_alphanumeric)
                    && !question[i + name.len()..].starts_with(char::is_alphanumeric)
            })
}

pub(crate) fn named(corpus: &Path, company: &str, question: &str) -> Option<Value> {
    let zone = meeting_zone(corpus, Some(company));
    if !zone.starts_with(corpus)
        || zone
            .ancestors()
            .take_while(|p| *p != corpus)
            .any(Path::is_symlink)
    {
        return None;
    }
    let until = Instant::now() + Duration::from_millis(150);
    let calls = call_filing::checked_calls(corpus).ok()?;
    let mut records = Vec::new();
    let mut other = false;
    let question = question.to_lowercase();
    // Fall back to Rich's normal search on large, unreadable or changing
    // folders. Do not represent a truncated scan as complete coverage.
    for (index, entry) in fs::read_dir(&zone).ok()?.enumerate() {
        if index >= 64 || Instant::now() >= until {
            return None;
        }
        let entry = entry.ok()?;
        let kind = entry.file_type().ok()?;
        if kind.is_symlink() {
            return None;
        }
        if !kind.is_dir() {
            continue;
        }
        let session = entry.file_name().into_string().ok()?;
        let dir = entry.path();
        let facts: MeetingFacts =
            serde_json::from_str(&small(&dir.join("meeting.json"), 65536)?).ok()?;
        let title = facts.title.as_deref().unwrap_or_default();
        let id = facts.continues.as_deref().unwrap_or(&session);
        let owned = match calls.get(id) {
            Some(call) => call.zone == zone && call.allows(Some(company)),
            None => facts.filing.is_none() && facts.entity.as_deref() == Some(company),
        };
        if !owned || !mentioned(&question, title) || facts.ended_at <= facts.started_at {
            other = true;
            continue;
        }
        if records.len() >= 4 || dir.is_symlink() {
            return None;
        }
        let text = small(&dir.join("transcript.md"), 6144)?;
        if text.trim().is_empty() || dir.is_symlink() {
            return None;
        }
        let lines: Vec<_> = text.lines().enumerate().map(|(i, s)| (i + 1, s)).collect();
        records.push(json!({"session":session,"date":facts.date_line,"title":title,
            "started":facts.started_at,"warnings":facts.warnings,"stopped_early":facts.stopped_early,
            "lines":lines}));
    }
    if records.is_empty() || Instant::now() >= until {
        return None;
    }
    records.sort_by_key(|r| r["started"].as_u64());
    Some(json!({"other_recordings":other,"transcripts":records}))
}

#[cfg(test)]
mod tests {
    use super::*;
    #[test]
    fn comparison_preserves_lines_and_excludes_unrelated_or_redirected_calls() {
        let root = std::env::temp_dir().join(format!("named-calls-{}", uuid::Uuid::new_v4()));
        let zone = meeting_zone(&root, Some("acme"));
        let add = |session: &str, company: &str, title: &str, words: &str| {
            let dir = zone.join(session);
            fs::create_dir_all(&dir).unwrap();
            fs::write(
                dir.join("meeting.json"),
                json!({"title":title,"entity":company,
                "dateLine":"Jan 1","startedAt":1,"endedAt":2,"stoppedEarly":false,"manual":true})
                .to_string(),
            )
            .unwrap();
            fs::write(dir.join("transcript.md"), words).unwrap();
        };
        add(
            "first",
            "acme",
            "Vendor renewal",
            "Header\n\n**[01:10] Them:** First terms.",
        );
        let question = "Compare Vendor Renewal with our calls.";
        assert!(named(&root, "acme", "Vendor renewals").is_none());
        assert!(named(&root, "acme", "Compare Vendor").is_none());
        assert!(named(&root, "another", question).is_none());
        let first = named(&root, "acme", question).unwrap();
        assert_eq!(first["other_recordings"], false);
        assert_eq!(first["transcripts"][0]["lines"][2][0], 3);
        add("another", "another", "Vendor renewal", "Other company");
        add("second", "acme", "Budget review", "Unrelated");
        let current = named(&root, "acme", question).unwrap();
        assert_eq!(current["other_recordings"], true);
        assert_eq!(current["transcripts"], first["transcripts"]);
        let path = zone.join("first/transcript.md");
        fs::write(&path, "x".repeat(6145)).unwrap();
        assert!(named(&root, "acme", question).is_none());
        #[cfg(unix)]
        {
            fs::remove_file(&path).unwrap();
            std::os::unix::fs::symlink(zone.join("another/transcript.md"), &path).unwrap();
            assert!(named(&root, "acme", question).is_none());
        }
        fs::remove_dir_all(root).unwrap();
    }
}
