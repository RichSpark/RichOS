//! A prepared native connection retains its company and reserved conversation identity.
//! Opening it spends no hidden model call. Native session regressions cover that boundary.
use richos_core::{cognition::{MockCognition,MockLeaseFactory},entity::EntityId,ledger::Ledger,spine::SpareReady};
mod support;
fn femcboost() -> EntityId {
    EntityId::parse("femcboost").unwrap()
}

fn deeply() -> EntityId {
    EntityId::parse("deeply").unwrap()
}

fn tmp_ledger(tag: &str) -> (std::path::PathBuf, Ledger) {
    let path = std::env::temp_dir().join(format!(
        "richos-spare-test-{tag}-{}-{}.jsonl",
        std::process::id(),
        richos_core::util::now_millis()
    ));
    let _ = std::fs::remove_file(&path);
    let ledger = Ledger::open(&path).unwrap();
    (path, ledger)
}

#[test]
fn the_spare_is_spawned_under_the_very_id_the_thread_is_then_created_with() {
    let (path, ledger) = tmp_ledger("scoped-to-the-reserved-id");
    let mut spine = support::spine(ledger);
    let factory = MockLeaseFactory::new(vec!["On it!"]);
    let scoped_to = factory.scoped_to.clone();
    spine.set_lease_factory(Box::new(factory));

    spine.ready_a_spare_front_desk(&femcboost());
    let reserved = spine.spare_front_desk_reserved_thread().unwrap().to_string();
    assert_eq!(
        scoped_to.lock().unwrap().as_slice(),
        &[("femcboost".to_string(), reserved.clone())],
        "the child was spawned scoped to the reserved id and its entity"
    );

    let thread = spine.create_thread("Pricing", &femcboost()).unwrap();
    assert_eq!(thread, reserved, "the thread took the id its desk was already scoped to");
    assert_eq!(
        spine.ledger().thread_binding(&thread).unwrap().entity_id().as_str(),
        "femcboost"
    );
    let _ = std::fs::remove_file(path);
}

#[test]
fn a_reserved_id_writes_no_thread_record_and_a_spare_he_never_uses_leaves_none() {
    let (path, ledger) = tmp_ledger("no-record-until-he-sends");
    let mut spine = support::spine(ledger);
    spine.set_lease_factory(Box::new(MockLeaseFactory::new(vec!["On it!"])));

    spine.ready_a_spare_front_desk(&femcboost());
    let reserved = spine.spare_front_desk_reserved_thread().unwrap().to_string();
    assert_eq!(spine.threads().len(), 0);
    assert!(spine.ledger().thread_binding(&reserved).is_err(), "a reserved id is not a thread");

    // He quits without typing. The ledger on disk is re-read from scratch: no thread.
    drop(spine);
    let reopened = Ledger::open(&path).unwrap();
    assert_eq!(reopened.threads().len(), 0, "a spare he never spoke to left no record");
    let _ = std::fs::remove_file(path);
}

#[test]
fn a_spare_primed_for_one_company_is_never_adopted_by_another() {
    let (path, ledger) = tmp_ledger("never-across-entities");
    let mut spine = support::spine(ledger);
    let factory = MockLeaseFactory::new(vec!["On it!", "On it!"]);
    let spawned = factory.spawned.clone();
    spine.set_lease_factory(Box::new(factory));

    spine.ready_a_spare_front_desk(&femcboost());
    let reserved = spine.spare_front_desk_reserved_thread().unwrap().to_string();

    // He starts a thread in the OTHER company.
    let thread = spine.create_thread("Q4 board pack", &deeply()).unwrap();
    assert_ne!(thread, reserved, "Deeply's thread did not take FemcBoost's reserved id");
    assert!(
        spine.spare_front_desk_is_ready_for(&femcboost()),
        "FemcBoost's spare is still standing — starting a thread in Deeply says nothing about it"
    );
    assert_eq!(spawned.lock().unwrap().len(), 1, "no second spare was spawned by the switch");
    let _ = std::fs::remove_file(path);
}

