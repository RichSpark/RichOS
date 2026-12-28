//! A tool-free Haiku process owned by one conversation. It never dispatches work.
use crate::{engine_profile::EngineProfile, owned_process::OwnedChild};
use serde_json::{json, Value};
use std::{io::{BufRead, BufReader, Read, Write}, path::{Path, PathBuf}, process::{Command, Stdio},
    sync::{Arc, atomic::{AtomicBool, AtomicU64, Ordering}, mpsc::{self, Receiver, Sender, SyncSender}}, thread::JoinHandle, time::{Duration, Instant}};

// The guest took 1.4–1.9 s to warm after the conversation connected. Give
// preparation at most two seconds INSIDE the existing five-second total.
// A wrong handoff held the question behind it for 11–21 s on nightly .179.
const READY_WAIT: Duration = Duration::from_secs(2);
const WAIT: Duration = Duration::from_secs(5);
const WARMUP: Duration = Duration::from_secs(30);
const MAX_BYTES: usize = 64 * 1024;
const HAIKU: &str = "claude-haiku-5-5";
/// The first input, before any message. The instructions (routing.md) name it and its answer:
/// left to judge it as a message, Haiku said something else now and then (nightly .189), and
/// that conversation had no classifier for the next eight seconds or so.
const READY: &str = r#"{"warmup":true}"#;

pub(crate) struct Live {
    child: OwnedChild,
    input: Option<Sender<String>>,
    frames: Receiver<Result<Value,String>>,
    readers: Vec<JoinHandle<()>>,
    /// The model every answer must come from, when the launch named an exact one.
    model: Option<String>,
    /// Whether this launch may use tools (only [`Provider::writing`] gives it any).
    tools: bool,
    private_text: bool,
    rate_limit_error: Option<&'static str>,
    pub(crate) quota_limit: Option<crate::claude_accounts::UsageLimit>,
    pub(crate) initialized_at: Option<Instant>,
    pub(crate) verified_empty_tools: bool,
    visual: bool,
}
impl Drop for Live {
    fn drop(&mut self) {
        drop(self.input.take());
        if let Err(error)=self.child.kill() {eprintln!("[richos] classifier stop failed: {error}");}
        if let Err(error)=self.child.wait() {eprintln!("[richos] classifier cleanup failed: {error}");}
        for reader in self.readers.drain(..) {
            if reader.join().is_err() {eprintln!("[richos] classifier reader ended unexpectedly");}
        }
    }
}

struct Request {
    body: String,
    deadline: Instant,
    canceled: Arc<AtomicBool>,
    reply: Sender<Result<String,String>>,
}

static NEXT: AtomicU64 = AtomicU64::new(1);
static RECENT: std::sync::Mutex<std::collections::VecDeque<String>> =
    std::sync::Mutex::new(std::collections::VecDeque::new());

fn tracing() -> bool { std::env::var("RICHOS_HOP_TRACE").is_ok_and(|v| v == "1") }

fn timing(id: u64, stage: &'static str, elapsed: Duration) {
    let line = format!("classifier {id} {stage} {} ms", elapsed.as_millis());
    if tracing() { eprintln!("[richos] {line}"); }
    record_timing(line);
}

pub(crate) fn visual_timing(id: u64, stage: &'static str, elapsed: Duration) {
    if tracing() {
        eprintln!("[richvision] {stage} #{id} {} ms", elapsed.as_millis());
    }
    record_timing(format!("RichVision {stage} #{id} {} ms", elapsed.as_millis()));
}

fn record_timing(line: String) {
    if let Ok(mut recent) = RECENT.lock() {
        if recent.len() == 32 { recent.pop_front(); }
        recent.push_back(line);
    }
}

/// Content-free, process-local stages for the user's bug report.
pub fn recent_routing_timings() -> Option<String> {
    let rows = RECENT.lock().ok()?;
    (!rows.is_empty()).then(|| rows.iter().cloned().collect::<Vec<_>>().join("\n"))
}

pub struct RequestClassifier {
    id: u64,
    skills: PathBuf,
    requests: Option<SyncSender<Request>>,
    stopped: Arc<AtomicBool>,
    backing_off: Arc<AtomicBool>,
    worker: Option<JoinHandle<()>>,
}

impl Drop for RequestClassifier {
    fn drop(&mut self) {
        self.stopped.store(true, Ordering::Release);
        drop(self.requests.take());
        if let Some(worker)=self.worker.take() {worker.thread().unpark();drop(worker.join());}
    }
}

