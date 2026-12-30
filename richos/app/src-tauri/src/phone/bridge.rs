//! **THE SEAM INTO THE REST OF THE APP** — [`routes::Bridge`] implemented over the Tauri handles,
//! and the one honest limit it runs into.
//!
//! # The wall this file works around, measured
//!
//! `Spine::submit_prompt` takes `&mut self` and does not return until the turn is over, and the
//! shell holds the one `Spine` behind a `Mutex` (`main.rs`, `state.spine.lock().unwrap()`). So for
//! the whole length of a turn — the spec's own example is *"Worked for 2h 17m 50s"* — **every path
//! into the spine is blocked.**
//!
//! Two consequences, and they are handled differently because they are different problems:
//!
//! **Writing** is already solved and not by this file: the CEO's words go to the durable intake
//! log, which is reachable without the spine lock, and `Spine::poll_intake` drains it. So
//! [`PhoneBridge::submit_text`] returns in the time one `fsync` takes, and the turn itself runs on
//! a thread that is allowed to wait for the lock for as long as it needs.
//!
//! **Reading** is the one that needed a decision. A phone opening its stream while Rich is
//! mid-turn cannot be made to wait for the lock: that is an HTTP request held open for
//! potentially hours, which presents as a phone that will not start. So this file keeps **the last
//! gated payload it was able to read** and serves that when the lock is busy.
//!
//! **What that costs, stated rather than buried:** a phone whose very first connection happens
//! during a long turn, on an install that has never had one, gets a readable *"Rich is working"*
//! instead of the conversation. Every other case is covered, because the cache is primed when the
//! channel starts (he has just opened the pairing screen, so nothing is running) and refreshed
//! after every turn the channel itself starts. It is a cache of something already gated — never a
//! second source of truth, and never something the phone can disagree with the Mac about for
//! longer than one turn.

use super::routes::{Accepted, Bridge, PhoneThread};
use richos_core::entity::{EntityId, EntityRegistry};
use crate::timeline_view::timeline_payload;
use crate::AppState;
use richos_core::read_view::SpineView;
use serde_json::Value;
use std::collections::HashMap;
use std::sync::Mutex;
use tauri::{AppHandle, Manager};

/// What the phone is allowed to reach, and how.
pub struct PhoneBridge {
    app: AppHandle,
    /// The last gated payload per thread, and the thread list. Refreshed whenever the spine lock
    /// happens to be free.
    cache: Mutex<Cache>,
    voice: super::voice::VoiceDesk,
}

#[derive(Default)]
struct Cache {
    payloads: HashMap<String, Value>,
    threads: Vec<PhoneThread>,
    active: Option<String>,
    /// The list of chats the phone was last given, to send only what changed since.
    chats: Option<Value>,
    /// One line of each chat's last words, with the activity it was read at.
    last_words: HashMap<String, (u64, usize, Option<String>)>,
}

/// The most chats whose last words are read: the newest ones. The rest say none.
const LAST_WORDS_CHATS: usize = 100;

impl PhoneBridge {
    pub fn new(app: AppHandle) -> Self {
        let directory = app.state::<AppState>().data_dir.join("phone/speech");
        let bridge = PhoneBridge { app, cache: Mutex::new(Cache::default()), voice: super::voice::VoiceDesk::new(directory) };
        // Primed at construction, which is when the CEO opens the pairing screen — so nothing is
        // running and the lock is free. This is what makes the degraded path above rare rather
        // than ordinary.
        bridge.refresh();
        bridge
    }

    /// Read everything the phone might ask for, if the spine is free. Called at construction and
    /// after every turn the channel starts.
    pub fn refresh(&self) {
        let state = self.app.state::<AppState>();
        let Ok(spine) = state.spine.try_lock() else { return };
        let threads = with_held_calls(titled(spine.threads(), spine.entity_registry(), state.nav.lock().unwrap().state()));
        let active = spine.active_thread().map(|s| s.to_string()).or_else(|| threads.first().map(|t| t.id.clone()));
        let mut payloads = HashMap::new();
        if let Some(id) = active.as_deref() {
            if let Ok(payload) = timeline_payload(&*spine, id) {
                payloads.insert(id.to_string(), payload);
            }
        }
        let mut cache = self.cache.lock().unwrap();
        cache.threads = threads;
        cache.active = active;
        for (k, v) in payloads {
            cache.payloads.insert(k, v);
        }
    }

