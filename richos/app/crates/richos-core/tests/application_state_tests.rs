//! Replayable state machine over the desktop intake, delivery and recovery paths.
//! Only the provider is scripted. Check its inputs independently of the visible ledger.
use richos_core::{
    cognition::{Cognition, CognitionError, LeaseFactory, MockCognition},
    entity::{EntityId, ThreadBinding},
    ledger::{Ledger, Source},
    spine::{drive_shared_turns, Spine},
    steering::{ConversationControl, TurnControl},
};
use std::{path::Path, sync::{Arc, Mutex}};
mod support;

// Concurrent spawns can append to two separate observation logs in different
// orders. Keep the actual provider's prompt log and its binding in one record.
struct Session {
    binding: ThreadBinding,
    prompts: Arc<Mutex<Vec<String>>>,
}

#[derive(Clone, Default)]
struct Providers(Arc<Mutex<Vec<Session>>>);

impl LeaseFactory for Providers {
    fn spawn(&self) -> Result<Box<dyn Cognition>, CognitionError> {
        panic!("a desktop prompt must have a chat binding")
    }

    fn spawn_scoped(
        &self,
        binding: &ThreadBinding,
        _: &ConversationControl,
    ) -> Result<Box<dyn Cognition>, CognitionError> {
        let id = uuid::Uuid::new_v4().to_string();
        let provider = MockCognition::new(&id, vec!["Received"; 32]);
        self.0.lock().unwrap().push(Session {
            binding: binding.clone(),
            prompts: provider.prompts.clone(),
        });
        Ok(Box::new(provider))
    }
}

fn open(root: &Path) -> (Spine, TurnControl) {
    let mut spine = support::spine(Ledger::open(root.join("ledger.jsonl")).unwrap());
    let control = TurnControl::open(root.join("intake.jsonl")).unwrap();
    spine.set_turn_control(control.clone());
    spine.detach_conversation_io();
    (spine, control)
}

#[test]
fn delayed_delivery_and_reopen_preserve_the_owner_and_order_of_every_send() {
    for seed in [7u32, 181, 182, 20261226] {
        let root = std::env::temp_dir().join(format!("state-{}", uuid::Uuid::new_v4()));
        std::fs::create_dir_all(&root).unwrap();
        let (mut spine, mut control) = open(&root);
        let companies = ["deeply", "deeply", "femcboost"].map(|s| EntityId::parse(s).unwrap());
        let chats = companies
            .each_ref()
            .map(|e| spine.create_thread("Draft", e).unwrap());
        let mut expected: [Vec<String>; 3] = Default::default();
        let mut random = seed;
        let mut pick = || {
            random = random.wrapping_mul(1664525).wrapping_add(1013904223);
            (random >> 16) as usize
        };
        let providers = Providers::default();
        for batch in 0..6 {
            spine.set_lease_factory(Box::new(providers.clone()));
            // Leave intake pending across a close. Two destinations always have work.
            let first = pick() % 3;
            for index in 0..(2 + pick() % 3) {
                let owner = (first + index) % 3;
                spine.switch_thread(&chats[owner]).unwrap();
                let text = format!("Draft {seed} batch {batch} item {index}");
                control
                    .for_thread(&chats[owner])
                    .submit_from_desk(&chats[owner], Some(companies[owner].clone()), &text)
                    .unwrap();
                expected[owner].push(text);
            }
            if batch % 2 == 0 {
                drop((spine, control));
                (spine, control) = open(&root);
                spine.set_lease_factory(Box::new(providers.clone()));
                spine.recover_after_restart().unwrap();
            } else {
                spine.poll_intake().unwrap();
            }
            // Keep provider completion behind navigation, then race two desktop drivers.
            let selected = &chats[pick() % 3];
            spine.switch_thread(selected).unwrap();
            let shared = Mutex::new(spine);
            std::thread::scope(|scope| {
                for _ in 0..2 {
                    scope.spawn(|| drive_shared_turns(&shared).unwrap());
                }
            });
            spine = shared.into_inner().unwrap();
            spine.poll_intake().unwrap();
            let context = format!("seed {seed}, batch {batch}");
            assert_eq!(spine.active_thread(), Some(selected.as_str()), "{context}");
            let mut seen: [Vec<String>; 3] = Default::default();
            for session in providers.0.lock().unwrap().iter() {
                let chat = session.binding.thread_id();
                let index = chats.iter().position(|s| s == chat).unwrap();
                assert_eq!(session.binding.entity_id(), &companies[index], "{context}");
                seen[index].extend(session.prompts.lock().unwrap().iter().cloned());
            }
            for (i, chat) in chats.iter().enumerate() {
                let binding = spine.ledger().thread_binding(chat).unwrap();
                assert_eq!(binding.entity_id(), &companies[i], "{context}");
                let turns = spine.ledger().thread_turns_scoped(&binding).unwrap();
                let delivered: Vec<_> = turns
                    .iter()
                    .filter(|t| t.source == Source::Text)
                    .map(|t| t.user_text.clone())
                    .collect();
                assert_eq!(delivered, expected[i], "ledger {context} chat {i}");
            }
            assert_eq!(seen, expected, "provider {context}");
        }
        drop((spine, control));
        std::fs::remove_dir_all(root).unwrap();
    }
}
