//! Calendar meetings for the meeting prompt (Granola PRD V4, "Meeting prompts and automatic
//! completion"): what the existing calendar sync has written, read back as the meetings that
//! should prompt one minute before they start.
//!
//! The sync itself is the service's (`richos-service workspace sync <vendor> --once --source
//! calendar`); this module only READS what it wrote: `<zone>/<vendor>/calendar/<event>/rev-*/
//! item.json`, one directory per revision. Per event the latest revision wins (its
//! `provenance.fetchedAt`), so a cancellation or a move synced since the last pass is what this
//! answers. A meeting prompts when it is timed (not all-day), not canceled or withdrawn, and has
//! someone other than the CEO in it. The same meeting on two calendars prompts once.
//!
//! Pure functions over a directory, so the rules are unit tests; the app runs the sync and the
//! timer (`meetings.rs`).

use crate::meeting::{MeetingApp, Scheduled};
use std::collections::{BTreeMap, BTreeSet};
use std::path::{Path, PathBuf};
use std::time::Duration;

/// The calendar vendors the service syncs, each with the client file `workspace connect` writes in
/// the zone (`config.js` `workspaceClientConfigPath`).
pub const APPLE_SNAPSHOT: &str = "_apple_calendar.json";
pub const VENDORS: [(&str, &str); 3] = [("apple", APPLE_SNAPSHOT), ("google", "_oauth_client.json"), ("microsoft", "_oauth_client_microsoft.json")];

/// How long before its start a calendar meeting prompts.
pub const PROMPT_LEAD_MS: u64 = 60_000;

/// How often the app pulls the calendar (PRD V4: at launch and every five minutes).
pub const REFRESH_MS: u64 = 5 * 60_000;

/// Wait for the next poll tick after the one just finished. Skip ticks that elapsed during sync.
pub fn refresh_delay(elapsed: Duration) -> Duration {
    let elapsed_in_interval = elapsed.as_millis() % u128::from(REFRESH_MS);
    Duration::from_millis(REFRESH_MS - elapsed_in_interval as u64)
}

/// The Google adapter's stored key for a canceled event, spelled as the service writes it.
const GOOGLE_CANCELED_KEY: &str = "cancelled"; // dialect-exempt: the service's stored JSON key

/// The CEO's workspace zone, where `workspace connect` and `sync` keep a calendar connected with
/// no company active (`config.js` `workspaceZone`, `evidenceRoot`).
pub fn workspace_zone(corpus: &Path) -> PathBuf {
    corpus.join("ceo").join("evidence").join("unfiled").join("workspace")
}

/// The vendors connected in this zone: the ones whose client file exists.
pub fn connected_vendors(zone: &Path) -> Vec<&'static str> {
    VENDORS.iter().filter(|(_, file)| zone.join(file).is_file()).map(|(v, _)| *v).collect()
}

/// Only accounts configured for invitations belong in RichBrief. A
/// workspace client can be installed for mail or files alone.
pub fn calendar_accounts(zone: &Path) -> Vec<String> {
    let mut addresses = BTreeSet::new();
    for (vendor, file) in VENDORS {
        let Ok(text) = std::fs::read_to_string(zone.join(file)) else { continue };
        let Ok(config) = serde_json::from_str::<serde_json::Value>(&text) else { continue };
        if vendor == "apple" {
            if let Some(label) = config["accountId"].as_str().filter(|s| !s.is_empty()) {
                addresses.insert(label.to_string());
            }
            continue;
        }
        for entry in config["accounts"].as_array().map(Vec::as_slice).unwrap_or(std::slice::from_ref(&config)) {
            let Some(id) = entry["accountId"].as_str().map(str::trim).filter(|id| id.contains('@')) else { continue };
            let sources = entry["sources"].as_array().map(Vec::as_slice).unwrap_or_default();
            let scopes = entry["scopes"].as_array().into_iter().flatten().chain(entry["legacyScopes"].as_array().into_iter().flatten());
            let legacy = scopes.filter_map(serde_json::Value::as_str).collect::<Vec<_>>();
            if (sources.is_empty() && legacy.is_empty()) || sources.iter().any(|s| s == "calendar")
                || legacy.iter().any(|s| s.starts_with("https://www.googleapis.com/auth/calendar") || s.to_ascii_lowercase().contains("calendars.read")) {
                addresses.insert(id.to_lowercase());
            }
        }
    }
    addresses.into_iter().collect()
}

/// One meeting that may prompt.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct CalendarMeeting {
    pub event_id: String,
    pub title: String,
    pub starts_at: u64,
    pub ends_at: Option<u64>,
    /// The app its meeting link opens, when the location or invite text has one.
    pub app: Option<MeetingApp>,
}

impl CalendarMeeting {
    /// Its end, or, with none, an hour after its start.
    fn end(&self) -> u64 {
        self.ends_at.unwrap_or(self.starts_at + 60 * 60_000)
    }

    /// Due to prompt at `now`: from a minute before its start until it ends (or, with no end, for
    /// an hour), so an app opened late in a meeting still offers notes.
    pub fn due(&self, now: u64) -> bool {
        now + PROMPT_LEAD_MS >= self.starts_at && now < self.end()
    }

