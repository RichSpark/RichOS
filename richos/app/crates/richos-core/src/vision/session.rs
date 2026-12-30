//! One fresh, nonpersistent Claude Code interaction. The outer MCP result
//! contains only the written receipt. Pictures stay on the scoped tool path.
use crate::owned_process::OwnedChild;
use crate::search_tools::computer_call;
use serde_json::{json, Value};
use std::{
    io::{BufRead, BufReader, Write},
    path::Path,
    process::{Command, Stdio},
    sync::mpsc,
    time::Duration,
};

const INSTRUCTIONS: &str = include_str!("../../../../../engine/app/computer.md");
const OFFLINE:&str="RichVision lost its computer session. Check the destination for partial changes before trying again.";

type SessionResult = (String, Value);

fn launch(
    bin: &Path,
    endpoint: &Path,
    job: &str,
) -> Result<
    (
        OwnedChild,
        std::process::ChildStdin,
        mpsc::Receiver<SessionResult>,
    ),
    String,
> {
    let executable = std::env::current_exe().map_err(|_| OFFLINE)?;
    let config = json!({"mcpServers":{"computer":{"type":"stdio","command":executable,
        "args":["--vision-steps-mcp",endpoint,job]}}});
    let mut command = Command::new(bin);
    for (key, _) in std::env::vars_os() {
        let name = key.to_string_lossy();
        if name.starts_with("ANTHROPIC_")
            || name.starts_with("OTEL_")
            || matches!(
                name.as_ref(),
                "CLAUDECODE"
                    | "CLAUDE_CODE_USE_BEDROCK"
                    | "CLAUDE_CODE_USE_VERTEX"
                    | "CLAUDE_CODE_USE_FOUNDRY"
                    | "CLAUDE_CODE_OAUTH_TOKEN"
                    | "CLAUDE_CODE_PROVIDER_MANAGED_BY_HOST"
                    | "CLAUDE_CODE_ENABLE_TELEMETRY"
                    | "CLAUDE_CODE_ENABLE_FEEDBACK_SURVEY_FOR_OTEL"
            )
        {
            command.env_remove(key);
        }
    }
    let allowed = super::computer::steps()["tools"]
        .as_array()
        .unwrap()
        .iter()
        .filter_map(|v| v["name"].as_str().map(|n| format!("mcp__computer__{n}")))
        .collect::<Vec<_>>()
        .join(",");
    command.env("DISABLE_TELEMETRY","1").args(["-p","--model","sonnet","--effort","low",
        "--input-format","stream-json","--output-format","stream-json","--verbose",
        "--system-prompt",INSTRUCTIONS,"--tools","","--allowedTools",&allowed,
        "--strict-mcp-config","--mcp-config",&config.to_string(),"--setting-sources","",
        "--no-session-persistence","--disable-slash-commands","--debug-file","/dev/null",
        "--settings",r#"{"disableAllHooks":true,"autoMemoryEnabled":false,"claudeMdExcludes":["**/CLAUDE.md","**/CLAUDE.local.md","**/.claude/rules/**"]}"#,
        "--permission-mode","dontAsk"])
        .stdin(Stdio::piped()).stdout(Stdio::piped()).stderr(Stdio::null());
    OwnedChild::configure(&mut command);
    let mut child = command.spawn().map_err(|_| OFFLINE)?;
    let input = child.stdin.take().ok_or(OFFLINE)?;
    let output = child.stdout.take().ok_or(OFFLINE)?;
    let child = OwnedChild::new(child);
    let (tx, rx) = mpsc::channel();
    std::thread::spawn(move || {
        for raw in BufReader::new(output).lines().map_while(Result::ok) {
            let Ok(row) = serde_json::from_str::<Value>(&raw) else {
                continue;
            };
            if row["type"] == "result" {
                if let Some(s) = receipt(&row) {
                    let _sent = tx.send((s.to_owned(), usage(&row)));
                }
                break;
            }
        }
    });
    Ok((child, input, rx))
}

