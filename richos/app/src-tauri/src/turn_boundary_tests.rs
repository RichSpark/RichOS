//! Typed, spoken and phone handoffs wake Stu through the same durable peer inbox.
//! Writing an operational assignment is not a second dispatch channel.

use super::*;
use richos_core::assignment::{self, AssignmentState, Registration};
use richos_core::cognition::TurnItem;
use richos_core::entity::ThreadBinding;
use richos_core::work_host::{SilentNotifier, WorkHost};
use std::path::PathBuf;
use std::sync::Mutex;
use std::time::{Duration, Instant};

/// The conversation's lease, registering what he asked for the way the assignment tool does.
struct WritesItDown {
    state: PathBuf,
    scope: Option<(ThreadBinding, String, String)>,
}

impl Cognition for WritesItDown {
    fn session_id(&self) -> &str {
        "writes-it-down"
    }

    /// The host's scope for the visible turn: the binding, the turn and his exact words —
    /// the same three facts the real tool's scope file carries.
    fn prepare_work_turn(
        &mut self,
        binding: &ThreadBinding,
        _turn: &str,
        original_turn: &str,
        input: richos_core::cognition::WorkTurnInput<'_>,
        _on_item: &mut dyn FnMut(TurnItem),
    ) -> Result<(), CognitionError> {
        self.scope = Some((binding.clone(), original_turn.to_string(), input.text.to_string()));
        Ok(())
    }
    fn prompt(&mut self, _: &str, on_item: &mut dyn FnMut(TurnItem)) -> Result<String, CognitionError> {
        let (binding, turn, text) = self.scope.take().expect("the host scopes every visible turn");
        let digest = ring::digest::digest(&ring::digest::SHA256, text.as_bytes());
        let request = Registration {
            entity_id: binding.entity_id().to_string(),
            thread_id: binding.thread_id().to_string(),
            obligation_id: format!("obligation-{turn}"),
            instruction_ledger_ref: format!("ledger:{}:{turn}", binding.thread_id()),
            instruction_sha256: digest.as_ref().iter().map(|b| format!("{b:02x}")).collect(),
            title: text,
            repositories: Vec::new(),
            needs_screen: false,
        };
        assignment::register(&self.state, &request).map_err(|e| CognitionError::Protocol(e.to_string()))?;
        let scope=richos_core::status_tools::StatusToolScope {version:1,state_root:self.state.clone(),
            entity_id:binding.entity_id().to_string(),thread_id:binding.thread_id().to_string()};
        let path=self.state.join(format!("{}-status.json",binding.thread_id()));
        richos_core::session_tools::bind(&path,&scope,"writes-it-down","rich",None).map_err(CognitionError::Protocol)?;
        richos_core::session_tools::send(&path,&scope,serde_json::json!({"text":request.title})).map_err(CognitionError::Protocol)?;
        on_item(TurnItem::Text { seq: 0, text: "On it!" });
        Ok("end_turn".into())
    }
}

/// The conversation's factory: every front desk is a `WritesItDown`.
struct ConversationDesks(PathBuf);

impl LeaseFactory for ConversationDesks {
    fn spawn(&self) -> Result<Box<dyn Cognition>, CognitionError> {
        Ok(Box::new(WritesItDown { state: self.0.clone(), scope: None }))
    }
}

/// The work host's factory: records the conversation every work lease is asked for, then
/// refuses, so the observation is the start and nothing else happens.
struct RecordsWorkStarts(Arc<Mutex<Vec<String>>>);

impl LeaseFactory for RecordsWorkStarts {
    fn spawn(&self) -> Result<Box<dyn Cognition>, CognitionError> {
        Err(CognitionError::Protocol("not a conversation factory".into()))
    }
    fn spawn_work(&self, binding: &ThreadBinding) -> Result<Box<dyn Cognition>, CognitionError> {
        self.0.lock().unwrap().push(binding.thread_id().to_string());
        Ok(Box::new(richos_core::cognition::MockCognition::new("independent-stu", vec![])))
    }
}

struct Mac {
    root: PathBuf,
    state: PathBuf,
    spine: Mutex<Spine>,
    work: Arc<WorkHost>,
    started: Arc<Mutex<Vec<String>>>,
    control: TurnControl,
    shown: String,
    other: String,
}