/// A tool-free Haiku launch: the instruction file it is given (relative to the engine) and
/// the private folder it runs in. The classifier and the conversation titler
/// (`thread_title.rs`) start the same way and differ only in these two. The update of the
/// user's own instructions (`instructions_update.rs`) starts the same launch on another model
/// with the Write tool ([`Provider::writing`]).
pub(crate) struct Provider {
    bin: PathBuf,
    profile: EngineProfile,
    instructions: &'static str,
    folder: &'static str,
    model: String,
    effort: &'static str,
    tools: &'static str,
    private_text: bool,
}

impl RequestClassifier {
    pub fn new(bin:&Path, profile:&EngineProfile, skills:&Path)->Self {
        // Keep the rendezvous unbuffered. Only a validated worker can take
        // ownership, so a caller that times out leaves no queued input.
        let id = NEXT.fetch_add(1, Ordering::Relaxed);
        let (send, requests)=mpsc::sync_channel::<Request>(0);
        let stopped=Arc::new(AtomicBool::new(false));
        let stop=stopped.clone();
        let backing_off = Arc::new(AtomicBool::new(false));
        let unavailable = backing_off.clone();
        let mut provider=Provider::new(bin,profile,"app/routing.md","classification");
        // Only this tool-free classifier omits Rich's meeting instructions and folder.
        // Provider owns a clone, so the conversation and other launches keep their profile.
        provider.profile.meetings_corpus=None;
        let worker=std::thread::spawn(move || {
            let mut recovered = false;
            while !stop.load(Ordering::Acquire) {
                let start = Instant::now();
                let mut warmed = false;
                let mut run=||->Result<(),String> {
                    let mut live=provider.start()?;
                    live.exchange(json!({"type":"user","message":{"role":"user","content":READY}}).to_string(),
                        Instant::now()+WARMUP,||stop.load(Ordering::Acquire),choice)?;
                    warmed = true;
                    timing(id, "start to ready", start.elapsed());
                    eprintln!("[richos] classifier warm and ready");
                    while !stop.load(Ordering::Acquire) {
                        // Detect an idle provider exit without sacrificing the
                        // first request to discover it. Drop still wakes recv.
                        let request=match requests.recv_timeout(Duration::from_millis(500)) {
                            Ok(request)=>request,
                            Err(mpsc::RecvTimeoutError::Disconnected)=>return Ok(()),
                            Err(mpsc::RecvTimeoutError::Timeout) => {
                                if live.readers.iter().any(JoinHandle::is_finished) {
                                    return Err("Classifier disconnected".into());
                                }
                                continue;
                            }
                        };
                        recovered = false;
                        let answer=live.exchange(request.body,request.deadline,
                            ||stop.load(Ordering::Acquire) || request.canceled.load(Ordering::Acquire),choice);
                        let failed=answer.is_err();
                        drop(request.reply.send(answer));
                        if failed {return Err("Classifier must prepare again".into())}
                    }
                    Ok(())
                };
                if let Err(error)=run() {
                    eprintln!("[richos] classifier unavailable: {error}");
                } else {break}
                if stop.load(Ordering::Acquire) {break}
                if warmed && !recovered {
                    // One immediate replacement, not a tight series of paid
                    // warmups if an idle provider repeatedly exits.
                    recovered = true;
                    continue;
                }
                timing(id, if warmed { "repeated exit" } else { "start failed" }, start.elapsed());
                // Back off on a broken launch. A failed warmup must not
                // receive a real message, even to wake the worker.
                unavailable.store(true, Ordering::Release);
                std::thread::park_timeout(Duration::from_secs(5));
                unavailable.store(false, Ordering::Release);
            }
        });
        Self {id,skills:skills.to_path_buf(),requests:Some(send),stopped,backing_off,worker:Some(worker)}
    }

    pub fn classify(&mut self, original:&str, context:&str, current_recording:bool, canceled:impl Fn()->bool)->Result<String,String> {
        self.classify_with_limits(original, context, current_recording, canceled, READY_WAIT, WAIT)
    }