    /// **The conversation list, read now, for a conversation just created or renamed** (Ray's
    /// nightly 66 and 67 walks: a conversation made on the Mac was `Conversation` in the phone's
    /// picker until opened, because this list was read only at construction and after a turn).
    /// Read from the reader's snapshot, which needs no spine lock, so a running turn cannot
    /// leave it stale; returned for [`super::PhoneRuntime::threads_changed`] to send.
    pub fn threads_changed(&self) -> Vec<PhoneThread> {
        let state = self.app.state::<AppState>();
        let view = state.reader.snapshot();
        let threads = with_held_calls(titled(view.threads(), view.entity_registry(), state.nav.lock().unwrap().state()));
        self.cache.lock().unwrap().threads = threads.clone();
        threads
    }
}

impl PhoneBridge {
    /// The companies in the sidebar's order and every chat with its state, read now from the
    /// same snapshot the sidebar is drawn from (`navigation_tree` with `chat_list`'s facts).
    fn chats_now(&self) -> Value {
        let state = self.app.state::<AppState>();
        self.chats_of(&crate::navigation_snapshot(&state))
    }

    fn chats_of(&self, tree: &crate::NavigationTree) -> Value {
        let state = self.app.state::<AppState>();
        let order = state.nav.lock().unwrap().state().company_order.clone();
        // The chat whose job waits for the person (an okay or Rich's question) needs them.
        let asking = super::jobs::desk().job().filter(super::jobs::asks).and_then(|job| job["thread_id"].as_str().map(str::to_owned));
        Self::project_chats(tree, &order, held_calls(), asking.as_deref(), |row| {
            Self::last_words(&self.cache, row, || crate::question_host::payload(&state, &row.id).ok())
        })
    }

    fn project_chats(
        tree: &crate::NavigationTree,
        order: &[String],
        calls: Vec<(String, String, u64)>,
        asking: Option<&str>,
        last_words: impl Fn(&crate::ThreadRow) -> Option<String>,
    ) -> Value {
        let mut groups: Vec<_> = tree.groups.iter().filter(|group| group.entity.status == "active").collect();
        groups.sort_by_key(|group| order.iter().position(|id| id == &group.entity.id).unwrap_or(order.len()));
        let companies: Vec<Value> = groups.iter()
            .map(|group| serde_json::json!({"id": group.entity.id, "name": group.entity.display_name}))
            .collect();
        let rows = groups.iter()
            .flat_map(|group| group.threads.iter().map(|row| (row, Some(group.entity.display_name.as_str()))))
            .chain(tree.unbound.iter().map(|row| (row, None)));
        let mut chats: Vec<_> = rows.map(|(row, company)| {
            let facts = &row.chat.facts;
            let chat = super::chats::Chat {
                id: row.id.clone(),
                title: row.display_title.clone(),
                titled: row.titled,
                company_id: row.entity_id.clone(),
                last_at: row.last_activity,
                questions: facts.question_count,
                waiting: facts.waiting_since.is_some() || asking == Some(row.id.as_str()),
                stopped: facts.stopped_at.is_some(),
                paused: facts.paused,
                working: facts.working_since.is_some() || row.has_pending_turn,
                back: row.chat.back_at.is_some(),
                unread: row.chat.unread,
                pinned: row.pinned,
                archived: row.archived,
                later_until: row.chat.later_until,
            };
            (chat, company, Some(row))
        }).collect();
        // A call waiting for its company is a question with no ledger conversation.
        chats.extend(calls.into_iter().map(|(id, title, last_at)| {
            let chat = super::chats::Chat {
                id, title, titled: true, last_at, questions: 1, ..Default::default()
            };
            (chat, None, None)
        }));
        chats.sort_by_key(|(chat, _, _)| std::cmp::Reverse(chat.last_at));
        let chats: Vec<Value> = chats.into_iter().enumerate().map(|(place, (chat, company, row))| {
            let words = row.filter(|_| place < LAST_WORDS_CHATS).and_then(&last_words);
            super::chats::entry(&chat, company, words.as_deref())
        }).collect();
        serde_json::json!({"companies": companies, "chats": chats})
    }

