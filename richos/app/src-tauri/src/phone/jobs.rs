//! **The job Rich has on this Mac, as the phone is told of it** (design round 172, version B;
//! contract `docs/architecture/phone-chats-and-jobs.md`).
//!
//! One job runs on a Mac at a time (`vision::computer`), so this holds one: its state, the okay
//! that is open on the Mac's card and who answered the last one. Every change goes to whoever
//! listens, which is the phone channel: a `job` frame on the open connection, the same value in
//! every `hello` and a notification when an okay opens.
//!
//! **The first answer counts.** The card on the Mac is the only thing that can be answered.
//! The phone's answer names the card it was shown by id and is a press on that card: a card that
//! is closed, answered or another one takes none, so an old card approves nothing that has
//! changed since.
use serde_json::{json, Value};
use std::sync::Mutex;

/// What the phone pressed on an okay.
#[derive(Clone, Debug, PartialEq)]
pub struct Answer {
    /// `once`, `time`, `always`, `yes` or `cancel`: the id of the choice the card offered.
    pub way: &'static str,
    /// For `time`: how long, as shown and chosen on the phone, which must send it. The Mac's
    /// limits hold (1 to 99 minutes, 1 to 24 hours).
    pub length: i64,
    pub hours: bool,
}

impl Answer {
    pub fn parse(body: &Value) -> Option<Self> {
        let way = ["once", "time", "always", "yes", "cancel"].into_iter().find(|way| body["answer"] == *way)?;
        let (length, hours) = match (way, body.get("length"), body["unit"].as_str()) {
            ("time", Some(length), Some(unit @ ("minutes" | "hours"))) => {
                let hours = unit == "hours";
                let length = length.as_i64().filter(|n| (1..=if hours { 24 } else { 99 }).contains(n))?;
                (length, hours)
            }
            // Always the time the phone showed: the Mac's card can be set to another one
            // meanwhile, and a press must give what the person read.
            ("time", _, _) => return None,
            _ => (0, false),
        };
        Some(Answer { way, length, hours })
    }
}

/// Why an answer was not taken.
#[derive(Debug, PartialEq)]
pub enum Refused {
    /// Answered before, here or on the Mac: who and what.
    Answered(Value),
    /// That card is no longer the one on the Mac.
    Gone,
    /// The card stands and the Mac could not take the press.
    Failed,
}

#[derive(Default)]
struct Held {
    job: Option<Value>,
    /// The second okay's picture of the Mac's screen, by okay id. Never on a frame.
    preview: Option<(String, Vec<u8>)>,
}

type Listener = Box<dyn Fn(&Value, Option<&str>) + Send + Sync>;

#[derive(Default)]
pub struct Desk {
    held: Mutex<Held>,
    /// Called with the job frame after every change, and with the id of an okay that just opened.
    listener: Mutex<Option<Listener>>,
}

/// The one desk of this app: the job runs in `vision`, the phone channel listens.
pub fn desk() -> &'static Desk {
    static DESK: std::sync::OnceLock<Desk> = std::sync::OnceLock::new();
    DESK.get_or_init(Desk::default)
}

fn now() -> String {
    super::rows::iso8601(super::now_millis())
}

impl Desk {
    pub fn listen(&self, listener: Listener) {
        *self.listener.lock().unwrap() = Some(listener);
    }

    pub fn job(&self) -> Option<Value> {
        self.held.lock().unwrap().job.clone()
    }

    pub fn preview(&self, okay: &str) -> Option<Vec<u8>> {
        self.held.lock().unwrap().preview.as_ref().filter(|(id, _)| id == okay).map(|(_, bytes)| bytes.clone())
    }