#[test]
fn asking_for_a_spare_in_another_company_retires_the_one_standing_there() {
    let (path, ledger) = tmp_ledger("one-spare-only");
    let mut spine = support::spine(ledger);
    let factory = MockLeaseFactory::new(vec!["On it!", "On it!"]);
    let spawned = factory.spawned.clone();
    spine.set_lease_factory(Box::new(factory));

    spine.ready_a_spare_front_desk(&femcboost());
    let first = spine.spare_front_desk_reserved_thread().unwrap().to_string();
    match spine.ready_a_spare_front_desk(&deeply()) {
        SpareReady::Ready { .. } => {}
        other => panic!("the second spare was not made ready: {other:?}"),
    }
    assert!(!spine.spare_front_desk_is_ready_for(&femcboost()));
    assert!(spine.spare_front_desk_is_ready_for(&deeply()));
    assert_ne!(spine.spare_front_desk_reserved_thread().unwrap(), first);
    assert_eq!(spawned.lock().unwrap().len(), 2, "two spares were spawned, never held at once");
    let _ = std::fs::remove_file(path);
}

#[test]
fn a_spare_is_never_primed_underneath_a_running_turn() {
    let (path, ledger) = tmp_ledger("never-under-a-turn");
    let mut spine = support::spine(ledger);
    let factory = MockLeaseFactory::new(vec!["On it!"]);
    let spawned = factory.spawned.clone();
    spine.set_lease_factory(Box::new(factory));
    spine.debug_set_turn_in_progress(true);

    assert_eq!(spine.ready_a_spare_front_desk(&femcboost()), SpareReady::TurnInProgress);
    assert_eq!(spawned.lock().unwrap().len(), 0, "nothing was spawned under a turn");
    assert!(spine.spare_front_desk_reserved_thread().is_none());
    let _ = std::fs::remove_file(path);
}

#[test]
fn an_unregistered_company_gets_no_spare() {
    let (path, ledger) = tmp_ledger("unregistered");
    let mut spine = support::spine(ledger);
    let factory = MockLeaseFactory::new(vec!["On it!"]);
    let spawned = factory.spawned.clone();
    spine.set_lease_factory(Box::new(factory));

    match spine.ready_a_spare_front_desk(&EntityId::parse("acme-holdings").unwrap()) {
        SpareReady::NotReady(why) => assert!(why.contains("acme-holdings"), "{why}"),
        other => panic!("an unregistered company got a spare: {other:?}"),
    }
    assert_eq!(spawned.lock().unwrap().len(), 0);
    let _ = std::fs::remove_file(path);
}

#[test]
fn a_reserved_id_can_be_spent_exactly_once() {
    let (path, ledger) = tmp_ledger("spent-once");
    let mut ledger = ledger;
    let reserved = Ledger::reserve_thread_id();
    let id = ledger.create_thread_with_reserved_id(&reserved, "Pricing", &femcboost()).unwrap();
    assert_eq!(id, reserved);
    let again = ledger.create_thread_with_reserved_id(&reserved, "Pricing again", &femcboost());
    assert!(matches!(again, Err(richos_core::ledger::LedgerError::ThreadIdAlreadySpent(_))), "{again:?}");
    assert_eq!(ledger.threads().len(), 1, "nothing was appended by the refused call");
    let _ = std::fs::remove_file(path);
}

#[test]
fn a_second_ask_for_the_same_company_spends_nothing() {
    let (path, ledger) = tmp_ledger("idempotent");
    let mut spine = support::spine(ledger);
    let factory = MockLeaseFactory::new(vec!["On it!"]);
    let spawned = factory.spawned.clone();
    spine.set_lease_factory(Box::new(factory));

    spine.ready_a_spare_front_desk(&femcboost());
    let reserved = spine.spare_front_desk_reserved_thread().unwrap().to_string();
    for _ in 0..5 {
        assert_eq!(spine.ready_a_spare_front_desk(&femcboost()), SpareReady::AlreadyReady);
    }
    assert_eq!(spawned.lock().unwrap().len(), 1);
    assert!(spawned.lock().unwrap()[0].lock().unwrap().is_empty(), "opening a connection spent a hidden model turn");
    assert_eq!(spine.spare_front_desk_reserved_thread().unwrap(), reserved);
    let _ = std::fs::remove_file(path);
}