    /// One line of the chat's last message, through the same gated rows the phone reads. Read
    /// again only when the chat has moved.
    fn last_words(cache: &Mutex<Cache>, row: &crate::ThreadRow, read: impl FnOnce() -> Option<Value>) -> Option<String> {
        let key = (row.last_activity, row.message_count);
        if let Some((at, count, words)) = cache.lock().unwrap().last_words.get(&row.id) {
            if (*at, *count) == key {
                return words.clone();
            }
        }
        // Search can keep the line we already showed before archiving. Never open
        // an archived conversation just to fill in a search result.
        if row.archived {
            return None;
        }
        let words = read()
            .and_then(|payload| super::rows::rows_from_payload(&payload).into_iter().rev()
                .find_map(|row| row["text"].as_str().map(super::chats::one_line).filter(|line| !line.is_empty())));
        cache.lock().unwrap().last_words.insert(row.id.clone(), (key.0, key.1, words.clone()));
        words
    }

    /// What changed in the list since the phone was last given it, as the data of a `chats`
    /// frame. `None` when nothing did.
    /// [`chats_changed`](Self::chats_changed) from a snapshot taken now, for a change the
    /// sidebar's observer does not see: the job on the Mac began or stopped asking.
    pub fn chats_changed_now(&self) -> Option<Value> {
        self.cache.lock().unwrap().chats.as_ref()?;
        let state = self.app.state::<AppState>();
        self.chats_changed(&crate::navigation_snapshot(&state))
    }

    pub fn chats_changed(&self, tree: &crate::NavigationTree) -> Option<Value> {
        // No phone has been given the list yet: its `hello` will carry all of it.
        self.cache.lock().unwrap().chats.as_ref()?;
        let now = self.chats_of(tree);
        let mut cache = self.cache.lock().unwrap();
        let changed = super::chats::changes(cache.chats.as_ref()?, &now);
        cache.chats = Some(now);
        changed
    }
}

/// The phone's list also holds each held call whose company question is open (`call:<id>`, its
/// meeting's title): a held call is in no conversation, and the question must reach the phone
/// like every other card (design round 146).
fn with_held_calls(mut threads: Vec<PhoneThread>) -> Vec<PhoneThread> {
    threads.extend(held_calls().into_iter().map(|(id, title, _)| PhoneThread { id, title, company: None }));
    threads
}

fn held_calls() -> Vec<(String, String, u64)> {
    crate::call_filing_host::instance().map(|host| host.phone_threads()).unwrap_or_default()
}

/// Each conversation names its own company and uses the title the Mac's rail shows
/// (`nav::NavState::display_title`): the CEO's rename where he made one, then the title Haiku
/// wrote from the first message, the ledger's title otherwise.
pub(crate) fn titled(
    threads: Vec<richos_core::thread::ThreadSummary>,
    registry: &EntityRegistry,
    nav: &crate::nav::NavState,
) -> Vec<PhoneThread> {
    threads
        .into_iter()
        .map(|t| {
            let title = nav.display_title(&t.id, &t.title);
            let company = t.entity_id.as_deref()
                .and_then(|id| EntityId::parse(id).ok())
                .and_then(|id| registry.get(&id))
                .map(|entity| entity.display_name.clone());
            PhoneThread { id: t.id, title, company }
        })
        .collect()
}

impl Bridge for PhoneBridge {
    fn reply_seen(&self, thread: &str, message: &str) {
        let state = self.app.state::<AppState>();
        let view = state.reader.snapshot();
        let Ok(payload) = timeline_payload(&*view, thread) else { return };
        let Some(turn) = payload["items"].as_array().into_iter().flatten().find_map(|item| {
            (item["kind"] == "rich_message" && item["id"] == message)
                .then(|| item["turnId"].as_str()).flatten()
        }) else { return };
        let Ok(turns) = view.ledger().thread_turns(thread) else { return };
        let Some(at) = turns.into_iter().find(|record| record.id == turn
            && record.state == richos_core::ledger::TurnState::Completed
            && record.superseded_by.is_none()).and_then(|record| record.ended_at) else { return };
        crate::chat_list::reply_seen_on_phone(&self.app, &state, thread, at);
    }