    /// Change the job and tell the listener when it is different now.
    fn change(&self, opened: bool, with: impl FnOnce(&mut Held)) {
        let (frame, okay) = {
            let mut held = self.held.lock().unwrap();
            let before = held.job.clone();
            with(&mut held);
            if held.job == before {
                return;
            }
            if let Some(job) = held.job.as_mut() {
                job["changed_at"] = json!(now());
            }
            // A failed start clears the line in the chat that saw it start.
            let Some(owner) = held.job.as_ref().or(before.as_ref()) else { return };
            let frame = json!({"thread_id": owner["thread_id"], "job": held.job});
            let okay = opened.then(|| frame["job"]["okay"]["id"].as_str().map(str::to_owned)).flatten();
            (frame, okay)
        };
        if let Some(listener) = self.listener.lock().unwrap().as_ref() {
            listener(&frame, okay.as_deref());
        }
    }

    fn state(&self, state: &'static str, question: Option<&str>) {
        self.change(false, |held| {
            if let Some(job) = held.job.as_mut().filter(|job| !ended(job)) {
                job["state"] = json!(state);
                job["question"] = json!(question);
            }
        });
    }

    /// A job began for this chat. It takes the place of the last one.
    pub fn begin(&self, id: &str, thread: &str, company: &str) {
        self.change(false, |held| {
            held.preview = None;
            held.job = Some(json!({"id": id, "thread_id": thread, "company": company, "state": "starting",
                "question": null, "okay": null, "answered": null}));
        });
    }

    /// The Mac's card, as `native/vision/Panel.m` tells it: opened with what it says, or closed
    /// with the choice and who made it.
    pub fn card(&self, told: &Value) {
        let Some(id) = told["id"].as_str() else { return };
        if told["open"] == true {
            use base64::{engine::general_purpose::STANDARD, Engine};
            let picture = told["preview"].as_str().and_then(|text| STANDARD.decode(text).ok());
            // The same question told again with another time on it is no new thing to tell
            // a phone in a pocket.
            self.change(told["again"] != true, |held| {
                let Some(job) = held.job.as_mut().filter(|job| !ended(job)) else { return };
                let second = told["kind"] == "second";
                job["state"] = json!(if second { "second_okay" } else { "waiting" });
                job["okay"] = json!({"id": id, "kind": told["kind"], "title": told["title"], "rows": told["rows"],
                    "foot": told["foot"], "choices": told["choices"], "preview": picture.is_some()});
                held.preview = picture.map(|bytes| (id.to_string(), bytes));
            });
            return;
        }
        self.change(false, |held| {
            let Some(job) = held.job.as_mut().filter(|job| job["okay"]["id"] == id) else { return };
            let choices = job["okay"]["choices"].as_array().cloned().unwrap_or_default();
            let second = job["okay"]["kind"] == "second";
            let ways = choices.len() == 4;
            // The card's own numbers: a row of the three ways, or its first button. Anything
            // else on a card that asked is Cancel; a card that closed with the job is neither.
            let answer = match told["choice"].as_i64().unwrap_or(0) {
                n @ 1..=3 if ways => choices[n as usize - 1]["id"].as_str(),
                1 => choices.first().and_then(|choice| choice["id"].as_str()),
                -1 if ways => Some("cancel"),
                2 if !ways => Some("cancel"),
                _ => None,
            };
            job["okay"] = Value::Null;
            held.preview = None;
            let Some(answer) = answer else { return };
            job["answered"] = json!({"okay_id": id, "answer": answer, "by": told["by"], "at": now()});
            // Cancel on the second okay skips that action and the job goes on. Cancel on the
            // first ends the job, which says so itself.
            if answer != "cancel" || second {
                job["state"] = json!(if second { "working" } else { "starting" });
            }
        });
    }

    pub fn working(&self) {
        self.state("working", None);
    }

    /// Someone uses the Mac, or Rich asks: only the Mac offers Continue.
    pub fn paused(&self, question: Option<&str>) {
        self.state(if question.is_some() { "question" } else { "paused" }, question);
    }