    pub fn scheduled(&self) -> Scheduled {
        Scheduled { event_id: self.event_id.clone(), title: self.title.clone(), starts_at: self.starts_at, ends_at: self.end(), app: self.app }
    }
}

/// Cached meetings for connected vendors, earliest first. A vendor without a sync report
/// can use its cache. A report with no eligible accounts suppresses that vendor's prompts.
pub fn cached_meetings(
    zone: &Path,
    connected: &[&str],
    reported_instances: &BTreeMap<String, Vec<String>>,
) -> Vec<CalendarMeeting> {
    meetings(zone, |vendor, instance| {
        connected.contains(&vendor)
            && reported_instances.get(vendor).is_none_or(|ids| ids.iter().any(|id| id == instance))
    })
}

fn meetings(zone: &Path, eligible: impl Fn(&str, &str) -> bool) -> Vec<CalendarMeeting> {
    let latest = revisions(zone, eligible);
    let mut seen = BTreeSet::new();
    let mut out: Vec<CalendarMeeting> = latest.into_values().filter_map(|(_, item, dir)| meeting_of(&item, &stored_text(&item, &dir))).collect();
    out.sort_by(|a, b| (a.starts_at, &a.event_id).cmp(&(b.starts_at, &b.event_id)));
    // One meeting on two calendars (or two accounts) is one prompt.
    out.retain(|m| seen.insert((m.starts_at, m.title.clone())));
    out
}

fn revisions(zone: &Path, eligible: impl Fn(&str, &str) -> bool) -> BTreeMap<PathBuf, (u64, serde_json::Value, PathBuf)> {
    let mut latest: BTreeMap<PathBuf, (u64, serde_json::Value, PathBuf)> = BTreeMap::new();
    // EventKit provides a complete bounded view. A single atomic replacement
    // withdraws deletions, moved occurrences and disappeared calendars.
    if eligible("apple", "mac") {
        if let Some(snapshot) = apple_snapshot(zone) {
            for item in apple_items(&snapshot) {
                let Some(id) = item["sourceItemId"].as_str() else { continue };
                latest.insert(PathBuf::from(id), (0, item, zone.to_owned()));
            }
        }
    }
    for (vendor, _) in VENDORS {
        if vendor == "apple" { continue; }
        let Ok(events) = std::fs::read_dir(zone.join(vendor).join("calendar")) else { continue };
        for event in events.flatten() {
            let Ok(revisions) = std::fs::read_dir(event.path()) else { continue };
            for revision in revisions.flatten() {
                let Ok(text) = std::fs::read_to_string(revision.path().join("item.json")) else { continue };
                let Ok(item) = serde_json::from_str::<serde_json::Value>(&text) else { continue };
                let Some(instance) = item["sourceItemId"].as_str().and_then(|id| id.split(':').nth(2)) else { continue };
                if !eligible(vendor, instance) { continue; }
                let fetched = item["provenance"]["fetchedAt"].as_u64().unwrap_or(0);
                let newer = latest.get(&event.path()).is_none_or(|(at, _, _)| fetched >= *at);
                if newer {
                    latest.insert(event.path(), (fetched, item, revision.path()));
                }
            }
        }
    }
    latest
}

pub fn apple_snapshot(zone: &Path) -> Option<serde_json::Value> {
    let bytes = std::fs::read(zone.join(APPLE_SNAPSHOT)).ok()?;
    serde_json::from_slice(&bytes).ok()
}

pub fn replace_apple_snapshot(zone: &Path, snapshot: &serde_json::Value) -> std::io::Result<()> {
    crate::quota::atomic_write(&zone.join(APPLE_SNAPSHOT), snapshot)
}

fn apple_items(snapshot: &serde_json::Value) -> impl Iterator<Item = serde_json::Value> + '_ {
    snapshot["events"].as_array().into_iter().flatten().filter_map(|event| {
        let id = event["id"].as_str()?;
        let uid = event["uid"].as_str()?;
        let start = event["start"].as_u64()?;
        Some(serde_json::json!({
            "vendor":"apple", "source":"calendar", "sourceItemId":format!("apple:calendar:mac:{id}"),
            "identityKey":format!("apple:calendar:mac:{uid}|{start}"),
            "provenance":{"vendorEtag":event["etag"],"fetchedAt":snapshot["fetchedAt"]},
            "temporal":{"occurredAt":start,"validUntil":event["end"]},
            "actors":{"author":event["author"],"attendees":event["attendees"]},
            "content":{"title":event["title"],"text":event["notes"],"structured":{
                "location":event["location"],"meetingLinks":[event["url"]],"isAllDay":event["isAllDay"]
            }}
        }))
    })
}

/// A selection binds the account and occurrence as well as the visible invitation.
/// Keep copies separate here so the person can see which account they selected.
#[derive(Clone, Debug, PartialEq, Eq, serde::Serialize, serde::Deserialize)]
pub struct Invite {
    pub uid: String,
    pub revision: String,
    pub id: String,
    pub vendor: String,
    pub account: String,
    pub title: String,
    pub start: u64,
    pub end: u64,
    pub organizer: String,
    pub people: BTreeSet<String>,
}

