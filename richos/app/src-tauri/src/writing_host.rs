//! The app owns consent and one short text-provider worker. The dictation tool
//! owns native targets and proposal UI. No conversation or provider stays warm.
use crate::{AppState, dictation::{ipc::{AppMessage,ToolMessage},store::{self,WritingConsent}}, writing_context};
use richos_core::{engine_profile::EngineProfile, writing::{self,Failure,Mode}};
use serde_json::{json,Value};
use std::{path::PathBuf,sync::{Arc,Mutex,OnceLock,atomic::{AtomicBool,Ordering}},thread::JoinHandle,time::Instant};
use tauri::{AppHandle,Manager,Emitter};

struct Worker { stop:Arc<AtomicBool>, join:JoinHandle<()> }
// Keep ownership of a canceled request through shutdown. A local result can be
// delivered while its old provider process exits. A new provider must wait.
#[derive(Default)]
struct PreviousRequest(Option<Worker>);
impl PreviousRequest {
    fn finish(&mut self) {
        if let Some(worker) = self.0.take() { worker.join.join().ok(); }
    }
}
impl Drop for PreviousRequest {
    fn drop(&mut self) { self.finish(); }
}

struct ContextWorker {
    sequence: Option<u64>,
    scope: Arc<writing_context::Scope>,
    consent: WritingConsent,
    worker: Worker,
    prepared: Arc<OnceLock<Arc<crate::doc_search::DictationMemory>>>,
}
#[derive(Clone)]
struct Operation { id:String, binding:WritingConsent, consented:bool, automatic:bool }
impl Operation {
    fn reply(&self, app: &AppHandle, action: &str, payload: Value) {
        tell(app, &self.id, if self.automatic { "automatic-result" } else { action }, payload);
    }

    fn permits(&self,id:&str,current:&WritingConsent,allowed:bool)->bool {
        self.id==id && self.binding==*current && self.consented && allowed
    }
}
struct PreparedGrant {
    codex: bool,
    request: String,
    sequence: u64,
    binding: WritingConsent,
    context: Option<writing_context::Context>,
}

#[derive(Default)]
pub struct Host {
    editor: writing::AutomaticEditor,
    prepared: Mutex<std::collections::VecDeque<PreparedGrant>>,
    revoked:AtomicBool,
    operation:Mutex<Option<Operation>>,
    worker:Mutex<Option<Worker>>,
    context: Mutex<Option<ContextWorker>>,
    formatter: Arc<crate::writing_model::Model>,
}

impl Host {
    pub fn cancel(&self) {
        self.operation.lock().unwrap_or_else(|p|p.into_inner()).take();
        if let Some(worker)=self.worker.lock().unwrap_or_else(|p|p.into_inner()).as_ref() {
            worker.stop.store(true,Ordering::Release);
        }
    }
    pub fn stop(&self) {
        self.formatter.stop();
        self.cancel();
        let worker=self.worker.lock().unwrap_or_else(|p|p.into_inner()).take();
        if let Some(worker)=worker {worker.join.join().ok();}
        let context = self.context.lock().unwrap_or_else(|p| p.into_inner()).take();
        if let Some(context) = context {
            context.worker.stop.store(true, Ordering::Release);
            context.worker.join.join().ok();
        }
    }

    fn stop_context(&self) {
        self.prepared.lock().unwrap_or_else(|p| p.into_inner()).clear();
        let mut context = self.context.lock().unwrap_or_else(|p| p.into_inner());
        if let Some(active) = context.as_ref() {
            active.worker.stop.store(true, Ordering::Release);
            if active.worker.join.is_finished() {
                if let Some(active) = context.take() { active.worker.join.join().ok(); }
            }
        }
    }

    fn take_context(&self, sequence: u64, consent: &WritingConsent, consume: bool) -> Option<CapturedContext> {
        let mut context = self.context.try_lock().ok()?;
        let worker = context.as_mut().filter(|worker| worker.sequence == Some(sequence) && &worker.consent == consent
            && !worker.worker.stop.load(Ordering::Acquire))?;
        if consume { worker.sequence = None; }
        Some(CapturedContext { scope: worker.scope.clone(), memory: worker.prepared.get().cloned() })
    }
}

struct CapturedContext {
    scope: Arc<writing_context::Scope>,
    memory: Option<Arc<crate::doc_search::DictationMemory>>,
}