#[test]
fn a_build_that_cannot_spawn_a_lease_says_so_and_costs_him_nothing() {
    let (path, ledger) = tmp_ledger("no-factory");
    let mut spine = support::spine(ledger);
    match spine.ready_a_spare_front_desk(&femcboost()) {
        SpareReady::NotReady(_) => {}
        other => panic!("a spine with no factory claimed a spare: {other:?}"),
    }
    // And the ordinary path is untouched: his thread is created and primed exactly as before.
    let thread = spine.create_thread("Pricing", &femcboost()).unwrap();
    let lease = MockCognition::new("sess-one", vec!["On it!"]);
    let reprimes = lease.reprimes.clone();
    spine.attach_lease(Box::new(lease));
    spine.prime_front_desk(&thread);
    assert!(reprimes.lock().unwrap().is_empty());
    let _ = std::fs::remove_file(path);
}


use richos_core::spine::DraftState;
use std::{sync::Mutex, time::Duration};

fn draft_spine(tag: &str) -> (std::path::PathBuf, Mutex<richos_core::spine::Spine>) {
    let (path, ledger) = tmp_ledger(tag);
    let mut spine = support::spine(ledger);
    spine.set_lease_factory(Box::new(MockLeaseFactory::new(vec!["On it!"])));
    (path, Mutex::new(spine))
}

#[test]
fn reading_for_ninety_seconds_then_writing_for_a_minute_keeps_the_ordinary_spare() {
    let (path, lock) = draft_spine("older");
    let mut spine = lock.lock().unwrap();
    let company = femcboost();
    spine.ready_a_spare_front_desk(&company);
    let start = richos_core::util::now_millis();
    let reserved = spine.spare_front_desk_reserved_thread().unwrap().to_owned();
    assert!(spine.new_chat_spare(&company, DraftState::Empty, true, start + 90_000).is_none());
    spine.retire_idle_front_desks(start + 150_000, Duration::ZERO, &|_| false);
    assert!(spine.new_chat_spare(&company, DraftState::Left, true, start + 150_000).is_none());
    spine.retire_idle_front_desks(start + 900_000, Duration::ZERO, &|_| false);
    assert_eq!(spine.create_thread("First message", &company).unwrap(), reserved);
    std::fs::remove_file(path).unwrap();
}

#[test]
fn a_new_chat_written_while_another_conversation_works_has_its_session_before_send() {
    let (path, lock) = draft_spine("beside-a-turn");
    let company = femcboost();
    lock.lock().unwrap().debug_set_turn_in_progress(true);
    let plan = lock.lock().unwrap().new_chat_spare(&company, DraftState::Writing, true, 0)
        .expect("a turn elsewhere must not leave the start of Claude Code for after Send");
    plan.finish(&lock);
    let mut spine = lock.lock().unwrap();
    let reserved = spine.spare_front_desk_reserved_thread().unwrap().to_owned();
    assert_eq!(spine.create_thread("First message", &company).unwrap(), reserved);
    assert!(spine.front_desk_is_resident(&reserved));
    std::fs::remove_file(path).unwrap();
}

/// Holds a session's start until the test lets it go and counts the starts.
struct SlowStart {
    started: std::sync::atomic::AtomicUsize,
    go: std::sync::Mutex<std::sync::mpsc::Receiver<bool>>,
    inner: MockLeaseFactory,
}
impl richos_core::cognition::LeaseFactory for SlowStart {
    fn spawn(&self) -> Result<Box<dyn richos_core::cognition::Cognition>, richos_core::cognition::CognitionError> { self.inner.spawn() }
    fn spawn_scoped(&self, binding: &richos_core::entity::ThreadBinding, control: &richos_core::steering::ConversationControl)
        -> Result<Box<dyn richos_core::cognition::Cognition>, richos_core::cognition::CognitionError> {
        self.started.fetch_add(1, std::sync::atomic::Ordering::SeqCst);
        if !self.go.lock().unwrap().recv().unwrap() {
            return Err(richos_core::cognition::CognitionError::Io("the start failed".into()));
        }
        self.inner.spawn_scoped(binding, control)
    }
}

