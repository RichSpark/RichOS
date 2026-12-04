//! Codex rollouts are the durable source when no indexed view covers the thread.
use crate::{
    swearmeter_checkpoint::SourceStamp,
    swearmeter_claude_history::{open_regular, read_record},
    swearmeter_provider_history::{is_user_text, Submission},
};
use serde_json::Value;
use std::{
    collections::{HashMap, HashSet},
    fs,
    io::{self, BufRead, BufReader},
    path::{Path, PathBuf},
};

#[derive(Default)]
pub(crate) struct Rollouts {
    files: HashMap<PathBuf, (SourceStamp, Vec<Submission>, bool)>,
}

impl Rollouts {
    pub(crate) fn read(
        &mut self,
        root: &Path,
        indexed: &HashSet<String>,
        rows: &mut HashSet<Submission>,
    ) -> bool {
        let mut directories = vec![root.join("sessions"), root.join("archived_sessions")];
        let mut visited = HashSet::new();
        let mut complete = true;
        while let Some(directory) = directories.pop() {
            let entries = match fs::read_dir(directory) {
                Ok(entries) => entries,
                Err(error) if error.kind() == io::ErrorKind::NotFound => continue,
                Err(_) => {
                    complete = false;
                    continue;
                }
            };
            for entry in entries {
                let Ok(entry) = entry else {
                    complete = false;
                    continue;
                };
                let Ok(kind) = entry.file_type() else {
                    complete = false;
                    continue;
                };
                let path = entry.path();
                if kind.is_dir() {
                    directories.push(path);
                    continue;
                }
                let Some(name) = path.file_name().and_then(|name| name.to_str()) else {
                    continue;
                };
                let bare = name.strip_suffix(".zst").unwrap_or(name);
                let Some(stem) = bare.strip_suffix(".jsonl") else {
                    continue;
                };
                if !kind.is_file() {
                    complete = false;
                    continue;
                }
                if stem.len() >= 36
                    && stem
                        .get(stem.len() - 36..)
                        .is_some_and(|id| indexed.contains(id))
                {
                    continue;
                }
                let Ok(Some(stamp)) = SourceStamp::at(&path) else {
                    complete = false;
                    continue;
                };
                visited.insert(path.clone());
                if self.files.get(&path).is_none_or(|cached| cached.0 != stamp) {
                    match read_rollout(&path, name.ends_with(".zst")) {
                        Ok((found, clean))
                            if SourceStamp::at(&path).ok() == Some(Some(stamp.clone())) =>
                        {
                            self.files.insert(path.clone(), (stamp, found, clean));
                        }
                        _ => {
                            complete = false;
                            continue;
                        }
                    }
                }
                let (_, found, clean) = &self.files[&path];
                rows.extend(found.iter().cloned());
                complete &= clean;
            }
        }
        self.files.retain(|path, _| visited.contains(path));
        complete
    }
}

fn read_rollout(path: &Path, compressed: bool) -> io::Result<(Vec<Submission>, bool)> {
    let file = open_regular(path)?;
    if compressed {
        let mut decoder = zstd::stream::read::Decoder::new(file)?;
        decoder.window_log_max(26)?;
        parse(BufReader::new(decoder))
    } else {
        parse(BufReader::new(file))
    }
}