fn prepare_context(app: &AppHandle, host: &Host, sequence: u64, payload: &Value) {
    host.prepared.lock().unwrap_or_else(|p| p.into_inner()).retain(|grant| grant.sequence == sequence);
    let state = app.state::<AppState>();
    let consent = binding(app);
    if !automatic_payload(&state.data_dir, &consent, payload) || !automatic_allowed(app, &consent) { return; }
    let scope = writing_context::scope(&state, payload["richosTarget"].as_bool() == Some(true),
        payload["company"].as_str(), payload["document"].as_str().map(std::path::Path::new));
    let mut context = host.context.lock().unwrap_or_else(|p| p.into_inner());
    if let Some(previous) = context.as_mut() {
        if !previous.worker.stop.load(Ordering::Acquire) && previous.consent == consent
            && scope.as_ref() == Some(previous.scope.as_ref())
            && previous.prepared.get().map_or_else(|| !previous.worker.join.is_finished(), |memory| memory.current(&state.loro_install))
        {
            previous.sequence = Some(sequence);
            return;
        }
        previous.worker.stop.store(true, Ordering::Release);
        if !previous.worker.join.is_finished() { return; }
    }
    if let Some(previous) = context.take() { previous.worker.join.join().ok(); }
    let Some(scope) = scope.map(Arc::new) else { return; };
    let stop = Arc::new(AtomicBool::new(false));
    let prepared = Arc::new(OnceLock::new());
    let flag = stop.clone();
    let result = prepared.clone();
    let app = app.clone();
    let captured = scope.clone();
    let expected = consent.clone();
    if let Ok(join) = std::thread::Builder::new().name("dictation-context".into()).spawn(move || {
        let state = app.state::<AppState>();
        let obsolete = || flag.load(Ordering::Acquire);
        if let Some(context) = writing_context::prepare(&state, &captured, &obsolete) {
            if !obsolete() && automatic_allowed(&app, &expected) { result.set(Arc::new(context)).ok(); }
        }
    }) {
        *context = Some(ContextWorker { sequence: Some(sequence), scope, consent, worker: Worker { stop, join }, prepared });
    }
}

fn host(app:&AppHandle)->Option<Arc<Host>> {app.try_state::<Arc<Host>>().map(|h|h.inner().clone())}
fn binding(app:&AppHandle)->WritingConsent {
    WritingConsent {account:app.state::<AppState>().quota.lease_account().id,destination:writing::DESTINATION.into()}
}
fn allowed(app:&AppHandle, expected:&WritingConsent)->bool {
    if host(app).is_some_and(|host|host.revoked.load(Ordering::Acquire)) {return false}
    store::read(&app.state::<AppState>().data_dir).is_ok_and(|s|s.writing_consent.as_ref()==Some(expected))
}
fn automatic_allowed(app: &AppHandle, expected: &WritingConsent) -> bool {
    store::read(&app.state::<AppState>().data_dir).is_ok_and(|s|
        s.automatic_cleanup_consent.as_ref() == Some(expected))
}

fn automatic_payload(data_dir: &std::path::Path, consent: &WritingConsent, payload: &Value) -> bool {
    payload["dataDir"].as_str().map(std::path::Path::new) == Some(data_dir)
        && payload["account"] == consent.account && payload["destination"] == consent.destination
}

fn operation_allowed(app: &AppHandle, op: &Operation) -> bool {
    if op.automatic { automatic_allowed(app, &op.binding) } else { allowed(app, &op.binding) }
}

