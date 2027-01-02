//! Direct native-session evidence and durable peer input. No provider turn lock is used.
//! Transport acceptance advances the existing cursor. An accepted handoff stays active
//! until its matching Stu report is terminal or the user's Stop is durable.
use crate::status_tools::StatusToolScope;
use serde::{Deserialize, Serialize};
use serde_json::{json, Value};
use std::io::{BufRead, BufReader, Read, Seek, SeekFrom, Write};
use std::path::{Path, PathBuf};

#[derive(Clone, Serialize, Deserialize)]
pub struct Session {
    pub session_id: String,
    pub role: String,
    pub entity_id: String,
    pub thread_id: String,
    #[serde(default)]
    pub instruction: Option<crate::ecs::UserInstruction>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub assignments_scope: Option<PathBuf>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub waiting_assignment: Option<WorkReference>,
}

fn component(text: &str) -> bool {
    !text.is_empty() && text.len() <= 128
        && text.bytes().all(|b| b.is_ascii_alphanumeric() || b == b'-' || b == b'_')
}

/// One RichPlace production uses the existing assignment's work seat. Only
/// the host derives its inbox from the app's assignment UUID.
#[derive(Debug, Clone, PartialEq, Eq)]
pub(crate) struct Production {
    pub role: String,
    pub obligation: String,
    pub seat: String,
}

pub(crate) fn production_id(role: &str) -> Option<&str> {
    let id = role.strip_prefix("stan-")?;
    (uuid::Uuid::parse_str(id).ok()?.to_string() == id).then_some(id)
}

impl Production {
    pub(crate) fn open(scope: &StatusToolScope, id: &str) -> Result<Option<Self>, String> {
        let role = format!("stan-{id}");
        production_id(&role).ok_or("Use the assignment_id on the existing handoff to Stu")?;
        let row = crate::assignment::read(&scope.state_root, &scope.entity_id, &scope.thread_id, id)
            .map_err(|error| error.to_string())?;
        if row.id != id || crate::assignment::chart::owns(&row) {
            return Err("This assignment cannot be given to Stan".into());
        }
        Ok(row.accepts_input().then_some(Self { role, obligation: row.obligation_id, seat: row.seat }))
    }
}

fn valid_role(role: &str) -> bool {
    matches!(role, "rich" | "stu") || production_id(role).is_some()
}

pub fn bind(scope_path: &Path, scope: &StatusToolScope, session: &str, role: &str, instruction: Option<crate::ecs::UserInstruction>) -> Result<(), String> {
    bind_with_assignments(scope_path,scope,session,role,instruction,None,None)
}

pub(crate) fn bind_with_assignments(scope_path: &Path, scope: &StatusToolScope, session: &str, role: &str,
    instruction: Option<crate::ecs::UserInstruction>, assignments: Option<&Path>,
    waiting_notice: Option<&Message>) -> Result<(), String> {
    if !component(session) || !valid_role(role) {
        return Err("Invalid native session binding".into());
    }
    // A waiting notice never borrows an earlier request. Taken into the person's running turn
    // it leaves that turn its own: the assignments scope is then still there (`prepare_work_turn`).
    let alone=waiting_notice.is_some() && !assignments.is_some_and(Path::exists);
    let instruction=if role != "rich" {None} else if alone {instruction}
        else {instruction.or_else(||std::fs::read(scope_path.with_extension("session.json")).ok()
        .and_then(|bytes|serde_json::from_slice::<Session>(&bytes).ok())
        .filter(|old|old.session_id==session && old.role==role && old.entity_id==scope.entity_id && old.thread_id==scope.thread_id)
        .and_then(|old|old.instruction))};
    let record = Session {session_id:session.into(), role:role.into(),
        entity_id:scope.entity_id.clone(), thread_id:scope.thread_id.clone(),instruction,
        assignments_scope:assignments.filter(|_|role=="rich").map(Path::to_path_buf),
        waiting_assignment:waiting_notice.and_then(|message|message.work.clone())};
    let text = serde_json::to_string(&record).map_err(|e|e.to_string())?;
    let folder=scope.state_root.join("evidence").join(session);
    std::fs::create_dir_all(&folder).map_err(|e|e.to_string())?;
    crate::doctrine::write_verified(&folder.join("binding.json"), &text).map_err(|e|e.to_string())?;
    crate::doctrine::write_verified(&scope_path.with_extension("session.json"), &text).map_err(|e|e.to_string())
}

fn sessions(scope: &StatusToolScope) -> Result<Vec<Session>, String> {
    let entries=match std::fs::read_dir(scope.state_root.join("evidence")) {
        Ok(entries)=>entries, Err(e) if e.kind()==std::io::ErrorKind::NotFound=>return Ok(vec![]),
        Err(e)=>return Err(e.to_string()),
    };
    let mut found=Vec::new();
    for entry in entries {
        let entry=entry.map_err(|e|e.to_string())?;
        if !entry.file_type().map_err(|e|e.to_string())?.is_dir() {continue}
        let path=entry.path().join("binding.json");
        if !path.exists() {continue}
        let record:Session=serde_json::from_slice(&std::fs::read(&path).map_err(|e|e.to_string())?).map_err(|e|e.to_string())?;
        if record.entity_id==scope.entity_id && record.thread_id==scope.thread_id
            && entry.file_name()==record.session_id.as_str() && component(&record.session_id) {
            found.push(record);
        }
    }
    found.sort_by(|a,b|a.session_id.cmp(&b.session_id));
    Ok(found)
}

/// **Where a session's record lives after it was carried to another account's folder**
/// (`native::record_on_account`): `{"transcript_path": …}` in the session's evidence folder. The
/// provider's callbacks name the first path, which is then the old account's.
pub(crate) const RECORD: &str = "record.json";

pub(crate) fn record_moved(scope: &StatusToolScope, session: &str, path: &Path) -> Result<(), String> {
    if !component(session) {return Err("Invalid native session identity".into())}
    let text=json!({"transcript_path":path}).to_string();
    crate::doctrine::write_verified(&scope.state_root.join("evidence").join(session).join(RECORD),&text).map_err(|e|e.to_string())
}

/// **A record is found wherever the shared records folder holds it** (the CEO 2026-11-01:
/// removing an account broke the chats that had run on it). The provider names the path it wrote
/// under the account the session ran on (`claude-accounts/<id>/projects/…`, a link to Account 1's
/// records folder, `claude_accounts::Accounts::share_records`); once that account is removed the
/// path is gone, and the same project and name in Account 1's records folder is the record.
pub(crate) fn native_path(scope: &StatusToolScope, session: &str) -> Result<PathBuf,String> {
    let path=named_path(scope,session)?;
    if path.exists() {return Ok(path)}
    let shared=crate::engine_profile::machine_claude_home().map(|home|home.join(crate::claude_accounts::RECORDS));
    Ok(shared.and_then(|shared|crate::claude_accounts::record_in(&path,&shared)).unwrap_or(path))
}

fn named_path(scope: &StatusToolScope, session: &str) -> Result<PathBuf,String> {
    if !component(session) {return Err("Invalid native session identity".into())}
    let record:Session=serde_json::from_slice(&std::fs::read(scope.state_root.join("evidence").join(session).join("binding.json"))
        .map_err(|e|e.to_string())?).map_err(|e|e.to_string())?;
    if record.session_id!=session || record.entity_id!=scope.entity_id || record.thread_id!=scope.thread_id {
        return Err("That native session does not belong to this company and conversation".into());
    }
    let moved=std::fs::read(scope.state_root.join("evidence").join(session).join(RECORD)).ok()
        .and_then(|bytes|serde_json::from_slice::<Value>(&bytes).ok())
        .and_then(|record|record["transcript_path"].as_str().map(PathBuf::from))
        .filter(|path|path.is_absolute() && path.file_name().is_some_and(|n|n==format!("{session}.jsonl").as_str()));
    if let Some(path)=moved {return Ok(path)}
    let file=std::fs::File::open(scope.state_root.join("evidence").join(session).join("callbacks.jsonl")).map_err(|e|e.to_string())?;
    // SessionStart is near the beginning. Do not scan an entire live transcript to locate it.
    for line in BufReader::new(file.take(1024*1024)).lines() {
        let line=line.map_err(|e|e.to_string())?;
        let Ok(record)=serde_json::from_str::<Value>(&line) else {continue};
        let Some(raw)=record.pointer("/callback/transcript_path").and_then(Value::as_str) else {continue};
        let path=PathBuf::from(raw);
        if path.is_absolute() && path.file_name().is_some_and(|n|n==format!("{session}.jsonl").as_str()) {
            return Ok(path);
        }
    }
    Err("The provider has not recorded this session's native transcript path".into())
}

pub fn call(scope: &StatusToolScope, name: &str, args: Value) -> Result<Value,String> {
    if name=="sessions" {return Ok(json!({"sessions":sessions(scope)?.into_iter().map(|s|json!({
        "session_id":s.session_id,"role":s.role,"entity_id":s.entity_id,"thread_id":s.thread_id})).collect::<Vec<_>>()}))}
    #[derive(Deserialize)]
    #[serde(deny_unknown_fields)]
    struct ReadArgs {session_id:String, worker:Option<String>, offset:Option<u64>, limit:Option<usize>}
    let args:ReadArgs=serde_json::from_value(args).map_err(|e|e.to_string())?;
    let mut path=native_path(scope,&args.session_id)?;
    if let Some(worker)=args.worker {
        if !component(&worker) {return Err("Invalid worker identity".into())}
        path=path.with_extension("").join("subagents").join(format!("agent-{worker}.jsonl"));
    }
    let mut file=std::fs::File::open(&path).map_err(|e|e.to_string())?;
    let length=file.metadata().map_err(|e|e.to_string())?.len();
    let limit=args.limit.unwrap_or(64*1024).clamp(1,128*1024);
    let offset=args.offset.unwrap_or_else(||length.saturating_sub(limit as u64)).min(length);
    file.seek(SeekFrom::Start(offset)).map_err(|e|e.to_string())?;
    let mut bytes=Vec::new();file.take(limit as u64).read_to_end(&mut bytes).map_err(|e|e.to_string())?;
    Ok(json!({"session_id":args.session_id,"path":path,"offset":offset,
        "next_offset":offset+bytes.len() as u64,"observed_length":length,
        "native_jsonl":String::from_utf8_lossy(&bytes),"partial_lines_possible":true}))
}

/// References to the existing work record, not another execution or tracking record.
#[derive(Clone, Debug, PartialEq, Eq, Serialize, Deserialize)]
pub struct WorkReference {pub assignment_id:String, pub obligation_id:String}