fn a_mac(tag: &str) -> Mac {
    let root = std::env::temp_dir().join(format!(
        "richos-turn-boundary-{tag}-{}-{}",
        std::process::id(),
        richos_core::util::now_millis()
    ));
    let state = root.join("engine-state");
    std::fs::create_dir_all(&state).unwrap();
    let mut spine = Spine::new(Ledger::open(root.join("conversation-ledger.jsonl")).unwrap());
    spine.set_entity_registry(
        EntityRegistry::new(vec![Entity::new("alpha", "Alpha", &["/fixture/alpha"]).unwrap()]).unwrap(),
    );
    let alpha = EntityId::parse("alpha").unwrap();
    let shown = spine.create_thread("The proposal", &alpha).unwrap();
    let other = spine.create_thread("The hiring plan", &alpha).unwrap();
    spine.switch_thread(&shown).unwrap();
    spine.set_lease_factory(Box::new(ConversationDesks(state.clone())));
    let control = TurnControl::open(root.join("intake.jsonl")).unwrap();
    spine.set_turn_control(control.clone());
    let started = Arc::new(Mutex::new(Vec::new()));
    let work = WorkHost::new(
        &state,
        Box::new(RecordsWorkStarts(started.clone())),
        Arc::new(SilentNotifier),

    );
    work.start();
    Mac { root, state, spine: Mutex::new(spine), work, started, control, shown, other }
}

impl Mac {
    fn states(&self, thread: &str) -> Vec<AssignmentState> {
        assignment::read_all(&self.state, "alpha", thread)
            .unwrap_or_default()
            .into_iter()
            .map(|row| row.state)
            .collect()
    }
    /// Bounded: the runner is a thread of its own, so the start is awaited, never assumed.
    fn work_started_on(&self, thread: &str, within: Duration) -> bool {
        let deadline = Instant::now() + within;
        loop {
            if self.started.lock().unwrap().iter().any(|t| t == thread) {
                return true;
            }
            if Instant::now() >= deadline {
                return false;
            }
            std::thread::sleep(Duration::from_millis(10));
        }
    }
    fn finish(self) {
        self.work.shutdown();
        std::fs::remove_dir_all(&self.root).expect("the test's own directory could not be removed");
    }
}

const HIS_TASK: &str = "land the three branches";

#[test]
fn work_he_gives_aloud_starts_without_a_typed_message() {
    let mac = a_mac("spoken");
    let binding = mac.spine.lock().unwrap().active_binding().unwrap().clone();
    run_the_spoken_turn(&mac.spine, &mac.work, &binding, HIS_TASK, false);
    assert_eq!(mac.states(&mac.shown).len(), 1, "positive control: the spoken turn wrote the task down");
    assert!(
        mac.work_started_on(&mac.shown, Duration::from_secs(10)),
        "a task he gave aloud is still Registered with nothing started: {:?}",
        mac.states(&mac.shown)
    );
    mac.finish();
}

#[test]
fn work_he_gives_from_the_phone_starts_without_a_typed_message() {
    let mac = a_mac("phone");
    // His phone is on the OTHER conversation, not the one the Mac shows.
    mac.control
        .submit_from_channel(&mac.other, Some(EntityId::parse("alpha").unwrap()), HIS_TASK, "phone")
        .unwrap();
    drain_incoming_messages(&mac.spine, &mac.work).unwrap();
    assert_eq!(mac.states(&mac.other).len(), 1, "positive control: the phone's turn wrote the task down");
    assert!(
        mac.work_started_on(&mac.other, Duration::from_secs(10)),
        "a task he gave from the phone is still Registered with nothing started: {:?}",
        mac.states(&mac.other)
    );
    assert!(mac.states(&mac.shown).is_empty(), "nothing was given on the conversation the Mac shows");
    mac.finish();
}