impl Invite {
    pub fn occurrence(&self) -> String {
        format!("{}:{}", self.uid, self.start)
    }
}

pub fn invitations(zone: &Path) -> Vec<Invite> {
    let vendors = connected_vendors(zone);
    let mut out = Vec::new();
    for (_, item, _) in revisions(zone, |vendor, _| vendors.contains(&vendor)).into_values() {
        let Some(m) = meeting_of(&item, "") else { continue };
        let Some(account) = m.event_id.split(':').nth(2).filter(|s| !s.is_empty()) else { continue };
        let actors = &item["actors"];
        let address = |p: &serde_json::Value| p["email"].as_str().unwrap_or_default().trim().to_lowercase();
        let organizer = address(&actors["author"]);
        let Some(attendees) = actors["attendees"].as_array() else { continue };
        let mut people: BTreeSet<_> = attendees.iter().map(address).collect();
        people.insert(organizer.clone());
        if people.len() < 2 || people.iter().any(|s| !s.contains('@')) { continue; }
        let Some(revision)=item["provenance"]["vendorEtag"].as_str().filter(|s|!s.is_empty()) else {continue};
        // The service prefixes the cross-calendar key with vendor, source and
        // account. Normalize the occurrence time separately across providers.
        let Some(uid)=item["identityKey"].as_str().and_then(|s|s.splitn(4, ':').nth(3))
            .and_then(|s|s.rsplit_once('|')).map(|(id,_)|id).filter(|s|!s.is_empty()) else {continue};
        out.push(Invite { uid:uid.into(), revision:revision.into(), vendor: item["vendor"].as_str().unwrap_or_default().into(),
            account: account.into(), start: m.starts_at, end: m.end(), id: m.event_id, title: m.title, organizer, people });
    }
    out.sort_by_key(|i| i.start);
    out
}

/// **What each synced invitation says, for filing the call under the right company** (richos-hq
/// `docs/prds/2026-12-10-call-to-company.md`: "every synced event has its organizer's address,
/// every attendee's address, which of your connected accounts it came from, its title and its
/// series"), by the event id the prompt carries, for every meeting that could prompt; and his own
/// addresses: each connected account's address and every attendee a vendor marked as this
/// calendar's own (`orgRelation: self`).
pub fn invitation_facts(zone: &Path) -> (BTreeMap<String, crate::call_filing::Meeting>, BTreeSet<String>) {
    use crate::call_filing::{Meeting, Person};
    let vendors = connected_vendors(zone);
    let mut mine = account_addresses(zone);
    let mut out = BTreeMap::new();
    let person = |p: &serde_json::Value| -> Option<Person> {
        let email = p["email"].as_str().map(str::trim).filter(|e| e.contains('@'))?;
        Some(Person::new(email, p["name"].as_str().unwrap_or("")))
    };
    for (_, item, dir) in revisions(zone, |vendor, _| vendors.contains(&vendor)).into_values() {
        let text = stored_text(&item, &dir);
        let Some(m) = meeting_of(&item, &text) else { continue };
        let actors = &item["actors"];
        let raw: Vec<&serde_json::Value> = actors["attendees"].as_array().map(|a| a.iter().collect()).unwrap_or_default();
        let selves: Vec<String> = raw.iter().filter(|a| a["orgRelation"] == "self").filter_map(|a| person(a)).map(|p| p.email).collect();
        mine.extend(selves.iter().cloned());
        let s = &item["content"]["structured"];
        let mut labels: Vec<String> = Vec::new();
        for key in ["label", "eventLabel"] {
            if let Some(l) = s[key].as_str().filter(|l| !l.trim().is_empty()) {
                labels.push(l.trim().to_string());
            }
        }
        for key in ["labels", "categories"] {
            labels.extend(s[key].as_array().into_iter().flatten().filter_map(|l| l.as_str()).map(|l| l.trim().to_string()).filter(|l| !l.is_empty()));
        }
        // The series every week shares: Outlook's series master when it names one (each Outlook
        // occurrence has its own iCalUId), else the iCalUID Google gives every week alike.
        // The invitation itself: the iCalUID every copy on any of his calendars shares.
        let invitation = item["identityKey"].as_str().and_then(|k| k.splitn(4, ':').nth(3))
            .and_then(|k| k.rsplit_once('|')).map(|(uid, _)| uid.to_string()).filter(|u| !u.is_empty());
        let series = s["seriesMasterId"].as_str().filter(|m| !m.is_empty()).map(|m| format!("outlook-series:{m}"))
            .or_else(|| invitation.clone());
        out.insert(m.event_id.clone(), Meeting {
            series,
            title: m.title.clone(),
            text,
            organizer: person(&actors["author"]),
            attendees: raw.iter().filter_map(|a| person(a)).collect(),
            invited_as: selves.first().cloned(),
            labels,
            starts_at: m.starts_at,
            invitation,
        });
    }
    // A vendor that marks no attendee as the calendar's own (Microsoft): the invitation went to
    // whichever of his addresses is in it.
    for meeting in out.values_mut() {
        if meeting.invited_as.is_none() {
            meeting.invited_as = meeting.attendees.iter().map(|p| p.email.clone()).find(|e| mine.contains(e));
        }
    }
    (out, mine)
}