#[derive(Clone, Debug, PartialEq, Eq, Serialize, Deserialize)]
pub struct BridgeReference {pub connection_id:String, pub message_id:String, pub payload_digest:String, pub locator:String, #[serde(default,skip_serializing_if="Option::is_none")] pub reply_to:Option<String>}

#[derive(Clone, Serialize, Deserialize)]
pub struct Message {#[serde(default,skip_serializing_if="Option::is_none")] pub bridge:Option<BridgeReference>, #[serde(default, skip_serializing_if="std::ops::Not::not")] pub handoff:bool, pub from:String, pub text:String, #[serde(default)] pub instruction:Option<crate::ecs::UserInstruction>,
    #[serde(default,skip_serializing_if="Option::is_none")] pub work:Option<WorkReference>}

pub fn inbox(scope: &StatusToolScope, role: &str) -> Result<PathBuf,String> {
    if !component(&scope.entity_id) || !component(&scope.thread_id) || !valid_role(role) {
        return Err("Invalid conversation message scope".into())
    }
    Ok(scope.state_root.join("messages").join(&scope.entity_id).join(&scope.thread_id).join(format!("{role}.jsonl")))
}

/// The terminal handover owns this conversation's pending work until reconciliation.
pub fn terminal_handover_active(scope: &StatusToolScope) -> bool {
    let Ok(inbox) = inbox(scope, "rich") else { return true };
    let Some(folder) = inbox.parent() else { return true };
    match std::fs::symlink_metadata(folder.join("terminal-handover.json")) {
        Ok(_) => true,
        Err(error) => error.kind() != std::io::ErrorKind::NotFound,
    }
}

pub fn send(scope_path: &Path, scope: &StatusToolScope, args:Value) -> Result<Value,String> {
    #[derive(Deserialize)]
    #[serde(deny_unknown_fields)]
    struct SendArgs {
        text: String,
        place_assignment: Option<String>,
        place_control: Option<String>,
        #[serde(default)] follow_up: bool,
        #[serde(default)] result: bool,
    }
    let args:SendArgs=serde_json::from_value(args).map_err(|e|e.to_string())?;
    if args.text.trim().is_empty() || args.text.len()>128*1024 {return Err("Message must contain 1–131072 bytes".into())}
    let sender:Session=serde_json::from_slice(&std::fs::read(scope_path.with_extension("session.json")).map_err(|e|e.to_string())?).map_err(|e|e.to_string())?;
    if sender.entity_id!=scope.entity_id || sender.thread_id!=scope.thread_id {return Err("Message scope changed".into())}
    if let Some(action) = args.place_control {
        if sender.role != "rich" || args.follow_up || args.result || !matches!(action.as_str(), "pause" | "stop") {
            return Err("Only Rich can pause or stop a production at the user's request".into());
        }
        let instruction = sender.instruction.ok_or("No user request for this turn")?;
        crate::work_host::verified_instruction(&scope.state_root, &scope.entity_id, &scope.thread_id,
            &instruction.ledger_ref, &instruction.sha256)?;
        let id = args.place_assignment.as_deref().ok_or("Select the user's current RichPlace assignment")?;
        let role = format!("stan-{id}");
        production_id(&role).ok_or("Invalid production")?;
        if !inbox(scope, &role)?.metadata().is_ok_and(|meta| meta.len() > 0) {
            return Err("No RichPlace production for that assignment".into());
        }
        let row = crate::assignment::suspend_place(&scope.state_root, &scope.entity_id, &scope.thread_id,
            id, action == "pause").map_err(|e| e.to_string())?;
        let at = row.user_stop_requested_at_ms.ok_or("The production already ended")?;
        // The same inbox watcher shuts down Stan on the durable user stop.
        // No follow-up to Stan can start this assignment again.
        observe_user_stop(scope, id, &row.obligation_id, at)?;
        crate::questions::Store::new(&scope.state_root).close(
            &scope.entity_id, &scope.thread_id, Some(&row.obligation_id), &row.detail, false,
        )?;
        crate::question_work::discard(&scope.state_root, &scope.entity_id, &scope.thread_id, &row.obligation_id)?;
        return Ok(json!({"saved":true,"assignment_id":id,"obligation_id":row.obligation_id,"detail":row.detail}));
    }
    if args.place_assignment.is_some() || production_id(&sender.role).is_some() {
        let (id, from, returning) = match (sender.role.as_str(), args.place_assignment.as_deref()) {
            ("stu", Some(id)) if !args.result => (id, if args.follow_up { "stu-update" } else { "stu" }, false),
            (role, None) if !args.follow_up => (
                production_id(role).ok_or("Only Stan can return production work")?,
                if args.result { "stan-result" } else { "stan" }, true,
            ),
            _ => return Err("Only Stu can give an existing assignment to Stan. Stan replies to Stu.".into()),
        };
        let production = Production::open(scope, id)?.ok_or("That assignment is closed")?;
        if returning || args.follow_up {
            let path = inbox(scope, &production.role)?;
            if !path.is_file() || path.metadata().map_err(|e| e.to_string())?.len() == 0 {
                return Err("Stan needs the initial handoff first".into());
            }
        }
        let peer = if returning { "stu" } else { &production.role };
        let work = WorkReference { assignment_id: id.into(), obligation_id: production.obligation };
        let mut message = Message {
            bridge: None, handoff: false, from: from.into(), text: args.text,
            instruction: None, work: Some(work),
        };
        let (_, duplicate) = append_record(scope, peer, &mut message, false, None)?;
        return Ok(json!({"saved":true, "already_saved":duplicate, "assignment_id":id,
            "to":if returning { "stu" } else { "stan" }}));
    }
    if args.follow_up || args.result {return Err("That option requires a RichPlace assignment".into())}
    let peer=match sender.role.as_str() {"rich"=>"stu","stu"=>"rich",_=>return Err("Invalid sender role".into())};
    append(scope,peer,&Message {bridge:None,handoff:false,from:sender.role,text:args.text,instruction:sender.instruction,work:None})?;
    Ok(json!({"saved":true,"to":peer}))
}

/// A host observation is information, never a user instruction or a peer's authorship.
pub(crate) fn observe_stall(scope:&StatusToolScope,text:&str)->Result<(),String> {
    append(scope,"stu",&Message {bridge:None,handoff:false,from:"stall-watch".into(),text:text.into(),instruction:None,work:None})
}

/// Codex wrote a new entry in one of the user's Codex channels (`codex_watch.rs`): the engine
/// watcher's block, as written, for Stu, who acts on it. Given to Rich, he passed most of them
/// on to Stu, so each cost a turn of Rich's as well (richos-hq
/// `docs/research/2026-10-31-app-token-burn`, 1d). A host observation, like the stall watch's.
pub(crate) fn observe_codex(scope:&StatusToolScope,text:&str)->Result<(),String> {
    append(scope,"stu",&Message {bridge:None,handoff:false,from:"codex-watch".into(),text:text.into(),instruction:None,work:None})
}

pub(crate) fn observe_vision(scope:&StatusToolScope,text:String)->Result<(),String> {
    append(scope,"rich",&Message {bridge:None,handoff:false,from:"richvision".into(),text,instruction:None,work:None})
}

pub(crate) fn observe_work_status(scope:&StatusToolScope,facts:Value)->Result<(),String> {
    append(scope,"rich",&Message {bridge:None,handoff:false,from:"work-status".into(),text:facts.to_string(),instruction:None,work:None})
}

/// Verified waiting-work evidence uses the receiving conversation's ordinary inbox.
pub fn observe_waiting(scope: &StatusToolScope, facts: Value, instruction: Option<crate::ecs::UserInstruction>) -> Result<u64, String> {
    append_record(scope, "rich", &mut Message { bridge: None, handoff: false, from: "ecs-waiting".into(),
        text: facts.to_string(), instruction, work: None }, false, None).map(|(through, _)| through)
}

/// One of Stu's workers, or an automatic turn of his own, met an overload: its wait is over, or
/// its retries are used up (`work_host.rs` observe_worker, observe_automatic_turn). A host
/// observation, like the stall watch's.
pub(crate) fn observe_overload_retry(role: &str, scope:&StatusToolScope,facts:&Value)->Result<(),String> {
    append(scope,role,&Message {bridge:None,handoff:false,from:"overload-retry".into(),text:facts.to_string(),instruction:None,work:None})
}

/// Source identity is part of the existing synced inbox, including acknowledged history.
pub fn observe_channel(scope:&StatusToolScope,text:&str,bridge:BridgeReference)->Result<(u64,bool),String> {
    observe_channel_from(scope,text,bridge,"codex-watch")
}

pub(crate) fn observe_channel_from(scope:&StatusToolScope,text:&str,bridge:BridgeReference,from:&str)->Result<(u64,bool),String> {
    let result=append_record(scope,"stu",&mut Message {bridge:Some(bridge),handoff:false,from:from.into(),
        text:text.into(),instruction:None,work:None},false,None)?;
    sync_inbox_parents(scope,"stu")?;
    Ok(result)
}

fn sync_inbox_parents(scope:&StatusToolScope,role:&str)->Result<(),String> {
    let path=inbox(scope,role)?;
    let mut parent=path.parent();
    while let Some(dir)=parent.filter(|dir|dir.starts_with(&scope.state_root)) {
        std::fs::File::open(dir).and_then(|f|f.sync_all()).map_err(|e|e.to_string())?;
        if dir==scope.state_root {break} parent=dir.parent();
    }
    if let Some(parent)=scope.state_root.parent() {std::fs::File::open(parent).and_then(|f|f.sync_all()).map_err(|e|e.to_string())?;}
    Ok(())
}

// A filesystem notification can precede the writer's fsync. Bridge and waiting-work observations
// cannot reach an actor until the existing writer lock is released and the
// exact retained row/directories are synced. A busy owner never blocks others.
fn sync_observation(file:&std::fs::File,scope:&StatusToolScope,role:&str,message:&Message)->Result<(),String> {
    if message.bridge.is_none() && message.from != "ecs-waiting" {return Ok(())}
    #[cfg(unix)] {
        use std::os::fd::AsRawFd;
        // lock-busy: hold this input; the existing peer receiver retries while other chats progress.
        if unsafe {libc::flock(file.as_raw_fd(),libc::LOCK_SH|libc::LOCK_NB)}!=0 {return Err("Bridge inbox writer is busy; input remains on disk".into())}
    }
    let result=file.sync_all().map_err(|e|e.to_string()).and_then(|_|sync_inbox_parents(scope,role));
    #[cfg(unix)] {use std::os::fd::AsRawFd;unsafe {libc::flock(file.as_raw_fd(),libc::LOCK_UN);}}
    result
}

/// An inbox receipt can be retained history or belong to a pair the terminal now owns.
pub(crate) fn inactive_codex_input(scope: &StatusToolScope, message: &Message) -> Result<bool, String> {
    let Some(reference) = &message.bridge else { return Ok(false) };
    if message.from == "codex-watch" && reference.connection_id.starts_with("legacy-") &&
            (matches!(reference.message_id.as_str(), "legacy-outbox" | "legacy-tail") ||
                reference.message_id.strip_prefix("legacy-").is_some_and(|hash|
                    hash.len() == 64 && hash.bytes().all(|byte| byte.is_ascii_hexdigit()))) {
        return Ok(true);
    }
    crate::codex_bridge::ownership::retained_input_handed_to_terminal(
        Path::new(&reference.locator), &reference.connection_id, &scope.entity_id, &scope.thread_id,
    ).map_err(|error| format!("Codex inbox ownership unavailable ({:?})", error.kind()))
}

/// Stu's Claude account is being switched (`account_switch`: something of his still runs on the
/// account being left) or he has been moved to it (`account_moved`) (`work_host.rs`
/// move_to_account_in_use). A host observation, like the overload retry's.
pub(crate) fn observe_account_switch(role: &str, scope:&StatusToolScope,facts:&Value)->Result<(),String> {
    append(scope,role,&Message {bridge:None,handoff:false,from:"account-switch".into(),text:facts.to_string(),instruction:None,work:None})
}

pub(crate) fn observe_fable_switch(role: &str, scope: &StatusToolScope, facts: &Value) -> Result<(), String> {
    append(scope, role, &Message {
        bridge: None, handoff: false, from: "fable-quota".into(),
        text: facts.to_string(), instruction: None, work: None,
    })
}

/// The reload after Stu's turn registered a changed team (`work_host.rs` run_message): one
/// more turn for him, so the work he left for it goes on. A host observation, like the others.
pub(crate) fn observe_team_reloaded(role: &str, scope: &StatusToolScope) -> Result<u64, String> {
    let mut message = Message { bridge: None, handoff: false, from: "team-reload".into(),
        text: json!({"event":"team_reloaded"}).to_string(), instruction: None, work: None };
    append_record(scope, role, &mut message, false, None).map(|(through, _)| through)
}

pub(crate) fn observe_user_stop(scope:&StatusToolScope,assignment:&str,obligation:&str,at:u64)->Result<(),String> {
    append(scope,"stu",&Message {bridge:None,handoff:false,from:"user-control".into(),text:json!({"event":"user_stop",
        "assignment_id":assignment,"obligation_id":obligation,"requested_at_ms":at}).to_string(),instruction:None,work:None})
}

/// Execution ownership is recorded in the existing inbox, using the original ledger reference.
pub fn delegate(scope_path:&Path,scope:&StatusToolScope,args:Value)->Result<Value,String> {
    delegate_with(scope_path,scope,args,&crate::assignment_tools::EcsObligations)
}

pub(crate) fn delegate_with(scope_path:&Path,scope:&StatusToolScope,args:Value,
    opener:&dyn crate::assignment_tools::ObligationOpener)->Result<Value,String> {
    if terminal_handover_active(scope) { return Err("The terminal owns this conversation's work until handover completes".into()); }
    #[derive(Deserialize)]
    #[serde(deny_unknown_fields)]
    struct Args {text:String}
    let args:Args=serde_json::from_value(args).map_err(|e|e.to_string())?;
    if args.text.trim().is_empty() || args.text.len()>128*1024 {return Err("Handoff must contain 1–131072 bytes".into())}
    let sender:Session=serde_json::from_slice(&std::fs::read(scope_path.with_extension("session.json")).map_err(|e|e.to_string())?).map_err(|e|e.to_string())?;
    if sender.role!="rich" || sender.entity_id!=scope.entity_id || sender.thread_id!=scope.thread_id {return Err("Only this conversation's Rich can hand work to Stu".into())}
    let mut instruction=sender.instruction.ok_or("No original user request is bound to this turn")?;
    let text=crate::work_host::verified_instruction(&scope.state_root,&scope.entity_id,&scope.thread_id,&instruction.ledger_ref,&instruction.sha256).map_err(str::to_string)?;
    instruction=crate::ecs::UserInstruction::with_text(instruction.ledger_ref,instruction.sha256,Some(&text));
    let mut message=Message {bridge:None,handoff:true,from:"rich".into(),text:args.text,
        instruction:Some(instruction),work:sender.waiting_assignment};
    let (through,already_saved)=append_record(scope,"stu",&mut message,true,Some((sender.assignments_scope.as_deref(),opener)))?;
    Ok(json!({"saved":true,"to":"stu","through":through,"already_saved":already_saved,
        "work":message.work,"instruction_ledger_ref":message.instruction.unwrap().ledger_ref}))
}

pub fn saved_handoff(scope:&StatusToolScope,instruction:&crate::ecs::UserInstruction)->Result<Option<(Message,u64)>,String> {
    let path=inbox(scope,"stu")?;
    let file=match read_inbox(&path) {Ok(file)=>file,Err(e) if e.kind()==std::io::ErrorKind::NotFound=>return Ok(None),Err(e)=>return Err(e.to_string())};
    find_handoff(&mut BufReader::new(file),instruction,None)
}

fn find_handoff(reader:&mut impl BufRead,instruction:&crate::ecs::UserInstruction,
    work: Option<&WorkReference>)->Result<Option<(Message,u64)>,String> {
    find_record(reader,|message| {
        if !message.handoff || message.instruction.as_ref().is_none_or(|i|i.ledger_ref!=instruction.ledger_ref)
            || work.is_some_and(|work| message.work.as_ref()!=Some(work)) {return Ok(false)}
        if message.instruction.as_ref().unwrap().sha256!=instruction.sha256 {return Err("Saved handoff disagrees with the original request".into())}
        Ok(true)
    })
}

fn reported_input(message: &Message) -> Option<(&str, String)> {
    let expected = match message.from.as_str() {
        "work-status" => "upstream_turn",
        "ecs-waiting" => "waiting_condition",
        _ => return None,
    };
    let facts: Value = serde_json::from_str(&message.text).ok()?;
    if facts["event"] != expected { return None; }
    Some((expected, facts["input_id"].as_str()?.to_owned()))
}

fn find_record(reader:&mut impl BufRead,mut matches:impl FnMut(&Message)->Result<bool,String>)->Result<Option<(Message,u64)>,String> {
    let mut through=0;
    loop {
        let mut line=String::new();
        let count=reader.take(256*1024+1).read_line(&mut line).map_err(|e|e.to_string())?;
        if count>256*1024 {return Err("Saved peer input exceeds its frame limit".into())}
        if count==0 || !line.ends_with('\n') {return Ok(None)}
        through+=count as u64;
        let message:Message=serde_json::from_str(&line).map_err(|e|e.to_string())?;
        if matches(&message)? {return Ok(Some((message,through)))}
    }
}

fn append(scope:&StatusToolScope,role:&str,message:&Message)->Result<(),String> {
    append_record(scope,role,&mut message.clone(),false,None).map(|_|())
}

fn read_inbox(path:&Path)->std::io::Result<std::fs::File> {
    let mut options=std::fs::OpenOptions::new();options.read(true);
    #[cfg(unix)] {use std::os::unix::fs::OpenOptionsExt;options.custom_flags(libc::O_NOFOLLOW|libc::O_NONBLOCK);}
    let file=options.open(path)?;
    if !file.metadata()?.is_file(){return Err(std::io::Error::other("Peer inbox is not an ordinary file"))}
    Ok(file)
}

struct InboxLock(std::fs::File);

impl Drop for InboxLock {
    fn drop(&mut self) {
        #[cfg(unix)]
        {
            use std::os::fd::AsRawFd;
            // A child between fork and exec can still hold a copy of our descriptor.
            let _unlocked = unsafe { libc::flock(self.0.as_raw_fd(), libc::LOCK_UN) };
        }
    }
}

enum InboxAdmission {
    Wait,
    Defer,
    BridgeReport,
}

fn locked_inbox(scope:&StatusToolScope,role:&str,admission:InboxAdmission)->Result<InboxLock,String> {
    let path=inbox(scope,role)?;
    if !path.exists() && path.with_extension("cursor").exists() {return Err("Saved peer inbox is unavailable; restore its original history".into())}
    std::fs::create_dir_all(path.parent().unwrap()).map_err(|e|e.to_string())?;
    let mut options=std::fs::OpenOptions::new();options.create(true).append(true).read(true);
    #[cfg(unix)] {use std::os::unix::fs::OpenOptionsExt;options.custom_flags(libc::O_NOFOLLOW|libc::O_NONBLOCK);}
    let file=options.open(&path).map_err(|e|e.to_string())?;
    if !file.metadata().map_err(|e|e.to_string())?.is_file(){return Err("Peer inbox is not an ordinary file".into())}
    #[cfg(unix)]
    {
        use std::os::fd::AsRawFd;
        match admission {
            InboxAdmission::BridgeReport => crate::codex_bridge::lock_for_report(
                &file, "Codex report inbox is busy; report remains saved",
            ).map_err(|e| e.to_string())?,
            InboxAdmission::Wait | InboxAdmission::Defer => {
                // lock-busy: first-read reconciliation retries at the receiver cadence.
                let flags = libc::LOCK_EX | if matches!(admission, InboxAdmission::Defer) { libc::LOCK_NB } else { 0 };
                if unsafe { libc::flock(file.as_raw_fd(), flags) } != 0 {
                    return Err(std::io::Error::last_os_error().to_string());
                }
            }
        }
    }
    Ok(InboxLock(file))
}

pub(crate) fn work_reference(scope:&StatusToolScope,message:&Message)->Result<Option<WorkReference>,String> {
    let Some(instruction)=message.instruction.as_ref().filter(|_|message.handoff) else {return Ok(None)};
    if let Some(reference)=message.work.as_ref() {
        let row=crate::assignment::read(&scope.state_root,&scope.entity_id,&scope.thread_id,
            &reference.assignment_id).map_err(|e|e.to_string())?;
        if crate::assignment::chart::owns(&row) {return Err("RichOS is handling this chart request directly.".into())}
        if row.obligation_id!=reference.obligation_id || row.instruction_ledger_ref!=instruction.ledger_ref
            || row.instruction_sha256!=instruction.sha256 {
            return Err("The handoff's work record disagrees with its original request".into());
        }
        return Ok(Some(reference.clone()));
    }
    let matches:Vec<_>=crate::assignment::read_all(&scope.state_root,&scope.entity_id,&scope.thread_id)
        .map_err(|e|e.to_string())?.into_iter().filter(|r|r.instruction_ledger_ref==instruction.ledger_ref
            && r.instruction_sha256==instruction.sha256).collect();
    if matches.iter().any(crate::assignment::chart::owns) {return Err("RichOS is handling this chart request directly.".into())}
    if matches.len()>1 {return Err("This request has more than one operational record; inspect it before continuing".into())}
    Ok(matches.first().map(|r|WorkReference {assignment_id:r.id.clone(),obligation_id:r.obligation_id.clone()}))
}

fn record_handoff(scope:&StatusToolScope,message:&mut Message,path:Option<&Path>,
    opener:&dyn crate::assignment_tools::ObligationOpener)->Result<(),String> {
    if let Some(work)=work_reference(scope,message)? {message.work=Some(work);return Ok(())}
    let instruction=message.instruction.as_ref().ok_or("Handoff has no original request")?;
    let text=crate::work_host::verified_instruction(&scope.state_root,&scope.entity_id,&scope.thread_id,
        &instruction.ledger_ref,&instruction.sha256).map_err(str::to_string)?;
    let path=path.ok_or("The handoff has no assignment recording context")?;
    let recording=crate::assignment_tools::read_scope(path)?;
    if recording.state_root!=scope.state_root || recording.entity_id!=scope.entity_id || recording.thread_id!=scope.thread_id
        || recording.instruction_ledger_ref!=instruction.ledger_ref || recording.instruction_sha256!=instruction.sha256 {
        return Err("The assignment recording context does not match the original request".into())
    }
    // The row describes the user's request; the full authored handoff remains in this inbox.
    let facts=crate::assignment_tools::call_with(path,crate::assignment_tools::RECORD_TOOL_NAME,json!({"assignment":text}),opener)?;
    message.work=Some(WorkReference {
        assignment_id:facts["assignment_id"].as_str().ok_or("No assignment was recorded")?.into(),
        obligation_id:facts["obligation_id"].as_str().ok_or("No work obligation was recorded")?.into()});
    Ok(())
}

/// Upgrade a pending older handoff using the same inbox lock and existing register.
pub(crate) fn record_pending_handoff(scope:&StatusToolScope,message:&mut Message,path:&Path)->Result<(),String> {
    let _lock=locked_inbox(scope,"stu",InboxAdmission::Wait)?;
    record_handoff(scope,message,Some(path),&crate::assignment_tools::EcsObligations)
}

fn append_record(scope:&StatusToolScope,role:&str,message:&mut Message,unique:bool,
    recording:Option<(Option<&Path>,&dyn crate::assignment_tools::ObligationOpener)>)->Result<(u64,bool),String> {
    let admission = if message.bridge.is_some() { InboxAdmission::BridgeReport } else { InboxAdmission::Wait };
    let lock = locked_inbox(scope, role, admission)?;
    let mut file=&lock.0;
    let mut record=serde_json::to_vec(message).map_err(|e|e.to_string())?;record.push(b'\n');
    if record.len()>256*1024 {return Err("Encoded message exceeds the input frame limit".into())}
    let length=file.metadata().map_err(|e|e.to_string())?.len();
    if length>0 {
        let start=length.saturating_sub(256*1024);
        file.seek(SeekFrom::Start(start)).map_err(|e|e.to_string())?;
        let mut tail=Vec::new();file.read_to_end(&mut tail).map_err(|e|e.to_string())?;
        if tail.last()!=Some(&b'\n') {
            let complete=tail.iter().rposition(|b|*b==b'\n').map(|n|start+n as u64+1).unwrap_or(0);
            if complete==0 && start>0 {return Err("Incomplete message exceeds the frame limit".into())}
            file.set_len(complete).map_err(|e|e.to_string())?;
        }
    }
    // One commission per job. Deduplicate a replay of the same result,
    // but let Stan return a correction while Stu still has the job open.
    if message.work.is_some() && (production_id(role).is_some() && message.from == "stu"
        || role == "stu" && message.from == "stan-result") {
        file.seek(SeekFrom::Start(0)).map_err(|e|e.to_string())?;
        if let Some((_, through)) = find_record(&mut BufReader::new(&mut file), |saved| {
            Ok(saved.from == message.from && saved.work == message.work
                && (message.from != "stan-result" || saved.text == message.text))
        })? {
            file.sync_all().map_err(|e|e.to_string())?;
            return Ok((through, true));
        }
    }
    if let Some(reference)=message.bridge.as_ref() {
        file.seek(SeekFrom::Start(0)).map_err(|e|e.to_string())?;
        if let Some((saved,through))=find_record(&mut BufReader::new(&mut file),|saved|Ok(saved.bridge.as_ref()
            .is_some_and(|r|r.connection_id==reference.connection_id && r.message_id==reference.message_id)))? {
            if saved.bridge.as_ref()!=Some(reference) || saved.text!=message.text || saved.from!=message.from {
                return Err("Channel message ID conflicts with its saved inbox receipt".into())
            }
            file.sync_all().map_err(|e|e.to_string())?;
            return Ok((through,true))
        }
    }
    // Retries and restarts report one failed logical input, using the inbox itself.
    // Scan acknowledged records too: Rich having read a failure cannot make it new.
    if let Some(input)=reported_input(message) {
        file.seek(SeekFrom::Start(0)).map_err(|e|e.to_string())?;
        if let Some((_,through))=find_record(&mut BufReader::new(&mut file),|saved|Ok(reported_input(saved).as_ref()==Some(&input)))? {
            return Ok((through,true))
        }
    }
    if unique {
        file.seek(SeekFrom::Start(0)).map_err(|e|e.to_string())?;
        if let Some((mut saved,through))=find_handoff(&mut BufReader::new(&mut file),message.instruction.as_ref().ok_or("Handoff has no request")?,message.work.as_ref())? {
            if let Some((path,opener))=recording {record_handoff(scope,&mut saved,path,opener)?;}
            message.work=saved.work;
            file.sync_all().map_err(|e|e.to_string())?;return Ok((through,true))
        }
    }
    if let Some((path,opener))=recording {record_handoff(scope,message,path,opener)?;}
    let mut record=serde_json::to_vec(message).map_err(|e|e.to_string())?;record.push(b'\n');
    if record.len()>256*1024 {return Err("Encoded message exceeds the input frame limit".into())}
    #[cfg(test)] if message.bridge.is_some() {crate::codex_bridge::crash_boundary("before-inbox-write");}
    file.write_all(&record).map_err(|e|e.to_string())?;
    #[cfg(test)] if message.bridge.is_some() {crate::codex_bridge::crash_boundary("before-inbox-sync");}
    file.sync_all().map_err(|e|e.to_string())?;
    #[cfg(test)] if message.bridge.is_some() {crate::codex_bridge::crash_boundary("after-inbox-sync");}
    Ok((file.metadata().map_err(|e|e.to_string())?.len(),false))
}

/// The cursor is acknowledged only after the receiving path durably accepts the record.
pub fn pending(scope: &StatusToolScope, role: &str) -> Result<Option<(Message,u64)>,String> {
    pending_after(scope,role,0)
}

/// Read an existing inbox record by its bounded frame offset, independent of history.
fn input_at(path:&Path,through:u64)->Result<Message,String> {
    let mut file=read_inbox(path).map_err(|e|e.to_string())?;
    if through==0 || through>file.metadata().map_err(|e|e.to_string())?.len(){return Err("Unfinished input no longer matches its durable inbox".into())}
    let start=through.saturating_sub(256*1024+1);file.seek(SeekFrom::Start(start)).map_err(|e|e.to_string())?;
    let mut bytes=Vec::new();file.take(through-start).read_to_end(&mut bytes).map_err(|e|e.to_string())?;
    if bytes.last()!=Some(&b'\n'){return Err("Unfinished input is not a complete durable record".into())}
    let end=bytes.len()-1;let from=bytes[..end].iter().rposition(|b|*b==b'\n').map_or(0,|n|n+1);
    if from==0 && start>0{return Err("Unfinished input exceeds the existing frame limit".into())}
    serde_json::from_slice(&bytes[from..end]).map_err(|e|e.to_string())
}

/// The saved input at `through`: a handoff whose screen wait has ended (`work_host.rs`,
/// `held_for_screen`) is delivered from its own place in the inbox.
pub(crate) fn saved_input(scope:&StatusToolScope,role:&str,through:u64)->Result<Message,String> {
    input_at(&inbox(scope,role)?,through)
}

/// Only the matching Stu-authored terminal report or durable user Stop ends a handoff.
fn handoff_finished(scope:&StatusToolScope,message:&Message)->Result<bool,String> {
    if !message.handoff{return Ok(true)}
    let reference=match &message.work {Some(work)=>Some(work.clone()),None=>work_reference(scope,message)?};
    let Some(work)=reference else{return Ok(false)};
    let record=crate::assignment::read(&scope.state_root,&scope.entity_id,&scope.thread_id,&work.assignment_id).map_err(|e|e.to_string())?;
    if record.obligation_id!=work.obligation_id || message.instruction.as_ref().is_some_and(|i|record.instruction_ledger_ref!=i.ledger_ref || record.instruction_sha256!=i.sha256){return Err("The handoff's terminal report belongs to a different request".into())}
    Ok(record.user_stop_requested_at_ms.is_some() || matches!(record.reported_state(),Some(crate::assignment::AssignmentState::Settled|crate::assignment::AssignmentState::Failed)))
}

/// Older builds consumed handoffs when a native turn ended, even with work unfinished.
/// Repair their existing receipts once from the canonical inbox, never from a dispatcher.
fn retain_legacy_handoffs(scope:&StatusToolScope)->Result<(),String> {
    let path=inbox(scope,"stu")?;
    update_cursor_with_lock(scope,"stu",true,|cursor| {
        if cursor["handoffs_retained"]==true {return Ok(())}
        let mut reader=BufReader::new(read_inbox(&path).map_err(|e|e.to_string())?);
        let mut through=0;
        while let Some((message,length))=find_record(&mut reader,|_|Ok(true))? {
            through+=length;
            let accepted=through<=cursor["through"].as_u64().unwrap() || cursor["accepted"].get(through.to_string()).is_some();
            if accepted && message.handoff && !handoff_finished(scope,&message)? {
                let input=format!("peer:{through}");
                if cursor["active"].get(&input).is_none() {
                    cursor["active"][&input]=json!({"input":input,"session_id":null});
                }
            }
        }
        cursor["handoffs_retained"]=json!(true);
        Ok(())
    })
}

/// Read unfinished input in durable order after this receiver's current scan position.
pub fn pending_after(scope:&StatusToolScope,role:&str,after:u64)->Result<Option<(Message,u64)>,String> {
    pending_after_with_held(scope, role, after, |_| {})
}

/// Tell the live receiver which rows it bypasses so its session can revisit them after
/// handling later input. The durable cursor still retains every unaccepted row.
pub(crate) fn pending_after_with_held(scope: &StatusToolScope, role: &str, after: u64,
    mut hold_ownership: impl FnMut(u64),
) -> Result<Option<(Message, u64)>, String> {
    let path=inbox(scope,role)?;let mut cursor=cursor_state(&path)?;
    if role=="stu" && cursor["handoffs_retained"]!=true && path.is_file() {
        retain_legacy_handoffs(scope)?;
        cursor=cursor_state(&path)?;
    }
    let accepted=cursor["through"].as_u64().unwrap();let mut unfinished=None;let mut retired=false;
    let mut deferred = None;
    for input in cursor["active"].as_object().unwrap().keys() {
        let Some(offset)=input.strip_prefix("peer:") else{continue};
        let offset=offset.parse::<u64>().map_err(|_|"Invalid unfinished input identity")?;
        if role=="stu" {
            let message=input_at(&path,offset)?;
            let inactive = match inactive_codex_input(scope, &message) {
                Ok(inactive) => inactive,
                Err(error) => {
                    hold_ownership(offset);
                    deferred.get_or_insert(error);
                    continue;
                }
            };
            if inactive || (message.handoff && handoff_finished(scope,&message)?) {
                acknowledge(scope,role,offset)?;retired=true;continue
            }
        }
        if offset<=accepted && offset>after{unfinished=Some(unfinished.map_or(offset,|old:u64|old.min(offset)));}
    }
    if retired {cursor=cursor_state(&path)?;}
    let accepted=cursor["through"].as_u64().unwrap();
    if let Some(through)=unfinished {
        if accepted>std::fs::metadata(&path).map_err(|e|e.to_string())?.len(){return Err("Message input is shorter than its saved cursor".into())}
        return Ok(Some((input_at(&path,through)?,through)))
    }
    let mut file=match read_inbox(&path){Ok(f)=>f,Err(e) if e.kind()==std::io::ErrorKind::NotFound=>return Ok(None),Err(e)=>return Err(e.to_string())};
    let mut through=accepted.max(after);
    if through>file.metadata().map_err(|e|e.to_string())?.len(){return Err("Message input is shorter than its saved cursor".into())}
    file.seek(SeekFrom::Start(through)).map_err(|e|e.to_string())?;let mut reader=BufReader::new(file);
    loop {
        let mut line=String::new();let count=(&mut reader).take(256*1024+1).read_line(&mut line).map_err(|e|e.to_string())?;
        if count>256*1024{return Err("Saved peer input exceeds its frame limit".into())}
        if count==0 || !line.ends_with('\n'){return deferred.map_or(Ok(None), Err)}through+=count as u64;
        if cursor["accepted"].get(through.to_string()).is_some() && cursor["active"].get(format!("peer:{through}")).is_none(){continue}
        let message:Message=serde_json::from_str(&line).map_err(|e|e.to_string())?;
        sync_observation(reader.get_ref(),scope,role,&message)?;
        if role=="stu" {
            let inactive = match inactive_codex_input(scope, &message) {
                Ok(inactive) => inactive,
                Err(error) => {
                    // Keep the durable cursor and any attempt for this row. A later row
                    // can be acknowledged independently while ownership is unavailable.
                    hold_ownership(through);
                    deferred.get_or_insert(error);
                    continue;
                }
            };
            if inactive || (message.handoff && handoff_finished(scope,&message)?) {
                acknowledge(scope,role,through)?;continue
            }
        }
        return Ok(Some((message,through)))
    }
}

/// **Saved input this role has not yet been given** (P0, 2026-10-28): a record past the cursor
/// that no delivery has accepted, other than a handoff whose job has already ended. An
/// accepted handoff whose job is still open is NOT here: it was given, and its job stays open
/// on its own record (`pending_after` still hands it back after a restart, as a reconciliation).
/// A pure read: unlike `pending_after`, it never acknowledges anything.
pub(crate) fn undelivered(scope:&StatusToolScope,role:&str)->Result<bool,String> {
    undelivered_where(scope,role,&|_|true)
}

/// [`undelivered`], counting only the rows `counts` (given each row's end) says count: the one
/// rule's held input is not work that runs (`WorkHost::peer_work_pending`).
pub(crate) fn undelivered_where(scope:&StatusToolScope,role:&str,counts:&dyn Fn(u64)->bool)->Result<bool,String> {
    undelivered_matching(scope, role, &|end, _| counts(end))
}

/// The worker names at the heads of the session monitor's notices. A user or
/// another peer quoting the same text cannot make an assignment look active.
pub(crate) fn monitored_workers(message: &Message) -> impl Iterator<Item=&str> {
    message.text.lines().filter(|_| message.from == "stall-watch").filter_map(|line| {
        let mut words = line.split_whitespace();
        words.next()?.strip_prefix('[')?.strip_suffix(']')?;
        words.next()?.strip_suffix(':')
    }).take(128)
}

pub(crate) fn notice_waiting(scope: &StatusToolScope, name: &str) -> bool {
    undelivered_matching(scope, "stu", &|_, message|
        monitored_workers(message).any(|worker| worker == name)).unwrap_or(false)
}

fn undelivered_matching(scope: &StatusToolScope, role: &str, counts: &dyn Fn(u64, &Message) -> bool) -> Result<bool,String> {
    let path=inbox(scope,role)?;let cursor=cursor_state(&path)?;
    let mut file=match read_inbox(&path){Ok(f)=>f,Err(e) if e.kind()==std::io::ErrorKind::NotFound=>return Ok(false),Err(e)=>return Err(e.to_string())};
    let mut through=cursor["through"].as_u64().unwrap();
    if through>file.metadata().map_err(|e|e.to_string())?.len(){return Err("Message input is shorter than its saved cursor".into())}
    file.seek(SeekFrom::Start(through)).map_err(|e|e.to_string())?;let mut reader=BufReader::new(file);
    let mut deferred = None;
    loop {
        let mut line=String::new();let count=(&mut reader).take(256*1024+1).read_line(&mut line).map_err(|e|e.to_string())?;
        if count>256*1024{return Err("Saved peer input exceeds its frame limit".into())}
        if count==0 || !line.ends_with('\n'){return deferred.map_or(Ok(false), Err)}through+=count as u64;
        if cursor["accepted"].get(through.to_string()).is_some(){continue}
        let message:Message=serde_json::from_str(&line).map_err(|e|e.to_string())?;
        if !counts(through, &message) {continue}
        if role=="stu" {
            match inactive_codex_input(scope, &message) {
                Ok(inactive) if inactive || (message.handoff && handoff_finished(scope,&message)?) => continue,
                Ok(_) => {}
                Err(error) => {
                    deferred.get_or_insert(error);
                    continue;
                }
            }
        }
        return Ok(true)
    }
}

/// **Open handoffs a session of Stu's already holds in its own record** (CEO, 2026-11-01, richos-hq
/// `docs/audits/2026-11-01-app-start` finding A: at every start of the app Stu was handed the same
/// six handoffs from 10-28/29 again, because what a session was given was remembered only until
/// the app quit, `work_host::Inner::delivered`). Each one is returned with the session its cursor
/// entry names (`begin_attempt`, the session it was given to) when that session's native record
/// ([`native_path`], the file Claude Code resumes) contains the same message: Claude Code wrote
/// it there because the session received it. A record that cannot be read proves nothing, so
/// its handoffs are not returned and are given once, as before. A found one is marked on its
/// entry (`received`), so a later start reads the mark rather than the whole record again; the
/// next `begin_attempt` (a delivery to a session) replaces the entry and the mark with it.
///
/// **An entry that names no session** is one an older build's receipt was repaired into
/// (`retain_legacy_handoffs`, run here first so the repair never comes after this read): it
/// was given to Stu's saved session, so it is checked against that session's record
/// ([`saved_stu_session`]), and a found one is marked with that session as well as `received`
/// (review rv-20261101T181827Z-aee06997-e9c7: an upgrade from those cursors re-sent it once).
pub(crate) fn received_handoffs(scope:&StatusToolScope)->Result<Vec<(u64,String)>,String> {
    let path=inbox(scope,"stu")?;let mut cursor=cursor_state(&path)?;
    if cursor["handoffs_retained"]!=true && path.is_file() {
        retain_legacy_handoffs(scope)?;
        cursor=cursor_state(&path)?;
    }
    let mut received=Vec::new();
    let mut wanted:std::collections::HashMap<String,Vec<(u64,Message)>>=Default::default();
    let mut saved:Option<Option<String>>=None;
    for (input,entry) in cursor["active"].as_object().unwrap() {
        let Some(offset)=input.strip_prefix("peer:").and_then(|offset|offset.parse::<u64>().ok()) else {continue};
        let session=match entry["session_id"].as_str() {
            Some(session)=>Some(session.to_string()).filter(|session|component(session)),
            None if entry["session_id"].is_null()=>saved.get_or_insert_with(||saved_stu_session(scope)).clone(),
            None=>None,
        };
        let Some(session)=session else {continue};
        if entry["received"]==true {received.push((offset,session));continue}
        let message=input_at(&path,offset)?;
        if message.handoff {wanted.entry(session.to_string()).or_default().push((offset,message));}
    }
    for (session,messages) in wanted {
        let Ok(record)=native_path(scope,&session) else {continue};
        let found=match record_holds(&record,&messages) {
            Ok(found)=>found,
            Err(error)=>{eprintln!("[richos] Stu's record {} could not be read: {error}",record.display());continue}
        };
        for offset in found {
            let input=format!("peer:{offset}");
            update_cursor(scope,"stu",|cursor| {
                let Some(entry)=cursor["active"].get_mut(&input) else {return Ok(())};
                if entry["session_id"]==session.as_str() || entry["session_id"].is_null() {
                    entry["session_id"]=json!(session);
                    entry["received"]=json!(true);
                }
                Ok(())
            })?;
            received.push((offset,session.clone()));
        }
    }
    Ok(received)
}

/// **Stu's saved session on this conversation, as the app's own files say**: of the sessions
/// bound to it as Stu ([`sessions`]), the one whose binding was written last, since every lease
/// writes its session's binding when it starts (`bind`) and the next lease resumes the session
/// the last one ran (`native::native_resume`). `None` when there is none or it cannot be read.
fn saved_stu_session(scope:&StatusToolScope)->Option<String> {
    let written=|session:&str| std::fs::metadata(scope.state_root.join("evidence").join(session).join("binding.json"))
        .and_then(|meta|meta.modified()).ok();
    sessions(scope).ok()?.into_iter().filter(|record|record.role=="stu")
        .filter_map(|record|Some((written(&record.session_id)?,record.session_id)))
        .max().map(|(_,session)|session)
}

/// The inbox offsets of `messages` whose message is a user turn in the native record at `record`.
/// The app sends each one as the text of a user message (`work_host`, `run_message`), with
/// `previous_delivery_attempt` and `work` added; neither is part of what was asked, so the
/// sender, the text, the handoff mark and the user's instruction are what is compared.
fn record_holds(record:&Path,messages:&[(u64,Message)])->std::io::Result<std::collections::HashSet<u64>> {
    let same=|a:&Message,b:&Message| a.handoff==b.handoff && a.from==b.from && a.text==b.text
        && a.instruction.as_ref().map(|i|(&i.ledger_ref,&i.sha256))==b.instruction.as_ref().map(|i|(&i.ledger_ref,&i.sha256));
    let mut found=std::collections::HashSet::new();
    for line in BufReader::new(std::fs::File::open(record)?).split(b'\n') {
        let line=line?;
        // A cheap pass over the record's other rows; spacing is the writer's, so only the word.
        if !String::from_utf8_lossy(&line).contains("\"user\"") {continue}
        let Ok(row)=serde_json::from_slice::<Value>(&line) else {continue};
        if row["type"]!="user" {continue}
        let texts:Vec<&str>=match &row["message"]["content"] {
            Value::String(text)=>vec![text.as_str()],
            Value::Array(parts)=>parts.iter().filter(|part|part["type"]=="text").filter_map(|part|part["text"].as_str()).collect(),
            _=>continue,
        };
        for text in texts {
            let Ok(given)=serde_json::from_str::<Message>(text) else {continue};
            found.extend(messages.iter().filter(|(_,message)|same(message,&given)).map(|(offset,_)|*offset));
        }
        if found.len()==messages.len() {break}
    }
    Ok(found)
}

/// **Stu's inboxes as far as the update gate poll has read them** (Tom's review of P0, follow-up
/// 2: every five-second poll re-scanned the inbox from its start for each open record, 232 KB
/// measured, and nothing prunes it). An inbox only grows, record by record (`append_record`;
/// its one truncation drops an incomplete last line, which this never reads past), so a poll
/// reads only the records appended since the last one. A different file at the path, or one
/// shorter than what was read, is read again from its start.
#[derive(Default)]
pub(crate) struct HandoffIndex {
    inboxes:std::collections::HashMap<PathBuf,ScannedInbox>,
    /// Inbox bytes read since this index was made: what the polls have cost.
    read_bytes:u64,
}

#[derive(Default)]
struct ScannedInbox {
    inode:u64,
    /// The end of the last complete record read.
    through:u64,
    /// The first handoff saved for each request (`ledger_ref`): its digest and where it ends.
    handoffs:std::collections::HashMap<String,(String,u64)>,
    /// The record that could not be read. Nothing after it is read, as in [`find_record`].
    failed:Option<String>,
}

impl HandoffIndex {
    #[cfg(test)]
    pub(crate) fn read_bytes(&self)->u64 {self.read_bytes}

