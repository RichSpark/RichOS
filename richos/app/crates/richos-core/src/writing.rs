//! One consented text-only revision, on the current account. No conversation,
//! warm-up, tools or resident provider. The caller owns consent.
pub mod codex;
mod email;
mod grounded;
mod local;
pub mod model_proposal;
pub use plain::{editing_cue, fluent_tail, fluent_with_names};
pub use structure::short_replacement;
pub use umless::contains_retraction;
mod plain;
mod structure;
mod sections;
mod umless;

/// Finish a grounded spoken edit or fluent everyday English on the device.
pub fn local_automatic(text: &str) -> Option<String> {
    if model_proposal::needs_full_edit(text) { return None; }
    let restarted = local::repeated_opening(text);
    let text = restarted.as_deref().unwrap_or(text);
    local::short_text(text).or_else(|| structure::edit(text)).or_else(|| plain::edit(text)).or_else(|| sections::edit(text))
}

/// Use the upstream retraction rule as a hypothesis. The caller checks its
/// word boundaries against the final recognition and the prepared revision.
pub fn retract_ending(text: &str) -> String {
    umless::retract(text)
}

use crate::{engine_profile::EngineProfile, request_classifier::Provider};
use serde::{Deserialize, Serialize};
use serde_json::{json, Value};
use std::{path::Path, sync::atomic::{AtomicBool, Ordering}, time::{Duration, Instant}};

pub const MAX_CHARACTERS: usize = 12_000;
pub const DEADLINE: Duration = Duration::from_secs(10);
pub const DESTINATION: &str = "https://api.anthropic.com";
const FABLE: &str = "claude-fable-5-2";
const OPUS: &str = "claude-opus-5-5";

// Choose on each available draft, including while capture is still running.
// Long replies favor Opus. Cap characters too for speech without word spaces.
fn short_draft(text: &str) -> bool {
    text.split_whitespace().nth(100).is_none() && text.chars().nth(600).is_none()
}

#[derive(Clone, Copy, Debug, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all="kebab-case")]
pub enum Mode { Cleanup, Rewrite }

#[derive(Clone, Copy, Debug, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all="kebab-case")]
pub enum Failure { Empty, Instruction, TooLong, Canceled, Timeout, Quota, Offline, Unavailable, Invalid }

/// Numeric endpoints only. Full text remains in the calling operation's memory.
pub struct Revision {
    pub text: String,
    pub used_fable: bool,
    pub spawn_ms: u64,
    pub init_frame_ms: Option<u64>,
    pub init_to_result_ms: Option<u64>,
    pub ready_to_result_ms: u64,
}

pub fn validate(mode:Mode, original:&str, instruction:&str)->Result<(),Failure> {
    if original.trim().is_empty() {return Err(Failure::Empty)}
    if mode==Mode::Rewrite && instruction.trim().is_empty() {return Err(Failure::Instruction)}
    if original.chars().count().saturating_add(instruction.chars().count())>MAX_CHARACTERS {return Err(Failure::TooLong)}
    Ok(())
}

#[derive(Clone, Copy)]
pub struct Request<'a> {
    pub mode: Mode,
    pub original: &'a str,
    pub instruction: &'a str,
    pub spelling_hints: &'a [String],
}

fn request_text(request: Request<'_>) -> String {
    let mut payload = json!({"action":request.mode,"original":request.original,"instruction":request.instruction});
    if request.mode == Mode::Cleanup && !request.spelling_hints.is_empty() {
        payload["spellingHints"] = json!(request.spelling_hints);
    }
    payload.to_string()
}

pub fn revise(bin:&Path, profile:&EngineProfile, request:Request<'_>, canceled:&AtomicBool,
    budget:Duration)->Result<Revision,Failure> {
    revise_with_model(bin, profile, request, canceled, budget, None)
}

/// Automatic cleanup uses low effort on the selected subscription.
pub fn revise_automatic(bin:&Path, profile:&EngineProfile, request:Request<'_>, canceled:&AtomicBool,
    budget:Duration)->Result<Revision,Failure> {
    AutomaticEditor::default().revise(bin, profile, request, canceled, budget)
}

/// A rejection in the private dictation process can precede the shared quota
/// reading. Remember only the account and retry time, without switching the
/// user's account or placing other Claude work on hold.
#[derive(Default)]
pub struct AutomaticEditor {
    rejected: AccountHold,
    fable: AccountHold,
}

