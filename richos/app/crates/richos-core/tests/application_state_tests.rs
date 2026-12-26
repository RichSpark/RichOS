//! Replayable state machine over the desktop intake, delivery and recovery paths.
//! Only the provider is scripted. Check its inputs independently of the visible ledger.
use richos_core::{
    cognition::MockLeaseFactory,
    entity::EntityId,
    ledger::{Ledger, Source},
    spine::{drive_shared_turns, Spine},
    steering::TurnControl,
};
use std::{path::Path, sync::Mutex};
mod support;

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
        let mut providers = Vec::new();
        for batch in 0..6 {
            let factory = MockLeaseFactory::new(vec!["Received"; 32]);
            providers.push((factory.scoped_to.clone(), factory.spawned_prompts.clone()));
            spine.set_lease_factory(Box::new(factory));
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
                let factory = MockLeaseFactory::new(vec!["Received"; 32]);
                providers.push((factory.scoped_to.clone(), factory.spawned_prompts.clone()));
                spine.set_lease_factory(Box::new(factory));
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
            for (scopes, prompts) in &providers {
                let scopes = scopes.lock().unwrap();
                let prompts = prompts.lock().unwrap();
                assert_eq!(scopes.len(), prompts.len(), "{context}");
                for ((company, chat), log) in scopes.iter().zip(prompts.iter()) {
                    let index = chats.iter().position(|s| s == chat).unwrap();
                    assert_eq!(company, companies[index].as_str(), "{context}");
                    seen[index].extend(log.lock().unwrap().iter().cloned());
                }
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