    fn questions_available(&self)->bool {true}
    fn answer_question(&self,thread:&str,answer:richos_core::questions::AnswerRequest)->Result<Value,String> {
        let method=if answer.text.trim().is_empty(){"phone_tap"}else{"phone_typed"};
        let state=self.app.state::<AppState>();
        Ok(crate::question_host::answer(&state,thread,answer,method,"phone")?.public_value())
    }
    fn question_shown(&self,thread:&str,question:&str)->Result<(),String> {
        crate::question_host::shown(&self.app.state::<AppState>(),thread,question,"phone")
    }

    fn native_notifications_available(&self)->bool {true}
    fn register_native_notifications(&self,device:&str,registration:Option<super::notifications::Registration>)->Result<Value,String> {
        self.app.state::<std::sync::Arc<super::PhoneRuntime>>().register_native_notifications(device,registration)
    }
    fn voice_available(&self) -> bool { self.voice.available() }
    fn oxford_comma(&self) -> bool { self.app.state::<AppState>().config.lock().unwrap().oxford_comma() }
    /// `intake_<n>` -> the turn drained from intake record `n`, read with `try_lock` so a phone
    /// request never waits on a running turn: busy means "not yet", and the next request asks again.
    fn turn_for_intake(&self, message_id: &str) -> Option<String> {
        let n = message_id.strip_prefix("intake_")?.parse::<u64>().ok()?;
        let state = self.app.state::<AppState>();
        let spine = state.spine.try_lock().ok()?;
        spine.ledger().turn_for_intake(n).map(|turn| turn.id.clone())
    }
    fn transcribe(&self, bytes: &[u8]) -> Result<String, String> { self.voice.transcribe(bytes) }
    fn reply_audio(&self, thread: Option<&str>, id: &str) -> Result<Vec<u8>, String> {
        let payload = self.snapshot(thread)?;
        let rows = super::rows::rows_from_payload(&payload);
        let row = rows.iter().find(|row| row["id"] == id && row["role"] == "rich" && row["complete"] != false)
            .ok_or("This reply is not available for playback.")?;
        self.voice.synthesize(row["text"].as_str().unwrap_or(""))
    }

    fn chats_available(&self) -> bool { true }
    fn chat_list(&self) -> Option<Value> {
        // Given whole, and remembered as what the phone holds: a `chats` frame that follows
        // carries only what changed after it.
        let now = self.chats_now();
        self.cache.lock().unwrap().chats = Some(now.clone());
        Some(now)
    }
    fn company_known(&self, company_id: &str) -> bool {
        EntityId::parse(company_id).is_ok_and(|id| self.app.state::<AppState>().reader.snapshot().entity_registry().contains(&id))
    }
    /// A chat in the Mac's own ledger that the Mac does not open, also when it has none open
    /// (`Spine::create_thread_unopened`): starting a chat on the phone does not change what the
    /// Mac shows.
    fn start_chat(&self, company_id: &str) -> Result<String, String> {
        let entity = EntityId::parse(company_id).map_err(|e| e.to_string())?;
        let state = self.app.state::<AppState>();
        let id = state.spine.lock().map_err(|_| "Your Mac could not start a chat just now.".to_string())?
            .create_thread_unopened("New thread", &entity).map_err(|e| e.to_string())?;
        // The picker's list and the routes that check a chat exists read this cache.
        drop(self.threads_changed());
        Ok(id)
    }