#[test]
fn a_chat_sent_while_its_session_starts_waits_for_that_one() {
    use std::sync::{atomic::Ordering, mpsc, Arc};
    for works in [true, false] {
        let (path, lock) = draft_spine("pasted");
        let (release, go) = mpsc::channel();
        let factory = Arc::new(SlowStart { started: Default::default(), go: Mutex::new(go), inner: MockLeaseFactory::new(vec!["On it!"]) });
        struct Shared(Arc<SlowStart>);
        impl richos_core::cognition::LeaseFactory for Shared {
            fn spawn(&self) -> Result<Box<dyn richos_core::cognition::Cognition>, richos_core::cognition::CognitionError> { self.0.spawn() }
            fn spawn_scoped(&self, b: &richos_core::entity::ThreadBinding, c: &richos_core::steering::ConversationControl)
                -> Result<Box<dyn richos_core::cognition::Cognition>, richos_core::cognition::CognitionError> { self.0.spawn_scoped(b, c) }
        }
        let company = femcboost();
        lock.lock().unwrap().set_lease_factory(Box::new(Shared(factory.clone())));
        lock.lock().unwrap().detach_conversation_io();
        let plan = lock.lock().unwrap().new_chat_spare(&company, DraftState::Writing, true, 0).unwrap();
        let shared = Arc::new(lock);
        let warming = { let shared = shared.clone(); std::thread::spawn(move || plan.finish(&shared)) };
        while factory.started.load(Ordering::SeqCst) == 0 { std::thread::yield_now(); }
        // Pasted and sent while Claude Code still starts.
        let thread = {
            let mut spine = shared.lock().unwrap();
            let thread = spine.create_thread("First message", &company).unwrap();
            spine.switch_thread(&thread).unwrap();
            spine.submit_prompt("First message", richos_core::ledger::Source::Text).unwrap();
            thread
        };
        let sending = { let shared = shared.clone(); std::thread::spawn(move || richos_core::spine::drive_shared_turns(&shared).unwrap()) };
        release.send(works).unwrap();
        if !works { release.send(true).unwrap(); } // The message then starts a session of its own.
        warming.join().unwrap();
        sending.join().unwrap();
        let spine = shared.lock().unwrap();
        assert_eq!(factory.started.load(Ordering::SeqCst), if works { 1 } else { 2 });
        assert_eq!(spine.ledger().thread_turns(&thread).unwrap()[0].assistant_text, "On it!");
        assert!(spine.front_desk_is_resident(&thread));
        assert!(spine.spare_front_desk_reserved_thread().is_none(), "the session belongs to the chat that was sent");
        drop(spine);
        std::fs::remove_file(path).unwrap();
    }
}

#[test]
fn the_new_chat_on_screen_keeps_its_session_from_another_companys_preparation() {
    use richos_core::spine::ready_a_spare_front_desk_without_the_spine as prepare_ahead;
    let (path, lock) = draft_spine("two-companies");
    let (acme, beta) = (femcboost(), deeply());
    // Beta's session can stand from before or come from the draft. Neither may be taken.
    for ordinary in [false, true] {
        if ordinary { assert!(matches!(prepare_ahead(&lock, &beta), SpareReady::Ready { .. })); }
        for draft in [DraftState::Empty, DraftState::Writing] {
            if let Some(plan) = { let mut spine = lock.lock().unwrap(); spine.new_chat_spare(&beta, draft, true, 0) } { plan.finish(&lock); }
            let ready = lock.lock().unwrap().spare_front_desk_reserved_thread().unwrap().to_owned();
            assert!(matches!(prepare_ahead(&lock, &acme), SpareReady::NotReady(_)));
            let mut spine = lock.lock().unwrap();
            assert!(spine.spare_front_desk_is_ready_for(&beta));
            assert_eq!(spine.spare_front_desk_reserved_thread(), Some(ready.as_str()));
            if draft == DraftState::Writing { assert_eq!(spine.create_thread("First message", &beta).unwrap(), ready); }
        }
        // Once that page is left, the other company's next chat is prepared again.
        lock.lock().unwrap().new_chat_spare(&beta, DraftState::Left, true, 0);
        assert!(matches!(prepare_ahead(&lock, &acme), SpareReady::Ready { .. }));
    }
    std::fs::remove_file(path).unwrap();
}