/// **The door is what starts it, and nothing else does.** The same turn run straight through
/// the spine, with no boundary, leaves the task `Registered` and nothing asked for: the host
/// has no timer that would have picked it up, so the two tests above are measuring the door.
#[test]
fn the_boundary_wakes_peer_input_without_dispatching_the_record() {
    let mac = a_mac("door");
    let mut spine = mac.spine.lock().unwrap();
    spine.submit_prompt_spoken(HIS_TASK, Source::Jam, false).unwrap();
    std::thread::sleep(Duration::from_millis(300));
    assert_eq!(mac.states(&mac.shown), vec![AssignmentState::Registered]);
    assert!(mac.started.lock().unwrap().is_empty(), "nothing may start work but a turn boundary");
    assert_eq!(adopt_at_the_turn_boundary(spine, &mac.work), 0, "records never independently dispatch");
    assert!(mac.work_started_on(&mac.shown, Duration::from_secs(10)));
    mac.finish();
}

// ---------------------------------------------------------------------------------------
// EVERY ENTRANCE, BY NAME
// ---------------------------------------------------------------------------------------

/// The calls that run one of his turns. A shell line that makes one must be followed by a
/// boundary door before the next function begins.
const RUNS_HIS_TURNS: [&str; 11] = [
    ".submit_prompt(",
    ".submit_prompt_to(",
    ".submit_prompt_to_provenance(",
    ".submit_background_prompt(",
    ".submit_prompt_spoken(",
    ".submit_spoken_to(",
    ".poll_intake(",
    ".reconcile_intake(",
    ".recover_after_restart(",
    ".recover_after_restart_except(",
    "::prime_front_desk_without_the_spine(",
];

/// The doors: the one function that adopts, and the two entrance functions that end in it.
const DOORS: [&str; 3] = ["adopt_at_the_turn_boundary(", "run_the_spoken_turn(", "drain_incoming_messages("];

/// The shell's shipped source with every `#[cfg(test)]` item removed, as `(file, line no, line)`.
/// Braces are counted per line outside `//` comments; test items here are ordinary modules.
fn shipped_lines(file: &str, source: &str) -> Vec<(String, usize, String)> {
    let mut out = Vec::new();
    let mut skipping = false;
    let mut depth: i64 = 0;
    let mut entered = false;
    for (n, line) in source.lines().enumerate() {
        let code = line.split("//").next().unwrap_or("");
        if !skipping && line.trim() == "#[cfg(test)]" {
            skipping = true;
            depth = 0;
            entered = false;
            continue;
        }
        if skipping {
            for c in code.chars() {
                match c {
                    '{' => {
                        depth += 1;
                        entered = true;
                    }
                    '}' => depth -= 1,
                    _ => {}
                }
            }
            // `mod x;` (a file module) ends at its semicolon; a block ends when it closes.
            if (!entered && code.trim_end().ends_with(';')) || (entered && depth == 0) {
                skipping = false;
            }
            continue;
        }
        out.push((file.to_string(), n + 1, line.to_string()));
    }
    out
}

fn is_fn_start(line: &str) -> bool {
    let t = line.trim_start();
    let t = t.strip_prefix("pub(crate) ").or_else(|| t.strip_prefix("pub ")).unwrap_or(t);
    let t = t.strip_prefix("async ").unwrap_or(t);
    t.starts_with("fn ")
}

/// Every shipped line that runs his turn, and whether a door follows it inside its function.
fn entrances() -> Vec<(String, usize, bool)> {
    let files = [
        ("src/main.rs", include_str!("main.rs")),
        ("src/phone/bridge.rs", include_str!("phone/bridge.rs")),
    ];
    let mut found = Vec::new();
    for (file, source) in files {
        let lines = shipped_lines(file, source);
        for (i, (_, n, line)) in lines.iter().enumerate() {
            let code = line.split("//").next().unwrap_or("");
            if !RUNS_HIS_TURNS.iter().any(|call| code.contains(call)) {
                continue;
            }
            let door = lines[i..]
                .iter()
                .skip(1)
                .take_while(|(_, _, next)| !is_fn_start(next))
                .any(|(_, _, next)| DOORS.iter().any(|d| next.split("//").next().unwrap_or("").contains(d)));
            found.push((file.to_string(), *n, door));
        }
    }
    found
}

#[test]
fn every_entrance_that_runs_his_turns_adopts_at_its_boundary() {
    let found = entrances();
    eprintln!("entrances that run his turns: {found:?}");
    // Positive control: the scan sees every entrance there is. Typed (three roads), spoken,
    // phone, priming and boot, seven lines. A new entrance changes this count on purpose.
    assert_eq!(
        found.len(),
        7,
        "the shell's entrances that run his turns changed; each needs a turn-boundary door: {found:?}"
    );
    let missing: Vec<_> = found.iter().filter(|(_, _, door)| !door).collect();
    assert!(missing.is_empty(), "these run his turns and never adopt what they wrote down: {missing:?}");
}