pub(crate) fn run(
    bin: &Path,
    scope: &Path,
    endpoint: &Path,
    name: &str,
    mut args: Value,
) -> Result<Value, String> {
    if matches!(name, "resume" | "answer" | "sendings") {
        return computer_call(endpoint, "", name, args);
    }
    if name == "stop" {
        let ended = computer_call(endpoint, "", name, args)?;
        return Ok(json!([{"type":"text","text":ended_early(&ended[0])}]));
    }
    if name != "begin" {
        return Err("Use begin for a Mac job.".into());
    }
    let scope = crate::status_tools::read_scope(scope)?;
    let job = uuid::Uuid::new_v4().to_string();
    let context = args
        .as_object_mut()
        .and_then(|o| o.remove("context"))
        .unwrap_or_default();
    let extra = context.as_str().unwrap_or_default();
    if extra.len() > 4000 {
        return Err("Use only essential context.".into());
    }
    let apps = args["apps"].clone();
    let (_child, mut input, rx) = launch(bin, endpoint, &job)?;
    let endpoint = endpoint.to_owned();
    // The person may be at the phone. Rich gets his turn back as soon as the
    // question stands on the Mac, so he can say that it waits there.
    let (first, begun) = mpsc::channel();
    let (at, id) = (endpoint.clone(), job.clone());
    std::thread::spawn(move || {
        let _gone = first.send(computer_call(&at, &id, "begin", args));
    });
    let started = until_asked(&begun, || {
        computer_call(&endpoint, &job, "job_state", json!({}))
            .is_ok_and(|state| state[0]["asking"] == true)
    })?;
    let answer = if started.is_some() { STARTED } else { ASKED };
    let extra = extra.to_owned();
    std::thread::spawn(move || {
        let _owner = _child;
        let result: Result<SessionResult, String> = (|| {
            let initial = match started {
                Some(view) => view,
                None => begun.recv().map_err(|_| OFFLINE)??,
            };
            let mut blocks = initial.as_array().cloned().ok_or(OFFLINE)?;
            blocks.push(json!({"type":"text","text":format!("Approved apps: {apps}. Context from Rich: {extra}")}));
            let user = json!({"type":"user","message":{"role":"user","content":blocks}});
            writeln!(input, "{user}")
                .and_then(|()| input.flush())
                .map_err(|_| OFFLINE)?;
            drop(input);
            // The Mac releases input independently on Stop, idle timeout
            // or lease loss. Do not leave the provider thinking for 15 min.
            let mut asked = 0;
            loop {
                match rx.recv_timeout(Duration::from_secs(4)) {
                    Ok(text) => return Ok(text),
                    Err(mpsc::RecvTimeoutError::Disconnected) => return Err(OFFLINE.into()),
                    Err(mpsc::RecvTimeoutError::Timeout) => {
                        let state = computer_call(&endpoint, &job, "job_state", json!({}))
                            .map_err(|_| OFFLINE)?;
                        if state[0]["active"] != true {
                            return Err(OFFLINE.into());
                        }
                        // A later question that stands for seconds may have
                        // nobody at the Mac. Say so once for each of them.
                        asked = if state[0]["asking"] == true { asked + 1 } else { 0 };
                        if asked == 2 {
                            crate::session_tools::observe_vision(&scope, WAITS.into())?;
                        }
                    }
                }
            }
        })();
        let stats = result
            .as_ref()
            .map(|(_, u)| u.clone())
            .unwrap_or(Value::Null);
        let status = computer_call(&endpoint, &job, "finish", json!({"stats":stats}));
        let message = match (status, result) {
            (Ok(_), Ok((receipt, _))) => {
                let mut steps = Value::Null;
                for _ in 0..20 {
                    match computer_call(&endpoint, &job, "job_state", json!({})) {
                        Ok(state) if state[0]["active"] != true => {
                            steps = state[0]["seen"]["steps"].clone();
                            break;
                        }
                        Ok(_) => std::thread::sleep(Duration::from_millis(100)),
                        Err(_) => break,
                    }
                }
                with_sendings(receipt, &steps)
            }
            (_, result) => {
                // The record is whole once the Mac has let go of the job.
                let mut record = Value::Null;
                for _ in 0..20 {
                    match computer_call(&endpoint, &job, "job_state", json!({})) {
                        // Rich ended it himself and has the steps already.
                        Ok(state) if state[0]["told"] == true => return,
                        Ok(state) if state[0]["active"] != true => {
                            record = state[0]["seen"].clone();
                            break;
                        }
                        Ok(_) => std::thread::sleep(Duration::from_millis(100)),
                        Err(_) => break,
                    }
                }
                if record.is_null() {
                    result.err().unwrap_or_else(|| OFFLINE.into())
                } else {
                    ended_early(&record)
                }
            }
        };
        if crate::session_tools::observe_vision(&scope, message).is_err() {
            eprintln!("[richvision] receipt delivery failed");
        }
    });
    Ok(json!([{"type":"text","text":answer}]))
}

const WAITS: &str = "RichVision waits. A question of this job stands on the person's Mac and needs their answer there.";
const STARTED: &str =
    "RichVision started. The result will arrive here. Do not wait or start another job.";
const ASKED: &str = "The question stands on the person's Mac and is not answered yet. The job starts with their okay there. The result will arrive here. Do not wait or start another job.";

// The first view when the person was quick, nothing while the question stands,
// or why no question could be asked.
fn until_asked(
    begun: &mpsc::Receiver<Result<Value, String>>,
    asking: impl Fn() -> bool,
) -> Result<Option<Value>, String> {
    loop {
        match begun.recv_timeout(Duration::from_millis(100)) {
            Ok(result) => return result.map(Some),
            Err(mpsc::RecvTimeoutError::Disconnected) => return Err(OFFLINE.into()),
            Err(mpsc::RecvTimeoutError::Timeout) if asking() => return Ok(None),
            Err(mpsc::RecvTimeoutError::Timeout) => {}
        }
    }
}