fn parse(mut reader: impl BufRead) -> io::Result<(Vec<Submission>, bool)> {
    let mut line = Vec::new();
    let mut complete = true;
    let mut session_seen = false;
    let mut items: Vec<(u8, Option<String>, Submission)> = Vec::new();
    loop {
        line.clear();
        if read_record(&mut reader, &mut line)? == 0 {
            break;
        }
        if line.is_empty() {
            complete = false;
            continue;
        }
        if ![
            &b"\"session_meta\""[..],
            &b"\"input_text\""[..],
            &b"\"user_message\""[..],
        ]
        .iter()
        .any(|key| line.windows(key.len()).any(|piece| piece == *key))
        {
            continue;
        }
        let Ok(row) = serde_json::from_slice::<Value>(&line) else {
            complete = false;
            continue;
        };
        let payload = &row["payload"];
        if row["type"] == "session_meta" {
            if payload["source"].get("subagent").is_some()
                || payload["thread_source"]
                    .as_str()
                    .is_some_and(|value| value.contains("subagent"))
            {
                return Ok((Vec::new(), true));
            }
            session_seen = true;
            continue;
        }
        let (priority, text) = if row["type"] == "response_item"
            && payload["type"] == "message"
            && payload["role"] == "user"
        {
            let Some(content) = payload["content"].as_array() else {
                continue;
            };
            let kinds = payload["internal_chat_message_metadata_passthrough"]["content_item_kinds"]
                .as_array();
            let typed = kinds.is_some_and(|kinds| kinds.iter().any(user_kind));
            if kinds.is_some_and(|kinds| !kinds.is_empty()) && !typed {
                continue;
            }
            let text = content
                .iter()
                .enumerate()
                .filter(|(i, part)| {
                    part["type"] == "input_text"
                        && !image_wrapper(content, *i)
                        && kinds
                            .filter(|kinds| kinds.len() == content.len())
                            .is_none_or(|kinds| user_kind(&kinds[*i]))
                })
                .filter_map(|(_, part)| part["text"].as_str())
                .filter(|text| is_user_text(text))
                .collect::<Vec<_>>()
                .join("\n");
            (if typed { 3 } else { 1 }, text)
        } else if row["type"] == "event_msg" && payload["type"] == "user_message" {
            (
                2,
                payload["message"]
                    .as_str()
                    .filter(|text| is_user_text(text))
                    .unwrap_or_default()
                    .to_owned(),
            )
        } else {
            continue;
        };
        let count = match count_codex_input(&text) {
            Ok(Some(count)) => count,
            Ok(None) => continue,
            Err(InvalidFormReply) => {
                complete = false;
                continue;
            }
        };
        let Some(at) = row["timestamp"]
            .as_str()
            .and_then(crate::swearmeter_provider_history::parse_timestamp)
        else {
            complete = false;
            continue;
        };
        let turn = payload["internal_chat_message_metadata_passthrough"]["turn_id"]
            .as_str()
            .or_else(|| payload["turn_id"].as_str())
            .map(str::to_owned);
        items.push((priority, turn, Submission::with_count(at, &text, count)));
    }
    // Prefer richer renderings of the same submission. A newer format elsewhere
    // in a resumed session must never discard older independent messages.
    items.sort_by_key(|(priority, _, row)| (std::cmp::Reverse(*priority), row.at));
    let mut accepted: Vec<(u8, Option<String>, Submission, u8)> = Vec::new();
    let mut by_text = HashMap::<[u8; 32], Vec<usize>>::new();
    let mut by_turn = HashMap::<String, Vec<usize>>::new();
    for (priority, turn, row) in items {
        let mask = 1 << priority;
        let same_turn = turn.as_ref().and_then(|turn| by_turn.get(turn));
        let same_text = by_text.get(&row.text_digest);
        let duplicate = same_turn
            .into_iter()
            .flatten()
            .chain(same_text.into_iter().flatten())
            .copied()
            .filter(|&index| {
                let (prior_priority, prior_turn, prior, formats) = &accepted[index];
                if *prior_priority == priority || *formats & mask != 0 {
                    return false;
                }
                match (prior_turn, &turn) {
                    (Some(a), Some(b)) => a == b,
                    _ => prior.text_digest == row.text_digest && prior.at.abs_diff(row.at) < 250,
                }
            })
            .min_by_key(|&index| accepted[index].2.at.abs_diff(row.at));
        if let Some(index) = duplicate {
            accepted[index].3 |= mask;
            continue;
        }
        let index = accepted.len();
        by_text.entry(row.text_digest).or_default().push(index);
        if let Some(turn) = &turn {
            by_turn.entry(turn.clone()).or_default().push(index);
        }
        accepted.push((priority, turn, row, mask));
    }
    Ok((
        accepted.into_iter().map(|(_, _, row, _)| row).collect(),
        complete && session_seen,
    ))
}