#[test]
fn the_voice_callback_and_the_phone_drain_go_through_their_doors() {
    let main = shipped_lines("src/main.rs", include_str!("main.rs"));
    let bridge = shipped_lines("src/phone/bridge.rs", include_str!("phone/bridge.rs"));
    let calls = |lines: &[(String, usize, String)], door: &str| {
        lines.iter().filter(|(_, _, l)| l.split("//").next().unwrap_or("").contains(door)).count()
    };
    // The voice callback's one call, and the phone drain's.
    assert_eq!(calls(&main, "run_the_spoken_turn(&state.spine, &state.work"), 1, "the voice callback must end in its door");
    assert_eq!(calls(&bridge, "crate::dispatch_incoming_messages(&self.app, &thread)"), 1, "the phone must drain through its door");
    // The scan's own negative control: a door removed from the text is seen as missing.
    let broken = include_str!("main.rs").replace("adopt_at_the_turn_boundary(&mut spine, &work);", "");
    let lines = shipped_lines("src/main.rs", &broken);
    let recovery = lines.iter()
        .position(|(_, _, l)| l.contains("spine.recover_after_restart_except("))
        .expect("the startup recovery entrance must be present in the scan");
    let adopted = lines[recovery..]
        .iter()
        .skip(1)
        .take_while(|(_, _, l)| !is_fn_start(l))
        .any(|(_, _, l)| DOORS.iter().any(|d| l.split("//").next().unwrap_or("").contains(d)));
    assert!(!adopted, "the scan must notice a missing door, or it proves nothing");
}

#[test]
fn opening_the_just_created_chat_keeps_the_first_live_reply_visible() {
    let dir = tempfile::tempdir().unwrap();
    let mut spine = Spine::new(Ledger::open(dir.path().join("ledger.jsonl")).unwrap());
    spine.set_entity_registry(EntityRegistry::new(vec![
        Entity::new("alpha", "Alpha", &["/fixture/alpha"]).unwrap(),
    ]).unwrap());
    let entity = EntityId::parse("alpha").unwrap();
    let id = create_for_composer(&mut spine, "Chart", &entity, None).unwrap();
    let sent = spine.active_binding().unwrap().clone();
    let reader = spine.reader();
    let control = TurnControl::open(dir.path().join("intake.jsonl")).unwrap();
    control.for_thread(&id).begin_turn(richos_core::steering::ActiveTurn {
        thread_id: id.clone(), turn_id: "first".into(), entity_id: Some(entity), started_at: None,
    });
    let shared = Mutex::new(spine);
    switch_thread_in(&shared, &reader, &control, &id, false).unwrap();
    assert_eq!(reader.snapshot().active_binding(), Some(&sent));
    // A deliberate switch while another chat is being created still
    // wins against that creation, including a switch back to this chat.
    switch_thread_in(&shared, &reader, &control, &id, true).unwrap();
    assert_ne!(reader.snapshot().active_binding(), Some(&sent));
}

#[test]
fn background_creation_respects_a_later_switch_even_back_to_the_same_chat() {
    let dir = tempfile::tempdir().unwrap();
    let mut spine = Spine::new(Ledger::open(dir.path().join("ledger.jsonl")).unwrap());
    spine.set_entity_registry(EntityRegistry::new(vec![
        Entity::new("alpha", "Alpha", &["/fixture/alpha"]).unwrap(),
        Entity::new("beta", "Beta", &["/fixture/beta"]).unwrap(),
    ]).unwrap());
    let alpha = EntityId::parse("alpha").unwrap();
    let beta = EntityId::parse("beta").unwrap();
    let shown = spine.create_thread("Shown", &alpha).unwrap();
    let revision = spine.active_binding().unwrap().binding_revision();
    let reader = spine.reader();
    let control = TurnControl::open(dir.path().join("intake.jsonl")).unwrap();
    control.for_thread(&shown).begin_front_desk_prime();
    let shared = Mutex::new(spine);
    switch_thread_in(&shared, &reader, &control, &shown, false).unwrap();
    assert_eq!(shared.lock().unwrap().active_binding().unwrap().binding_revision(), revision);
    switch_thread_in(&shared, &reader, &control, &shown, true).unwrap();
    let mut spine = shared.into_inner().unwrap();
    let other = create_for_composer(&mut spine, "Background", &beta, Some(revision)).unwrap();
    assert_ne!(shown, other);
    assert_eq!(spine.active_thread(), Some(shown.as_str()));
    let current = spine.active_binding().unwrap().binding_revision();
    let ordinary = create_for_composer(&mut spine, "Foreground", &beta, Some(current)).unwrap();
    assert_eq!(spine.active_thread(), Some(ordinary.as_str()));
    let legacy = create_for_composer(&mut spine, "Ordinary caller", &alpha, None).unwrap();
    assert_eq!(spine.active_thread(), Some(legacy.as_str()));
}