/// The address each connected calendar account was connected with (`accounts[].accountId` in
/// the zone's client files; `client-config.js`).
fn account_addresses(zone: &Path) -> BTreeSet<String> {
    let mut out = BTreeSet::new();
    for (_, file) in VENDORS {
        let Ok(text) = std::fs::read_to_string(zone.join(file)) else { continue };
        let Ok(config) = serde_json::from_str::<serde_json::Value>(&text) else { continue };
        let top = config["accountId"].as_str().into_iter();
        let listed = config["accounts"].as_array().into_iter().flatten().filter_map(|a| a["accountId"].as_str());
        out.extend(top.chain(listed).map(|a| a.trim().to_lowercase()).filter(|a| a.contains('@')));
    }
    out
}

/// A revision's invite text: `content.text`, or, as the service stores it (`evidence.js`
/// `writeEvidence` moves the text out of the JSON), the file `content.textFile` names beside
/// `item.json` (rv-20261014T114658Z-04417671-85c4 #3: a Google invite's Zoom link only in its
/// HTML description was never read). A bare file name only; empty when there is none.
fn stored_text(item: &serde_json::Value, revision: &Path) -> String {
    if let Some(text) = item["content"]["text"].as_str() {
        return text.to_string();
    }
    item["content"]["textFile"]
        .as_str()
        .filter(|name| !name.is_empty() && Path::new(name).file_name() == Some(std::ffi::OsStr::new(name)))
        .and_then(|name| std::fs::read_to_string(revision.join(name)).ok())
        .unwrap_or_default()
}

/// The meeting a revision describes, when it should prompt. `text` is its invite text
/// ([`stored_text`]).
fn meeting_of(item: &serde_json::Value, text: &str) -> Option<CalendarMeeting> {
    let s = &item["content"]["structured"];
    let flag = |key: &str| s[key].as_bool() == Some(true);
    let withdrawn = flag(GOOGLE_CANCELED_KEY) || flag("withdrawn") || flag("removed");
    let timed = match item["vendor"].as_str() {
        Some("google") => s["start"]["dateTime"].is_string(),
        _ => !flag("isAllDay"),
    };
    if withdrawn || !timed {
        return None;
    }
    let starts_at = item["temporal"]["occurredAt"].as_u64()?;
    // "With other attendees": more than one person (by address) between organizer and attendees.
    let mut people = BTreeSet::new();
    let actors = &item["actors"];
    for person in std::iter::once(&actors["author"]).chain(actors["attendees"].as_array().into_iter().flatten()) {
        if let Some(email) = person["email"].as_str().map(str::trim).filter(|e| !e.is_empty()) {
            people.insert(email.to_lowercase());
        }
    }
    if people.len() < 2 {
        return None;
    }
    Some(CalendarMeeting {
        event_id: item["sourceItemId"].as_str()?.to_string(),
        title: item["content"]["title"].as_str().unwrap_or("Meeting").to_string(),
        starts_at,
        ends_at: item["temporal"]["validUntil"].as_u64(),
        // The link is in the location (a Zoom or Teams URL there), the links the adapter kept
        // (Google's conference link, an HTML invite's link targets: `meetingLinks`), or the
        // invite text (rv-20261014T105556Z-71dc7488-f9ab #3).
        app: s["location"]
            .as_str()
            .and_then(MeetingApp::in_text)
            .or_else(|| s["meetingLinks"].as_array().into_iter().flatten().filter_map(|l| l.as_str()).find_map(MeetingApp::in_text))
            .or_else(|| MeetingApp::in_text(text)),
    })
}

/// The prompts to withdraw after a refresh: a meeting known before that is gone now (canceled,
/// or no longer a meeting) or has moved. A moved meeting is withdrawn and then prompts at its new
/// time (the monitor forgets it on withdrawal).
pub fn withdrawn(previous: &BTreeMap<String, u64>, current: &[CalendarMeeting]) -> Vec<String> {
    let now: BTreeMap<&str, u64> = current.iter().map(|m| (m.event_id.as_str(), m.starts_at)).collect();
    previous
        .iter()
        .filter(|(id, start)| now.get(id.as_str()) != Some(start))
        .map(|(id, _)| id.clone())
        .collect()
}

#[cfg(test)]
mod tests {
    use super::*;
    use serde_json::json;

    #[test]
    fn calendar_polling_skips_ticks_while_a_pass_is_running() {
        assert_eq!(refresh_delay(Duration::from_secs(90)), Duration::from_secs(210));
        assert_eq!(refresh_delay(Duration::from_secs(300)), Duration::from_secs(300));
        assert_eq!(refresh_delay(Duration::from_secs(360)), Duration::from_secs(240));
    }