    /// **Was the saved handoff for this request given to Stu?** Accepted by his cursor, which
    /// happens only once a delivery reached a turn of his (`acknowledge`, `accept_live_handoff`).
    /// `false` when no handoff for it is saved at all. The same answer as reading the inbox from
    /// its start ([`saved_handoff`]), including its refusals.
    pub(crate) fn given(&mut self,scope:&StatusToolScope,instruction:&crate::ecs::UserInstruction)->Result<bool,String> {
        let path=inbox(scope,"stu")?;
        let Some(through)=self.saved(&path,instruction)? else {return Ok(false)};
        let cursor=cursor_state(&path)?;
        Ok(through<=cursor["through"].as_u64().unwrap() || cursor["accepted"].get(through.to_string()).is_some())
    }

    fn saved(&mut self,path:&Path,instruction:&crate::ecs::UserInstruction)->Result<Option<u64>,String> {
        let file=match read_inbox(path) {
            Ok(file)=>file,
            Err(e) if e.kind()==std::io::ErrorKind::NotFound=>{self.inboxes.remove(path);return Ok(None)}
            Err(e)=>return Err(e.to_string()),
        };
        let meta=file.metadata().map_err(|e|e.to_string())?;
        #[cfg(unix)]
        let inode=std::os::unix::fs::MetadataExt::ino(&meta);
        #[cfg(not(unix))]
        let inode=0;
        let scanned=self.inboxes.entry(path.to_path_buf()).or_default();
        if scanned.inode!=inode || meta.len()<scanned.through {
            *scanned=ScannedInbox{inode,..Default::default()};
        }
        if scanned.failed.is_none() && meta.len()>scanned.through {
            let mut reader=BufReader::new(file);
            reader.seek(SeekFrom::Start(scanned.through)).map_err(|e|e.to_string())?;
            loop {
                let mut line=String::new();
                let count=match (&mut reader).take(256*1024+1).read_line(&mut line) {
                    Ok(count)=>count,
                    Err(e)=>{scanned.failed=Some(e.to_string());break}
                };
                self.read_bytes+=count as u64;
                if count>256*1024 {scanned.failed=Some("Saved peer input exceeds its frame limit".into());break}
                if count==0 || !line.ends_with('\n') {break}
                let message:Message=match serde_json::from_str(&line) {
                    Ok(message)=>message,
                    Err(e)=>{scanned.failed=Some(e.to_string());break}
                };
                scanned.through+=count as u64;
                if let Some(saved)=message.instruction.filter(|_|message.handoff) {
                    scanned.handoffs.entry(saved.ledger_ref).or_insert((saved.sha256,scanned.through));
                }
            }
        }
        match scanned.handoffs.get(&instruction.ledger_ref) {
            Some((sha256,_)) if *sha256!=instruction.sha256=>Err("Saved handoff disagrees with the original request".into()),
            Some((_,through))=>Ok(Some(*through)),
            None=>match &scanned.failed {Some(failed)=>Err(failed.clone()),None=>Ok(None)},
        }
    }
}

pub fn acknowledge(scope:&StatusToolScope,role:&str,through:u64)->Result<(),String> {
    let finished=role!="stu" || handoff_finished(scope,&input_at(&inbox(scope,role)?,through)?)?;
    accept_input(scope,role,through,finished,true)
}

/// Acceptance between tool calls keeps the interrupted-turn recovery witness.
pub(crate) fn accept_live_handoff(scope:&StatusToolScope,role:&str,through:u64)->Result<(),String> {
    accept_input(scope,role,through,false,false)
}

/// `delivered`: the turn given this input has ended ([`acknowledge`]), so an entry kept for a
/// handoff whose job is still open says so (`"delivered": true`). An entry without the mark is
/// an input whose delivery was still under way when the app last ended: the one rule lets only
/// that one carry on at the next launch (`turn_gate`, `WorkHost::may_send`).
fn accept_input(scope:&StatusToolScope,role:&str,through:u64,finished:bool,delivered:bool)->Result<(),String> {
    let path=inbox(scope,role)?;
    update_cursor(scope,role,|cursor| {
        let input=format!("peer:{through}");
        if finished {cursor["active"].as_object_mut().unwrap().remove(&input);}
        else if cursor["active"].get(&input).is_none(){cursor["active"][&input]=json!({"input":input,"session_id":null});}
        if !finished && delivered {cursor["active"][&input]["delivered"]=json!(true);}
        let mut frontier=cursor["through"].as_u64().unwrap();
        if through<=frontier {return Ok(())}
        cursor["accepted"][through.to_string()]=json!(true);
        let mut file=read_inbox(&path).map_err(|e|e.to_string())?;
        file.seek(SeekFrom::Start(frontier)).map_err(|e|e.to_string())?;
        let mut reader=BufReader::new(file);
        loop {
            let mut line=String::new();let count=(&mut reader).take(256*1024+1).read_line(&mut line).map_err(|e|e.to_string())?;
            if count>256*1024 {return Err("Saved peer input exceeds its frame limit".into())}
            if count==0 || !line.ends_with('\n') {break}
            let next=frontier+count as u64;
            if cursor["accepted"].as_object_mut().unwrap().remove(&next.to_string()).is_none() {break}
            frontier=next;
        }
        cursor["through"]=json!(frontier);Ok(())
    })
}

fn update_cursor(scope:&StatusToolScope,role:&str,edit:impl FnOnce(&mut Value)->Result<(),String>)->Result<(),String> {
    update_cursor_with_lock(scope,role,false,edit)
}

fn update_cursor_with_lock(scope:&StatusToolScope,role:&str,nonblocking:bool,edit:impl FnOnce(&mut Value)->Result<(),String>)->Result<(),String> {
    let path=inbox(scope,role)?;
    let admission = if nonblocking { InboxAdmission::Defer } else { InboxAdmission::Wait };
    let _lock = locked_inbox(scope, role, admission)?;
    let mut cursor=cursor_state(&path)?;
    edit(&mut cursor)?;
    crate::doctrine::write_verified(&path.with_extension("cursor"),&cursor.to_string()).map_err(|e|e.to_string())
}

fn cursor_state(inbox:&Path)->Result<Value,String> {
    let mut value=match std::fs::read_to_string(inbox.with_extension("cursor")) {
        Ok(text)=>serde_json::from_str::<Value>(&text).map_err(|e|e.to_string())?,
        // No acknowledged offsets exist to migrate. Replay all retained input;
        // legacy repair is only needed for an actual saved cursor from an older build.
        Err(e) if e.kind()==std::io::ErrorKind::NotFound=>json!({"through":0,"handoffs_retained":true}),
        Err(e)=>return Err(e.to_string()),
    };
    if value.is_u64() {value=json!({"through":value});}
    if !value.is_object() || !value["through"].is_u64() {return Err("Invalid input cursor".into())}
    if let Some(input)=value["active"]["input"].as_str().map(str::to_string) {
        let previous=value["active"].clone();value["active"]=json!({input:previous});
    } else if value["active"].is_null() {value["active"]=json!({});}
    if !value["active"].is_object() {return Err("Invalid active input record".into())}
    if value["accepted"].is_null() {value["accepted"]=json!({});}
    if !value["accepted"].as_object().is_some_and(|rows|rows.iter().all(|(key,value)|key.parse::<u64>().is_ok() && value==true)) {return Err("Invalid accepted input receipts".into())}
    Ok(value)
}

fn saved_attempt(scope: &StatusToolScope, role: &str, input: &str) -> Result<Option<Value>, String> {
    Ok(cursor_state(&inbox(scope, role)?)?["active"].get(input).cloned())
}

pub fn previous_attempt(scope: &StatusToolScope, role: &str, input: &str) -> Result<Option<Value>, String> {
    Ok(saved_attempt(scope, role, input)?.map(|mut attempt| {
        // This marker is for the app's startup rule. Session reconciliation still sees the
        // native session and its receipts in the same format.
        if let Some(fields) = attempt.as_object_mut() {
            fields.remove("app_run_id");
        }
        attempt
    }))
}

fn began_in_run(attempt: &Value, run_id: &str) -> bool {
    attempt["app_run_id"].as_str() == Some(run_id)
}

/// Legacy attempts without a run marker are evidence from before this launch.
pub(crate) fn previous_run_attempt(
    scope: &StatusToolScope, role: &str, input: &str, run_id: Option<&str>,
) -> Result<Option<Value>, String> {
    Ok(saved_attempt(scope, role, input)?.filter(|attempt| {
        run_id.is_none_or(|run_id| !began_in_run(attempt, run_id))
    }))
}

/// Keep uncertain peer delivery and question-answer evidence independently until accepted.
pub fn complete_attempt(scope:&StatusToolScope,role:&str,input:&str)->Result<(),String> {
    if let Some(offset)=input.strip_prefix("peer:"){return acknowledge(scope,role,offset.parse().map_err(|_|"Invalid peer input identity")?)}
    update_cursor(scope, role, |cursor| { cursor["active"].as_object_mut().unwrap().remove(input); Ok(()) })
}

/// **He chose "Quit and stop the work"**: every delivery still under way in this inbox is marked
/// stopped, so the next launch does not carry it on as a turn the quit cut off (`turn_gate`,
/// `WorkHost::origin_of`). Its input stays saved and waits for him like the rest.
pub(crate) fn stop_open_attempts(scope:&StatusToolScope,role:&str)->Result<(),String> {
    update_cursor(scope, role, |cursor| {
        for entry in cursor["active"].as_object_mut().unwrap().values_mut() { entry["stopped"]=json!(true); }
        Ok(())
    })
}

/// Preserve the actual native session that may have acted before an interrupted delivery.
pub fn begin_attempt(scope: &StatusToolScope, role: &str, input: &str, session: &str) -> Result<(), String> {
    begin_attempt_in_run(scope, role, input, session, None)
}

pub(crate) fn begin_attempt_in_run(
    scope: &StatusToolScope, role: &str, input: &str, session: &str, run_id: Option<&str>,
) -> Result<(), String> {
    let mut attempt = json!({"input": input, "session_id": session});
    if let Some(run_id) = run_id {
        attempt["app_run_id"] = json!(run_id);
    }
    update_cursor(scope, role, |cursor| {
        cursor["active"][input] = attempt;
        Ok(())
    })
}

/// **Inbox inputs given to a session and still open**, each with whether its turn ended
/// (`delivered`): none that "Quit and stop the work" stopped (`stopped`), whether or not that
/// session's record holds it (`received`). Only attempts from earlier runs are candidates for
/// work the app's end cut off (`WorkHost::next_for_stu`).
pub(crate) fn open_inputs(scope:&StatusToolScope,role:&str,run_id:&str)->Result<std::collections::BTreeMap<u64,bool>,String> {
    let cursor=cursor_state(&inbox(scope,role)?)?;
    Ok(cursor["active"].as_object().into_iter().flatten().filter(|(_,entry)| entry["session_id"].is_string()
        && entry["stopped"]!=true && !began_in_run(entry, run_id))
        .filter_map(|(input,entry)| Some((input.strip_prefix("peer:")?.parse().ok()?, entry["delivered"]==true))).collect())
}

/// The session's own record holds this input, as `received_handoffs` finds at a launch.
#[cfg(test)]
pub(crate) fn mark_received(scope:&StatusToolScope,role:&str,input:&str)->Result<(),String> {
    update_cursor(scope, role, |cursor| { cursor["active"][input]["received"]=json!(true); Ok(()) })
}

#[cfg(test)]
mod tests {
    use super::*;
    #[derive(Default)]
    struct Opened(std::sync::atomic::AtomicUsize);
    impl crate::assignment_tools::ObligationOpener for Opened {
        fn open(&self,_:&crate::assignment_tools::ObligationDesk,_:&str,_:&str,_:crate::assignment::AssignmentKind)->Result<(),String> {
            self.0.fetch_add(1,std::sync::atomic::Ordering::SeqCst);Ok(())
        }
        fn abandon(&self,_:&crate::assignment_tools::ObligationDesk,_:&str) {panic!("registration unexpectedly failed")}
    }
    fn recording(path:&Path,scope:&StatusToolScope,instruction:&crate::ecs::UserInstruction) {
        crate::assignment_tools::write_scope(path,&crate::assignment_tools::AssignmentToolScope {
            version:1,actions_allowed:true,state_root:scope.state_root.clone(),entity_id:scope.entity_id.clone(),thread_id:scope.thread_id.clone(),
            instruction_ledger_ref:instruction.ledger_ref.clone(),instruction_sha256:instruction.sha256.clone(),
            obligation_desk:Some(crate::assignment_tools::ObligationDesk {
                bridge:crate::ecs::EcsBridge {python:PathBuf::from("unused"),component:PathBuf::from("unused"),state_root:scope.state_root.clone()},
                binding:crate::ecs::Binding {entity_id:scope.entity_id.clone(),thread_id:scope.thread_id.clone(),session_id:"native-rich".into(),turn_id:"original".into(),audience:"rich".into(),revision:1},seat:None})}).unwrap();
    }
    #[cfg(unix)]
    #[test]
    fn a_fresh_cursor_reads_saved_input_without_taking_the_legacy_repair_lock() {
        use std::os::fd::AsRawFd;
        let root=std::env::temp_dir().join(format!("richos-fresh-inbox-{}",uuid::Uuid::new_v4()));
        let scope=StatusToolScope {version:1,state_root:root.clone(),entity_id:"company".into(),thread_id:"thread".into()};
        let sender=root.join("sender.json");
        bind(&sender,&scope,"native-rich","rich",None).unwrap();
        send(&sender,&scope,json!({"text":"Already durably saved ordinary peer input"})).unwrap();
        let path=inbox(&scope,"stu").unwrap();
        let length=std::fs::metadata(&path).unwrap().len();
        let held=std::fs::OpenOptions::new().read(true).write(true).open(&path).unwrap();
        // lock-busy: this fixture must own its already-synced inbox without waiting.
        assert_eq!(unsafe {libc::flock(held.as_raw_fd(),libc::LOCK_EX|libc::LOCK_NB)},0);
        let result=pending_after(&scope,"stu",0);
        let wrote_cursor=path.with_extension("cursor").exists();
        drop(held);
        std::fs::remove_dir_all(root).unwrap();
        let (message,through)=result.expect("a fresh cursor needs no legacy repair lock").unwrap();
        assert_eq!(message.text,"Already durably saved ordinary peer input");
        assert_eq!(through,length);
        assert!(!wrote_cursor,"reading a new inbox must not create migration state");
    }