fn tell(app:&AppHandle,id:&str,action:&str,payload:Value) {
    if let Some(link)=app.try_state::<Arc<crate::dictation_app::Link>>() {
        link.tell(&AppMessage::Writing {id:id.into(),action:action.into(),payload});
    }
}
fn availability(app:&AppHandle, expected:&WritingConsent)->Option<Failure> {
    let view=app.state::<AppState>().quota.view();
    if view.leaving.contains(&expected.account) || view.held_until.is_some() ||
        matches!(view.admission,richos_core::quota::Admission::Held {..}) {return Some(Failure::Quota)}
    if view.accounts.iter().any(|a|a.id==expected.account && a.signed_in==Some(false)) ||
        view.in_use.as_ref().is_some_and(|a|a.id==expected.account) && view.signed_in==Some(false) {return Some(Failure::Unavailable)}
    None
}
fn publish_binding(app:&AppHandle,id:&str,current:&WritingConsent) {
    tell(app,id,"binding",json!({"account":current.account,"destination":current.destination,
        "allowed":allowed(app,current),"failure":availability(app,current)}));
}
fn profile(app:&AppHandle, expected:&WritingConsent)->Result<(PathBuf,EngineProfile),Failure> {
    let state=app.state::<AppState>();
    let account=state.quota.lease_account();
    if account.id!=expected.account {return Err(Failure::Canceled)}
    let engine=state.engine_dir.lock().map_err(|_|Failure::Unavailable)?.clone();
    let runtime=richos_core::runtime::verify_engine(&engine).map_err(|_|Failure::Unavailable)?;
    let mut profile=EngineProfile::prepare(&engine,&state.data_dir,runtime).map_err(|_|Failure::Unavailable)?;
    profile.claude_account=Some(account);
    profile.token_sink=Some(state.quota.token_sink());
    let bin=state.claude_bin.lock().map_err(|_|Failure::Unavailable)?.clone();
    Ok((bin,profile))
}

/// Revoking is immediate and affects pending requests as well as the next one. Granting comes
/// from Settings' switch only after its privacy notice (writing-notice.js), the same notice
/// the menu's "consent" step shows, so it clears an earlier revocation the same way.
#[richos_command::command]
pub fn dictation_writing_allowed(app:AppHandle,on:Option<bool>)->Result<Value,String> {
    let current=binding(&app);
    if on==Some(false) {
        // End the operation even if saving the preference fails. This process
        // requires fresh explicit consent before another request is allowed.
        if let Some(host)=host(&app) {host.revoked.store(true,Ordering::Release);host.cancel();}
        tell(&app,"","revoked",json!({}));
    }
    if let Some(on)=on {
        store::update(&app.state::<AppState>().data_dir,|s|s.writing_consent=on.then(||current.clone()))?;
        if on {if let Some(host)=host(&app) {host.revoked.store(false,Ordering::Release);}}
    }
    Ok(json!({"allowed":allowed(&app,&current)}))
}

/// The switch itself explains the per-dictation text transfer. Its grant is
/// separate from consent for a user-requested proposal and follows the account.
#[richos_command::command]
pub fn dictation_automatic_cleanup(app: AppHandle, on: Option<bool>, learn: Option<bool>, forget: Option<usize>, generation: Option<String>) -> Result<Value, String> {
    let current = binding(&app);
    if let Some(on) = on {
        store::update(&app.state::<AppState>().data_dir, |s| {
            if !on || s.automatic_cleanup_consent.as_ref() != Some(&current) {
                s.spelling_memory = None;
            }
            s.automatic_cleanup_consent = on.then(|| current.clone());
            s.cleanup_during_capture = on;
            s.personal_spelling_context = on;
            s.on_device_formatting = on;
        })?;
        if !on {
            if let Some(host) = host(&app) {
                let automatic = host.operation.lock().unwrap_or_else(|p| p.into_inner()).as_ref()
                    .is_some_and(|op| op.automatic);
                if automatic { host.cancel(); }
                host.stop_context();
                host.formatter.stop();
            }
        }
        if let Some(link) = app.try_state::<Arc<crate::dictation_app::Link>>() {
            link.tell(&AppMessage::SettingsChanged);
        }
    }
    let state = app.state::<AppState>();
    let settings = if learn.is_some() || forget.is_some() {
        let saved = store::try_update(&state.data_dir, |s| {
            if s.automatic_cleanup_consent.as_ref() != Some(&current) {
                return Err("Enable automatic cleanup first.".into());
            }
            if let Some(enable) = learn {
                if enable {
                    s.spelling_memory.get_or_insert_with(Default::default);
                } else {
                    s.spelling_memory = None;
                }
            }
            if let Some(index) = forget {
                if !s.spelling_memory.as_mut().is_some_and(|m| m.forget(generation.as_deref().unwrap_or_default(), index)) {
                    return Err("The saved spellings changed. Reopen settings.".into());
                }
            }
            Ok(())
        })?;
        if let Some(link) = app.try_state::<Arc<crate::dictation_app::Link>>() {
            link.tell(&AppMessage::SettingsChanged);
        }
        saved
    } else {
        store::read(&state.data_dir)?
    };
    let enabled = settings.automatic_cleanup_consent.as_ref() == Some(&current);
    let memory = settings.spelling_memory.filter(|_| enabled).map(|m| m.view());
    Ok(json!({"enabled": enabled, "memory": memory}))
}