#[test]
fn background_reply_cannot_take_a_spoken_turn_from_another_company() {
    use richos_core::cognition::{MockCognition, PendingReply};
    use std::sync::mpsc;
    // Both waits are hang guards. The spoken submission itself releases the answer.
    struct Held(mpsc::Sender<()>, Option<mpsc::Receiver<()>>);
    impl Cognition for Held {
        fn session_id(&self) -> &str { "background" }
        fn prompt(&mut self, _: &str, _: &mut dyn FnMut(TurnItem)) -> Result<String, CognitionError> { unreachable!() }
        fn enqueue_prompt(&mut self, _: &str, started: Box<dyn FnOnce() -> Result<(), String> + Send>) -> Result<PendingReply, CognitionError> {
            started().map_err(CognitionError::Protocol)?;
            let ready = self.0.clone();
            // On the broken path speech queues behind the background
            // reply on this same desk. Let it finish to assert its binding.
            let Some(release) = self.1.take() else {
                return Ok(PendingReply::new(|_| Ok("end_turn".into())));
            };
            Ok(PendingReply::new(move |emit| {
                ready.send(()).unwrap();
                release.recv_timeout(Duration::from_secs(60)).expect("spoken submission never released the answer");
                emit(TurnItem::Text { seq: 0, text: "Beta reply" });
                Ok("end_turn".into())
            }))
        }
    }
    let dir = tempfile::tempdir().unwrap();
    let mut spine = Spine::new(Ledger::open(dir.path().join("ledger.jsonl")).unwrap());
    spine.set_entity_registry(EntityRegistry::new(vec![
        Entity::new("alpha", "Alpha", &["/fixture/alpha"]).unwrap(),
        Entity::new("beta", "Beta", &["/fixture/beta"]).unwrap(),
    ]).unwrap());
    let (ready, running) = mpsc::channel();
    let (release, wait) = mpsc::channel();
    let other = spine.create_thread("Background", &EntityId::parse("beta").unwrap()).unwrap();
    spine.attach_lease(Box::new(Held(ready, Some(wait))));
    let shown = spine.create_thread("Shown", &EntityId::parse("alpha").unwrap()).unwrap();
    spine.switch_thread(&shown).unwrap();
    spine.attach_lease(Box::new(MockCognition::new("foreground", vec!["Alpha reply"])));
    spine.detach_conversation_io();
    let reader = spine.reader();
    let words = "For Beta";
    spine.submit_background_prompt(&other, words, false, richos_core::swearmeter::Authorship::all(words)).unwrap();
    let shared = Mutex::new(spine);
    std::thread::scope(|scope| {
        let turn = scope.spawn(|| richos_core::spine::drive_shared_turns(&shared));
        running.recv_timeout(Duration::from_secs(60)).expect("background reply never started");
        let mut state = shared.lock().unwrap();
        let active = reader.snapshot().active_thread().map(str::to_owned);
        let spoken = state.submit_prompt_spoken("For Alpha", Source::Jam, false).unwrap();
        let destination = state.ledger().turn(&spoken).unwrap().thread_id.clone();
        drop(state);
        release.send(()).unwrap();
        turn.join().unwrap().unwrap();
        assert_eq!(destination, shown, "speech went to the background company");
        assert_eq!(active.as_deref(), Some(shown.as_str()));
    });
    let spine = shared.lock().unwrap();
    let texts = |id| spine.messages(id).unwrap().into_iter().map(|m| m.text).collect::<Vec<_>>();
    assert_eq!(texts(&other), ["For Beta", "Beta reply"]);
    assert_eq!(texts(&shown), ["For Alpha", "Alpha reply"]);
    assert_eq!(spine.active_thread(), Some(shown.as_str()));
}