    struct Zone(PathBuf);
    impl Zone {
        fn new(name: &str) -> Zone {
            let dir = std::env::temp_dir().join(format!("richos-meeting-calendar-{name}-{}", std::process::id()));
            if dir.exists() {
                std::fs::remove_dir_all(&dir).unwrap();
            }
            std::fs::create_dir_all(&dir).unwrap();
            Zone(dir)
        }
        fn revision(&self, vendor: &str, event: &str, rev: &str, item: serde_json::Value) {
            let dir = self.0.join(vendor).join("calendar").join(event).join(rev);
            std::fs::create_dir_all(&dir).unwrap();
            std::fs::write(dir.join("item.json"), item.to_string()).unwrap();
        }
    }
    impl Drop for Zone {
        fn drop(&mut self) {
            if self.0.exists() {
                std::fs::remove_dir_all(&self.0).unwrap();
            }
        }
    }

    fn google(id: &str, title: &str, start: u64, fetched: u64, canceled: bool, others: &[&str]) -> serde_json::Value {
        let mut attendees = vec![json!({"name": "Me", "email": "me@example.com", "orgRelation": "self"})];
        attendees.extend(others.iter().map(|e| json!({"name": "", "email": e, "orgRelation": "unknown"})));
        let mut structured = json!({"start": {"dateTime": "2026-10-12T14:00:00Z"}});
        structured[GOOGLE_CANCELED_KEY] = json!(canceled);
        json!({
            "sourceItemId": id, "vendor": "google", "source": "calendar",
            "provenance": {"fetchedAt": fetched},
            "actors": {"author": {"email": "me@example.com", "orgRelation": "self"}, "attendees": attendees},
            "temporal": {"occurredAt": start, "validUntil": start + 30 * 60_000},
            "content": {"title": title, "structured": structured}
        })
    }

    #[test]
    fn selected_occurrences_survive_copies_but_never_a_changed_invitation() {
        let z=Zone::new("selected");
        std::fs::write(z.0.join("_oauth_client.json"),"{}").unwrap();
        let mut event=google("google:calendar:a:one","Terms",1000,1,false,&["Dana@example.com"]);
        event["identityKey"]=json!("google:calendar:a:shared-uid|start");
        event["provenance"]["vendorEtag"]=json!("original");
        z.revision("google","one","1",event.clone());
        let selected=invitations(&z.0).remove(0);
        assert!(selected.people.contains("dana@example.com"));
        let mut copy=event.clone();
        copy["sourceItemId"]=json!("google:calendar:b:two");
        copy["identityKey"]=json!("google:calendar:b:shared-uid|another-offset");
        z.revision("google","two","1",copy);
        assert_eq!(invitations(&z.0)[1].occurrence(),selected.occurrence());
        event["temporal"]["occurredAt"]=json!(2000);
        event["provenance"]["fetchedAt"]=json!(2);
        event["provenance"]["vendorEtag"]=json!("moved");
        z.revision("google","one","2",event.clone());
        let moved=invitations(&z.0);
        assert!(!moved.contains(&selected));
        assert_ne!(moved[1].occurrence(),selected.occurrence());
        event["provenance"]["fetchedAt"]=json!(3);
        event["content"]["structured"][GOOGLE_CANCELED_KEY]=json!(true);
        z.revision("google","one","3",event);
        assert_eq!(invitations(&z.0).len(),1);
    }

    #[test]
    fn timed_meetings_with_others_prompt_once_at_their_latest_revision() {
        let z = Zone::new("latest");
        z.revision("google", "a", "rev-1", google("google:calendar:x:a", "Acme pricing review", 1_000_000, 1, false, &["maya@acme.example"]));
        // A later revision moved it by an hour.
        let mut moved = google("google:calendar:x:a", "Acme pricing review", 4_600_000, 2, false, &["maya@acme.example"]);
        moved["content"]["structured"]["location"] = json!("https://us02web.zoom.us/j/123");
        z.revision("google", "a", "rev-2", moved);
        // Canceled since: its latest revision withdraws it.
        z.revision("google", "b", "rev-1", google("google:calendar:x:b", "Standup", 2_000_000, 1, false, &["sam@acme.example"]));
        z.revision("google", "b", "rev-2", google("google:calendar:x:b", "Standup", 2_000_000, 2, true, &["sam@acme.example"]));
        // Nobody else in it: a focus block never prompts.
        z.revision("google", "c", "rev-1", google("google:calendar:x:c", "Focus", 3_000_000, 1, false, &[]));
        // All-day: never prompts.
        let mut all_day = google("google:calendar:x:d", "Offsite", 3_000_000, 1, false, &["sam@acme.example"]);
        all_day["content"]["structured"]["start"] = json!({"date": "2026-10-12"});
        z.revision("google", "d", "rev-1", all_day);
        // The same meeting on a second account's calendar: one prompt.
        z.revision("google", "e", "rev-1", google("google:calendar:y:a", "Acme pricing review", 4_600_000, 1, false, &["maya@acme.example"]));
        // A Microsoft meeting the CEO was invited to (his own entry is not marked self there).
        z.revision("microsoft", "f", "rev-1", json!({
            "sourceItemId": "microsoft:calendar:z:f", "vendor": "microsoft", "source": "calendar",
            "provenance": {"fetchedAt": 1},
            "actors": {"author": {"email": "lee@partner.example"}, "attendees": [{"email": "me@example.com"}]},
            "temporal": {"occurredAt": 5_000_000u64, "validUntil": null},
            "content": {"title": "Partner sync", "text": "Join: https://teams.microsoft.com/l/meetup-join/x",
                        "structured": {"location": "Microsoft Teams Meeting", "isAllDay": false, "withdrawn": false}}
        }));
        let found = meetings(&z.0, |_, _| true);
        let titles: Vec<(&str, u64)> = found.iter().map(|m| (m.title.as_str(), m.starts_at)).collect();
        assert_eq!(titles, vec![("Acme pricing review", 4_600_000), ("Partner sync", 5_000_000)]);
        // The meeting link's app, from the location or else the invite text.
        assert_eq!(found.iter().map(|m| m.app).collect::<Vec<_>>(), vec![Some(MeetingApp::Zoom), Some(MeetingApp::Teams)]);
    }