    /// The Mac has let go: done with its report to come, or stopped.
    pub fn ended(&self, done: bool) {
        self.change(false, |held| {
            if let Some(job) = held.job.as_mut().filter(|job| !ended(job)) {
                job["state"] = json!(if done { "done" } else { "stopped" });
                job["question"] = Value::Null;
                job["okay"] = Value::Null;
            }
            held.preview = None;
        });
    }

    /// A job that could not begin at all was never one.
    pub fn forget(&self) {
        self.change(false, |held| *held = Held::default());
    }

    /// The phone's answer. `press` is the press on the Mac's card (`rv_answer`): `true` when
    /// that card took it. The card's own closing then records the answer, so both sides read
    /// one record of who answered.
    pub fn answer(&self, thread: &str, okay: &str, press: impl FnOnce() -> bool) -> Result<Value, Refused> {
        let answered = |desk: &Desk| {
            desk.job().map(|job| job["answered"].clone()).filter(|answered| answered["okay_id"] == okay)
        };
        let open = self.job().is_some_and(|job| job["thread_id"] == thread && job["okay"]["id"] == okay);
        if !open {
            return Err(answered(self).map_or(Refused::Gone, Refused::Answered));
        }
        // Not under the lock: the card's closing comes back through `card` during the press.
        if press() {
            // The record is written by the job's own thread a moment after the press.
            for _ in 0..100 {
                if let Some(answered) = answered(self) {
                    return Ok(answered);
                }
                std::thread::sleep(std::time::Duration::from_millis(20));
            }
            return Ok(json!({"okay_id": okay, "by": "phone"}));
        }
        Err(answered(self).map_or(Refused::Failed, Refused::Answered))
    }
}

/// Whether the job waits for the person: an okay is open or Rich asked. The chat of such a job
/// says "Needs you" in the phone's list.
pub fn asks(job: &Value) -> bool {
    matches!(job["state"].as_str(), Some("waiting" | "second_okay" | "question"))
}

fn ended(job: &Value) -> bool {
    matches!(job["state"].as_str(), Some("done" | "stopped"))
}

#[cfg(test)]
mod tests {
    use super::*;
    use std::sync::{Arc, Mutex as Lock};

    fn first(id: &str) -> Value {
        json!({"open": true, "id": id, "kind": "first", "title": "Let Rich use your Mac for this job?",
            "rows": [["Company", "Northwind"], ["The job", "Reorder the catalog"]], "foot": "…",
            "choices": [{"id": "once", "label": "Allow once"}, {"id": "time", "label": "Allow all for the next 2 hours", "length": 2, "unit": "hours"},
                {"id": "always", "label": "Always allow"}, {"id": "cancel", "label": "Cancel"}]})
    }
    fn second(id: &str) -> Value {
        json!({"open": true, "id": id, "kind": "second", "title": "Send this email?", "rows": [["Email", "Dana\nSpring catalog"]],
            "foot": "Cancel skips this action.", "preview": "/9j/2w==",
            "choices": [{"id": "yes", "label": "Send"}, {"id": "cancel", "label": "Cancel"}]})
    }
    fn closed(id: &str, choice: i64, by: &str) -> Value {
        json!({"open": false, "id": id, "choice": choice, "by": by})
    }
    /// Each state the listener was told, with the okay that opened in it.
    type Told = Arc<Lock<Vec<(String, Option<String>)>>>;
    fn told() -> (Desk, Told) {
        let desk = Desk::default();
        let seen = Arc::new(Lock::new(Vec::new()));
        let log = seen.clone();
        desk.listen(Box::new(move |frame, okay| {
            log.lock().unwrap().push((frame["job"]["state"].as_str().unwrap().to_string(), okay.map(str::to_owned)));
        }));
        (desk, seen)
    }