#[test]
fn the_first_spoken_turn_goes_once_to_the_newly_opened_company_chat() {
    use richos_core::cognition::MockCognition;
    let dir = tempfile::tempdir().unwrap();
    let mut spine = Spine::new(Ledger::open(dir.path().join("ledger.jsonl")).unwrap());
    spine.set_entity_registry(EntityRegistry::new(vec![
        Entity::new("alpha", "Alpha", &["/fixture/alpha"]).unwrap(),
        Entity::new("beta", "Beta", &["/fixture/beta"]).unwrap(),
    ]).unwrap());
    let mut previous = spine.create_thread("Initial", &EntityId::parse("alpha").unwrap()).unwrap();
    let reader = spine.reader();
    let control = TurnControl::open(dir.path().join("intake.jsonl")).unwrap();
    let shared = Mutex::new(spine);
    for company in ["beta", "alpha"] {
        let mut spine = shared.lock().unwrap();
        let before = spine.messages(&previous).unwrap().len();
        let revision = spine.active_binding().unwrap().binding_revision();
        let entity = EntityId::parse(company).unwrap();
        let id = create_for_composer(&mut spine, "New thread", &entity, Some(revision)).unwrap();
        drop(spine);
        switch_thread_in(&shared, &reader, &control, &id, false).unwrap();
        let mut spine = shared.lock().unwrap();
        assert_eq!(spine.active_binding().unwrap().entity_id(), &entity);
        spine.attach_lease(Box::new(MockCognition::new(company, vec!["Reply"])));
        let spoken = spine.submit_prompt_spoken("My first sentence", Source::Jam, false).unwrap();
        assert_eq!(spine.ledger().turn(&spoken).unwrap().thread_id, id);
        assert_eq!(spine.messages(&previous).unwrap().len(), before);
        let texts = spine.messages(&id).unwrap().into_iter().map(|m| m.text).collect::<Vec<_>>();
        assert_eq!(texts, ["My first sentence", "Reply"]);
        previous = id;
    }
}

/// Capture the session now and let another test choose when recognition ends.
pub(crate) fn hold_recognition<'a>(
    spine: &'a Mutex<Spine>, work: &'a Arc<WorkHost>, thread_id: &str,
) -> impl FnOnce(&str) + Send + 'a {
    let binding = talk_binding(&spine.lock().unwrap(), thread_id).expect("Talk must start in its own chat");
    move |words| run_the_spoken_turn(spine, work, &binding, words, false)
}

/// Stand in for the recognizer with a channel. Only release the whole sentence
/// after both the spine and its published selection have switched companies.
fn finish_speaking_after_switch(from: &str, to: &str) {
    use richos_core::cognition::MockCognition;
    let dir = tempfile::tempdir().unwrap();
    let mut spine = Spine::new(Ledger::open(dir.path().join("ledger.jsonl")).unwrap());
    spine.set_entity_registry(EntityRegistry::new(vec![
        Entity::new("alpha", "Alpha", &["/fixture/alpha"]).unwrap(),
        Entity::new("beta", "Beta", &["/fixture/beta"]).unwrap(),
    ]).unwrap());
    let mut chat = |company: &str| {
        let id = spine.create_thread(company, &EntityId::parse(company).unwrap()).unwrap();
        spine.switch_thread(&id).unwrap();
        spine.attach_lease(Box::new(MockCognition::new(company, vec!["Reply"])));
        id
    };
    let next = chat(to);
    let original = chat(from);
    let reader = spine.reader();
    let control = TurnControl::open(dir.path().join("intake.jsonl")).unwrap();
    let shared = Mutex::new(spine);
    let work = WorkHost::new(dir.path(), Box::new(RecordsWorkStarts(Arc::default())), Arc::new(SilentNotifier));
    let finish = hold_recognition(&shared, &work, &original);
    let sentence = "Send the letter only after I approve it";
    let (release, recognition) = std::sync::mpsc::channel::<&str>();
    std::thread::scope(|scope| {
        scope.spawn(move || finish(recognition.recv().unwrap()));
        switch_thread_in(&shared, &reader, &control, &next, false).unwrap();
        assert_eq!(reader.snapshot().active_thread(), Some(next.as_str()));
        release.send(sentence).unwrap();
    });
    let spine = shared.lock().unwrap();
    let texts = |id| spine.messages(id).unwrap().into_iter().map(|m| m.text).collect::<Vec<_>>();
    assert_eq!(spine.active_thread(), Some(next.as_str()), "speech stole the new selection");
    assert_eq!((texts(&original), texts(&next)), (vec![sentence.to_owned(), "Reply".into()], vec![]));
}