// Old response items bracket an actual image with generated text components.
// Drop only that structure and retain ordinary user text quoting either tag.
fn image_wrapper(content: &[Value], index: usize) -> bool {
    let text_at = |i: usize| {
        content
            .get(i)
            .filter(|part| part["type"] == "input_text")
            .and_then(|part| part["text"].as_str())
            .map(str::trim)
    };
    let opening_at = |i: usize| {
        text_at(i).is_some_and(|text| {
            text == "<image>"
                || text
                    .strip_prefix("<image name=[Image #")
                    .and_then(|label| label.strip_suffix("]>"))
                    .is_some_and(|number| number.parse::<u32>().is_ok_and(|number| number > 0))
        })
    };
    let image_at = |i: usize| {
        content
            .get(i)
            .is_some_and(|part| part["type"] == "input_image")
    };
    if opening_at(index) {
        return image_at(index + 1) && text_at(index + 2) == Some("</image>");
    }
    index >= 2 && text_at(index) == Some("</image>") && image_at(index - 1) && opening_at(index - 2)
}

pub(crate) struct InvalidFormReply;

/// Filter generated dispatches and extract the authored part of Codex form replies.
/// The index and rollout use the same tagged JSON representation for these replies.
pub(crate) fn count_codex_input(text: &str) -> Result<Option<u64>, InvalidFormReply> {
    const FORM_OPEN: &str = "<send_user_message_question_reply>";
    const FORM_CLOSE: &str = "</send_user_message_question_reply>";

    let text = text.trim();
    if text.is_empty() || is_richos_dispatch(text) {
        return Ok(None);
    }
    let Some(form) = text.strip_prefix(FORM_OPEN) else {
        return Ok(Some(crate::swearmeter::count(text)));
    };

    #[derive(serde::Deserialize)]
    struct Reply {
        answer: String,
    }
    let body = form.strip_suffix(FORM_CLOSE).ok_or(InvalidFormReply)?;
    let replies: Vec<Reply> = serde_json::from_str(body).map_err(|_| InvalidFormReply)?;
    let count = replies
        .iter()
        .map(|reply| crate::swearmeter::count(&reply.answer))
        .sum();
    Ok(Some(count))
}

/// Codex records RichOS's stdin dispatch as a user item. Recognize its framing
/// from engine/scripts/lib/codex_channels.py after joining the text parts.
fn is_richos_dispatch(text: &str) -> bool {
    const CONNECTION: &str = "Use this dedicated RichOS connection: ";
    const RECOVERY: &str = concat!(
        "Continue the pending RichOS task in this chat. ",
        "Check prior progress before repeating any effects. Pending request follows.\n\n"
    );
    let text = text.strip_prefix(RECOVERY).unwrap_or(text);
    let (frame, initial) = if let Some(frame) = text.strip_prefix(CONNECTION) {
        (frame, false)
    } else {
        let Some((body, frame)) = text.rsplit_once("\n\nUse this dedicated RichOS connection: ") else {
            return false;
        };
        if !body.lines().any(|line| line.starts_with("Original source: ")) {
            return false;
        }
        (frame, true)
    };

    let mut lines = frame.lines();
    let Some(locator) = lines.next() else { return false; };
    if !locator.starts_with('/') || !locator.contains("/connections/") {
        return false;
    }
    if !lines.next().is_some_and(|line| line.starts_with("Helper: ")
        && line.contains("codex_channels.py")
        && line.contains("Use send/read with this locator; connect creates a NEW pair."))
    {
        return false;
    }
    if initial {
        lines.next() == Some("Send updates and results to Rich via this connection.")
    } else {
        lines.find(|line| !line.is_empty())
            .and_then(|line| line.strip_prefix("Message "))
            .and_then(|line| line.strip_suffix(" from Rich:"))
            .is_some_and(|id| !id.is_empty() && !id.chars().any(char::is_whitespace))
    }
}

