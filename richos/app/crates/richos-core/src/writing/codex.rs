//! Automatic text-only fallback through the Codex installation enabled for reviews.
use super::{
    request_text, revision_text, validate, Failure, Mode, Request, Revision, DEADLINE,
    MAX_CHARACTERS,
};
use crate::{codex_reviews::Probe, owned_process::OwnedChild};
use serde_json::Value;
use std::{
    fs,
    io::{Read, Write},
    path::Path,
    process::{Command, Stdio},
    sync::mpsc,
    time::{Duration, Instant},
};

/// Keep a part of the existing visible deadline for failover when Claude stalls.
pub fn primary_budget(total: Duration, fallback_enabled: bool) -> Duration {
    if fallback_enabled {
        total.saturating_sub((total / 2).min(Duration::from_secs(4)))
    } else {
        total
    }
}

pub fn unavailable(error: Failure) -> bool {
    matches!(
        error,
        Failure::Quota | Failure::Unavailable | Failure::Offline | Failure::Timeout
    )
}

fn answer(bytes: &[u8]) -> Result<String, Failure> {
    let mut proposal = None;
    let mut completed = false;
    for line in bytes.split(|c| *c == b'\n').filter(|line| !line.is_empty()) {
        let frame: Value = serde_json::from_slice(line).map_err(|_| Failure::Invalid)?;
        match frame["type"].as_str() {
            Some("thread.started" | "turn.started") => {}
            Some("item.started" | "item.completed") => match frame["item"]["type"].as_str() {
                Some("reasoning") => {}
                Some("agent_message") => {
                    if frame["type"] == "item.completed" {
                        proposal = frame["item"]["text"].as_str().map(str::to_owned);
                    }
                }
                _ => return Err(Failure::Invalid),
            },
            Some("turn.completed") => completed = true,
            Some("error" | "turn.failed") => return Err(Failure::Unavailable),
            _ => return Err(Failure::Invalid),
        }
    }
    proposal
        .filter(|text| {
            completed
                && !text.trim().is_empty()
                && !text.contains('\0')
                && text.chars().count() <= MAX_CHARACTERS
        })
        .ok_or(Failure::Invalid)
}

pub fn revise(
    probe: &Probe,
    engine: &Path,
    data_dir: &Path,
    request: Request<'_>,
    budget: Duration,
    permitted: impl Fn() -> bool,
) -> Result<Revision, Failure> {
    if request.mode != Mode::Cleanup || !request.instruction.is_empty() {
        return Err(Failure::Invalid);
    }
    validate(request.mode, request.original, request.instruction)?;
    let started = Instant::now();
    let deadline = started + budget.min(DEADLINE);
    if !permitted() {
        return Err(Failure::Canceled);
    }
    let binary = probe.find().ok_or(Failure::Unavailable)?;
    let instructions = engine
        .join("app/writing.md")
        .canonicalize()
        .map_err(|_| Failure::Unavailable)?;
    let directory = data_dir.join("engine-state/writing");
    fs::create_dir_all(&directory).map_err(|_| Failure::Unavailable)?;
    let mut command = Command::new(binary);
    command
        .current_dir(directory)
        .env_clear()
        .envs(&probe.env)
        .env_remove("CLAUDE_CONFIG_DIR")
        .args([
            "exec",
            "--ephemeral",
            "--ignore-user-config",
            "--ignore-rules",
            "--json",
            "--skip-git-repo-check",
            "--sandbox",
            "read-only",
            "-m",
            "gpt-6.2-sol",
            "-c",
            "forced_login_method=\"chatgpt\"",
            "-c",
            "model_reasoning_effort=\"low\"",
            "-c",
            "project_doc_max_bytes=0",
            "-c",
            "notify=[]",
            "-c",
            "approval_policy=\"never\"",
            "-c",
            "web_search=\"disabled\"",
            "-c",
            "mcp_servers={}",
            "-c",
        ])
        .arg(format!(
            "model_instructions_file={}",
            serde_json::json!(instructions)
        ));
    for tool in [
        "plugins",
        "apps",
        "hooks",
        "computer_use",
        "browser_use",
        "shell_tool",
        "unified_exec",
        "multi_agent",
        "multi_agent_v2",
        "image_generation",
    ] {
        command.args(["--disable", tool]);
    }
    command
        .arg("-")
        .stdin(Stdio::piped())
        .stdout(Stdio::piped())
        .stderr(Stdio::null());
    if !permitted() {
        return Err(Failure::Canceled);
    }
    if Instant::now() >= deadline {
        return Err(Failure::Timeout);
    }
    OwnedChild::configure(&mut command);
    let mut process = command.spawn().map_err(|_| Failure::Unavailable)?;
    let mut stdin = process.stdin.take().expect("piped standard input");
    let stdout = process.stdout.take().expect("piped standard output");
    let mut child = OwnedChild::new(process);
    let spawn_ms = started.elapsed().as_millis() as u64;
    let source = request.original;
    let body = request_text(request);
    let (tx, rx) = mpsc::sync_channel(1);
    let proposal = std::thread::scope(|scope| {
        let writer = scope.spawn(move || stdin.write_all(body.as_bytes()));
        scope.spawn(move || {
            let mut buf = Vec::new();
            let limit = (MAX_CHARACTERS * 12) as u64;
            let result = match stdout.take(limit + 1).read_to_end(&mut buf) {
                Ok(n) if n as u64 <= limit => answer(&buf),
                _ => Err(Failure::Invalid),
            };
            // The receiver can be gone after a deadline or permission change.
            drop(tx.send(result));
        });
        let result = loop {
            if !permitted() {
                break Err(Failure::Canceled);
            }
            let remaining = deadline.saturating_duration_since(Instant::now());
            if remaining.is_zero() {
                break Err(Failure::Timeout);
            }
            match rx.recv_timeout(remaining.min(Duration::from_millis(35))) {
                Ok(result) => break result,
                Err(mpsc::RecvTimeoutError::Timeout) => {}
                Err(mpsc::RecvTimeoutError::Disconnected) => break Err(Failure::Unavailable),
            }
        };
        // Reap the whole process group before joining the pipe workers on cancellation.
        let result = result.and_then(|text| loop {
            if !permitted() {
                break Err(Failure::Canceled);
            }
            match child.try_wait() {
                Ok(Some(code)) if code.success() => break Ok(text),
                Ok(Some(_)) | Err(_) => break Err(Failure::Unavailable),
                Ok(None) if Instant::now() < deadline => {
                    std::thread::sleep(Duration::from_millis(2))
                }
                Ok(None) => break Err(Failure::Timeout),
            }
        });
        drop(child);
        let sent = writer.join().is_ok_and(|output| output.is_ok());
        result.and_then(|text| {
            if sent {
                Ok(text)
            } else {
                Err(Failure::Unavailable)
            }
        })
    })?;
    if !permitted() {
        return Err(Failure::Canceled);
    }
    Ok(Revision {
        text: revision_text(source, &proposal)?,
        used_fable: false,
        spawn_ms,
        init_frame_ms: None,
        init_to_result_ms: None,
        ready_to_result_ms: started.elapsed().as_millis() as u64,
    })
}