pub struct AutomaticPolicy<'a> {
    pub allow_fable: bool,
    pub retry_allowed: &'a dyn Fn() -> bool,
}

#[derive(Default)]
struct AccountHold(std::sync::Mutex<Option<(String, u64)>>);

impl AccountHold {
    fn active(&self, account: &str, now: u64) -> bool {
        self.0.lock().unwrap_or_else(|p| p.into_inner()).as_ref()
            .is_some_and(|(id, until)| id == account && now < *until)
    }

    fn clear(&self, account: &str) {
        let mut held = self.0.lock().unwrap_or_else(|p| p.into_inner());
        if held.as_ref().is_some_and(|(id, _)| id == account) { *held = None; }
    }

    fn remember(&self, account: &str, reset: Option<u64>, now: u64) {
        // Bare 429 responses may be transient. Recheck even a longer hold
        // occasionally in case the subscription changes before its reset.
        let until = reset.unwrap_or_else(|| now.saturating_add(30_000))
            .min(now.saturating_add(300_000));
        self.hold_until(account, until);
    }

    fn hold_until(&self, account: &str, until: u64) {
        *self.0.lock().unwrap_or_else(|p| p.into_inner()) = Some((account.into(), until));
    }
}

impl AutomaticEditor {
    pub fn waiting_for_reset(&self, account: &str, now: u64) -> bool {
        self.rejected.active(account, now)
    }

    pub fn revise(&self, bin: &Path, profile: &EngineProfile, request: Request<'_>,
        canceled: &AtomicBool, budget: Duration) -> Result<Revision, Failure> {
        self.revise_permitted(bin, profile, request, canceled, budget,
            AutomaticPolicy { allow_fable: true, retry_allowed: &|| true })
    }

    pub fn revise_permitted(&self, bin: &Path, profile: &EngineProfile, request: Request<'_>,
        canceled: &AtomicBool, budget: Duration, policy: AutomaticPolicy<'_>,
    ) -> Result<Revision, Failure> {
        if request.mode != Mode::Cleanup || !request.instruction.is_empty() { return Err(Failure::Invalid); }
        let began = Instant::now();
        let budget = budget.min(DEADLINE);
        let held = profile.claude_account.as_ref().is_some_and(|account|
            self.fable.active(&account.id, crate::util::now_millis()));
        if policy.allow_fable && !held && short_draft(request.original) {
            match revise_with_model(bin, profile, request, canceled, budget, Some((self, FABLE))) {
                Err(Failure::Unavailable) => {
                    if !(policy.retry_allowed)() { return Err(Failure::Canceled); }
                }
                result => return result,
            }
        }
        let mut result = revise_with_model(bin, profile, request, canceled,
            budget.saturating_sub(began.elapsed()), Some((self, OPUS)))?;
        result.ready_to_result_ms = began.elapsed().as_millis() as u64;
        Ok(result)
    }
}