    fn jobs_available(&self) -> bool { true }
    fn job(&self) -> Option<Value> { super::jobs::desk().job() }
    fn answer_okay(&self, thread: &str, okay: &str, answer: &super::jobs::Answer) -> Result<Value, super::jobs::Refused> {
        super::jobs::desk().answer(thread, okay, || crate::vision::computer::answer_card(okay, answer))
    }
    fn stop_job(&self, thread: &str) -> Result<bool, String> { crate::vision::computer::stop_from_phone(thread) }
    fn file_preview(&self, thread: &str, id: &str) -> Result<Vec<u8>, richos_core::rich_files::Fetch> {
        use richos_core::rich_files::Fetch;
        // The picture on the second okay's card: the Mac's own, for the job of this chat.
        if let Some(okay) = id.strip_prefix("okay_") {
            let open = super::jobs::desk().job().is_some_and(|job| job["thread_id"] == thread && job["okay"]["id"] == okay);
            return open.then(|| super::jobs::desk().preview(okay)).flatten().ok_or(Fetch::Gone);
        }
        let (name, body) = self.rich_file(thread, id)?;
        super::previews::small(&name, &body).ok_or(Fetch::NotAttached)
    }

    fn files_available(&self) -> bool { true }
    fn rich_file(&self, thread: &str, id: &str) -> Result<(String, Vec<u8>), richos_core::rich_files::Fetch> {
        let state = self.app.state::<AppState>();
        let root = crate::rich_files_host::root(&state);
        if id.starts_with("mm_") {
            let view = state.reader.snapshot();
            let binding = view.ledger().thread_binding(thread).map_err(|_| richos_core::rich_files::Fetch::NotAttached)?;
            return richos_core::media_moments::read_for_phone(&root, binding.entity_id().as_str(), thread, id);
        }
        richos_core::rich_files::read_for_phone(&root, thread, id).map(|(row, body)| {
            let body = if row.name == richos_core::meeting_notes::BRIEF_FILE {
                match String::from_utf8(body) {
                    Ok(brief) => richos_core::meeting_notes::plain_brief_sources(&brief).into_bytes(),
                    Err(error) => error.into_bytes(),
                }
            } else {
                body
            };
            (row.name, body)
        })
    }

    fn submit_text(&self, thread_id: Option<&str>, text: &str, client_id: &str) -> Result<Accepted, String> {self.submit_words(thread_id,text,"phone_typed",client_id,false)}
    /// The transcript of a voice note: the same road as typed words, written as a voice note, so
    /// every row of the turn (the live one that can beat this POST's answer included) is a voice
    /// row from its first appearance (`rows::message_kind`).
    fn submit_attached_text(&self, thread_id: Option<&str>, text: &str, client_id: &str, authored_bytes: usize) -> Result<Accepted, String> {
        self.submit_words_authored(thread_id, text, "phone_typed", client_id, false, Some(authored_bytes))
    }
    fn submit_voice(&self, thread_id: Option<&str>, text: &str, client_id: &str) -> Result<Accepted, String> {self.submit_words(thread_id,text,"phone_voice",client_id,true)}

    fn snapshot(&self, thread_id: Option<&str>) -> Result<Value, String> {
        let state = self.app.state::<AppState>();
        let thread = thread_id
            .map(|s| s.to_string())
            .or_else(|| self.cache.lock().unwrap().active.clone())
            .ok_or_else(|| "this Mac has no conversation yet".to_string())?;
        crate::question_host::payload(&state,&thread)
    }

    fn current_thread(&self) -> Option<(String, String)> {
        let (id, threads) = {
            let cache = self.cache.lock().unwrap();
            (cache.active.clone()?, cache.threads.clone())
        };
        let title = self
            .shown(threads)
            .into_iter()
            .find(|t| t.id == id)
            .map(|t| t.title)
            .unwrap_or_else(|| "Rich".to_string());
        Some((id, title))
    }

    fn threads(&self) -> Vec<PhoneThread> {
        let threads = self.cache.lock().unwrap().threads.clone();
        self.shown(threads)
    }
}

impl PhoneBridge {
    /// **The titles the Mac's sidebar shows**, read when the phone asks rather than when the
    /// cache was filled: his own rename, then the title Haiku wrote from the first message
    /// (`nav::NavState::display_title`). So a conversation is called the same thing on both,
    /// and a title Haiku wrote after the last turn is on the phone's next list.
    fn shown(&self, threads: Vec<PhoneThread>) -> Vec<PhoneThread> {
        let state = self.app.state::<AppState>();
        let Ok(nav) = state.nav.lock() else { return threads };
        threads.into_iter().map(|mut thread| {
            thread.title = nav.state().display_title(&thread.id, &thread.title);
            thread
        }).collect()
    }
}


