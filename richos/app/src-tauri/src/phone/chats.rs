//! **The phone's list of chats and companies** (design round 174; contract
//! `docs/architecture/phone-chats-and-jobs.md`). One projection of the Mac's own sidebar
//! (`navigation_tree` with `chat_list`'s facts), so a chat says the same thing on both. It is
//! sent whole in a `hello` and as the changed entries in a `chats` frame, on the connection
//! that is already open.
use serde_json::{json, Map, Value};

/// One chat as the sidebar holds it, with nothing the phone is not sent.
#[derive(Clone, Debug, Default, PartialEq)]
pub struct Chat {
    pub id: String,
    pub title: String,
    /// Whether the Mac or the person has named it. Until then the phone shows "New chat".
    pub titled: bool,
    pub company_id: Option<String>,
    pub last_at: u64,
    pub questions: usize,
    pub waiting: bool,
    pub stopped: bool,
    pub paused: bool,
    pub working: bool,
    pub back: bool,
    pub unread: bool,
    pub pinned: bool,
    pub archived: bool,
    pub later_until: Option<u64>,
}

/// The Mac's own word for a chat, in the order its sidebar decides it (`ui/chat-list.js`,
/// `status`): a chat that needs the person says so before anything else.
pub fn state(chat: &Chat) -> Option<&'static str> {
    if chat.questions > 0 || chat.waiting {
        Some("needs_you")
    } else if chat.stopped {
        Some("stopped")
    } else if chat.paused {
        Some("paused")
    } else if chat.working {
        Some("working")
    } else if chat.back {
        Some("back")
    } else if chat.unread {
        Some("new")
    } else {
        None
    }
}

/// One line of a chat's last words: the first line that says something, cut at 140 characters.
pub fn one_line(text: &str) -> String {
    let line = text.lines().map(str::trim).find(|line| !line.is_empty()).unwrap_or("");
    let mut cut: String = line.chars().take(140).collect();
    if line.chars().count() > 140 {
        cut.push('…');
    }
    cut
}

/// The entry the phone receives for one chat. `company` is its name, sent beside the id so a
/// chat can be drawn before the company list is read.
pub fn entry(chat: &Chat, company: Option<&str>, last_words: Option<&str>) -> Value {
    json!({
        "id": chat.id,
        "title": chat.title,
        "titled": chat.titled,
        "company_id": chat.company_id,
        "company": company,
        "last_at": super::rows::iso8601(chat.last_at),
        "state": state(chat),
        "questions": chat.questions,
        "pinned": chat.pinned,
        "archived": chat.archived,
        "later_until": chat.later_until.map(super::rows::iso8601),
        "last_words": last_words,
    })
}

/// What changed between two lists, as the data of a `chats` frame: the entries that are new or
/// different, the ids that are gone and the companies when they changed. `None` when nothing did,
/// so nothing is sent.
pub fn changes(before: &Value, after: &Value) -> Option<Value> {
    let by_id = |list: &Value| -> Map<String, Value> {
        list["chats"].as_array().into_iter().flatten()
            .filter_map(|chat| Some((chat["id"].as_str()?.to_string(), chat.clone())))
            .collect()
    };
    let (old, new) = (by_id(before), by_id(after));
    let changed: Vec<Value> = after["chats"].as_array().into_iter().flatten()
        .filter(|chat| chat["id"].as_str().is_some_and(|id| old.get(id) != Some(*chat)))
        .cloned()
        .collect();
    let gone: Vec<&String> = old.keys().filter(|id| !new.contains_key(*id)).collect();
    let companies = (before["companies"] != after["companies"]).then(|| after["companies"].clone());
    if changed.is_empty() && gone.is_empty() && companies.is_none() {
        return None;
    }
    let mut frame = json!({ "chats": changed, "gone": gone });
    if let Some(companies) = companies {
        frame["companies"] = companies;
    }
    Some(frame)
}

#[cfg(test)]
mod tests {
    use super::*;

    fn chat(id: &str) -> Chat {
        Chat { id: id.into(), title: "Lease".into(), titled: true, company_id: Some("north".into()), last_at: 1_758_200_000_000, ..Chat::default() }
    }

    #[test]
    fn a_chat_says_the_macs_own_word_and_needs_you_comes_first() {
        let mut c = chat("a");
        assert_eq!(state(&c), None);
        c.unread = true;
        assert_eq!(state(&c), Some("new"));
        c.back = true;
        assert_eq!(state(&c), Some("back"));
        c.working = true;
        assert_eq!(state(&c), Some("working"));
        c.paused = true;
        assert_eq!(state(&c), Some("paused"));
        c.stopped = true;
        assert_eq!(state(&c), Some("stopped"));
        c.questions = 1;
        assert_eq!(state(&c), Some("needs_you"));
        c.questions = 0;
        c.waiting = true;
        assert_eq!(state(&c), Some("needs_you"));
    }

    #[test]
    fn an_entry_names_the_company_by_id_and_by_name() {
        let mut c = chat("thr_1");
        c.pinned = true;
        c.later_until = Some(1_758_203_600_000);
        let sent = entry(&c, Some("Northwind"), Some("The lease is signed."));
        assert_eq!(sent, json!({
            "id": "thr_1", "title": "Lease", "titled": true, "company_id": "north", "company": "Northwind",
            "last_at": "2025-09-18T12:53:20.000Z", "state": null, "questions": 0, "pinned": true,
            "archived": false, "later_until": "2025-09-18T13:53:20.000Z", "last_words": "The lease is signed.",
        }));
        // A chat from before companies has neither.
        c.company_id = None;
        let unbound = entry(&c, None, None);
        assert!(unbound["company_id"].is_null() && unbound["company"].is_null() && unbound["last_words"].is_null());
    }

    #[test]
    fn the_last_words_are_one_line_and_never_a_whole_reply() {
        assert_eq!(one_line("\n\n  First line.  \nSecond line."), "First line.");
        assert_eq!(one_line(""), "");
        let long = "é".repeat(200);
        let cut = one_line(&long);
        assert_eq!(cut.chars().count(), 141);
        assert!(cut.ends_with('…'));
    }

    #[test]
    fn only_what_changed_goes_out_and_nothing_goes_out_when_nothing_did() {
        let companies = json!([{"id": "north", "name": "Northwind"}]);
        let a = entry(&chat("a"), Some("Northwind"), None);
        let b = entry(&chat("b"), Some("Northwind"), None);
        let before = json!({"companies": companies, "chats": [a, b]});
        assert_eq!(changes(&before, &before), None);

        let mut working = chat("b");
        working.working = true;
        let b2 = entry(&working, Some("Northwind"), None);
        let c = entry(&chat("c"), Some("Northwind"), None);
        let after = json!({"companies": companies, "chats": [b2, c]});
        let frame = changes(&before, &after).unwrap();
        assert_eq!(frame["chats"], json!([b2, c]));
        assert_eq!(frame["gone"], json!(["a"]));
        assert!(frame.get("companies").is_none(), "the companies did not change");

        let renamed = json!({"companies": [{"id": "north", "name": "Northwind Ltd"}], "chats": after["chats"]});
        let frame = changes(&after, &renamed).unwrap();
        assert_eq!(frame["companies"], renamed["companies"]);
        assert_eq!(frame["chats"], json!([]));
    }
}