    #[cfg(unix)]
    #[test]
    fn a_childs_inherited_descriptor_does_not_keep_a_finished_inbox_lock() {
        let root = std::env::temp_dir().join(format!("richos-inherited-inbox-{}", uuid::Uuid::new_v4()));
        let scope = StatusToolScope {
            version: 1,
            state_root: root.clone(),
            entity_id: "company".into(),
            thread_id: "thread".into(),
        };
        let lock = locked_inbox(&scope, "stu", InboxAdmission::Wait).unwrap();
        // A duplicate shares the open file description, just like a child before exec.
        let inherited = lock.0.try_clone().unwrap();
        drop(lock);

        let result = observe_channel(&scope, "New input", BridgeReference {
            connection_id: "pair".into(),
            message_id: "message".into(),
            payload_digest: "digest".into(),
            locator: "locator".into(),
            reply_to: None,
        });
        drop(inherited);
        std::fs::remove_dir_all(root).unwrap();
        assert!(!result.unwrap().1);
    }

    #[test]
    fn rich_can_accept_a_later_owner_result_while_a_waiting_notice_is_pending() {
        let root = std::env::temp_dir().join(format!("richos-waiting-inbox-{}", uuid::Uuid::new_v4()));
        let scope = StatusToolScope {
            version: 1, state_root: root.clone(), entity_id: "company".into(), thread_id: "thread".into(),
        };
        let held = observe_waiting(&scope, json!({"input_id":"keep-waiting:ready"}), None).unwrap();
        observe_work_status(&scope, json!({"input_id":"independent-owner-result"})).unwrap();
        let (notice, first) = pending(&scope, "rich").unwrap().unwrap();
        assert_eq!((notice.from.as_str(), first), ("ecs-waiting", held));
        let (owner, later) = pending_after(&scope, "rich", held).unwrap().unwrap();
        assert_eq!(owner.from, "work-status");
        acknowledge(&scope, "rich", later).unwrap();
        assert_eq!(pending(&scope, "rich").unwrap().unwrap().1, held);
        assert!(pending_after(&scope, "rich", held).unwrap().is_none());
        acknowledge(&scope, "rich", held).unwrap();
        assert!(pending(&scope, "rich").unwrap().is_none());
        std::fs::remove_dir_all(root).unwrap();
    }