fn revise_with_model(bin:&Path, profile:&EngineProfile, request:Request<'_>, canceled:&AtomicBool,
    budget:Duration, automatic:Option<(&AutomaticEditor, &str)>)->Result<Revision,Failure> {
    let original = request.original;
    validate(request.mode,original,request.instruction)?;
    let began=Instant::now();
    let deadline=began+budget.min(DEADLINE);
    if canceled.load(Ordering::Acquire) {return Err(Failure::Canceled)}
    if Instant::now()>=deadline {return Err(Failure::Timeout)}
    let model = automatic.map(|(_, model)| model);
    let mut live=Provider::new(bin,profile,"app/writing.md","writing").private_text(model).start()
        .map_err(|_|Failure::Unavailable)?;
    let spawn_ms=began.elapsed().as_millis() as u64;
    let request=json!({"type":"user","message":{"role":"user","content":
        request_text(request)}}).to_string();
    let fallback = (model == Some(FABLE)).then_some(OPUS);
    let mut result=live.exchange_with_fallback(request,deadline,||canceled.load(Ordering::Acquire),answer,fallback)
        .map_err(|error|match error.as_str() {
            "writing-quota"=>Failure::Quota,"writing-offline"=>Failure::Offline,
            "writing-invalid"=>Failure::Invalid,_=>Failure::Unavailable,
        });
    let received=Instant::now();
    let used_fable = live.model() == Some(FABLE);
    let fable_limit = model == Some(FABLE) && live.quota_limit.is_some_and(|limit|
        limit.window == crate::claude_accounts::LimitWindow::Fable);
    if fable_limit { result = Err(Failure::Unavailable); }
    if let (Some((editor, model)), Some(account)) = (automatic, &profile.claude_account) {
        let now = crate::util::now_millis();
        let reset = live.quota_limit.and_then(|limit| limit.resets_at);
        if matches!(result, Err(Failure::Quota)) {
            editor.rejected.remember(&account.id, reset, now);
        } else if result.is_ok() {
            editor.rejected.clear(&account.id);
        }
        if model == FABLE && !canceled.load(Ordering::Acquire) && received < deadline {
            if matches!(result, Err(Failure::Unavailable)) || (result.is_ok() && !used_fable) {
                editor.fable.hold_until(&account.id, reset.unwrap_or_else(|| now.saturating_add(300_000)));
            } else if result.is_ok() {
                editor.fable.clear(&account.id);
            }
        }
    }
    let init_frame_ms=live.initialized_at.map(|at|at.saturating_duration_since(began).as_millis() as u64);
    let init_to_result_ms=live.initialized_at.map(|at|received.saturating_duration_since(at).as_millis() as u64);
    // Include the inherited owned-child cleanup in the visible deadline.
    drop(live);
    if canceled.load(Ordering::Acquire) {return Err(Failure::Canceled)}
    if Instant::now()>=deadline {return Err(Failure::Timeout)}
    let text=revision_text(original,&result?)?;
    Ok(Revision {text,used_fable,spawn_ms,init_frame_ms,init_to_result_ms,ready_to_result_ms:began.elapsed().as_millis() as u64})
}

fn revision_text(original:&str, proposal:&str)->Result<String,Failure> {
    // Original edge whitespace belongs to the surrounding document: both a
    // selected paragraph's separator and spaces added by ordinary dictation.
    // Carry it once into the visible proposal, Copy and exact replacement.
    let start=original.len()-original.trim_start().len();
    let end=original.trim_end().len();
    let mut text=original[..start].to_string();
    text.push_str(proposal.trim());
    text.push_str(&original[end..]);
    if text.chars().count()>MAX_CHARACTERS {return Err(Failure::Invalid)}
    Ok(text)
}

/// Apply layout and address formatting supported by the spoken wording.
pub fn format_automatic(original: &str, text: String) -> String {
    let text = grounded::phrase_spacing(original, text);
    let text = email::format(original, text);
    let text = grounded::keep_introductions(original, text);
    if !text.contains("\n1. ") { return text; }
    let spoken: Vec<_> = original.split(['.', '!', '?', '\n']).flat_map(spoken_items).collect();
    if spoken.is_empty() { return text; }
    let original_words = list_words(original);
    let mut formatted = String::with_capacity(text.len());
    for line in text.split_inclusive('\n') {
        if let Some(restored) = restore_list_article(line, &spoken, &original_words) {
            formatted.push_str(&restored);
        } else {
            formatted.push_str(line);
        }
    }
    formatted
}

fn spoken_items(sentence: &str) -> Vec<(usize, Vec<String>)> {
    const MARKERS: [&str; 10] = ["one", "two", "three", "four", "five", "six", "seven", "eight", "nine", "ten"];
    const ORDINALS: [&str; 10] = ["first", "second", "third", "fourth", "fifth", "sixth", "seventh", "eighth", "ninth", "tenth"];
    let mut items: Vec<(usize, Vec<String>)> = Vec::new();
    let mut boundary = true;
    let mut conjunction = false;
    for word in sentence.split_whitespace() {
        let value = word.trim_matches([',', ':', ';']).to_lowercase();
        if boundary && value == "and" && !conjunction { conjunction = true; continue; }
        let number = if boundary {
            let digits = value.parse::<usize>().ok().filter(|n| (1..=99).contains(n));
            let ordinal = ORDINALS.iter().position(|w| *w == value);
            let cardinal = word.ends_with([',', ':']).then(|| MARKERS.iter().position(|w| *w == value)).flatten();
            digits.or_else(|| ordinal.or(cardinal).map(|i| i + 1))
        } else { None };
        if let Some(number) = number {
            items.push((number, Vec::new()));
        } else if let Some((_, words)) = items.last_mut() {
            if conjunction { words.push("and".into()); }
            words.push(value);
        }
        conjunction = false;
        boundary = word.ends_with([',', ':', ';']);
    }
    items
}