    #[test]
    fn the_phone_is_told_every_state_of_a_job_once_and_of_each_okay_as_it_opens() {
        let (desk, seen) = told();
        desk.begin("job-1", "thr_1", "Northwind");
        desk.card(&first("c1"));
        desk.card(&first("c1"));
        desk.card(&closed("c1", 1, "mac"));
        desk.working();
        desk.working();
        desk.paused(None);
        desk.working();
        desk.paused(Some("Which printer?"));
        assert_eq!(desk.job().unwrap()["question"], "Which printer?");
        assert!(asks(&desk.job().unwrap()), "a job with a question needs the person");
        desk.working();
        assert!(!asks(&desk.job().unwrap()), "a working job does not");
        desk.card(&second("c2"));
        assert!(desk.job().unwrap()["okay"]["preview"] == true && desk.preview("c2").is_some() && desk.preview("c1").is_none());
        desk.card(&closed("c2", 2, "mac"));
        assert_eq!(desk.job().unwrap()["answered"]["answer"], "cancel");
        assert!(desk.preview("c2").is_none(), "a closed card's picture is gone");
        desk.ended(true);
        desk.working();
        let states: Vec<_> = seen.lock().unwrap().clone();
        assert_eq!(states, vec![
            ("starting".into(), None), ("waiting".into(), Some("c1".into())), ("starting".into(), None),
            ("working".into(), None), ("paused".into(), None), ("working".into(), None), ("question".into(), None),
            ("working".into(), None), ("second_okay".into(), Some("c2".into())), ("working".into(), None), ("done".into(), None),
        ]);
        let job = desk.job().unwrap();
        assert!(job["thread_id"] == "thr_1" && job["company"] == "Northwind" && job["okay"].is_null() && job["changed_at"].is_string());
    }

    #[test]
    fn the_first_answer_counts_and_the_other_side_is_told_who_gave_it() {
        let (desk, _) = told();
        desk.begin("job-1", "thr_1", "Northwind");
        desk.card(&first("c1"));
        // Answered on the Mac first: the phone's press never reaches the card.
        desk.card(&closed("c1", 2, "mac"));
        let pressed = std::cell::Cell::new(false);
        let late = desk.answer("thr_1", "c1", || { pressed.set(true); true });
        assert_eq!(late, Err(Refused::Answered(desk.job().unwrap()["answered"].clone())));
        assert!(!pressed.get());
        assert!(desk.job().unwrap()["answered"]["answer"] == "time" && desk.job().unwrap()["answered"]["by"] == "mac");

        // Answered on the phone first: the card's own closing is the record.
        desk.card(&second("c2"));
        let answered = desk.answer("thr_1", "c2", || { desk.card(&closed("c2", 1, "phone")); true }).unwrap();
        assert!(answered["answer"] == "yes" && answered["by"] == "phone" && answered["okay_id"] == "c2");
        assert_eq!(desk.job().unwrap()["state"], "working");
        // The same press once more is told who answered and presses nothing.
        assert!(matches!(desk.answer("thr_1", "c2", || panic!("pressed twice")), Err(Refused::Answered(_))));
    }

    #[test]
    fn an_old_card_approves_nothing_that_has_changed_since() {
        let (desk, _) = told();
        desk.begin("job-1", "thr_1", "Northwind");
        desk.card(&first("c1"));
        desk.card(&closed("c1", 1, "mac"));
        desk.card(&second("c2"));
        // What would be sent changed: the Mac closed that card unanswered and shows another.
        desk.card(&closed("c2", 0, "mac"));
        desk.card(&second("c3"));
        assert_eq!(desk.answer("thr_1", "c2", || panic!("an old card was pressed")), Err(Refused::Gone));
        // Nor does a card answer from another chat, or after the job ended.
        assert_eq!(desk.answer("thr_2", "c3", || panic!("another chat pressed it")), Err(Refused::Gone));
        // The card stands and the Mac refuses the press (it closed in that instant).
        assert_eq!(desk.answer("thr_1", "c3", || false), Err(Refused::Failed));
        desk.ended(false);
        assert_eq!(desk.answer("thr_1", "c3", || panic!("a stopped job was pressed")), Err(Refused::Gone));
        assert_eq!(desk.job().unwrap()["state"], "stopped");
    }