pub fn on_message(app:&AppHandle,message:Option<&ToolMessage>) {
    let Some(host)=host(app) else{return};
    let Some(message)=message else {host.cancel();host.stop_context();host.formatter.stop();return};
    if let ToolMessage::State {data_dir,on,..}=message {
        if std::path::Path::new(data_dir)!=app.state::<AppState>().data_dir {return}
        let can_warm = *on && store::read(&app.state::<AppState>().data_dir).is_ok_and(|s|
            s.on_device_formatting && s.automatic_cleanup_consent.as_ref() == Some(&binding(app)));
        if can_warm { host.formatter.prepare(); } else { host.formatter.stop(); }
        let changed=host.operation.lock().unwrap_or_else(|p|p.into_inner()).as_ref()
            .is_some_and(|op|op.binding!=binding(app) || op.consented && !operation_allowed(app,op));
        if changed {host.cancel();tell(app,"","revoked",json!({}));}
        return;
    }
    let ToolMessage::Writing {id,action,payload}=message else{return};
    let owns=host.operation.lock().unwrap_or_else(|p|p.into_inner()).as_ref().is_some_and(|op|op.id==*id);
    match action.as_str() {
        "prepare"=>{
            host.cancel();
            let current=binding(app);
            *host.operation.lock().unwrap_or_else(|p|p.into_inner())=Some(Operation {id:id.clone(),binding:current.clone(),consented:allowed(app,&current),automatic:false});
            publish_binding(app,id,&current);
        }
        "cancel" if owns=>host.cancel(),
        "consent"=>{
            let current=binding(app);
            let matches=host.operation.lock().unwrap_or_else(|p|p.into_inner()).as_ref()
                .is_some_and(|op|op.id==*id && op.binding==current) && payload["account"]==current.account && payload["destination"]==current.destination;
            if matches && store::update(&app.state::<AppState>().data_dir,|s|s.writing_consent=Some(current.clone())).is_err() {
                tell(app,id,"failure",json!({"reason":Failure::Unavailable}));return;
            }
            if matches {host.revoked.store(false,Ordering::Release);}
            *host.operation.lock().unwrap_or_else(|p|p.into_inner())=Some(Operation {id:id.clone(),binding:current.clone(),consented:matches,automatic:false});
            publish_binding(app,id,&current);
        }
        "accounts" if owns=>{
            crate::reopen_window(app);
            app.emit("rich://cleaner-settings",json!({"surface":"accounts"})).ok();
        }
        "automatic-context" => {
            if let Ok(sequence) = id.parse() { prepare_context(app, &host, sequence, payload); }
        }
        "automatic-confirm" => {
            let response = confirm_prepared(app, &host, payload)
                .unwrap_or_else(|| json!({"reason": Failure::Canceled}));
            tell(app, id, "automatic-result", response);
        }
        "automatic" => {
            let current = binding(app);
            let data_dir = &app.state::<AppState>().data_dir;
            let during_capture = payload["duringCapture"].as_bool() == Some(true);
            let permitted = store::read(data_dir).is_ok_and(|s| s.on && s.automatic_cleanup_consent.as_ref() == Some(&current)
                && (!during_capture || s.cleanup_during_capture));
            if !automatic_payload(data_dir, &current, payload) || !permitted {
                tell(app, id, "automatic-result", json!({"reason": Failure::Canceled}));
                return;
            }
            host.cancel();
            *host.operation.lock().unwrap_or_else(|p| p.into_inner()) = Some(Operation {
                id: id.clone(), binding: current, consented: true, automatic: true,
            });
            start(app, host, id, payload);
        }
        "request" => {
            let manual = host.operation.lock().unwrap_or_else(|p| p.into_inner()).as_ref()
                .is_some_and(|op| op.id == *id && !op.automatic);
            if manual { start(app, host, id, payload); }
        }
        _=>{}
    }
}