impl PhoneBridge {
    fn submit_words(&self, thread_id: Option<&str>, text: &str, channel:&str, client_id: &str, voice_note: bool) -> Result<Accepted, String> {
        self.submit_words_authored(thread_id, text, channel, client_id, voice_note, None)
    }

    fn submit_words_authored(&self, thread_id: Option<&str>, text: &str, channel: &str,
        client_id: &str, voice_note: bool, authored_bytes: Option<usize>) -> Result<Accepted, String> {
        let state = self.app.state::<AppState>();
        // The thread the words belong to, resolved HERE and never at drain time: the desktop's
        // active thread can move while a record waits, and re-scoping the CEO's words to wherever
        // the Mac happens to be looking would launder them across an entity boundary (ECS §3.4).
        // Never the chat the Mac happens to have open: the words go where the person chose
        // (round 174, point 5), and the route refuses a message that names no chat.
        let thread = thread_id.map(|s| s.to_string()).ok_or_else(|| super::routes::NO_CHAT.to_string())?;
        let entity = Some(state.reader.snapshot().ledger().thread_binding(&thread)
            .map_err(|e| e.to_string())?.entity_id().clone());

        // Durable before the phone is answered. This is the whole reason the phone writes here
        // rather than calling the spine. The phone's own id for the message goes into the SAME
        // record, so no drain can make a turn of these words without it, and the row the Mac
        // sends back names the line the phone is already showing. Whether the words are a voice
        // note's transcript goes into the same record for the same reason.
        let record = if let Some(bytes) = authored_bytes {
            state.control.submit_authored_from_channel(&thread, entity, text, channel, Some(client_id), bytes).map_err(|e| e.to_string())?
        } else {
            write_phone_words(&state.control, &thread, entity, text, channel, client_id, voice_note)?
        };
        state.swearmeter.publish(&self.app);
        let intake_id = record.id();

        crate::dispatch_incoming_messages(&self.app, &thread)?;

        Ok(Accepted {
            // The intake id, not a turn id: there is no turn yet, and inventing one here would be
            // a claim that the message had been accepted as work rather than as words.
            message_id: format!("intake_{intake_id}"),
            thread_id: thread,
            at: super::now_millis(),
        })
    }

}

/// **The durable write of the phone's words, with the phone's own id for them in the same
/// record** (adoption ledger §2.8 row C5). One `fsync`, so no drain can make a turn of these
/// words without the id, and the CEO row the Mac sends back names the line the phone is already
/// showing (`rows::client_id_of`). `voice_note` rides in the same record: the words are a voice
/// note's transcript, so every row of the turn is a voice row (`rows::message_kind`). Apart from
/// [`PhoneBridge::submit_words`] only so it can be proved without a running app.
fn write_phone_words(
    control: &richos_core::steering::TurnControl,
    thread: &str,
    entity: Option<richos_core::entity::EntityId>,
    text: &str,
    channel: &str,
    client_id: &str,
    voice_note: bool,
) -> Result<richos_core::steering::IntakeRecord, String> {
    let written = if voice_note {
        control.submit_voice_note_from_channel(thread, entity, text, channel, Some(client_id))
    } else {
        control.submit_from_channel_as(thread, entity, text, channel, Some(client_id))
    };
    written.map_err(|e| e.to_string())
}

#[cfg(test)]
mod tests {
    use super::{titled, write_phone_words, PhoneBridge};
    use richos_core::{entity::{Entity, EntityRegistry}, ledger::Ledger, spine::Spine};
    use serde_json::{json, Value};

    fn sidebar(directory: &std::path::Path) -> Spine {
        let mut spine = Spine::new(Ledger::open(directory.join("ledger.jsonl")).unwrap());
        spine.set_entity_registry(EntityRegistry::new(vec![
            Entity::new("north", "Northwind", &["/fixture/north"]).unwrap(),
            Entity::new("lumen", "Lumen", &["/fixture/lumen"]).unwrap(),
        ]).unwrap());
        spine
    }