fn user_kind(kind: &Value) -> bool {
    matches!(
        kind.as_str(),
        Some("user.text" | "user.dictated_text" | "user.voice" | "user.transcription")
    )
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn codex_archive_excludes_both_renderings_of_richos_dispatches() {
        use serde_json::json;

        let body = "Task brief with a quoted shit.";
        let wrapper = concat!(
            "Original source: test fixture\n\n",
            "Use this dedicated RichOS connection: /home/example/.richos-coordination/connections/team/codex/0123456789abcdef0123456789abcdef\n",
            "Helper: python3 -B /opt/richos/codex_channels.py. Use send/read with this locator; connect creates a NEW pair.\n",
            "Send updates and results to Rich via this connection."
        );
        let rows = [
            json!({"type":"session_meta","payload":{"source":"exec"}}),
            json!({"timestamp":"2026-12-01T15:00:00.000Z","type":"response_item","payload":{
                "type":"message","role":"user","content":[
                    {"type":"input_text","text":format!("{body}\n")},
                    {"type":"input_text","text":wrapper}],
                "internal_chat_message_metadata_passthrough":{"content_item_kinds":["user.text","user.text"]}}}),
            json!({"timestamp":"2026-12-01T15:00:00.002Z","type":"event_msg","payload":{
                "type":"user_message","message":format!("{body}\n\n{wrapper}")}}),
            json!({"timestamp":"2026-12-01T15:00:01.000Z","type":"event_msg","payload":{
                "type":"user_message","message":"This shit is my own input."}}),
        ];
        let raw = rows.map(|row| row.to_string()).join("\n");
        let (items, complete) = parse(raw.as_bytes()).unwrap();
        assert!(complete);
        assert_eq!(items.len(), 1);
        assert_eq!(items[0].count, 1);
    }

    #[test]
    fn codex_archive_counts_only_answers_and_deduplicates_form_renderings() {
        use serde_json::json;

        let reply = concat!(
            "<send_user_message_question_reply>\n",
            r#"[{"questionItemId":"one","question":"What the hell?","answer":"damn-shit"},"#,
            r#"{"questionItemId":"two","question":"What a damn mess.","answer":""}]"#,
            "\n</send_user_message_question_reply>\n"
        );
        let malformed = "<send_user_message_question_reply>\nshit";
        let rows = [
            json!({"type":"session_meta","payload":{"source":"vscode"}}),
            json!({"timestamp":"2026-12-01T15:00:00.000Z","type":"response_item","payload":{
                "type":"message","role":"user","content":[{"type":"input_text","text":reply}],
                "internal_chat_message_metadata_passthrough":{"content_item_kinds":["user.text"]}}}),
            json!({"timestamp":"2026-12-01T15:00:00.002Z","type":"event_msg","payload":{
                "type":"user_message","message":reply}}),
        ];
        let raw = rows.map(|row| row.to_string()).join("\n");
        let (items, complete) = parse(raw.as_bytes()).unwrap();
        assert!(complete);
        assert_eq!(items.len(), 1);
        assert_eq!(items[0].count, 1);
        assert_eq!(items[0].text_digest, Submission::new(0, reply).text_digest);

        let malformed_row = json!({"timestamp":"2026-12-01T15:00:01.000Z","type":"event_msg","payload":{
            "type":"user_message","message":malformed}});
        let raw = format!("{raw}\n{malformed_row}");
        let (items, complete) = parse(raw.as_bytes()).unwrap();
        assert!(!complete);
        assert_eq!(items.len(), 1);
        assert_eq!(items[0].count, 1);
    }

    #[test]
    fn older_messages_are_read_once_and_generated_items_are_excluded() {
        let raw = r#"{"type":"session_meta","payload":{"source":"vscode"}}
{"timestamp":"2026-02-04T21:13:20.618Z","type":"response_item","payload":{"type":"message","role":"user","content":[{"type":"input_text","text":"fuck-shit"}]}}
{"timestamp":"2026-02-04T21:13:20.618Z","type":"event_msg","payload":{"type":"user_message","message":"fuck-shit"}}
{"timestamp":"2026-02-04T21:13:21.618Z","type":"event_msg","payload":{"type":"user_message","message":"fuck-shit"}}
{"timestamp":"2026-02-04T21:13:22.618Z","type":"response_item","payload":{"type":"message","role":"user","content":[{"type":"input_text","text":"<heartbeat>shit shit</heartbeat>"}]}}"#;
        let (items, complete) = parse(raw.as_bytes()).unwrap();
        assert!(complete);
        assert_eq!(items.len(), 2);
        assert_eq!(items.iter().map(|item| item.count).sum::<u64>(), 2);
    }

    #[test]
    fn a_new_archive_format_does_not_erase_older_submissions() {
        let raw = r#"{"type":"session_meta","payload":{"source":"vscode"}}
{"timestamp":"2026-02-04T21:13:20.618Z","type":"response_item","payload":{"type":"message","role":"user","content":[{"type":"input_text","text":"shit"}]}}
{"timestamp":"2026-02-04T21:13:20.620Z","type":"event_msg","payload":{"type":"user_message","message":"shit"}}
{"timestamp":"2026-02-05T21:13:20.620Z","type":"event_msg","payload":{"type":"user_message","message":"shit"}}
{"timestamp":"2026-02-06T21:13:20.618Z","type":"response_item","payload":{"type":"message","role":"user","content":[{"type":"input_text","text":"all good"}],"internal_chat_message_metadata_passthrough":{"content_item_kinds":["user.text"]}}}"#;
        let (items, complete) = parse(raw.as_bytes()).unwrap();
        assert!(complete);
        assert_eq!(items.len(), 3);
        assert_eq!(items.iter().map(|item| item.count).sum::<u64>(), 2);
        let cutoff =
            crate::swearmeter_provider_history::parse_timestamp("2026-02-05T00:00:00Z").unwrap();
        assert_eq!(
            items
                .iter()
                .filter(|row| row.at <= cutoff)
                .map(|row| row.count)
                .sum::<u64>(),
            1
        );
    }

    #[test]
    fn generated_image_markers_do_not_create_a_second_submission() {
        let raw = r#"{"type":"session_meta","payload":{"source":"cli"}}
{"timestamp":"2026-11-13T12:00:00.000Z","type":"response_item","payload":{"type":"message","role":"user","content":[{"type":"input_text","text":"shit"},{"type":"input_text","text":"<image>"},{"type":"input_image","image_url":"data:image/png;base64,AA=="},{"type":"input_text","text":"</image>"}]}}
{"timestamp":"2026-11-13T12:00:00.002Z","type":"event_msg","payload":{"type":"user_message","message":"shit"}}
{"timestamp":"2026-11-13T12:00:01.000Z","type":"response_item","payload":{"type":"message","role":"user","content":[{"type":"input_text","text":"shit"},{"type":"input_text","text":"<image>"}]}}"#;
        for marker in ["<image>", "<image name=[Image #1]>"] {
            let input = raw.replace("<image>", marker);
            let (items, complete) = parse(input.as_bytes()).unwrap();
            assert!(complete);
            assert_eq!(items.len(), 2, "generated marker {marker}");
            assert_eq!(items.iter().map(|item| item.count).sum::<u64>(), 2);
            let authored = Submission::new(0, &format!("shit\n{marker}"));
            assert!(items
                .iter()
                .any(|item| item.text_digest == authored.text_digest));
        }
    }

    #[test]
    fn compressed_archive_is_read_without_an_external_decompressor() {
        let fixture = std::env::temp_dir().join(format!(
            "swearmeter-codex-{}.jsonl.zst",
            uuid::Uuid::new_v4()
        ));
        let raw = b"{\"type\":\"session_meta\",\"payload\":{\"source\":\"vscode\"}}\n";
        fs::write(&fixture, zstd::stream::encode_all(&raw[..], 0).unwrap()).unwrap();
        let result = read_rollout(&fixture, true).unwrap();
        fs::remove_file(fixture).unwrap();
        assert!(result.0.is_empty() && result.1);
    }
}