    #[test]
    fn upgrade_recovers_a_consumed_unfinished_handoff_without_repeating_finished_work() {
        let root=std::env::temp_dir().join(format!("richos-upgrade-inbox-{}",uuid::Uuid::new_v4()));
        let scope=StatusToolScope {version:1,state_root:root.clone(),entity_id:"company".into(),thread_id:"thread".into()};
        let mut offsets=Vec::new();let mut jobs=Vec::new();
        for index in 1..=2 {
            let instruction=crate::ecs::UserInstruction {ledger_ref:format!("ledger:thread:turn-{index}"),sha256:"0".repeat(64),text:None};
            let record=crate::assignment::register(&root,&crate::assignment::Registration {
                entity_id:"company".into(),thread_id:"thread".into(),obligation_id:format!("job-{index}"),
                instruction_ledger_ref:instruction.ledger_ref.clone(),instruction_sha256:instruction.sha256.clone(),
                title:format!("Original job {index}"),repositories:vec![],needs_screen:false,
            }).unwrap();
            append(&scope,"stu",&Message {bridge:None,handoff:true,from:"rich".into(),text:format!("Original job {index}"),instruction:Some(instruction),
                work:Some(WorkReference {assignment_id:record.id.clone(),obligation_id:format!("job-{index}")})}).unwrap();
            offsets.push(std::fs::metadata(inbox(&scope,"stu").unwrap()).unwrap().len());jobs.push(record.id);
        }
        crate::assignment::advance(&root,"company","thread",&jobs[0],crate::assignment::AssignmentState::Settled,"Verified completion before update").unwrap();
        crate::assignment::advance(&root,"company","thread",&jobs[1],crate::assignment::AssignmentState::Running,"Worker active before update").unwrap();
        append(&scope,"stu",&Message {bridge:None,handoff:false,from:"rich".into(),text:"Already consumed status request".into(),instruction:None,work:None}).unwrap();
        let path=inbox(&scope,"stu").unwrap();let through=std::fs::metadata(&path).unwrap().len();
        // Nightly 61 consumed the handoff at native end_turn and removed its active receipt.
        for legacy in [json!(through),json!({"through":through}),json!({"through":through,"active":{},"accepted":{}})] {
            crate::doctrine::write_verified(&path.with_extension("cursor"),&legacy.to_string()).unwrap();
            let (message,resumed)=pending(&scope,"stu").unwrap().expect("upgrade lost the unfinished canonical handoff");
            assert_eq!(resumed,offsets[1]);assert_eq!(message.work.unwrap().assignment_id,jobs[1]);
            acknowledge(&scope,"stu",resumed).unwrap();
            assert!(pending_after(&scope,"stu",resumed).unwrap().is_none(),"live Stu received completed work or an accepted correction twice");
            assert_eq!(pending(&scope,"stu").unwrap().unwrap().1,resumed,"another restart lost the recovery receipt");
            assert_eq!(crate::assignment::read_all(&root,"company","thread").unwrap().len(),2,"recovery registered duplicate work");
        }
        crate::assignment::advance(&root,"company","thread",&jobs[1],crate::assignment::AssignmentState::Settled,"Stu completed the resumed job").unwrap();
        assert!(pending(&scope,"stu").unwrap().is_none(),"completed jobs restarted again");
        std::fs::remove_dir_all(root).unwrap();
    }