    #[test]
    fn eventkit_snapshot_preserves_occurrences_and_withdraws_deleted_meetings() {
        let dir = std::env::temp_dir().join(format!("apple-{}", uuid::Uuid::new_v4()));
        let row = |id: &str, start: u64| json!({
            "id":id,"start":start,"end":start+3600000,"uid":"weekly","etag":"original","title":"Board",
            "author":{"email":"chair@example.org"},"attendees":[{"email":"ceo@example.org","orgRelation":"self"}],
            "location":"https://meet.google.com/abc-defg-hij"
        });
        let mut snapshot = json!({"accountId":"iCloud · Work","events":[row("a",100),row("b",604800100)]});
        replace_apple_snapshot(&dir,&snapshot).unwrap();
        let vendors = connected_vendors(&dir);
        assert_eq!(vendors, ["apple"]);
        assert_eq!(calendar_accounts(&dir), ["iCloud · Work"]);
        assert_eq!(cached_meetings(&dir,&vendors,&BTreeMap::new()).len(),2);
        let invites = invitations(&dir);
        assert_eq!(invites.len(),2);
        assert_ne!(invites[0].occurrence(),invites[1].occurrence());
        snapshot["events"] = json!([]);
        replace_apple_snapshot(&dir,&snapshot).unwrap();
        assert!(invitations(&dir).is_empty());
        assert!(cached_meetings(&dir,&vendors,&BTreeMap::new()).is_empty());
        std::fs::remove_dir_all(dir).unwrap();
    }