    fn classify_with_limits(&mut self, original: &str, context: &str, current_recording: bool,
        canceled: impl Fn() -> bool, readiness: Duration, total: Duration) -> Result<String, String> {
        if canceled() {return Err("Classification canceled".into())}
        let roles=|name|std::fs::read_to_string(self.skills.join(format!("agents/{name}.md"))).map_err(|e|e.to_string());
        let body=json!({"type":"user","message":{"role":"user","content":json!({"user_request":original,
            "recent_conversation":context,"current_recording":current_recording,"setting_ids":crate::control_guide::ids(),
            "roles":{"rich":roles("rich")?,"stu":roles("stu")?}}).to_string()}}).to_string();
        if body.len()>MAX_BYTES {return Err("Request exceeds classifier context budget".into())}
        let start = Instant::now();
        let deadline = start + total;
        let sender = self.requests.as_ref().ok_or("Classifier closed")?;
        // An idle process can exit between the readiness check and exchange.
        // Retry the tool-free classification once, never the actual handoff.
        for attempt in 0..=1 {
            let (reply, result) = mpsc::channel();
            let cancel = Arc::new(AtomicBool::new(false));
            let mut request = Request { body: body.clone(), deadline, canceled: cancel.clone(), reply };
            loop {
                if canceled() {
                    timing(self.id, "wait canceled", start.elapsed());
                    return Err("Classification canceled".into());
                }
                if self.backing_off.load(Ordering::Acquire) {
                    timing(self.id, "backing off", start.elapsed());
                    return Err("Classifier backing off".into());
                }
                let remaining = readiness.saturating_sub(start.elapsed());
                if remaining.is_zero() {
                    timing(self.id, "wait expired", start.elapsed());
                    return Err("Classifier not ready".into());
                }
                match sender.try_send(request) {
                    Ok(()) => break,
                    Err(mpsc::TrySendError::Disconnected(_)) => return Err("Classifier closed".into()),
                    Err(mpsc::TrySendError::Full(pending)) => request = pending,
                }
                std::thread::sleep(remaining.min(Duration::from_millis(20)));
            }
            timing(self.id, "wait to accepted", start.elapsed());
            loop {
                if canceled() || Instant::now() >= deadline {
                    cancel.store(true, Ordering::Release);
                    timing(self.id, "canceled or slow", start.elapsed());
                    return Err("Classification canceled or slow".into());
                }
                let remaining = deadline.saturating_duration_since(Instant::now());
                match result.recv_timeout(remaining.min(Duration::from_millis(50))) {
                    Ok(Err(error)) if attempt == 0 && error == "Classifier disconnected" => break,
                    Ok(answer) => {
                        timing(self.id, if answer.is_ok() { "decision" } else { "failed" }, start.elapsed());
                        return answer;
                    }
                    Err(mpsc::RecvTimeoutError::Timeout) => continue,
                    Err(_) => return Err("Classifier disconnected".into()),
                }
            }
        }
        Err("Classifier disconnected".into())
    }
}

impl Provider {
    pub(crate) fn new(bin:&Path, profile:&EngineProfile, instructions:&'static str, folder:&'static str)->Self {
        let mut profile = profile.clone();
        profile.other_attachments.clear();
        Provider {bin:bin.to_path_buf(),profile,instructions,folder,
            model:HAIKU.into(),effort:"low",tools:"",private_text:false}
    }

    /// Explicit text assistance retains the existing login and tool-free launch,
    /// with no automatic retries, diagnostics containing content or other traffic.
    pub(crate) fn private_text(mut self, model: Option<&str>)->Self {
        self.private_text=true;
        if let Some(model) = model { self.model = model.into(); }
        self
    }

    /// The same launch on `model` (a CLI alias) at high effort, with only the `tools` named.
    pub(crate) fn writing(mut self, model:&str, tools:&'static str)->Self {
        self.model=model.into();
        self.effort="high";
        self.tools=tools;
        self
    }

    pub(crate) fn start(&self)->Result<Live,String> {
        let standing=std::fs::read_to_string(self.profile.engine.join(self.instructions)).map_err(|e|e.to_string())?;
        self.launch(&standing)
    }

    // The app and the visual reply schema ship together, even on an older installed engine.
    pub(crate) fn visual(mut self, standing: &str) -> Result<Live,String> {
        self.profile.meetings_corpus = None;
        // The locator is a separate tool-free helper like the title writer.
        // This does not change the user's model for either conversation role.
        let mut live = self.private_text(Some("sonnet")).launch(standing)?;
        live.visual = true;
        Ok(live)
    }