    /// **An upgrade from an older cursor never re-sends a handoff Stu's saved session holds**
    /// (review rv-20261101T181827Z-aee06997-e9c7, its fixture `legacy-receipt.py`): the repair of
    /// those cursors restores the open handoff with no session named, so its receiver is Stu's
    /// saved session, the one whose binding was written last. Found in that record, it is a
    /// receipt marked with that session; in a record without it, it is still given once.
    #[test]
    fn a_repaired_legacy_receipt_is_checked_against_stus_saved_session() {
        for held in [true,false] {
        for legacy in [json!("THROUGH"),json!({"through":"THROUGH"}),json!({"through":"THROUGH","active":{},"accepted":{}})] {
            let root=std::env::temp_dir().join(format!("richos-legacy-receipt-{}",uuid::Uuid::new_v4()));
            let scope=StatusToolScope {version:1,state_root:root.clone(),entity_id:"company".into(),thread_id:"thread".into()};
            let message=Message {bridge:None,handoff:true,from:"rich".into(),text:"Build nightly 78".into(),
                instruction:Some(crate::ecs::UserInstruction {ledger_ref:"ledger:thread:turn".into(),sha256:"a".repeat(64),text:None}),work:None};
            append(&scope,"stu",&message).unwrap();
            let path=inbox(&scope,"stu").unwrap();let through=std::fs::metadata(&path).unwrap().len();
            // An older session of Stu's, then the one the next lease resumes: its binding is newer.
            let (older,saved)=("stu-older","stu-saved");
            for session in [older,saved] {
                bind(&root.join(format!("{session}.json")),&scope,session,"stu",None).unwrap();
                let record=root.join("projects").join(format!("{session}.jsonl"));
                std::fs::create_dir_all(record.parent().unwrap()).unwrap();
                record_moved(&scope,session,&record).unwrap();
                let text=serde_json::to_string(&message).unwrap();
                let row=json!({"type":"user","message":{"role":"user","content":[{"type":"text","text":text}]}});
                // The older session holds it in both cases, so only the saved one decides.
                std::fs::write(&record,if held || session==older {row.to_string()+"\n"} else {String::new()}).unwrap();
                std::thread::sleep(std::time::Duration::from_millis(20));
            }
            let cursor=legacy.to_string().replace("\"THROUGH\"",&through.to_string());
            crate::doctrine::write_verified(&path.with_extension("cursor"),&cursor).unwrap();
            let found=received_handoffs(&scope).unwrap();
            let input=format!("peer:{through}");
            let entry=cursor_state(&path).unwrap()["active"][&input].clone();
            if held {
                assert_eq!(found,vec![(through,saved.to_string())],"{legacy}: the saved session's record holds it");
                assert_eq!((entry["session_id"].clone(),entry["received"].clone()),(json!(saved),json!(true)),"{legacy}: {entry}");
                assert_eq!(received_handoffs(&scope).unwrap(),vec![(through,saved.to_string())],"{legacy}: the mark is read back");
            } else {
                assert!(found.is_empty(),"{legacy}: the saved session never received it: {found:?}");
                assert!(entry["session_id"].is_null() && entry["received"].is_null(),"{legacy}: {entry}");
            }
            assert_eq!(pending(&scope,"stu").unwrap().map(|(_,at)|at),Some(through),"{legacy}: the job is still open");
            std::fs::remove_dir_all(root).unwrap();
        }
        }
    }