// Resolve local spellings for everything the user finished saying, including
// words after the provider's draft. The final lookup never calls the provider.
fn confirm_prepared(app: &AppHandle, host: &Host, payload: &Value) -> Option<Value> {
    let state = app.state::<AppState>();
    let current = binding(app);
    let sequence = payload["captureSeq"].as_u64()?;
    let original = payload["original"].as_str()?;
    let proposal = payload["proposal"].as_str()?;
    writing::validate(Mode::Cleanup, original, "").ok()?;
    writing::validate(Mode::Cleanup, proposal, "").ok()?;
    if !automatic_payload(&state.data_dir, &current, payload)
        || !store::read(&state.data_dir).is_ok_and(|s| s.on && s.cleanup_during_capture
            && s.automatic_cleanup_consent.as_ref() == Some(&current)) {
        return None;
    }
    let mut grants = host.prepared.lock().unwrap_or_else(|p| p.into_inner());
    let position = grants.iter().position(|g| payload["preparedId"] == g.request
        && sequence == g.sequence && current == g.binding)?;
    let grant = grants.remove(position)?;
    drop(grants);
    if grant.codex && !richos_core::codex_reviews::read_on(&state.data_dir) { return None; }
    if grant.context.as_ref().is_some_and(|context| !context.current(&state)) {
        return None;
    }
    let started = Instant::now();
    let captured = host.take_context(sequence, &current, false);
    let context = match captured {
        Some(captured) => Some(writing_context::resolve(&state, original,
            payload["richosTarget"].as_bool() == Some(true), payload["company"].as_str(),
            payload["document"].as_str().map(std::path::Path::new),
            Some((&captured.scope, captured.memory)))?),
        None if grant.context.is_none() => None,
        None => return None,
    };
    let corrected = context.as_ref().map_or_else(|| proposal.to_owned(), |c| c.correct(&state, proposal));
    Some(json!({
        "locallyCorrected": corrected != proposal,
        "contextMs": started.elapsed().as_millis() as u64,
        "memoryReady": context.as_ref().is_some_and(|c| c.memory_ready()),
        "documentContext": context.as_ref().is_some_and(|c| c.document_context()),
        "text": writing::format_automatic(original, corrected),
    }))
}