    fn launch(&self, standing: &str)->Result<Live,String> {
        let folder=self.profile.state.join(self.folder);
        std::fs::create_dir_all(&folder).map_err(|e|e.to_string())?;
        let id=uuid::Uuid::new_v4().to_string();
        let (state,log)=crate::lease_commands::prepare(&self.profile.state,&id).map_err(|e|e.to_string())?;
        let mut command=Command::new(&self.profile.runtime.python);
        command.args(crate::lease_commands::supervisor_args(&self.profile.engine,&state,&log)).arg(&self.bin);
        self.profile.configure(&mut command,&self.bin,&id,&folder.join("no-action-scope.json"));
        command.env_remove("CLAUDECODE");
        if self.private_text {
            command.args(["--disable-slash-commands","--debug-file","/dev/null","--max-turns","1"])
                .env("CLAUDE_CODE_MAX_RETRIES","0")
                .env("CLAUDE_CODE_DISABLE_NONSTREAMING_FALLBACK","1")
                .env("CLAUDE_CODE_DISABLE_NONESSENTIAL_TRAFFIC","1")
                // This request uses the selected Claude Code subscription's own
                // login. Host-managed mode expects the embedding host to authenticate.
                .env_remove("CLAUDE_CODE_PROVIDER_MANAGED_BY_HOST")
                .env_remove("CLAUDE_CODE_ENABLE_TELEMETRY")
                .env_remove("CLAUDE_CODE_ENABLE_FEEDBACK_SURVEY_FOR_OTEL")
                .env("DISABLE_TELEMETRY","1");
            // This action is consented for the current Claude subscription,
            // never an inherited API key or alternate processing endpoint.
            let names:Vec<_>=std::env::vars_os().map(|(key,_)|key)
                .chain(command.get_envs().map(|(key,_)|key.to_owned())).collect();
            for key in names {
                let name=key.to_string_lossy();
                if name.starts_with("ANTHROPIC_") || name.starts_with("OTEL_") ||
                    matches!(name.as_ref(),"CLAUDE_CODE_USE_BEDROCK"|"CLAUDE_CODE_USE_VERTEX"|"CLAUDE_CODE_USE_FOUNDRY"|"CLAUDE_CODE_OAUTH_TOKEN") {
                    command.env_remove(key);
                }
            }
        }
        command.args(["-p","--model",&self.model,"--effort",self.effort,
            "--input-format","stream-json","--output-format","stream-json","--verbose",
            "--system-prompt",standing,"--tools",self.tools,"--strict-mcp-config","--mcp-config",
            "{\"mcpServers\":{}}","--setting-sources","","--no-session-persistence",
            "--settings","{\"disableAllHooks\":true,\"autoMemoryEnabled\":false,\"claudeMdExcludes\":[\"**/CLAUDE.md\",\"**/CLAUDE.local.md\",\"**/.claude/rules/**\"]}",
            "--permission-mode","bypassPermissions"])
            .current_dir(folder).stdin(Stdio::piped()).stdout(Stdio::piped()).stderr(Stdio::null());
        OwnedChild::configure(&mut command);
        let mut child=command.spawn().map_err(|e|e.to_string())?;
        let mut stdin=child.stdin.take().ok_or("Classifier input unavailable")?;
        let stdout=child.stdout.take().ok_or("Classifier output unavailable")?;
        let child=OwnedChild::supervised(child);
        let (input,requests)=mpsc::channel::<String>();
        // A provider that stops reading cannot block the conversation's write.
        let writer=std::thread::spawn(move || {for request in requests {
            if stdin.write_all(request.as_bytes()).and_then(|_|stdin.write_all(b"\n")).and_then(|_|stdin.flush()).is_err() {break}
        }});
        let (send,frames)=mpsc::channel();
        let sink=self.profile.claude_account.as_ref().and_then(|account|Some((account.id.clone(),self.profile.token_sink.clone()?)));
        let reader=std::thread::spawn(move || {
            let mut reader=BufReader::new(stdout);let mut tally=crate::quota::tokens::Tally::default();
            loop {
                let mut line=String::new();
                let frame=match reader.by_ref().take(MAX_BYTES as u64+1).read_line(&mut line) {
                    Ok(0)=>break,
                    Ok(n) if n>MAX_BYTES || !line.ends_with('\n')=>Err("Invalid classifier frame".into()),
                    Ok(_)=>serde_json::from_str::<Value>(&line).map_err(|e|e.to_string()),
                    Err(e)=>Err(e.to_string()),
                };
                if let (Ok(frame),Some((account,sink)))=(&frame,&sink) {
                    for found in tally.frame(frame,crate::util::now_millis()) {sink.push(account,found);}
                }
                let failed=frame.is_err();
                if send.send(frame).is_err() || failed {break}
            }
        });
        let rate_limit_error = if self.private_text {
            Some("writing-quota")
        } else if self.folder == "cleaner" {
            Some("folder-quota")
        } else {
            None
        };
        Ok(Live {child,input:Some(input),frames,readers:vec![writer,reader],
            model:(self.private_text || self.model==HAIKU).then(||self.model.clone()),tools:!self.tools.is_empty(),private_text:self.private_text,rate_limit_error,quota_limit:None,initialized_at:None,verified_empty_tools:false,visual:false})
    }

}