    #[test]
    fn concurrent_hook_and_manual_handoffs_survive_restart_without_duplicating_execution() {
        use crate::{ledger::{Ledger,Source},entity::EntityId};
        use sha2::Digest;
        let root=std::env::temp_dir().join(format!("richos-handoff-{}",uuid::Uuid::new_v4()));
        let mut ledger=Ledger::open(root.join("conversation-ledger.jsonl")).unwrap();
        let entity=EntityId::parse("company").unwrap();
        let thread=ledger.create_thread("work",&entity).unwrap();
        let binding=ledger.thread_binding(&thread).unwrap();
        let original="Investigate the repository and implement the requested fix";
        let turn=ledger.record_prompt_received(&binding,original,Source::Text).unwrap();
        let instruction=crate::ecs::UserInstruction::with_text(format!("ledger:{thread}:{turn}"),format!("{:x}",sha2::Sha256::digest(original)),Some(original));
        let scope=StatusToolScope {version:1,state_root:root.join("engine-state"),entity_id:entity.to_string(),thread_id:thread};
        let path=root.join("status.json");let assignments=root.join("assignments.json");
        recording(&assignments,&scope,&instruction);
        bind_with_assignments(&path,&scope,"native-rich","rich",Some(instruction.clone()),Some(&assignments),None).unwrap();
        let opened=Opened::default();
        let barrier=std::sync::Arc::new(std::sync::Barrier::new(3));
        let results=std::thread::scope(|threads| {
            let run=|text| {let b=barrier.clone();let path=&path;let scope=&scope;let opened=&opened;threads.spawn(move || {b.wait();delegate_with(path,scope,json!({"text":text}),opened).unwrap()})};
            let hook=run("Original request and recorded context");let manual=run("Rich's handoff with his findings");barrier.wait();
            [hook.join().unwrap(),manual.join().unwrap()]
        });
        assert_eq!(results[0]["through"],results[1]["through"]);
        assert_ne!(results[0]["already_saved"],results[1]["already_saved"]);
        assert_eq!(opened.0.load(std::sync::atomic::Ordering::SeqCst),1,"concurrent routes opened duplicate obligations");
        let records=crate::assignment::read_all(&scope.state_root,&scope.entity_id,&scope.thread_id).unwrap();
        assert_eq!(records.len(),1,"job and Stop must exist before any Stu prompt");
        assert_eq!(results[0]["work"]["assignment_id"],records[0].id);
        let (message,through)=pending(&scope,"stu").unwrap().unwrap();assert!(message.handoff);
        assert_eq!(message.instruction.as_ref().unwrap().text.as_deref(),Some(original));
        crate::assignment::record_user_stop(&scope.state_root,&scope.entity_id,&scope.thread_id,&records[0].id).unwrap();
        begin_attempt(&scope,"stu",&format!("peer:{through}"),"stu-before-crash").unwrap();
        // A fresh Rich session after a crash retries the same canonical request.
        bind(&path,&scope,"rich-after-crash","rich",Some(instruction.clone())).unwrap();
        assert_eq!(delegate(&path,&scope,json!({"text":"Retry after uncertain HTTP result"})).unwrap()["through"],through);
        assert_eq!(crate::assignment::read_all(&scope.state_root,&scope.entity_id,&scope.thread_id).unwrap().len(),1);
        assert!(crate::assignment::read(&scope.state_root,&scope.entity_id,&scope.thread_id,&records[0].id).unwrap().user_stop_requested_at_ms.is_some(),"retry erased Stop");
        assert_eq!(previous_attempt(&scope,"stu",&format!("peer:{through}")).unwrap().unwrap()["session_id"],"stu-before-crash");
        acknowledge(&scope,"stu",through).unwrap();
        assert!(delegate(&path,&scope,json!({"text":"Retry after Stu consumed it"})).unwrap()["already_saved"].as_bool().unwrap());
        assert!(pending(&scope,"stu").unwrap().is_none());
        send(&path,&scope,json!({"text":"A correction is still ordinary independent communication"})).unwrap();
        let (correction,offset)=pending(&scope,"stu").unwrap().unwrap();assert!(!correction.handoff);acknowledge(&scope,"stu",offset).unwrap();
        // Identical words in a NEW user turn remain a distinct request.
        let next=ledger.record_prompt_received(&binding,original,Source::Text).unwrap();
        let next_instruction=crate::ecs::UserInstruction::with_text(format!("ledger:{}:{next}",scope.thread_id),instruction.sha256.clone(),Some(original));
        recording(&assignments,&scope,&next_instruction);
        bind_with_assignments(&path,&scope,"rich-after-crash","rich",Some(next_instruction),Some(&assignments),None).unwrap();
        let next=delegate_with(&path,&scope,json!({"text":"The user asked again"}),&opened).unwrap();assert_ne!(next["through"],through);
        assert_eq!(opened.0.load(std::sync::atomic::Ordering::SeqCst),2);
        bind(&path,&scope,"native-stu","stu",Some(instruction.clone())).unwrap();assert!(delegate(&path,&scope,json!({"text":"wrong role"})).is_err());
        let mut forged=instruction;forged.sha256="0".repeat(64);bind(&path,&scope,"native-rich","rich",Some(forged)).unwrap();
        assert!(delegate(&path,&scope,json!({"text":"forged request"})).is_err());
        drop(ledger);std::fs::remove_dir_all(root).unwrap();
    }