fn start(app:&AppHandle,host:Arc<Host>,id:&str,payload:&Value) {
    let Some(operation)=host.operation.lock().unwrap_or_else(|p|p.into_inner()).clone().filter(|op|op.id==id) else{return};
    let current=binding(app);
    if !operation.permits(id,&current,operation_allowed(app,&operation)) || payload["account"]!=current.account || payload["destination"]!=current.destination {
        if operation.automatic {
            operation.reply(app, "failure", json!({"reason": Failure::Canceled}));
        } else {
            publish_binding(app,id,&current);
        }
        return;
    }
    let received=Instant::now();
    let prepared=(|| {
        if !operation.automatic {
            if let Some(failure)=availability(app,&current) {return Err(failure)}
        }
        let mode: Mode = if operation.automatic { Mode::Cleanup } else {
            serde_json::from_value(payload["mode"].clone()).map_err(|_| Failure::Invalid)?
        };
        let original=payload["original"].as_str().ok_or(Failure::Invalid)?.to_string();
        let instruction = if operation.automatic { String::new() } else {
            payload["instruction"].as_str().ok_or(Failure::Invalid)?.to_string()
        };
        writing::validate(mode,&original,&instruction)?;
        Ok((mode,original,instruction))
    })();
    let (mode,original,instruction)=match prepared {
        Ok(value)=>value,Err(reason)=>{operation.reply(app,"failure",json!({"reason":reason}));return}
    };
    let mut worker=host.worker.lock().unwrap_or_else(|p|p.into_inner());
    if worker.as_ref().is_some_and(|w| !w.join.is_finished() && !w.stop.load(Ordering::Acquire)) {
        operation.reply(app,"failure",json!({"reason":Failure::Unavailable}));return;
    }
    let previous = worker.take();
    let stop=Arc::new(AtomicBool::new(false));let flag=stop.clone();
    let worker_app=app.clone();let worker_id=id.to_string();let owner=host.clone();
    let budget=std::time::Duration::from_millis(payload["budgetMs"].as_u64().unwrap_or(0).min(10_000))
        .saturating_sub(received.elapsed());
    let worker_operation = operation.clone();
    let selected_company = payload["company"].as_str().map(str::to_owned);
    let document = payload["document"].as_str().map(PathBuf::from);
    let richos_target = payload["richosTarget"].as_bool() == Some(true);
    let sequence = payload["captureSeq"].as_u64();
    let during_capture = payload["duringCapture"].as_bool() == Some(true);
    let join=std::thread::Builder::new().name("writing-request".into()).spawn(move || {
        let operation = worker_operation;
        let began=Instant::now();
        let mut previous = PreviousRequest(previous);
        // Engine/profile setup must not occupy the dictation link reader:
        // WillListen and cancellation stay immediately available to local capture.
        let state = worker_app.state::<AppState>();
        let context_started = Instant::now();
        let captured = sequence.and_then(|sequence| owner.take_context(sequence, &operation.binding, !during_capture));
        let context = if operation.automatic && !flag.load(Ordering::Acquire) && (sequence.is_none() || captured.is_some()) {
            writing_context::resolve(&state, &original, richos_target, selected_company.as_deref(),
                document.as_deref(),
                captured.as_ref().map(|context| (context.scope.as_ref(), context.memory.clone())))
        } else {
            None
        };
        let context_ms = context_started.elapsed().as_millis() as u64;
        let memory_ready = context.as_ref().is_some_and(|context| context.memory_ready());
        let document_context = context.as_ref().is_some_and(|context| context.document_context());
        let spelling_hints = context.as_ref().map_or(&[][..], |context| context.hints.as_slice());
        let resolved = |candidate: &str| context.as_ref().is_none_or(|c| c.resolves_hints(&state, &original, candidate));
        let use_local = operation.automatic && resolved(&original);
        let rules = use_local.then(|| writing::local_automatic(&original).or_else(|| {
            // Keep the original here. Apply the spelling only after rechecking
            // the grant immediately before returning the result.
            context.as_ref()?.spelling_finishes_sentence(&state, &original).then(|| original.clone())
        })).flatten();
        let formatted = if use_local && rules.is_none() { owner.formatter.edit(&original) } else { None };
        let attempted_formatter_edit = formatted.is_some();
        let local = rules.or(formatted).filter(|candidate| resolved(candidate));
        let on_device = local.is_some();
        let used_formatter = on_device && attempted_formatter_edit;
        let mut used_codex = false;
        let mut reused_quota_rejection = false;
        let result = (|| {
            if let Some(text) = local {
                return Ok(writing::Revision { text, used_fable: false, spawn_ms: 0, init_frame_ms: None,
                    init_to_result_ms: None, ready_to_result_ms: 0 });
            }
            previous.finish();
            if flag.load(Ordering::Acquire) { return Err(Failure::Canceled); }
            if !spelling_hints.is_empty() && context.as_ref().is_some_and(|c| !c.current(&state)) {
                return Err(Failure::Canceled);
            }
            let request = writing::Request { mode, original: &original, instruction: &instruction, spelling_hints };
            let enabled = operation.automatic && richos_core::codex_reviews::read_on(&state.data_dir);
            let primary = (|| {
                if let Some(failure) = availability(&worker_app, &operation.binding) { return Err(failure); }
                if enabled && owner.editor.waiting_for_reset(&operation.binding.account, richos_core::util::now_millis()) {
                    reused_quota_rejection = true;
                    return Err(Failure::Quota);
                }
                let (bin, profile) = profile(&worker_app, &operation.binding)?;
                let remaining = budget.saturating_sub(began.elapsed());
                if operation.automatic {
                    let allow_fable = state.quota.included_fable_available(&operation.binding.account);
                    let retry_allowed = || binding(&worker_app) == operation.binding
                        && automatic_allowed(&worker_app, &operation.binding)
                        && availability(&worker_app, &operation.binding).is_none()
                        && (spelling_hints.is_empty() || context.as_ref().is_some_and(|c| c.current(&state)));
                    owner.editor.revise_permitted(&bin, &profile, request, &flag,
                        writing::codex::primary_budget(remaining, enabled),
                        writing::AutomaticPolicy { allow_fable, retry_allowed: &retry_allowed })
                } else {
                    writing::revise(&bin, &profile, request, &flag, remaining)
                }
            })();
            match primary {
                Err(failure) if enabled && writing::codex::unavailable(failure) => {
                    let permitted = || !flag.load(Ordering::Acquire) && binding(&worker_app) == operation.binding
                        && automatic_allowed(&worker_app, &operation.binding) && richos_core::codex_reviews::read_on(&state.data_dir)
                        && (spelling_hints.is_empty() || context.as_ref().is_some_and(|c| c.current(&state)));
                    if !permitted() { return Err(Failure::Canceled); }
                    let engine = state.engine_dir.lock().map_err(|_| Failure::Unavailable)?.clone();
                    richos_core::runtime::verify_engine(&engine).map_err(|_| Failure::Unavailable)?;
                    let probe = richos_core::codex_reviews::Probe::system(&richos_core::codex_reviews::search_path());
                    let answer = writing::codex::revise(&probe, &engine, &state.data_dir, request,
                        budget.saturating_sub(began.elapsed()), permitted);
                    used_codex = answer.is_ok();
                    answer
                }
                result => result,
            }
        })();
        let valid=!flag.load(Ordering::Acquire) && owner.operation.lock().unwrap_or_else(|p|p.into_inner()).as_ref()
            .is_some_and(|op|op.permits(&worker_id,&binding(&worker_app),operation_allowed(&worker_app,op)));
        if !valid || (used_codex && !richos_core::codex_reviews::read_on(&state.data_dir)) {
            if operation.automatic {
                operation.reply(&worker_app, "failure", json!({"reason": Failure::Canceled}));
            }
            return;
        }
        match result {
            Ok(result) => {
                let corrected = context.as_ref().map(|context| context.correct(&state, &result.text));
                let locally_corrected = corrected.as_ref().is_some_and(|text| text != &result.text);
                let text = corrected.unwrap_or(result.text);
                let hint_count = spelling_hints.len();
                if let Some(sequence) = sequence.filter(|_| during_capture) {
                    let mut grants = owner.prepared.lock().unwrap_or_else(|p| p.into_inner());
                    if grants.len() >= 3 { grants.pop_front(); }
                    grants.push_back(PreparedGrant { codex: used_codex, request: worker_id.clone(), sequence,
                        binding: operation.binding.clone(), context });
                }
                operation.reply(&worker_app, "proposal", json!({
                    "contextMs": context_ms, "spellingHints": hint_count, "locallyCorrected": locally_corrected,
                    "memoryReady": memory_ready, "documentContext": document_context, "onDevice": on_device, "usedFormatter": used_formatter, "usedCodex": used_codex,
                    "reusedQuotaRejection": reused_quota_rejection,
                    "usedFable": result.used_fable,
                    "text": if operation.automatic { writing::format_automatic(&original, text) } else { text },
                    "spawnMs": result.spawn_ms, "initFrameMs": result.init_frame_ms,
                    "initToResultMs": result.init_to_result_ms, "readyToResultMs": result.ready_to_result_ms,
                }));
            }
            Err(reason) => {
                let mut payload = json!({"reason": reason, "readyToResultMs": began.elapsed().as_millis() as u64});
                if reason != Failure::Canceled {
                    if let Some(context) = &context {
                        let text = context.correct(&state, &original);
                        payload["contextMs"] = json!(context_ms);
                        payload["spellingHints"] = json!(spelling_hints.len());
                        payload["memoryReady"] = json!(memory_ready);
                        payload["documentContext"] = json!(document_context);
                        if text != original {
                            payload["text"] = json!(text);
                            payload["locallyCorrected"] = json!(true);
                        }
                    }
                }
                operation.reply(&worker_app, "failure", payload);
            }
        }
    });
    match join {Ok(join)=>*worker=Some(Worker {stop,join}),Err(_)=>operation.reply(app,"failure",json!({"reason":Failure::Unavailable}))}
}

#[cfg(test)]
mod tests {
    use super::*;
    #[test]
    fn consent_cannot_follow_a_late_result_to_another_account_or_destination() {
        let binding=WritingConsent {account:"current-account".into(),destination:writing::DESTINATION.into()};
        let operation=Operation {id:"current-operation".into(),binding:binding.clone(),consented:true,automatic:false};
        assert!(operation.permits("current-operation",&binding,true));
        assert!(!operation.permits("canceled-operation",&binding,true));
        assert!(!operation.permits("current-operation",&binding,false));
        let mut changed=binding.clone();changed.account="other-account".into();
        assert!(!operation.permits("current-operation",&changed,true));
        changed=binding;changed.destination="https://other.example".into();
        assert!(!operation.permits("current-operation",&changed,true));
        let unapproved=Operation {consented:false,..operation};
        assert!(!unapproved.permits("current-operation",&unapproved.binding,true));
    }
}