impl Live {
    /// One request, one answer from the requested model.
    pub(crate) fn exchange(&mut self, request:String, deadline:Instant, canceled:impl Fn()->bool,
        answer:fn(&Value)->Result<String,String>)->Result<String,String> {
        self.exchange_with_fallback(request, deadline, canceled, answer, None)
    }

    pub(crate) fn model(&self) -> Option<&str> { self.model.as_deref() }

    /// A private edit may accept one specific alternate model. Once an
    /// assistant frame arrives, every further frame must use that same model.
    pub(crate) fn exchange_with_fallback(&mut self, request:String, deadline:Instant, canceled:impl Fn()->bool,
        answer:fn(&Value)->Result<String,String>, fallback:Option<&str>)->Result<String,String> {
        if canceled() || Instant::now()>=deadline {return Err("Classification canceled or slow".into())}
        self.input.as_ref().ok_or("Classifier closed")?.send(request).map_err(|e|e.to_string())?;
        let mut model_seen=false;
        loop {
            if canceled() {return Err("Classification canceled".into())}
            let remaining=deadline.saturating_duration_since(Instant::now());
            if remaining.is_zero() {return Err("Classification deadline".into())}
            let frame=match self.frames.recv_timeout(remaining.min(Duration::from_millis(50))) {
                Ok(frame)=>frame?,Err(mpsc::RecvTimeoutError::Timeout)=>continue,
                Err(_)=>return Err("Classifier disconnected".into()),
            };
            if let Some(reason) = self.rate_limit_error {
                if let Some(limit) = crate::native::usage_limit_signal(&frame) {
                    self.quota_limit = Some(limit);
                    return Err(reason.into());
                }
            }
            if !self.tools && frame["type"]=="system" && frame["subtype"]=="init" && frame["tools"].as_array().is_some_and(|tools|!tools.is_empty()) {
                return Err("Classifier unexpectedly has tools".into())
            }
            if self.private_text && frame["type"]=="system" && frame["subtype"]=="init" {
                self.verified_empty_tools = frame["tools"] == json!([]) && frame["mcp_servers"] == json!([]);
                if self.visual && (!self.verified_empty_tools || self.initialized_at.is_some()) {
                    return Err("Invalid visual provider initialization".into());
                }
                self.initialized_at.get_or_insert_with(Instant::now);
            }
            if frame["type"]=="assistant" {
                // Resolve the helper alias once, then pin the exact model.
                if self.visual && !model_seen {
                    let name = frame["message"]["model"].as_str().unwrap_or_default();
                    if !self.verified_empty_tools ||
                        !matches!(crate::spend::family(name), Some((crate::spend::Family::Sonnet,_))) {
                        return Err("Unexpected visual provider".into());
                    }
                    self.model = Some(name.to_owned());
                }
                if self.private_text && !model_seen {
                    if let Some(other) = fallback.filter(|name| frame["message"]["model"] == *name) {
                        self.model = Some(other.to_owned());
                    }
                }
                if self.model.as_ref().is_some_and(|model|frame["message"]["model"]!=model.as_str()) || !self.tools && frame["message"]["content"].as_array()
                    .is_some_and(|blocks|blocks.iter().any(|b|b["type"]=="tool_use")) {return Err("Invalid classifier model or action".into())}
                model_seen=true;
            }
            if frame["type"]=="result" {
                if self.private_text && frame["is_error"]==true { return answer(&frame); }
                if !model_seen || frame["is_error"]!=false {return Err("Classifier failed".into())}
                return answer(&frame);
            }
        }
    }
}

fn choice(frame:&Value)->Result<String,String> {
    match frame["result"].as_str().map(str::trim) {
        Some("rich_handles_message")=>Ok("rich".into()),
        Some("compare_calls")=>Ok("compare_calls".into()),
        Some("new_stu_handoff")=>Ok("stu".into()),
        Some("uncertain")=>Ok("uncertain".into()),
        Some(value) if crate::control_guide::routed(value).is_some()=>Ok(value.into()),
        _=>Err("Invalid classifier decision".into()),
    }
}

#[cfg(test)]
pub(crate) mod tests {
    use super::*;