fn list_words(text: &str) -> Vec<String> {
    text.split_whitespace().map(|word| word.trim_matches(['.', ',', ':', ';', '?', '!']).to_lowercase()).collect()
}

fn restore_list_article(line: &str, spoken: &[(usize, Vec<String>)], original_words: &[String]) -> Option<String> {
    let (number, item) = line.split_once(". ")?;
    let number = number.parse::<usize>().ok()?;
    let mut matching = spoken.iter().filter(|(position, _)| *position == number);
    let (_, source) = matching.next()?;
    // Conflicting readings of the same item and explicitly stated replacement
    // wording take priority over mechanical article recovery.
    let written = list_words(item);
    if matching.next().is_some() || written.len() < 3 || source.len() != written.len() + 1
        || original_words.windows(written.len()).any(|words| words == written)
    {
        return None;
    }
    let position = (1..written.len()).find(|&index| {
        matches!(source[index].as_str(), "a" | "an" | "the")
            && source[..index] == written[..index] && source[index + 1..] == written[index..]
    })?;
    let mut after_space = true;
    let offset = item.char_indices().filter_map(|(offset, ch)| {
        let starts = after_space && !ch.is_whitespace();
        after_space = ch.is_whitespace();
        starts.then_some(offset)
    }).nth(position)? + line.len() - item.len();
    Some(format!("{}{} {}", &line[..offset], source[position], &line[offset..]))
}