    #[test]
    fn a_held_call_needs_an_answer_under_no_company_until_filed() {
        let dir = tempfile::tempdir().unwrap();
        let tree = crate::build_navigation_tree(&sidebar(dir.path()), &Default::default());
        let call = ("call:planning".into(), "Quarterly planning".into(), 11);
        let before = PhoneBridge::project_chats(&tree, &[], vec![call], None, |_| panic!("no ledger row"));
        let row = &before["chats"][0];
        assert_eq!(row["id"], "call:planning");
        assert_eq!(row["title"], "Quarterly planning");
        assert_eq!(row["titled"], true);
        assert_eq!(row["company_id"], Value::Null);
        assert_eq!(row["company"], Value::Null);
        assert_eq!(row["state"], "needs_you");
        assert_eq!(row["questions"], 1);
        assert_eq!(row["last_at"], crate::phone::rows::iso8601(11));
        let after = PhoneBridge::project_chats(&tree, &[], vec![], None, |_| None);
        assert_eq!(crate::phone::chats::changes(&before, &after).unwrap()["gone"], json!(["call:planning"]));
    }

    #[test]
    fn a_late_reply_moves_a_chat_into_the_twenty_newest() {
        let dir = tempfile::tempdir().unwrap();
        let mut ledger = String::new();
        for at in 1..=21 {
            let thread = format!("thr_{at}");
            let created = json!({"event":"ThreadCreated","thread_id":thread,"title":"Order","at":0,
                "entity_id":"north","person_id":"ceo-default","binding_revision":at});
            let prompt = json!({"event":"PromptReceived","thread_id":thread,"turn_id":thread,
                "entity_id":"north","binding_revision":at,"text":"Ready?","source":"text","at":at});
            ledger.push_str(&format!("{created}\n{prompt}\n"));
        }
        ledger.push_str(r#"{"event":"AssistantDelta","turn_id":"thr_1","text":"Yes","at":22}"#);
        ledger.push('\n');
        std::fs::write(dir.path().join("ledger.jsonl"), ledger).unwrap();

        let tree = crate::build_navigation_tree(&sidebar(dir.path()), &Default::default());
        let list = PhoneBridge::project_chats(&tree, &[], vec![], None, |_| None);
        assert_eq!(list["chats"][0]["id"], "thr_1");
        assert_eq!(list["chats"][0]["last_at"], crate::phone::rows::iso8601(22));
        let recent = crate::phone::routes::recent_threads(&list, "other", 20);
        assert_eq!(recent.len(), 20);
        assert_eq!(recent[0], "thr_1");
        assert!(!recent.contains(&"thr_2"));
    }

    #[test]
    fn archive_keeps_current_words_without_reading_another_conversation() {
        let dir = tempfile::tempdir().unwrap();
        let mut spine = sidebar(dir.path());
        let id = spine.create_thread_unopened("Plans", &richos_core::entity::EntityId::parse("north").unwrap()).unwrap();
        let mut nav = crate::nav::NavState::default();
        nav.archived_threads.push(id.clone());
        let tree = crate::build_navigation_tree(&spine, &nav);
        let cache = std::sync::Mutex::new(super::Cache::default());
        let words = || PhoneBridge::project_chats(&tree, &[], vec![], None, |row| {
            PhoneBridge::last_words(&cache, row, || panic!("archive read"))
        })["chats"][0]["last_words"].clone();
        assert_eq!(words(), Value::Null);
        let row = &tree.groups[0].threads[0];
        cache.lock().unwrap().last_words.insert(id, (row.last_activity, row.message_count, Some("All done".into())));
        assert_eq!(words(), "All done");
    }

    #[test]
    fn sidebar_edits_reach_a_connected_phone_without_another_hello() {
        let dir = tempfile::tempdir().unwrap();
        let mut spine = sidebar(dir.path());
        let id = spine.create_thread_unopened("Plans", &richos_core::entity::EntityId::parse("north").unwrap()).unwrap();
        let mut nav = crate::nav::NavStore::open(dir.path().join("nav.json"));
        let hub = crate::phone::stream::PhoneHub::new();
        hub.set_live(true);
        let mut phone = hub.subscribe();
        let snapshot = |nav: &crate::nav::NavState| {
            let tree = crate::build_navigation_tree(&spine, nav);
            PhoneBridge::project_chats(&tree, &nav.company_order, vec![], None, |_| None)
        };
        let mut before = snapshot(nav.state());
        assert_eq!(before["chats"][0]["title"], "Plans");
        assert_eq!(before["chats"][0]["titled"], true);
        let mut receive = |nav: &crate::nav::NavState| -> Value {
            let after = snapshot(nav);
            crate::phone::send_chats(&hub, crate::phone::chats::changes(&before, &after));
            before = after;
            let frame = phone.try_recv().expect("a live sidebar change");
            assert_eq!(frame.kind, "chats");
            serde_json::from_str(&frame.data).unwrap()
        };
        nav.set_company_order(vec!["lumen".into(), "north".into()], spine.entity_registry()).unwrap();
        assert_eq!(receive(nav.state())["companies"][0]["id"], "lumen");
        nav.set_thread_pinned(&id, true).unwrap();
        assert_eq!(receive(nav.state())["chats"][0]["pinned"], true);
        nav.set_thread_archived(&id, true).unwrap();
        assert_eq!(receive(nav.state())["chats"][0]["archived"], true);
        nav.rename_thread(&id, "June plans").unwrap();
        let changed = receive(nav.state());
        assert_eq!(changed["chats"][0]["id"], id);
        assert_eq!(changed["chats"][0]["title"], "June plans");
    }

    /// The phone's list names a conversation as the Mac's rail does: the CEO's rename when he
    /// made one, the ledger's title otherwise. Until this, a rename never reached the phone at all.
    #[test]
    fn the_phones_list_names_a_renamed_conversation_by_its_new_name() {
        let summary = |id: &str, title: &str| richos_core::thread::ThreadSummary {
            id: id.into(), title: title.into(), created_at: 0, message_count: 0, last_activity: 0, entity_id: None, binding_revision: 0,
        };
        let mut nav = crate::nav::NavState::default();
        nav.renamed_threads.insert("thr_b".to_string(), "Welcome email".to_string());
        assert_eq!(
            titled(vec![summary("thr_a", "Onboarding"), summary("thr_b", "New thread")], &Default::default(), &nav)
                .into_iter().map(|t| (t.id, t.title)).collect::<Vec<_>>(),
            vec![("thr_a".to_string(), "Onboarding".to_string()), ("thr_b".to_string(), "Welcome email".to_string())]
        );
    }
    use richos_core::steering::{IntakeRecord, TurnControl};

    /// The record a phone message becomes carries the phone's own id, and a second reader of
    /// the log (a restart) reads it back: the drain that turns it into a turn cannot miss it.
    #[test]
    fn the_phones_words_are_written_with_the_phones_own_id_for_them() {
        let path = std::env::temp_dir().join(format!(
            "richos-bridge-intake-{}-{}.jsonl",
            std::process::id(),
            super::super::now_millis()
        ));
        let control = TurnControl::open(&path).unwrap();
        let record = write_phone_words(&control, "thr_1", None, "call the bank", "phone_voice", "v1", true).unwrap();
        let typed = write_phone_words(&control, "thr_1", None, "and the bank", "phone_typed", "t1", false).unwrap();
        let carried = |r: &IntakeRecord| match r {
            IntakeRecord::Channel { client_id, text, channel, voice_note, .. } => {
                (client_id.clone(), text.clone(), channel.clone(), *voice_note)
            }
            other => panic!("a phone message became {other:?}"),
        };
        let expected = (Some("v1".to_string()), "call the bank".to_string(), "phone_voice".to_string(), true);
        let expected_typed = (Some("t1".to_string()), "and the bank".to_string(), "phone_typed".to_string(), false);
        assert_eq!(carried(&record), expected);
        assert_eq!(carried(&typed), expected_typed);
        let reread = TurnControl::open(&path).unwrap().pending_intake();
        assert_eq!(
            reread.iter().map(carried).collect::<Vec<_>>(),
            vec![expected, expected_typed],
            "not on disk as written"
        );
        if let Err(error) = std::fs::remove_file(&path) { eprintln!("fixture cleanup: {error}"); }
    }
}