    #[test]
    fn a_setting_decision_names_one_known_control() {
        for id in crate::control_guide::ids() {
            let label = format!("show_control:{id}");
            assert_eq!(choice(&json!({"result":label})).unwrap(), label);
        }
        for bad in ["show_control:", "show_control:#switch", "show_control:theme click", "show_control:theme,text-size"] {
            assert!(choice(&json!({"result":bad})).is_err());
        }
    }

    #[test]
    fn the_instructions_say_how_to_answer_the_readiness_question() {
        let engine = Path::new(env!("CARGO_MANIFEST_DIR")).join("../../../engine/app/routing.md");
        let text = std::fs::read_to_string(engine).unwrap();
        let line = text.lines().find(|line| line.contains(READY)).expect("the readiness question is not in the instructions");
        assert!(line.contains(&format!("{READY} is no message")) && line.contains("Answer it with rich_handles_message."));
    }

    #[test]
    fn a_folder_quota_signal_survives_the_tool_free_classifier() {
        let (root, bin, profile, _) = fixture(r#"
sys.stdin.readline()
print(json.dumps({"type":"result","api_error_status":429,"is_error":True}), flush=True)
"#);
        let mut live = Provider::new(&bin, &profile, "app/cleaner.md", "cleaner").start().unwrap();
        // load-bound: this guard limits a broken fake provider. The signal is the verdict.
        let stop = Instant::now() + Duration::from_secs(30);
        assert_eq!(live.exchange("{}".into(), stop, || false, choice).unwrap_err(), "folder-quota");
        drop(live);
        std::fs::remove_dir_all(root).unwrap();
    }
    #[test]
    fn decisions_name_the_next_action_and_reject_ambiguous_recipient_names() {
        for (label,handler) in [("rich_handles_message","rich"),("new_stu_handoff","stu"),("uncertain","uncertain")] {
            assert_eq!(choice(&json!({"result":label})).unwrap(),handler);
        }
        for result in [json!("stu"),json!("rich"),json!(null),json!("new_stu_handoff then rich_handles_message")] {
            assert!(choice(&json!({"result":result})).is_err());
        }
    }
    /// A stub `claude` (the Python `body`) over the real engine's instruction files; the
    /// conversation titler's tests start their provider through it too.
    pub(crate) fn fixture(body:&str)->(PathBuf,PathBuf,EngineProfile,PathBuf) {
        use std::os::unix::fs::PermissionsExt;
        let root=std::env::temp_dir().join(format!("richos-classifier-{}",uuid::Uuid::new_v4()));
        let skills=root.join("skills");
        std::fs::create_dir_all(skills.join("agents")).unwrap();
        for role in ["rich","stu"] {std::fs::write(skills.join(format!("agents/{role}.md")),role).unwrap();}
        let bin=root.join("provider");
        std::fs::write(&bin,format!("#!/usr/bin/python3\nimport json,os,sys,time\n{body}\n")).unwrap();
        std::fs::set_permissions(&bin,std::fs::Permissions::from_mode(0o700)).unwrap();
        let engine=PathBuf::from(env!("CARGO_MANIFEST_DIR")).join("../../../engine").canonicalize().unwrap();
        let profile=EngineProfile {
            engine,coordination:root.join("coordination"),plugin:root.join("plugin"),state:root.join("engine-state"),
            user:Default::default(),
            runtime:crate::runtime::EngineRuntime {root:PathBuf::from("/usr"),python:PathBuf::from("/usr/bin/python3"),
                node:PathBuf::from("/usr/bin/false"),git:PathBuf::from("/usr/bin/git"),versions:Default::default()},
            engine_archive_digest: None,
            work_scope:None, other_attachments: Vec::new(), search_binding: None, codex_root:root.join("codex-coordination"),
            claude_account:None,billing:None,token_sink:None,chat_readings:None,meetings_corpus:None,live_meeting_reader:None,
            lease_models:Default::default(),lease_efforts:Default::default(),machine_settings:Default::default(),
        };
        (root,bin,profile,skills)
    }

    #[test]
    fn stalled_classifier_falls_back_without_sending_the_visible_request() {
        let (root,bin,profile,skills)=fixture("for line in sys.stdin:\n    with open('received.jsonl','a') as f: f.write(line)\n    time.sleep(60) # Stalled provider; owned teardown, not timing, decides cleanup.");
        let mut classifier=RequestClassifier::new(&bin,&profile,&skills);
        let answer=classifier.classify("Visible request", "context",false,||false);
        assert_eq!(answer.unwrap_err(),"Classifier not ready");
        drop(classifier);
        let received=std::fs::read_to_string(profile.state.join("classification/received.jsonl")).unwrap_or_default();
        assert!(!received.contains("Visible request"), "Cold user input was sent to the provider");
        std::fs::remove_dir_all(root).unwrap();
    }

    // The bound prevents a broken fixture hanging the suite. Correctness comes
    // from the written startup/input facts, never from how fast this Mac is.
    pub(crate) fn until<T>(mut fact:impl FnMut()->Option<T>)->T {
        let guard=Instant::now()+Duration::from_secs(60);
        loop {
            if let Some(value)=fact() {return value}
            assert!(Instant::now()<guard,"Classifier fixture never reached its expected fact");
            std::thread::sleep(Duration::from_millis(5));
        }
    }

    #[test]
    fn first_message_waits_for_valid_warmup_and_survives_a_provider_restart() {
        let (root,bin,profile,skills)=fixture(r#"
for line in sys.stdin:
    data=json.loads(json.loads(line)['message']['content'])
    if data.get('warmup'):
        with open('requests','a') as log: print('warmup', file=log)
        while not os.path.exists('ready'):
            time.sleep(0.005) # Gate startup on the caller reaching its wait.
    else:
        with open('requests','a') as log: print(data['user_request'], file=log)
    result='new_stu_handoff'
    print(json.dumps({'type':'assistant','message':{'model':'claude-haiku-5-5'}}),flush=True)
    print(json.dumps({'type':'result','is_error':False,'result':result}),flush=True)
    if not data.get('warmup'): break
"#);
        let mut classifier=RequestClassifier::new(&bin,&profile,&skills);
        let folder=profile.state.join("classification");
        let polls=std::cell::Cell::new(0);
        // A hang guard only. Child teardown and a fresh interpreter can take
        // longer than the product budget under load. Assert the two warmups
        // and exact request sequence, independently of process startup speed.
        let guard = Duration::from_secs(60);
        let first=classifier.classify_with_limits("First","",false,||{
            polls.set(polls.get()+1);
            if polls.get()==2 {
                std::fs::create_dir_all(&folder).unwrap();
                std::fs::write(folder.join("ready"),"").unwrap();
            }
            false
        }, guard, guard);
        assert_eq!(first.as_deref(),Ok("stu"));
        let timings = recent_routing_timings().unwrap();
        assert!(timings.contains(&format!("classifier {} start to ready ",classifier.id)));
        assert!(timings.contains(&format!("classifier {} decision ",classifier.id)));
        assert!(!timings.contains("First"));
        assert_eq!(classifier.classify_with_limits("Second","",false,||false,guard,guard).as_deref(),Ok("stu"));
        drop(classifier);
        assert_eq!(std::fs::read_to_string(folder.join("requests")).unwrap(),"warmup\nFirst\nwarmup\nSecond\n");
        std::fs::remove_dir_all(root).unwrap();
    }

    #[test]
    fn invalid_warmup_cannot_take_an_early_message() {
        let (root,bin,profile,skills)=fixture(r#"
for line in sys.stdin:
    with open('received','a') as f: f.write(line)
    print(json.dumps({'type':'assistant','message':{'model':'claude-haiku-5-5'}}),flush=True)
    print(json.dumps({'type':'result','is_error':False,'result':'invalid'}),flush=True)
"#);
        let mut classifier=RequestClassifier::new(&bin,&profile,&skills);
        let seen=profile.state.join("classification/received");
        until(||classifier.backing_off.load(Ordering::Acquire).then_some(()));
        assert_eq!(classifier.classify("Early","",false,||false).unwrap_err(),"Classifier backing off");
        for _ in 0..3 {
            let probes = std::cell::Cell::new(0);
            let result = classifier.classify("During backoff","",false,||{
                probes.set(probes.get() + 1);
                probes.get() > 2
            });
            assert_eq!(result.unwrap_err(), "Classifier backing off", "no readiness polling during backoff");
        }
        drop(classifier);
        let rows=std::fs::read_to_string(seen).unwrap();
        assert!(rows.contains("warmup") && !rows.contains("Early") && !rows.contains("During backoff"));
        std::fs::remove_dir_all(root).unwrap();
    }

    #[test]
    fn stop_while_waiting_for_warmup_never_forwards_the_message() {
        let (root,bin,profile,skills)=fixture("for line in sys.stdin:\n    with open('received','a') as f: f.write(line)");
        let mut classifier=RequestClassifier::new(&bin,&profile,&skills);
        let stop=std::cell::Cell::new(false);
        let result=classifier.classify("Stopped","",false,||stop.replace(true));
        assert!(result.unwrap_err().contains("canceled"));
        drop(classifier);
        assert!(!std::fs::read_to_string(profile.state.join("classification/received")).unwrap_or_default().contains("Stopped"));
        std::fs::remove_dir_all(root).unwrap();
    }

    #[test]
    fn classifier_warms_before_use_and_reuses_one_tool_free_process() {
        let (root,bin,mut profile,skills)=fixture(r#"
assert '--model' in sys.argv and 'claude-haiku-5-5' in sys.argv
assert sys.argv[sys.argv.index('--tools')+1] == ''
print(json.dumps({'type':'system','subtype':'init','tools':[]}),flush=True)
for line in sys.stdin:
    request=json.loads(line)
    data=json.loads(request['message']['content'])
    with open('seen.jsonl','a') as f: f.write(json.dumps({'pid':os.getpid(),'data':data,'argv':sys.argv})+'\n')
    result='new_stu_handoff' if data.get('user_request')=='Substantial work' else 'rich_handles_message'
    print(json.dumps({'type':'assistant','message':{'model':'claude-haiku-5-5','content':[{'type':'text','text':result}]}}),flush=True)
    print(json.dumps({'type':'result','is_error':False,'result':result}),flush=True)
"#);
        profile.work_scope=Some(("northwind".into(),"thread".into()));
        profile.meetings_corpus=Some(root.join("corpus"));
        let mut classifier=RequestClassifier::new(&bin,&profile,&skills);
        let seen=profile.state.join("classification/seen.jsonl");
        until(||std::fs::read_to_string(&seen).ok().filter(|text|text.contains("warmup")));
        let mut route=|text:&str|until(|| match classifier.classify(text,"recent conversation",false,||false) {
            Ok(answer)=>Some(answer),
            Err(error) if error=="Classifier not ready"=>None,
            Err(error)=>panic!("{error}"),
        });
        assert_eq!(route("Quick question"),"rich");
        assert_eq!(route("Substantial work"),"stu");
        let rows:Vec<Value>=std::fs::read_to_string(seen).unwrap().lines().map(|line|serde_json::from_str(line).unwrap()).collect();
        assert_eq!(rows.len(),3);
        let argv=rows[0]["argv"].as_array().unwrap();
        assert!(!argv.iter().any(|arg|arg=="--append-system-prompt"));
        let standing=argv.iter().position(|arg|arg=="--system-prompt").unwrap()+1;
        assert_eq!(argv[standing],std::fs::read_to_string(profile.engine.join("app/routing.md")).unwrap());
        assert_eq!(rows[0]["data"]["warmup"],true);
        assert!(rows.iter().all(|row|row["pid"]==rows[0]["pid"]));
        assert_eq!(rows[1]["data"]["recent_conversation"],"recent conversation");
        assert_eq!(rows[2]["data"]["user_request"],"Substantial work");
        drop(classifier);
        std::fs::remove_dir_all(root).unwrap();
    }


    #[test]
    fn ready_classifier_waits_for_the_model_instead_of_expiring_the_request() {
        let (root,bin,profile,skills)=fixture(r#"
print(json.dumps({'type':'system','subtype':'init','tools':[]}),flush=True)
for line in sys.stdin:
    data=json.loads(json.loads(line)['message']['content'])
    if data.get('user_request'):
        while not os.path.exists('release-answer'):
            time.sleep(0.005) # Controlled reply barrier; the owner stops the fixture on failure.
    result='new_stu_handoff'
    print(json.dumps({'type':'assistant','message':{'model':'claude-haiku-5-5','content':[{'type':'text','text':result}]}}),flush=True)
    print(json.dumps({'type':'result','is_error':False,'result':result}),flush=True)
"#);
        let mut classifier=RequestClassifier::new(&bin,&profile,&skills);
        let release=profile.state.join("classification/release-answer");
        // Release only after forty cancellation polls while the model is still
        // answering. The verdict is receipt of its answer, not an elapsed-time
        // assertion. `until` supplies the existing fixture hang guard.
        let answer=until(|| {
            let polls=std::cell::Cell::new(0);
            match classifier.classify("Substantial work","context",false,|| {
                let count=polls.get()+1;polls.set(count);
                if count==40 {std::fs::write(&release,"ready").unwrap();}
                false
            }) {
                Ok(answer)=>Some(answer),
                Err(error) if error=="Classifier not ready"=>None,
                Err(error)=>panic!("{error}"),
            }
        });
        assert_eq!(answer,"stu");
        drop(classifier);
        std::fs::remove_dir_all(root).unwrap();
    }

}