    #[test]
    fn accepted_live_work_recovers_in_order_until_its_actual_native_turn_finishes() {
        let root=std::env::temp_dir().join(format!("richos-live-handoff-{}",uuid::Uuid::new_v4()));
        let scope=StatusToolScope {version:1,state_root:root.clone(),entity_id:"company".into(),thread_id:"thread".into()};
        let path=root.join("scope.json");bind(&path,&scope,"native-rich","rich",None).unwrap();
        send(&path,&scope,json!({"text":"A"})).unwrap();let a=pending(&scope,"stu").unwrap().unwrap().1;
        begin_attempt(&scope,"stu",&format!("peer:{a}"),"before-crash").unwrap();
        send(&path,&scope,json!({"text":"B"})).unwrap();let b=pending_after(&scope,"stu",a).unwrap().unwrap().1;
        begin_attempt(&scope,"stu",&format!("peer:{b}"),"before-crash").unwrap();
        accept_live_handoff(&scope,"stu",b).unwrap();
        send(&path,&scope,json!({"text":"correction"})).unwrap();let correction=pending_after(&scope,"stu",b).unwrap().unwrap().1;
        acknowledge(&scope,"stu",correction).unwrap();
        assert_eq!(pending(&scope,"stu").unwrap().unwrap().1,a);
        acknowledge(&scope,"stu",a).unwrap();
        acknowledge(&scope,"stu",correction).unwrap();
        assert_eq!(pending(&scope,"stu").unwrap().unwrap().1,b,"a different session cannot erase unfinished B");
        assert_eq!(previous_attempt(&scope,"stu",&format!("peer:{b}")).unwrap().unwrap()["session_id"],"before-crash");
        acknowledge(&scope,"stu",b).unwrap();
        assert!(pending(&scope,"stu").unwrap().is_none());
        send(&path,&scope,json!({"text":"C"})).unwrap();let c=pending(&scope,"stu").unwrap().unwrap().1;
        begin_attempt(&scope,"stu",&format!("peer:{c}"),"completed-session").unwrap();accept_live_handoff(&scope,"stu",c).unwrap();
        acknowledge(&scope,"stu",c).unwrap();
        assert!(pending(&scope,"stu").unwrap().is_none(),"completed live input replayed");
        std::fs::remove_dir_all(root).unwrap();
    }


    #[test]
    fn a_live_update_ack_does_not_hide_an_older_unfinished_native_turn_on_restart() {
        let root=std::env::temp_dir().join(format!("richos-peer-frontier-{}",uuid::Uuid::new_v4()));
        let scope=StatusToolScope {version:1,state_root:root.clone(),entity_id:"company".into(),thread_id:"thread".into()};
        let path=root.join("scope.json");bind(&path,&scope,"native-rich","rich",None).unwrap();
        for _ in 0..3 {
            send(&path,&scope,json!({"text":"x".repeat(128*1024)})).unwrap();
            let through=pending(&scope,"stu").unwrap().unwrap().1;
            acknowledge(&scope,"stu",through).unwrap();
        }
        send(&path,&scope,json!({"text":"Original work still in progress"})).unwrap();
        let original=pending(&scope,"stu").unwrap().unwrap().1;
        let original_input=format!("peer:{original}");
        begin_attempt(&scope,"stu",&original_input,"native-before-restart").unwrap();
        send(&path,&scope,json!({"text":"Correction to that ongoing work"})).unwrap();
        let update=pending_after(&scope,"stu",original).unwrap().unwrap().1;
        begin_attempt(&scope,"stu",&format!("peer:{update}"),"native-before-restart").unwrap();
        acknowledge(&scope,"stu",update).unwrap();
        // Fresh reads after a process boundary must recover the unfinished input,
        // despite a larger accepted cursor. Its native session may already have acted.
        let saved=previous_attempt(&scope,"stu",&original_input).unwrap().unwrap();
        assert_eq!(saved["session_id"],"native-before-restart");
        let (message,through)=pending(&scope,"stu").unwrap().expect("unfinished native turn was hidden behind a later live update acknowledgement");
        assert_eq!(through,original);assert_eq!(message.text,"Original work still in progress");
        let cursor_file=inbox(&scope,"stu").unwrap().with_extension("cursor");
        let saved_cursor=std::fs::read_to_string(&cursor_file).unwrap();
        let mut damaged:Value=serde_json::from_str(&saved_cursor).unwrap();
        damaged["through"]=json!(std::fs::metadata(inbox(&scope,"stu").unwrap()).unwrap().len()+1);
        crate::doctrine::write_verified(&cursor_file,&damaged.to_string()).unwrap();
        let refused=pending(&scope,"stu").is_err();
        crate::doctrine::write_verified(&cursor_file,&saved_cursor).unwrap();
        assert!(refused,"unfinished-input recovery must retain the shorter-than-cursor refusal");
        acknowledge(&scope,"stu",original).unwrap();
        assert!(pending(&scope,"stu").unwrap().is_none(),"recovery must not rewind an accepted correction");
        assert!(previous_attempt(&scope,"stu",&original_input).unwrap().is_none());
        std::fs::remove_dir_all(root).unwrap();
    }

    #[test]
    fn peer_input_is_durable_scoped_and_recovers_an_unfinished_append() {
        let root=std::env::temp_dir().join(format!("richos-peer-{}",uuid::Uuid::new_v4()));
        let scope=StatusToolScope {version:1,state_root:root.clone(),entity_id:"company".into(),thread_id:"thread".into()};
        let path=root.join("scope.json");
        bind(&path,&scope,"native-rich","rich",None).unwrap();
        send(&path,&scope,json!({"text":"first"})).unwrap();
        let (message,through)=pending(&scope,"stu").unwrap().unwrap();
        assert_eq!(message.from,"rich");assert_eq!(message.text,"first");
        assert_eq!(pending(&scope,"stu").unwrap().unwrap().1,through,"reading must not acknowledge");
        let input=format!("peer:{through}");
        begin_attempt(&scope,"stu",&input,"old-native-session").unwrap();
        begin_attempt(&scope,"stu","answer:question","answer-native-session").unwrap();
        assert_eq!(previous_attempt(&scope,"stu",&input).unwrap().unwrap()["session_id"],"old-native-session");
        assert!(previous_attempt(&scope,"stu","peer:2").unwrap().is_none());
        acknowledge(&scope,"stu",through).unwrap();assert!(pending(&scope,"stu").unwrap().is_none());
        assert!(previous_attempt(&scope,"stu",&input).unwrap().is_none());
        assert_eq!(previous_attempt(&scope,"stu","answer:question").unwrap().unwrap()["session_id"],"answer-native-session");
        complete_attempt(&scope,"stu","answer:question").unwrap();
        assert!(previous_attempt(&scope,"stu","answer:question").unwrap().is_none());
        let mut file=std::fs::OpenOptions::new().append(true).open(inbox(&scope,"stu").unwrap()).unwrap();
        file.write_all(b"{\"from\":").unwrap();file.sync_all().unwrap();
        assert!(pending(&scope,"stu").unwrap().is_none());
        send(&path,&scope,json!({"text":"second"})).unwrap();
        assert_eq!(pending(&scope,"stu").unwrap().unwrap().0.text,"second");
        let other=StatusToolScope {thread_id:"other".into(),..scope.clone()};
        assert!(pending(&other,"stu").unwrap().is_none());assert!(send(&path,&other,json!({"text":"wrong"})).is_err());
        std::fs::remove_dir_all(root).unwrap();
    }

    #[test]
    fn native_transcript_read_needs_the_host_binding_and_reads_current_tool_results() {
        let root=std::env::temp_dir().join(format!("richos-native-read-{}",uuid::Uuid::new_v4()));
        let scope=StatusToolScope {version:1,state_root:root.clone(),entity_id:"company".into(),thread_id:"thread".into()};
        let path=root.join("status.json");bind(&path,&scope,"native-stu","stu",Some(crate::ecs::UserInstruction {
            ledger_ref:"ledger:thread:latest-job".into(),sha256:"a".repeat(64),text:None})).unwrap();
        let bound:Session=serde_json::from_slice(&std::fs::read(path.with_extension("session.json")).unwrap()).unwrap();
        assert!(bound.instruction.is_none(),"Stu must not inherit a job's authority from session binding");
        let transcript=root.join("native-stu.jsonl");std::fs::write(&transcript,b"{\"type\":\"tool_result\",\"content\":\"actual-output\"}\n").unwrap();
        std::fs::write(root.join("evidence/native-stu/callbacks.jsonl"),format!("{}\n",json!({"callback":{"transcript_path":transcript}}))).unwrap();
        let listed=call(&scope,"sessions",json!({})).unwrap();
        assert!(listed["sessions"][0].get("instruction").is_none(),"listing sessions must not replay authorization history");
        let unrelated=root.join("evidence/unrelated-native");std::fs::create_dir_all(&unrelated).unwrap();
        std::fs::write(unrelated.join("binding.json"),b"interrupted metadata").unwrap();
        let answer=call(&scope,"transcript",json!({"session_id":"native-stu","offset":0})).unwrap();
        assert!(answer["native_jsonl"].as_str().unwrap().contains("actual-output"));
        let other=StatusToolScope {entity_id:"other".into(),..scope.clone()};
        assert!(call(&other,"transcript",json!({"session_id":"native-stu"})).is_err());
        assert!(call(&scope,"transcript",json!({"session_id":"../outside"})).is_err());
        std::fs::remove_dir_all(root).unwrap();
    }

    /// **A Codex entry goes to Stu, who acts on it, and wakes no turn of Rich's** (richos-hq
    /// `docs/research/2026-10-31-app-token-burn`, 1d: Rich passed 9 of 16 on to Stu).
    #[test]
    fn a_codex_entry_is_saved_for_stu_and_never_for_rich() {
        let root=std::env::temp_dir().join(format!("richos-codex-entry-{}",uuid::Uuid::new_v4()));
        let scope=StatusToolScope {version:1,state_root:root.clone(),entity_id:"company".into(),thread_id:"thread".into()};
        observe_codex(&scope,"CODEX-WATCH channel/to-rich.md\n## 2026-10-31 09:00Z — READY TO LAND").unwrap();
        assert!(pending(&scope,"rich").unwrap().is_none(),"a Codex entry woke Rich");
        let (message,_)=pending(&scope,"stu").unwrap().expect("the Codex entry never reached Stu");
        assert_eq!((message.from.as_str(),message.handoff),("codex-watch",false));
        assert!(message.text.ends_with("READY TO LAND") && message.instruction.is_none() && message.work.is_none());
        std::fs::remove_dir_all(root).unwrap();
    }
}