#[test]
fn a_chat_written_while_another_companys_session_starts_gets_its_own_next() {
    let (path, lock) = draft_spine("two-starts");
    let (acme, beta) = (femcboost(), deeply());
    let acmes = lock.lock().unwrap().new_chat_spare(&acme, DraftState::Empty, true, 0).unwrap();
    lock.lock().unwrap().new_chat_spare(&acme, DraftState::Left, true, 0);
    // The window reports the first keystroke once.
    assert!(lock.lock().unwrap().new_chat_spare(&beta, DraftState::Writing, true, 0).is_none());
    acmes.finish(&lock);
    let mut spine = lock.lock().unwrap();
    assert!(spine.spare_front_desk_is_ready_for(&beta));
    let reserved = spine.spare_front_desk_reserved_thread().unwrap().to_owned();
    assert_eq!(spine.create_thread("First message", &beta).unwrap(), reserved);
    std::fs::remove_file(path).unwrap();
}

#[test]
fn a_long_first_draft_keeps_its_spare_until_ten_minutes_after_leaving() {
    let (path, lock) = draft_spine("writing");
    let company = femcboost();
    let controls = richos_core::steering::TurnControl::detached();
    lock.lock().unwrap().set_turn_control(controls.clone());
    let plan = lock.lock().unwrap().new_chat_spare(&company, DraftState::Empty, true, 0).unwrap();
    // The first keystroke can arrive during preparation.
    assert!(lock.lock().unwrap().new_chat_spare(&company, DraftState::Writing, true, 100).is_none());
    plan.finish(&lock);
    let mut spine = lock.lock().unwrap();
    let control = controls.for_thread(spine.spare_front_desk_reserved_thread().unwrap());
    for now in [150_000, 3_600_000] {
        spine.retire_idle_front_desks(now, Duration::ZERO, &|_| false);
        assert!(spine.spare_front_desk_is_ready_for(&company));
        assert!(control.lease_session().is_some());
    }
    spine.new_chat_spare(&company, DraftState::Left, false, 3_600_000);
    spine.retire_idle_front_desks(4_199_999, Duration::ZERO, &|_| false);
    assert!(spine.spare_front_desk_is_ready_for(&company));
    spine.retire_idle_front_desks(4_200_000, Duration::ZERO, &|_| false);
    assert!(control.lease_session().is_none());
    assert!(spine.threads().is_empty());
    std::fs::remove_file(path).unwrap();
}

#[test]
fn reselecting_an_empty_draft_renews_it_and_typing_after_expiry_prepares_again() {
    let (path, lock) = draft_spine("reselect");
    let company = femcboost();
    let plan = lock.lock().unwrap().new_chat_spare(&company, DraftState::Empty, true, 0).unwrap();
    plan.finish(&lock);
    let mut spine = lock.lock().unwrap();
    spine.new_chat_spare(&company, DraftState::Empty, true, 500_000);
    spine.retire_idle_front_desks(600_000, Duration::ZERO, &|_| false);
    assert!(spine.spare_front_desk_is_ready_for(&company));
    spine.retire_idle_front_desks(1_100_000, Duration::ZERO, &|_| false);
    assert!(!spine.spare_front_desk_is_ready_for(&company));
    assert!(spine.new_chat_spare(&company, DraftState::Writing, false, 1_100_001).is_none());
    let plan = spine.new_chat_spare(&company, DraftState::Writing, true, 1_100_002).unwrap();
    drop(spine);
    plan.finish(&lock);
    let mut spine = lock.lock().unwrap();
    let thread = spine.create_thread("First message", &company).unwrap();
    assert!(spine.front_desk_is_resident(&thread));
    std::fs::remove_file(path).unwrap();
}