    #[test]
    fn the_calendar_control_never_treats_a_mail_account_as_an_invitation_source() {
        let z = Zone::new("calendar-accounts");
        assert!(calendar_accounts(&z.0).is_empty());
        std::fs::write(z.0.join("_oauth_client.json"),
            r#"{"accounts":[{"accountId":"mail@example.test","sources":["mail"]},{"accountId":"events@example.test","sources":["calendar"]}]}"#).unwrap();
        assert_eq!(calendar_accounts(&z.0), ["events@example.test"]);
    }

    #[test]
    fn only_eligible_calendar_accounts_can_prompt_from_the_cache() {
        let z = Zone::new("eligible");
        let event = |id, title| google(id, title, 1_000_000, 1, false, &["other@example.com"]);
        z.revision("google", "a", "rev-1", event("google:calendar:expired:a", "Canceled while disconnected"));
        z.revision("google", "b", "rev-1", event("google:calendar:expired:b", "Shared invite"));
        z.revision("google", "c", "rev-1", event("google:calendar:healthy:c", "Shared invite"));
        let mut reports = BTreeMap::new();
        let found = cached_meetings(&z.0, &["google"], &reports);
        assert_eq!(found.len(), 2, "a connected vendor can prompt before its first report");
        assert!(cached_meetings(&z.0, &[], &reports).is_empty(), "a removed vendor cannot prompt");

        reports.insert("google".to_string(), vec!["healthy".to_string()]);
        let found = cached_meetings(&z.0, &["google"], &reports);
        assert_eq!(found.iter().map(|m| m.event_id.as_str()).collect::<Vec<_>>(), ["google:calendar:healthy:c"]);
        reports.insert("google".to_string(), vec![]);
        assert!(cached_meetings(&z.0, &["google"], &reports).is_empty(), "a report with no eligible accounts suppresses prompts");
    }

    #[test]
    fn the_meeting_link_the_service_kept_names_the_app() {
        // rv-20261014T105556Z-71dc7488-f9ab #3: what the adapters wrote for a Google Meet event
        // (its link only in the conference data) and a Teams invite (its link only as an HTML link
        // target). The adapters keep those links in `meetingLinks`.
        let z = Zone::new("links");
        let mut meet = google("google:calendar:x:m", "Google Meet A", 1_000_000, 1, false, &["other@example.com"]);
        meet["content"]["text"] = json!("");
        meet["content"]["structured"]["location"] = json!(null);
        meet["content"]["structured"]["meetingLinks"] = json!(["https://meet.google.com/abc-defg-hij"]);
        z.revision("google", "m", "rev-1", meet);
        z.revision("microsoft", "t", "rev-1", json!({
            "sourceItemId": "microsoft:calendar:z:t", "vendor": "microsoft", "source": "calendar",
            "provenance": {"fetchedAt": 1},
            "actors": {"author": {"email": "me@example.com"}, "attendees": [{"email": "other@example.com"}]},
            "temporal": {"occurredAt": 2_000_000u64, "validUntil": 3_800_000u64},
            "content": {"title": "Teams B", "text": "Join the meeting now",
                        "structured": {"location": "Microsoft Teams Meeting", "isAllDay": false, "withdrawn": false,
                                       "meetingLinks": ["https://teams.microsoft.com/l/meetup-join/fixture"]}}
        }));
        let found = meetings(&z.0, |_, _| true);
        assert_eq!(found.iter().map(|m| (m.title.as_str(), m.app)).collect::<Vec<_>>(), vec![("Google Meet A", Some(MeetingApp::Meet)), ("Teams B", Some(MeetingApp::Teams))]);
    }

    #[test]
    fn the_invite_text_is_read_from_where_the_service_stores_it() {
        // rv-20261014T114658Z-04417671-85c4 #3 (`fixtures/calendar_storage.mjs`): the service's
        // writeEvidence keeps an item's text in content.txt beside item.json, never in the JSON,
        // so a Google invite whose Zoom link is only in its HTML description named no app.
        let z = Zone::new("stored-text");
        let mut zoom = google("google:calendar:x:z", "Google HTML Zoom invite", 1_000_000, 1, false, &["other@example.com"]);
        zoom["content"]["textFile"] = json!("content.txt");
        zoom["content"]["structured"]["meetingLinks"] = json!([]);
        z.revision("google", "z", "rev-1", zoom);
        let dir = z.0.join("google").join("calendar").join("z").join("rev-1");
        std::fs::write(dir.join("content.txt"), "<a href=\"https://us02web.zoom.us/j/123\">Join Zoom</a>").unwrap();
        let found = meetings(&z.0, |_, _| true);
        assert_eq!(found.iter().map(|m| (m.title.as_str(), m.app)).collect::<Vec<_>>(), vec![("Google HTML Zoom invite", Some(MeetingApp::Zoom))]);
    }

    /// What the filing ladder reads off a synced invitation: who organized it, who is in it,
    /// which of his addresses it went to (Google marks it; a Microsoft copy names one of his
    /// connected accounts), his own label, and the series every week of it shares.
    #[test]
    fn an_invitation_says_who_is_in_it_and_which_of_his_addresses_it_went_to() {
        let z = Zone::new("filing");
        std::fs::write(z.0.join("_oauth_client.json"), r#"{"accounts":[{"accountId":"Alex@Northwind.example"}]}"#).unwrap();
        std::fs::write(z.0.join("_oauth_client_microsoft.json"), r#"{"accounts":[{"accountId":"alex@lumenlabs.example"}]}"#).unwrap();
        let mut weekly = google("google:calendar:x:w", "Weekly sync", 1_000_000, 1, false, &["maya@northwind.example"]);
        weekly["identityKey"] = json!("google:calendar:x:uid-weekly|1000");
        weekly["actors"]["author"] = json!({"name": "Maya Chen", "email": "maya@northwind.example"});
        weekly["content"]["structured"]["label"] = json!("Northwind Traders");
        z.revision("google", "w", "rev-1", weekly);
        z.revision("microsoft", "m", "rev-1", json!({
            "sourceItemId": "microsoft:calendar:z:m", "vendor": "microsoft", "source": "calendar",
            "provenance": {"fetchedAt": 1}, "identityKey": "microsoft:calendar:z:uid-intro|2000",
            "actors": {"author": {"name": "Dana Li", "email": "dana@newco.example"}, "attendees": [{"email": "alex@lumenlabs.example"}]},
            "temporal": {"occurredAt": 2_000_000u64, "validUntil": 3_800_000u64},
            "content": {"title": "Intro call", "text": "", "structured": {"isAllDay": false, "withdrawn": false, "categories": ["Lumen Labs"]}}
        }));
        let (meetings, mine) = invitation_facts(&z.0);
        assert!(mine.contains("alex@northwind.example") && mine.contains("alex@lumenlabs.example") && mine.contains("me@example.com"));
        let w = &meetings["google:calendar:x:w"];
        assert_eq!((w.series.as_deref(), w.invited_as.as_deref(), w.labels.clone()), (Some("uid-weekly"), Some("me@example.com"), vec!["Northwind Traders".to_string()]));
        assert_eq!(w.organizer.as_ref().map(|p| p.name.as_str()), Some("Maya Chen"));
        let m = &meetings["microsoft:calendar:z:m"];
        assert_eq!((m.invited_as.as_deref(), m.series.as_deref(), m.labels.clone()), (Some("alex@lumenlabs.example"), Some("uid-intro"), vec!["Lumen Labs".to_string()]));
        // Two Outlook weeks of one series: one key, however their iCalUIds differ.
        for (key, uid) in [("w1", "ical-week-1"), ("w2", "ical-week-2")] {
            z.revision("microsoft", key, "rev-1", json!({
                "sourceItemId": format!("microsoft:calendar:z:{key}"), "vendor": "microsoft", "source": "calendar",
                "provenance": {"fetchedAt": 1}, "identityKey": format!("microsoft:calendar:z:{uid}|1"),
                "actors": {"author": {"email": "dana@newco.example"}, "attendees": [{"email": "alex@lumenlabs.example"}]},
                "temporal": {"occurredAt": 9_000_000u64, "validUntil": 9_900_000u64},
                "content": {"title": format!("Sync {key}"), "text": "", "structured": {"isAllDay": false, "withdrawn": false, "seriesMasterId": "master-1"}}
            }));
        }
        let (meetings, _) = invitation_facts(&z.0);
        assert_eq!(meetings["microsoft:calendar:z:w1"].series, meetings["microsoft:calendar:z:w2"].series);
        assert_eq!(meetings["microsoft:calendar:z:w1"].series.as_deref(), Some("outlook-series:master-1"));
    }

    /// Review rv-20261211T024857Z-9101bd54-ce8e #2: two companies' own 9:00 "Weekly sync"
    /// invitations share a title and a start but are two invitations, each decided by itself;
    /// one invitation on two of his calendars is still one meeting, his label on either copy
    /// deciding both.
    #[test]
    fn two_invitations_with_one_title_and_start_are_decided_apart_and_copies_of_one_together() {
        use crate::call_filing::{decide_calendar, Company, Decision, Home, Learned, Rung};
        let z = Zone::new("two-invitations");
        std::fs::write(z.0.join("_oauth_client.json"), r#"{"accounts":[{"accountId":"owner@acme.example"},{"accountId":"owner@borealis.example"}]}"#).unwrap();
        let invite = |event: &str, account: &str, uid: &str, at: u64, own: &str, label: &str| {
            let mut item = google(&format!("google:calendar:{account}:{event}"), "Weekly sync", at, 1, false, &["dana@outside.example"]);
            item["identityKey"] = json!(format!("google:calendar:{account}:{uid}|{at}"));
            item["actors"]["author"] = json!({"email": "dana@outside.example"});
            item["actors"]["attendees"] = json!([{"email": own, "orgRelation": "self"}, {"email": "dana@outside.example"}]);
            item["content"]["structured"]["label"] = json!(label);
            z.revision("google", event, "rev-1", item);
        };
        // Two separately booked meetings: Acme's at the Acme address, Borealis's labeled Borealis.
        invite("acme-sync", "active", "acme-uid", 9_000_000, "owner@acme.example", "");
        invite("borealis-sync", "second", "borealis-uid", 9_000_000, "owner@borealis.example", "Borealis");
        // One invitation on two calendars: the copy on the second calendar carries his label.
        invite("shared-a", "active", "shared-uid", 20_000_000, "owner@acme.example", "");
        invite("shared-b", "second", "shared-uid", 20_000_000, "owner@borealis.example", "Borealis");
        let companies = vec![
            Company { id: "acme".into(), name: "Acme".into(), domains: ["acme.example".into()].into() },
            Company { id: "borealis".into(), name: "Borealis".into(), domains: ["borealis.example".into()].into() },
        ];
        let (meetings, mine) = invitation_facts(&z.0);
        let decided = decide_calendar(&meetings, &companies, &mine, &mut Learned::default());
        let filed = |id: &str, rung: Rung| Decision::Filed { home: Home::Company(id.into()), rung };
        assert_eq!(decided["google:calendar:active:acme-sync"], filed("acme", Rung::OwnAddress));
        assert_eq!(decided["google:calendar:second:borealis-sync"], filed("borealis", Rung::Label));
        assert_eq!(decided["google:calendar:active:shared-a"], filed("borealis", Rung::Label));
        assert_eq!(decided["google:calendar:second:shared-b"], filed("borealis", Rung::Label));
    }

    #[test]
    fn a_meeting_is_due_from_one_minute_before_its_start_until_it_ends() {
        let m = CalendarMeeting { event_id: "e".into(), title: "T".into(), starts_at: 10 * 60_000, ends_at: Some(40 * 60_000), app: None };
        assert!(!m.due(10 * 60_000 - PROMPT_LEAD_MS - 1));
        assert!(m.due(10 * 60_000 - PROMPT_LEAD_MS));
        assert!(m.due(39 * 60_000));
        assert!(!m.due(40 * 60_000));
    }

    #[test]
    fn a_canceled_or_moved_meeting_is_withdrawn_and_an_unchanged_one_is_not() {
        let previous: BTreeMap<String, u64> = [("a".to_string(), 100), ("b".to_string(), 200), ("c".to_string(), 300)].into();
        let now = vec![
            CalendarMeeting { event_id: "a".into(), title: "A".into(), starts_at: 100, ends_at: None, app: None },
            CalendarMeeting { event_id: "b".into(), title: "B".into(), starts_at: 250, ends_at: None, app: None },
        ];
        assert_eq!(withdrawn(&previous, &now), vec!["b".to_string(), "c".to_string()]);
    }

    #[test]
    fn the_connected_vendors_are_the_ones_with_a_client_file() {
        let z = Zone::new("vendors");
        assert!(connected_vendors(&z.0).is_empty());
        std::fs::write(z.0.join("_oauth_client_microsoft.json"), "{}").unwrap();
        assert_eq!(connected_vendors(&z.0), vec!["microsoft"]);
        assert_eq!(workspace_zone(Path::new("/c")), PathBuf::from("/c/ceo/evidence/unfiled/workspace"));
    }
}