// The messages without another question: whom to and on which words of the person.
// SEEN picks those that were seen to go out or the others.
fn without_card(steps: &Value, seen: bool) -> Vec<Value> {
    steps.as_array().into_iter().flatten()
        .filter(|step| step["asked"].is_object() && (step["uncertain"] != true) == seen)
        .map(|step| json!({"to":step["effect"]["target"],"what":step["effect"]["details"],
            "because_the_person_wrote":step["asked"]["words"]}))
        .collect()
}
fn with_sendings(mut receipt: String, steps: &Value) -> String {
    for (seen, line) in [(true, "Sent without another question"), (false, "Send was pressed, but the message was not seen to go out")] {
        let list = without_card(steps, seen);
        if !list.is_empty() {
            receipt += &format!("\n\n{line}: {}", json!(list));
        }
    }
    receipt
}

// Facts only. How Rich tells the person is in his instructions.
fn ended_early(record: &Value) -> String {
    let person = record["stopped_by_person"] == true;
    json!({"job":"ended before its receipt","ended_by":if person {"the person"} else {"unknown"},
        "steps":record["steps"],"every_step_listed":record["complete"] == true,
        "saved_pictures":record["saved_pictures"]})
    .to_string()
}

// Only totals, never account, model payloads or a provider identifier.
fn usage(row: &Value) -> Value {
    let u = &row["usage"];
    json!([
        row["duration_api_ms"].as_u64(),
        u["input_tokens"].as_u64(),
        u["cache_creation_input_tokens"].as_u64(),
        u["cache_read_input_tokens"].as_u64(),
        u["output_tokens"].as_u64()
    ])
}

fn receipt(row: &Value) -> Option<&str> {
    if row["type"] != "result" || row["is_error"] != false {
        return None;
    }
    row["result"]
        .as_str()
        .filter(|s| !s.trim().is_empty() && s.len() <= 64 * 1024)
}

#[cfg(test)]
mod tests {
    use super::*;
    #[test]
    fn a_stopped_job_says_who_stopped_it_and_what_it_did() {
        let steps = json!([{"did":"typed","on":"Phone","text":"555-0142"}]);
        let said = |record| serde_json::from_str::<Value>(&ended_early(&record)).unwrap();
        let mine = said(json!({"stopped_by_person":true,"complete":true,"steps":steps,"saved_pictures":["/p/Hall.png"]}));
        assert_eq!(mine["ended_by"], "the person");
        assert_eq!(mine["saved_pictures"], json!(["/p/Hall.png"]));
        assert_eq!((&mine["steps"], &mine["every_step_listed"]), (&steps, &json!(true)));
        for lost in [Value::Null, json!({"stopped_by_person":false,"steps":[]})] {
            let lost = said(lost);
            assert_eq!(lost["ended_by"], "unknown");
            assert_eq!(lost["every_step_listed"], false);
        }
    }

    #[test]
    fn the_receipt_says_what_went_out_without_a_question_and_why() {
        let sent = json!({"did":"sent","effect":{"target":"dana@acme.example","details":"The plan"},"asked":{"to":["Dana"],"words":"send Dana the plan"}});
        let said = with_sendings("Done.".into(), &json!([{"did":"typed","text":"Hi"}, sent]));
        assert!(said.starts_with("Done.\n\nSent without another question") && said.contains("dana@acme.example") && said.contains("send Dana the plan"));
        assert!(!said.contains("not seen"));
        let mut unclear = sent;
        unclear["uncertain"] = json!(true);
        let said = with_sendings("Done.".into(), &json!([unclear]));
        assert!(said.contains("was not seen to go out") && !said.contains("Sent without"));
        assert_eq!(with_sendings("Done.".into(), &json!([{"did":"typed"}])), "Done.");
        assert_eq!(with_sendings("Done.".into(), &Value::Null), "Done.");
    }

    #[test]
    fn rich_is_told_while_the_question_still_stands() {
        let (send, begun) = mpsc::channel();
        assert_eq!(until_asked(&begun, || true), Ok(None));
        send.send(Err("No such app.".to_owned())).unwrap();
        assert!(until_asked(&begun, || false).is_err());
        send.send(Ok(json!([]))).unwrap();
        assert_eq!(until_asked(&begun, || false), Ok(Some(json!([]))));
    }

    #[test]
    fn missing_usage_is_not_zero() {
        assert_eq!(
            usage(
                &json!({"result":"private","usage":{"input_tokens":6,"output_tokens":"private"}})
            ),
            json!([null, 6, null, null, null])
        );
    }
    #[test]
    fn only_successful_terminal_text_can_return_to_the_chat() {
        let mut row = json!({"type":"assistant","is_error":false,"result":"draft"});
        assert!(receipt(&row).is_none());
        row["type"] = json!("result");
        assert_eq!(receipt(&row), Some("draft"));
        row["is_error"] = json!(true);
        assert!(receipt(&row).is_none());
        row["is_error"] = json!(false);
        for bad in [
            json!(" "),
            json!([{"type":"image"}]),
            json!("x".repeat(65537)),
        ] {
            row["result"] = bad;
            assert!(receipt(&row).is_none());
        }
    }
}