#[test]
fn late_speech_from_alpha_stays_in_alpha() { finish_speaking_after_switch("alpha", "beta"); }

#[test]
fn late_speech_from_beta_stays_in_beta() { finish_speaking_after_switch("beta", "alpha"); }

/// Uses the same capture cancellation token as a pending Start. A page close
/// must win even while another thread owns the controller lock. Physical
/// device shutdown is checked separately on the signed candidate.
#[test]
fn switch_close_and_reopen_while_the_last_sentence_is_being_recognized() {
    use richos_core::cognition::MockCognition;
    use std::sync::atomic::Ordering;

    for (from, to) in [("alpha", "beta"), ("beta", "alpha")] {
        let dir = tempfile::tempdir().unwrap();
        let path = dir.path().join("ledger.jsonl");
        let mut spine = Spine::new(Ledger::open(&path).unwrap());
        let companies = EntityRegistry::new(vec![
            Entity::new("alpha", "Alpha", &["/fixture/alpha"]).unwrap(),
            Entity::new("beta", "Beta", &["/fixture/beta"]).unwrap(),
        ]).unwrap();
        spine.set_entity_registry(companies.clone());
        let mut chat = |name: &str| {
            let id = spine.create_thread(name, &EntityId::parse(name).unwrap()).unwrap();
            spine.switch_thread(&id).unwrap();
            spine.attach_lease(Box::new(MockCognition::new(name, vec!["Received"])));
            id
        };
        let destination = chat(to);
        let original = chat(from);
        let reader = spine.reader();
        let control = TurnControl::open(dir.path().join("intake.jsonl")).unwrap();
        spine.set_turn_control(control.clone());
        let work = WorkHost::new(dir.path(), Box::new(RecordsWorkStarts(Arc::default())), Arc::new(SilentNotifier));
        let shared = Mutex::new(spine);
        let app = voice_test_app();
        let voice = app.state::<VoiceHandle>();
        let session = voice.capture_signal();
        let finish = hold_recognition(&shared, &work, &original);
        let sentence = "Send the proposal only after approval";
        std::thread::scope(|scope| {
            // Drop the sender before joining if a close assertion fails.
            let (release, recognition) = std::sync::mpsc::channel::<&str>();
            scope.spawn(move || {
                if let Ok(words) = recognition.recv() {
                    finish(words);
                }
            });
            switch_thread_in(&shared, &reader, &control, &destination, false).unwrap();
            assert_eq!(reader.snapshot().active_thread(), Some(destination.as_str()));
            let starting = voice.controller.lock().unwrap();
            assert!(!session.load(Ordering::SeqCst));
            chat_window_close(app.handle(), "main", || {});
            assert!(session.load(Ordering::SeqCst), "closing waited for the controller");
            drop(starting);
            release.send(sentence).unwrap();
        });
        assert!(session.load(Ordering::SeqCst), "a late result reopened capture");
        assert!(voice.controller.lock().unwrap().is_none());
        assert_eq!(shared.lock().unwrap().active_thread(), Some(destination.as_str()));
        drop(shared);
        let mut reopened = Spine::new(Ledger::open(&path).unwrap());
        reopened.set_entity_registry(companies);
        let texts = |chat| reopened.messages(chat).unwrap().into_iter().map(|m| m.text).collect::<Vec<_>>();
        assert_eq!(texts(&original), [sentence, "Received"]);
        assert!(texts(&destination).is_empty());
    }
}