fn answer(frame:&Value)->Result<String,String> {
    if frame["is_error"]==true {
        let category=frame["subtype"].as_str().unwrap_or_default();
        return Err(match category {
            "error_rate_limit"|"rate_limit_error"=>"writing-quota",
            "error_api_connection"|"api_connection_error"=>"writing-offline",
            "authentication_error"|"error_authentication"|"server_error"|"overloaded_error"|
            "not_found_error"|"model_not_found"|"permission_error"=>"writing-unavailable",
            _ if matches!(frame["api_error_status"].as_u64(), Some(403 | 404))=>"writing-unavailable",
            _=>"writing-invalid",
        }.into())
    }
    let text=frame["result"].as_str().ok_or("writing-invalid")?;
    if text.trim().is_empty() || text.chars().count()>MAX_CHARACTERS || text.contains('\0') {return Err("writing-invalid".into())}
    Ok(text.to_string())
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::request_classifier::tests::fixture;

    #[test]
    fn a_late_explanation_cannot_replace_the_nearest_unrelated_phrase() {
        let raw = "Budget fifty for travel. Please file the report with the team. No, wait, the fifty was last month. Travel is eighty now.";
        assert!(local_automatic(raw).is_none());
        assert!(!model_proposal::eligible(raw));
        assert!(!short_replacement("the deposit was refunded".split_whitespace()));
        assert!(short_replacement("the larger deposit if the client agrees".split_whitespace()));
    }

    #[test]
    fn word_preserving_paths_defer_unresolved_formatting_and_sentence_restarts() {
        for raw in [
            "Meet me on Thursday at the office for the quarterly review. Change that to Friday.",
            "Send the invoice to the client today. Change that to tomorrow.",
            "Call the bank about the loan on Wednesday morning. Never mind, call them on Thursday.",
            "Please deliver the package on Tuesday. I meant Wednesday.",
            "Meet us on Friday, change it to Monday.",
            "Book a table. Nevermind, we will stay home.",
            "Label the crate all caps fragile before shipping.",
            "Use camel case reader count for the field.",
            "Notes for today. Indent. Bring the file.",
            "Write to kim at the office dot net, new line. Please confirm.",
            "The team is ready. The team is ready. We can begin.",
        ] {
            assert!(local_automatic(raw).is_none(), "{raw}");
            assert!(!fluent_with_names(raw, |_| true), "{raw}");
            assert!(!model_proposal::eligible(raw), "{raw}");
        }
        assert!(!model_proposal::needs_full_edit("The work is very, very important."));
        assert!(!model_proposal::needs_full_edit("No. No. The case is still open."));
        assert!(!model_proposal::needs_full_edit("We can change the plan if you change your mind."));
    }

    #[test]
    fn text_and_instruction_share_one_limit_without_truncation() {
        assert_eq!(validate(Mode::Rewrite,"draft",""),Err(Failure::Instruction));
        assert_eq!(validate(Mode::Cleanup,&"a".repeat(MAX_CHARACTERS),""),Ok(()));
        assert_eq!(validate(Mode::Rewrite,&"a".repeat(MAX_CHARACTERS),"edit"),Err(Failure::TooLong));
        assert_eq!(answer(&json!({"result":"Proposal\n\n"})).unwrap(),"Proposal\n\n");
        assert!(answer(&json!({"result":""})).is_err());
    }

    #[test]
    fn revisions_keep_original_boundary_whitespace_without_duplication() {
        for (original,proposal,wanted) in [
            ("Review the forecast.\n","Please review it.\n","Please review it.\n"),
            ("Review it.\r\n\r\n","Please review it.","Please review it.\r\n\r\n"),
            ("Review it.\u{2029}","Please review it.\n","Please review it.\u{2029}"),
            ("Review it.","Please review it.\n\n","Please review it."),
            (" So we need the forecast.","So we need the forecast."," So we need the forecast."),
            ("So we need the forecast. ","So we need the forecast.","So we need the forecast. "),
            (" \tReview it. \r\n","  Please review it. \n"," \tPlease review it. \r\n"),
        ] {assert_eq!(revision_text(original,proposal).unwrap(),wanted);}
        assert_eq!(revision_text("Original.\n",&"x".repeat(MAX_CHARACTERS)),Err(Failure::Invalid),
            "Restoring a selected separator cannot exceed the output bound");
    }

    #[test]
    fn automatic_cleanup_preserves_numbered_list_separator() {
        let draft = "Include these items:\n1. A first item\n2. A second item";
        let spaced = "Include these items: \n1. A first item\n2. A second item";
        for text in [draft, spaced] {
            assert_eq!(format_automatic("", text.into()), text);
        }
        assert_eq!(format_automatic("","A plain sentence.".into()), "A plain sentence.");
    }

    #[test]
    fn automatic_cleanup_recovers_a_spoken_list_article_without_undoing_a_revision() {
        let revised = "The agenda: \n1. Check badges\n2. Review allocation of available desks\n3. Confirm payment";
        let original = "The agenda. One, check badges. Two, review allocation of the available desks. And three, confirm payment.";
        let expected = revised.replace("of available", "of the available");
        assert_eq!(format_automatic(original, revised.into()), expected);
        assert_eq!(format_automatic(original, expected.clone()), expected);
        let inline = "The agenda: one, check badges, two, review allocation of the available desks, and 3 confirm payment.";
        assert_eq!(format_automatic(inline, revised.into()), expected);
        let ordinals = "First check badges, second review allocation of the available desks, third confirm payment.";
        assert_eq!(format_automatic(ordinals, revised.into()), expected);
        let altered = format!("{original} Change that to review allocation of available desks.");
        assert_eq!(format_automatic(&altered, revised.into()), revised);
        let rewritten = revised.replace("available desks", "office desks");
        assert_eq!(format_automatic(original, rewritten.clone()), rewritten);
    }

    #[test]
    fn explicit_request_uses_only_exact_text_and_instruction_and_exits() {
        let (root,bin,profile,_)=fixture(r#"
assert sys.argv[sys.argv.index('--tools')+1]==''
assert '--no-session-persistence' in sys.argv
assert '--disable-slash-commands' in sys.argv
assert sys.argv[sys.argv.index('--debug-file')+1]=='/dev/null'
assert os.environ['CLAUDE_CODE_MAX_RETRIES']=='0'
assert os.environ['CLAUDE_CODE_DISABLE_NONESSENTIAL_TRAFFIC']=='1'
assert 'CLAUDE_CODE_PROVIDER_MANAGED_BY_HOST' not in os.environ
assert os.environ.get('CLAUDE_CODE_ENABLE_TELEMETRY') is None
assert os.environ.get('DISABLE_TELEMETRY')=='1'
open('argv.json','w').write(json.dumps(sys.argv))
print(json.dumps({'type':'system','subtype':'init','tools':[]}),flush=True)
for line in sys.stdin:
    payload=json.loads(json.loads(line)['message']['content'])
    open('asked.json','w').write(json.dumps(payload))
    result='Please review the £36,000 forecast by Monday.\n'
    print(json.dumps({'type':'assistant','message':{'model':'claude-haiku-5-5','content':[{'type':'text','text':result}]}}),flush=True)
    print(json.dumps({'type':'result','is_error':False,'result':result}),flush=True)
"#);
        let result=revise(&bin,&profile,Request {mode:Mode::Rewrite,original:" Review £36,000 by Monday.\n",instruction:"Make this more polite.",spelling_hints:&[]},&AtomicBool::new(false),DEADLINE).unwrap();
        assert_eq!(result.text," Please review the £36,000 forecast by Monday.\n");
        let asked:Value=serde_json::from_str(&std::fs::read_to_string(profile.state.join("writing/asked.json")).unwrap()).unwrap();
        assert_eq!(asked,json!({"action":"rewrite","original":" Review £36,000 by Monday.\n","instruction":"Make this more polite."}));
        let args:Vec<String>=serde_json::from_str(&std::fs::read_to_string(profile.state.join("writing/argv.json")).unwrap()).unwrap();
        assert!(!args.iter().any(|a|a.contains("£36,000")),"User content never enters process arguments");
        assert_eq!(args[args.iter().position(|a|a=="--system-prompt").unwrap()+1],std::fs::read_to_string(profile.engine.join("app/writing.md")).unwrap());
        assert!(result.spawn_ms<=result.ready_to_result_ms);
        assert!(result.init_frame_ms.is_some_and(|n|n<=result.ready_to_result_ms));
        assert!(result.init_to_result_ms.is_some_and(|n|n<=result.ready_to_result_ms));
        std::fs::remove_dir_all(root).unwrap();
    }

    #[test]
    fn automatic_cleanup_uses_pinned_low_effort_editor_even_without_init_frame() {
        let (root,bin,profile,_)=fixture(r#"
assert sys.argv[sys.argv.index('--model')+1]=='claude-fable-5-2'
assert sys.argv[sys.argv.index('--effort')+1]=='low'
assert sys.argv[sys.argv.index('--tools')+1]==''
for line in sys.stdin:
    request=json.loads(json.loads(line)['message']['content'])
    assert request=={'action':'cleanup','original':'Keep the refusal.','instruction':'','spellingHints':['HarborDesk']}
    print(json.dumps({'type':'assistant','message':{'model':'claude-fable-5-2','content':[{'type':'text','text':'Keep the refusal.'}]}}),flush=True)
    print(json.dumps({'type':'result','is_error':False,'result':'Keep the refusal.'}),flush=True)
"#);
        let result=revise_automatic(&bin,&profile,Request {mode:Mode::Cleanup,original:"Keep the refusal.",instruction:"",spelling_hints:&["HarborDesk".into()]},&AtomicBool::new(false),DEADLINE).unwrap();
        assert_eq!(result.text,"Keep the refusal.");
        assert_eq!(result.init_frame_ms,None);
        assert_eq!(result.init_to_result_ms,None);
        std::fs::remove_dir_all(root).unwrap();
    }

    #[test]
    fn cancellation_before_submission_starts_no_provider() {
        let (root,bin,profile,_)=fixture("");
        assert!(matches!(revise(&bin,&profile,Request {mode:Mode::Cleanup,original:"draft",instruction:"",spelling_hints:&[]},&AtomicBool::new(true),DEADLINE),Err(Failure::Canceled)));
        std::fs::remove_dir_all(root).unwrap();
    }

    #[test]
    fn cancellation_stops_an_actual_request_and_reaps_its_provider() {
        let (root,bin,profile,_)=fixture(r#"
for line in sys.stdin:
    open('submitted.pid.tmp','w').write(str(os.getpid()))
    os.replace('submitted.pid.tmp','submitted.pid')
    time.sleep(120) # Hang fixture; cancellation and child reaping decide the verdict.
"#);
        let marker=profile.state.join("writing/submitted.pid");
        let stop=std::sync::Arc::new(AtomicBool::new(false));let canceled=stop.clone();
        let worker=std::thread::spawn(move||revise(&bin,&profile,Request {mode:Mode::Cleanup,original:"Keep £36,000 and Monday.",instruction:"",spelling_hints:&[]},&canceled,DEADLINE));
        let guard=Instant::now()+Duration::from_secs(30);
        // A finite hang guard, not a latency verdict: wait for actual submitted input.
        while !marker.exists() {
            if Instant::now()>=guard {panic!("The fixture never received its request")}
            std::thread::sleep(Duration::from_millis(10));
        }
        let pid:i32=std::fs::read_to_string(marker).unwrap().parse().unwrap();
        stop.store(true,Ordering::Release);
        assert!(matches!(worker.join().unwrap(),Err(Failure::Canceled)));
        assert_eq!(unsafe {libc::kill(pid,0)},-1,"The owned provider must be gone after cancellation");
        std::fs::remove_dir_all(root).unwrap();
    }

    #[test]
    fn a_stalled_request_returns_timeout_without_retrying() {
        let (root,bin,profile,_)=fixture(r#"
for line in sys.stdin:
    with open('requests','a') as log: log.write('request\n')
    time.sleep(120) # The production deadline ends this child, not a success-path sleep.
"#);
        let result=revise(&bin,&profile,Request {mode:Mode::Cleanup,original:"No commitment before Friday.",instruction:"",spelling_hints:&[]},&AtomicBool::new(false),DEADLINE);
        assert!(matches!(result,Err(Failure::Timeout)));
        assert_eq!(std::fs::read_to_string(profile.state.join("writing/requests")).unwrap(),"request\n");
        std::fs::remove_dir_all(root).unwrap();
    }

    #[test]
    fn short_drafts_use_fable_and_long_or_held_drafts_use_opus() {
        assert!(short_draft(&"word ".repeat(100)));
        assert!(!short_draft(&"word ".repeat(101)));
        assert!(!short_draft(&"語".repeat(601)));
        let (root, bin, profile, _) = fixture(r#"
model=sys.argv[sys.argv.index('--model')+1]
assert model=='claude-opus-5-5'
assert sys.argv[sys.argv.index('--effort')+1]=='low'
sys.stdin.readline()
print(json.dumps({'type':'assistant','message':{'model':model,'content':[]}}),flush=True)
print(json.dumps({'type':'result','is_error':False,'result':'Edited.'}),flush=True)
"#);
        let editor = AutomaticEditor::default();
        let long = "word ".repeat(101);
        for (original, allow_fable) in [(long.trim(), true), ("Short.", false)] {
            let request = Request { mode: Mode::Cleanup, original, instruction: "", spelling_hints: &[] };
            let result = editor.revise_permitted(&bin, &profile, request, &AtomicBool::new(false),
                DEADLINE, AutomaticPolicy { allow_fable, retry_allowed: &|| false }).unwrap();
            assert!(!result.used_fable);
        }
        std::fs::remove_dir_all(root).unwrap();
    }

    #[test]
    fn fable_only_limit_uses_opus_and_remembers_only_that_account() {
        let (root, bin, mut profile, _) = fixture(r#"
import time
model=sys.argv[sys.argv.index('--model')+1]
sys.stdin.readline()
with open('models','a') as log: log.write(model+'\n')
if model=='claude-fable-5-2':
    print(json.dumps({'type':'rate_limit_event','rate_limit_info':{
        'status':'rejected','rateLimitType':'seven_day_fable','resetsAt':int(time.time())+3600}}),flush=True)
else:
    print(json.dumps({'type':'assistant','message':{'model':model,'content':[]}}),flush=True)
    print(json.dumps({'type':'result','is_error':False,'result':'Edited.'}),flush=True)
"#);
        profile.claude_account = Some(crate::claude_accounts::Account {
            id: "first".into(), label: "First".into(), folder: None,
        });
        let editor = AutomaticEditor::default();
        let request = Request { mode: Mode::Cleanup, original: "Keep it.", instruction: "", spelling_hints: &[] };
        for _ in 0..2 {
            let result = editor.revise(&bin, &profile, request, &AtomicBool::new(false), DEADLINE).unwrap();
            assert_eq!(result.text, "Edited.");
            assert!(!result.used_fable);
        }
        let now = crate::util::now_millis();
        assert!(!editor.waiting_for_reset("first", now));
        assert!(editor.fable.active("first", now + 600_000));
        assert!(!editor.fable.active("first", now + 3_601_000));
        assert!(!editor.fable.active("second", now));
        assert_eq!(std::fs::read_to_string(profile.state.join("writing/models")).unwrap(),
            "claude-fable-5-2\nclaude-opus-5-5\nclaude-opus-5-5\n");
        std::fs::remove_dir_all(root).unwrap();
    }

    #[test]
    fn an_opus_answer_to_a_fable_request_is_used_once() {
        let (root, bin, profile, _) = fixture(r#"
assert sys.argv[sys.argv.index('--model')+1]=='claude-fable-5-2'
sys.stdin.readline()
with open('requests','a') as log: log.write('request\n')
print(json.dumps({'type':'assistant','message':{'model':'claude-opus-5-5','content':[]}}),flush=True)
print(json.dumps({'type':'result','is_error':False,'result':'Edited.'}),flush=True)
"#);
        let request = Request { mode: Mode::Cleanup, original: "Keep it.", instruction: "", spelling_hints: &[] };
        let result = AutomaticEditor::default().revise_permitted(&bin, &profile, request,
            &AtomicBool::new(false), DEADLINE, AutomaticPolicy { allow_fable: true, retry_allowed: &|| false }).unwrap();
        assert_eq!(result.text, "Edited.");
        assert!(!result.used_fable);
        assert_eq!(std::fs::read_to_string(profile.state.join("writing/requests")).unwrap(),"request\n");
        std::fs::remove_dir_all(root).unwrap();
    }

    #[test]
    fn unavailable_fable_rechecks_permission_before_another_submission() {
        let (root, bin, profile, _) = fixture(r#"
sys.stdin.readline()
with open('requests','a') as log: log.write('request\n')
print(json.dumps({'type':'result','is_error':True,'api_error_status':404}),flush=True)
"#);
        let request = Request { mode: Mode::Cleanup, original: "Keep it.", instruction: "", spelling_hints: &[] };
        let result = AutomaticEditor::default().revise_permitted(&bin, &profile, request,
            &AtomicBool::new(false), DEADLINE, AutomaticPolicy { allow_fable: true, retry_allowed: &|| false });
        assert!(matches!(result, Err(Failure::Canceled)));
        assert_eq!(std::fs::read_to_string(profile.state.join("writing/requests")).unwrap(),"request\n");
        std::fs::remove_dir_all(root).unwrap();
    }

    #[test]
    fn automatic_rejection_expires_at_the_reported_reset_for_this_account_only() {
        let (root, bin, mut profile, _) = fixture(r#"
import time
for line in sys.stdin:
    print(json.dumps({'type':'rate_limit_event','rate_limit_info':{
        'status':'rejected','resetsAt':int(time.time())+90}}),flush=True)
"#);
        profile.claude_account = Some(crate::claude_accounts::Account {
            id: "first".into(), label: "First".into(), folder: None,
        });
        let editor = AutomaticEditor::default();
        let request = Request { mode:Mode::Cleanup, original:"Keep it.", instruction:"", spelling_hints:&[] };
        assert!(matches!(editor.revise(&bin, &profile, request, &AtomicBool::new(false), DEADLINE), Err(Failure::Quota)));
        let now = crate::util::now_millis();
        assert!(editor.waiting_for_reset("first", now + 60_000));
        assert!(!editor.waiting_for_reset("first", now + 90_000));
        assert!(!editor.waiting_for_reset("second", now));
        editor.rejected.remember("first", None, now);
        assert!(editor.waiting_for_reset("first", now + 29_999));
        assert!(!editor.waiting_for_reset("first", now + 30_000));
        editor.rejected.remember("first", Some(now - 1), now);
        assert!(!editor.waiting_for_reset("first", now));
        std::fs::remove_dir_all(root).unwrap();
    }

    #[test]
    fn a_real_quota_signal_stops_without_switching_or_repeating() {
        let (root,bin,profile,_)=fixture(r#"
for line in sys.stdin:
    print(json.dumps({'type':'rate_limit_event','rate_limit_info':{'status':'rejected'}}),flush=True)
"#);
        assert!(matches!(revise(&bin,&profile,Request {mode:Mode::Cleanup,original:"Keep the original.",instruction:"",spelling_hints:&[]},&AtomicBool::new(false),DEADLINE),Err(Failure::Quota)));
        std::fs::remove_dir_all(root).unwrap();
    }
}