#[cfg(test)]
mod tests {
    use super::*;
    #[test]
    fn only_accepts_a_completed_text_turn_and_reserves_one_bounded_failover() {
        let content =
            br#"{"type":"item.completed","item":{"type":"agent_message","text":"Ship it."}}"#;
        let mut response = content.to_vec();
        assert!(answer(&response).is_err());
        response.extend_from_slice(b"\n{\"type\":\"turn.completed\"}\n");
        assert_eq!(answer(&response).unwrap(), "Ship it.");
        let mut crossed =
            br#"{"type":"item.completed","item":{"type":"command_execution"}}"#.to_vec();
        crossed.push(b'\n');
        crossed.extend_from_slice(&response);
        assert!(answer(&crossed).is_err());
        assert_eq!(primary_budget(DEADLINE, true), Duration::from_secs(6));
        assert_eq!(primary_budget(DEADLINE, false), DEADLINE);
        assert!(unavailable(Failure::Quota));
        assert!(!unavailable(Failure::Canceled));
        assert!(!unavailable(Failure::Invalid));
    }

    #[test]
    fn uses_the_review_installation_and_stops_reading_when_permission_changes() {
        use std::os::unix::fs::PermissionsExt;
        use std::sync::atomic::{AtomicBool, Ordering};
        let root = std::env::temp_dir().join(uuid::Uuid::new_v4().to_string());
        fs::create_dir_all(root.join("app")).unwrap();
        fs::write(
            root.join("app/writing.md"),
            "Only clean the supplied passage.",
        )
        .unwrap();
        let bin = root.join("codex");
        let marker = root.join("requested");
        let script = r#"#!/usr/bin/python3 -B
import json,os,sys
request=json.load(sys.stdin)
assert sys.argv[1:3] == ["exec","--ephemeral"]
assert "--ignore-user-config" in sys.argv and "--ignore-rules" in sys.argv
assert sys.argv[sys.argv.index("--sandbox")+1] == "read-only"
assert request == {"action":"cleanup","original":"A sample sentence.","instruction":"","spellingHints":["Acme"]}
marker=os.environ["REQUEST_MARKER"]
open(marker,"a").write("x")
if os.path.exists(marker+".hold"):
    import time
    time.sleep(30)
print(json.dumps({"type":"item.completed","item":{"type":"agent_message","text":"A sample sentence."}}))
print(json.dumps({"type":"turn.completed"}))
"#;
        fs::write(&bin, script).unwrap();
        fs::set_permissions(&bin, fs::Permissions::from_mode(0o700)).unwrap();
        let probe = Probe {
            roots: vec![],
            path: root.to_string_lossy().into_owned(),
            env: [(
                "REQUEST_MARKER".into(),
                marker.to_string_lossy().into_owned(),
            )]
            .into(),
        };
        let hints = vec!["Acme".into()];
        let req = Request {
            mode: Mode::Cleanup,
            original: "A sample sentence.",
            instruction: "",
            spelling_hints: &hints,
        };
        assert!(matches!(
            revise(&probe, &root, &root, req, DEADLINE, || false),
            Err(Failure::Canceled)
        ));
        assert!(!marker.exists());
        assert_eq!(
            revise(&probe, &root, &root, req, DEADLINE, || true)
                .unwrap()
                .text,
            "A sample sentence."
        );
        fs::write(marker.with_extension("hold"), "hold").unwrap();
        let granted = AtomicBool::new(true);
        let revoked = || {
            if fs::read(&marker).unwrap_or_default() == b"xx" {
                granted.store(false, Ordering::Release);
            }
            granted.load(Ordering::Acquire)
        };
        assert!(matches!(
            revise(&probe, &root, &root, req, DEADLINE, revoked),
            Err(Failure::Canceled)
        ));
        fs::remove_dir_all(root).unwrap();
    }
}