    /// The time is changed on the Mac's card: the phone's card said the old time, so it is
    /// closed unanswered and a new one stands. The phone in a pocket is not told a second time.
    #[test]
    fn a_time_changed_on_the_mac_is_a_new_card_and_the_old_one_gives_nothing() {
        let (desk, seen) = told();
        desk.begin("job-1", "thr_1", "Northwind");
        desk.card(&first("c1"));
        desk.card(&closed("c1", 0, "mac"));
        let mut again = first("c2");
        again["again"] = json!(true);
        again["choices"][1] = json!({"id": "time", "label": "Allow all for the next 8 hours", "length": 8, "unit": "hours"});
        desk.card(&again);
        assert_eq!(desk.answer("thr_1", "c1", || panic!("the old time was pressed")), Err(Refused::Gone));
        assert_eq!(desk.job().unwrap()["okay"]["choices"][1]["length"], 8);
        let told: Vec<_> = seen.lock().unwrap().iter().filter_map(|(_, okay)| okay.clone()).collect();
        assert_eq!(told, vec!["c1".to_string()], "one question, one notification");
    }

    #[test]
    fn cancel_on_the_first_okay_ends_the_job() {
        let (desk, seen) = told();
        desk.begin("job-1", "thr_1", "Northwind");
        desk.card(&first("c1"));
        desk.card(&closed("c1", -1, "phone"));
        assert!(desk.job().unwrap()["state"] == "waiting" && desk.job().unwrap()["answered"]["answer"] == "cancel");
        desk.ended(false);
        assert_eq!(seen.lock().unwrap().last().unwrap().0, "stopped");
    }

    #[test]
    fn an_unavailable_app_clears_starting_on_the_live_stream_and_on_reconnect() {
        let desk = Desk::default();
        let frames = Arc::new(Lock::new(Vec::new()));
        let sent = frames.clone();
        desk.listen(Box::new(move |frame, okay| {
            assert!(okay.is_none());
            sent.lock().unwrap().push(frame.clone());
        }));
        desk.begin("job-1", "thr_1", "Northwind");
        desk.forget();
        let frames = frames.lock().unwrap();
        assert_eq!(frames.len(), 2);
        assert_eq!(frames[0]["job"]["state"], "starting");
        assert_eq!(frames[1], json!({"thread_id":"thr_1", "job":null}));
        assert_eq!(desk.job(), None);
    }

    #[test]
    fn the_phones_answer_is_one_of_the_cards_choices_with_the_macs_limits() {
        let parse = |body: Value| Answer::parse(&body);
        assert_eq!(parse(json!({"answer": "once"})), Some(Answer { way: "once", length: 0, hours: false }));
        assert_eq!(parse(json!({"answer": "time", "length": 45, "unit": "minutes"})), Some(Answer { way: "time", length: 45, hours: false }));
        assert_eq!(parse(json!({"answer": "time", "length": 24, "unit": "hours"})), Some(Answer { way: "time", length: 24, hours: true }));
        for bad in [json!({"answer": "time", "length": 100, "unit": "minutes"}), json!({"answer": "time", "length": 25, "unit": "hours"}),
            json!({"answer": "time", "length": 0, "unit": "hours"}), json!({"answer": "time", "length": 2, "unit": "days"}),
            json!({"answer": "time", "length": 2}), json!({"answer": "time"}), json!({"answer": "forever"}), json!({})] {
            assert_eq!(parse(bad.clone()), None, "{bad}");
        }
        assert_eq!(parse(json!({"answer": "always"})).unwrap().way, "always");
        assert_eq!(parse(json!({"answer": "yes"})).unwrap().way, "yes");
        assert_eq!(parse(json!({"answer": "cancel"})).unwrap().way, "cancel");
    }
}
