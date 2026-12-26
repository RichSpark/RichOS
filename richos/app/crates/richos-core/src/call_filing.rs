//! **Every call filed under the right company, automatically** (richos-hq
//! `docs/prds/2026-12-10-call-to-company.md`, the CEO's chosen screens in design round 146).
//!
//! The pure half: one fact sheet per company, one ladder that walks a meeting down from the
//! strongest fact to the weakest, the one-line reason each rung gives, and the rule for what a
//! decision teaches. The app's half (the calendar sync, the recording, the move, the question)
//! is `src-tauri/src/call_filing_host.rs`.
//!
//! # The ladder (design, "The signals, and how they decide")
//!
//! The first rung that names exactly one company decides. A rung that names nothing is skipped.
//! A rung that names two of his companies makes it a two-company call (asked once, with the
//! higher rung's company recommended). Rungs 1 and 7-8 are acts (his choice, Rich's reading of
//! what was said, his answer) and are given to the host as such; rungs 1-6 that read the
//! invitation are [`decide`].
//!
//! 1. He chose: one company, or his own calendar label naming a company ([`Rung::Label`]).
//! 2. Same meeting as before: an earlier meeting of the series filed with certainty or by him.
//! 3. His own address: the invitation went to an address of his that belongs to one company.
//! 4. The company's own people: an organizer or attendee at a company's own domain.
//! 5. Outside people he knows: an attendee who has only ever been in one company's meetings.
//! 6. Named in the invitation: the title or text names exactly one company.
//!
//! Three rules keep it honest, each enforced here: **it is a ladder, not a score** (no weights;
//! every decision has its one-line reason); **only certainty teaches** ([`teaches`]: rungs 1 to 4
//! and his own answers, confirmations and moves, never a guess); **a public mail provider never
//! counts as a domain** ([`PUBLIC_MAIL`]).
//!
//! # His files, never built in for him
//!
//! What the ladder learns lives in his own record, `<corpus>/ceo/call-filing/` ([`FACTS_FILE`],
//! [`CALLS_FILE`]), readable and editable like the rest of it. Logs name the rung that decided,
//! never a title, a name or an address (design, "Privacy").

use serde::{Deserialize, Serialize};
use std::collections::{BTreeMap, BTreeSet};
use std::path::{Path, PathBuf};

/// The folder in the corpus that holds what call filing knows.
pub fn folder(corpus: &Path) -> PathBuf {
    corpus.join("ceo").join("call-filing")
}
/// The learned people and meeting series.
pub const FACTS_FILE: &str = "facts.json";
/// Every call RichBrief recorded since this existed: where it is, and why.
pub const CALLS_FILE: &str = "calls.json";

/// Public mail providers: an address there says nothing about a company (Attio, HubSpot). Such
/// an address is matched as a person or not at all.
pub const PUBLIC_MAIL: &[&str] = &[
    "gmail.com", "googlemail.com", "outlook.com", "hotmail.com", "live.com", "msn.com", "icloud.com",
    "me.com", "mac.com", "yahoo.com", "ymail.com", "aol.com", "proton.me", "protonmail.com", "pm.me",
    "gmx.com", "gmx.net", "gmx.de", "web.de", "yandex.com", "yandex.ru", "zoho.com", "fastmail.com",
    "hey.com", "mail.com", "qq.com", "163.com",
];

/// The domain part of an address, lowercased.
pub fn domain_of(address: &str) -> Option<String> {
    let (_, domain) = address.trim().rsplit_once('@')?;
    let domain = domain.trim().trim_end_matches('.').to_lowercase();
    (!domain.is_empty() && domain.contains('.')).then_some(domain)
}

/// A domain that can say which company someone belongs to: not a public mail provider, and not a
/// calendar's own container (`group.calendar.google.com`, `resource.calendar.google.com`).
pub fn company_domain(domain: &str) -> bool {
    !PUBLIC_MAIL.contains(&domain) && !domain.ends_with("calendar.google.com")
}

/// The domains a company's notes name: every web address or bare domain in `companies/<id>/
/// company.md`, which is where onboarding puts the website he gave ("Your company's website (or
/// websites)", `bootstrap-interview/SKILL.md`). `www.` is dropped; public mail and well-known
/// social sites are not a company's own domain.
pub fn domains_in_text(text: &str) -> BTreeSet<String> {
    const SOCIAL: &[&str] = &[
        "linkedin.com", "twitter.com", "x.com", "facebook.com", "instagram.com", "youtube.com", "github.com",
        "medium.com", "crunchbase.com", "tiktok.com", "google.com", "wikipedia.org", "bit.ly",
    ];
    let mut out = BTreeSet::new();
    for raw in text.split(|c: char| c.is_whitespace() || "()<>[]\"'`,;|*".contains(c)) {
        let word = raw.trim_matches(|c: char| !c.is_ascii_alphanumeric());
        let word = word.split_once("://").map_or(word, |(_, rest)| rest);
        if word.contains('@') {
            continue;
        }
        let host = word.split(['/', '?', '#', ':']).next().unwrap_or("").to_lowercase();
        let host = host.strip_prefix("www.").unwrap_or(&host).to_string();
        let labels: Vec<&str> = host.split('.').collect();
        let tld_ok = labels.last().is_some_and(|t| t.len() >= 2 && t.chars().all(|c| c.is_ascii_alphabetic()));
        let ok = labels.len() >= 2
            && tld_ok
            && labels.iter().all(|l| !l.is_empty() && l.chars().all(|c| c.is_ascii_alphanumeric() || c == '-'))
            // A file name ("company.md", "brief.md") is not a website.
            && !matches!(labels.last(), Some(&("md" | "json" | "txt" | "pdf" | "png" | "jpg" | "html" | "rs" | "js")));
        if ok && company_domain(&host) && !SOCIAL.iter().any(|s| host == *s || host.ends_with(&format!(".{s}"))) {
            out.insert(host);
        }
    }
    out
}

/// **The domains a company OWNS**, from its notes (mid-job review rv-20261210T224654Z-a585d693-c84e
/// P1 #3: a customer's link in the notes made that customer's people look like the company's own).
/// Only two things count. A domain under a label that names THIS company's own website: a line
/// `Website: acme.example` (onboarding asks for "Your company's website (or websites)" and saves one
/// headed section per part, `bootstrap-interview/SKILL.md`), `Acme website:`, `Our site:`, or the
/// lines under a `## Website` heading; a label with anyone else in it (`Customer website:`, `Globex
/// domain:`) is that other party's. And the domain of one of his own addresses when the notes name it
/// anywhere: his address there is the company's.
pub fn company_domains(notes: &str, company_name: &str, mine: &BTreeSet<String>) -> BTreeSet<String> {
    let mut out = BTreeSet::new();
    let mut under_website_heading = false;
    for line in notes.lines() {
        let bare = line.trim_start();
        if bare.starts_with('#') {
            under_website_heading = own_website_label(bare, company_name);
            continue;
        }
        // The label's colon, never the one in a link's `https://`.
        let colon = bare.char_indices().find(|&(i, c)| c == ':' && !bare[i + 1..].starts_with("//")).map(|(i, _)| i);
        match colon {
            Some(i) if own_website_label(&bare[..i], company_name) => out.extend(domains_in_text(&bare[i + 1..])),
            None if under_website_heading => out.extend(domains_in_text(bare)),
            _ => {}
        }
    }
    let text = notes.to_lowercase();
    out.extend(mine.iter().filter_map(|a| domain_of(a)).filter(|d| company_domain(d) && text.contains(d.as_str())));
    out
}

/// A label naming the company's own website: the word website (site, homepage, URL, domain), with
/// nothing before it but the company's own name or a word that points at the company itself.
fn own_website_label(label: &str, company_name: &str) -> bool {
    const KINDS: &[&str] = &["website", "websites", "site", "sites", "homepage", "homepages", "url", "urls", "domain", "domains"];
    const OWNERS: &[&str] = &[
        "company", "company's", "companys", "our", "their", "the", "its", "his", "her", "your", "own",
        "official", "main", "primary", "web", "home", "page", "pages", "and", "or",
    ];
    let without_asides: String = {
        let mut depth = 0usize;
        label.chars().filter(|c| match c {
            '(' => { depth += 1; false }
            ')' => { depth = depth.saturating_sub(1); false }
            _ => depth == 0,
        }).collect()
    };
    let words: Vec<String> = without_asides
        .split(|c: char| c.is_whitespace() || "#*_`>-/".contains(c))
        .map(|w| w.trim_matches(|c: char| !c.is_alphanumeric() && c != '\'').to_lowercase().replace('\u{2019}', "'"))
        .filter(|w| !w.is_empty())
        .collect();
    let name: Vec<String> = company_name.split_whitespace().map(|w| w.trim_matches(|c: char| !c.is_alphanumeric()).to_lowercase()).collect();
    let mentions_kind = words.iter().any(|w| KINDS.contains(&w.as_str()))
        || words.windows(2).any(|p| matches!((p[0].as_str(), p[1].as_str()), ("web", "site" | "sites") | ("home", "page" | "pages")));
    mentions_kind && words.iter().all(|w| {
        KINDS.contains(&w.as_str()) || OWNERS.contains(&w.as_str()) || name.iter().any(|n| !n.is_empty() && (w == n || w.strip_suffix("'s") == Some(n.as_str())))
    })
}

/// One of his companies, as the ladder knows it.
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct Company {
    pub id: String,
    pub name: String,
    /// The company's own domains (its website from onboarding).
    #[serde(default)]
    pub domains: BTreeSet<String>,
}

impl Company {
    /// How he says it in a sentence about one of his addresses: "your Northwind address". The
    /// first word of the name, or the whole name when that word is a filler.
    pub fn short(&self) -> String {
        let mut words = self.name.split_whitespace();
        match words.next() {
            Some(first) if !["the", "a", "an"].contains(&first.to_lowercase().as_str()) => first.to_string(),
            _ => self.name.clone(),
        }
    }

    fn owns(&self, domain: &str) -> bool {
        self.domains.iter().any(|d| domain == d || domain.ends_with(&format!(".{d}")))
    }

    /// The title or invitation text names this company: its whole name, or (three letters or
    /// more) its first word, as a word of its own.
    fn named_in(&self, text: &str) -> bool {
        let text = format!(" {} ", text.to_lowercase().replace(|c: char| !c.is_alphanumeric(), " "));
        let name = self.name.to_lowercase().replace(|c: char| !c.is_alphanumeric(), " ");
        let name = name.split_whitespace().collect::<Vec<_>>().join(" ");
        let short = self.short().to_lowercase();
        (!name.is_empty() && text.contains(&format!(" {name} ")))
            || (short.chars().count() >= 3 && text.contains(&format!(" {short} ")))
    }
}

/// Someone in a meeting.
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize, Default)]
pub struct Person {
    pub email: String,
    #[serde(default)]
    pub name: String,
}

impl Person {
    pub fn new(email: &str, name: &str) -> Person {
        Person { email: email.trim().to_lowercase(), name: name.trim().to_string() }
    }
    /// The name to say: their own name, else the part of the address before the `@`.
    pub fn said(&self) -> String {
        if !self.name.is_empty() {
            return self.name.clone();
        }
        self.email.split('@').next().unwrap_or(&self.email).to_string()
    }
}

/// What an invitation says, as the calendar reader found it.
#[derive(Debug, Clone, PartialEq, Eq, Default, Serialize, Deserialize)]
pub struct Meeting {
    /// The series key: an event's iCalUID, the same for every week of a recurring meeting.
    #[serde(default)]
    pub series: Option<String>,
    #[serde(default)]
    pub title: String,
    #[serde(default)]
    pub text: String,
    #[serde(default)]
    pub organizer: Option<Person>,
    #[serde(default)]
    pub attendees: Vec<Person>,
    /// His address the invitation went to (the attendee the vendor marks as this calendar's own).
    #[serde(default)]
    pub invited_as: Option<String>,
    /// His own calendar label or category on the meeting.
    #[serde(default)]
    pub labels: Vec<String>,
    #[serde(default)]
    pub starts_at: u64,
    /// The invitation itself, the same on every copy of it on any of his calendars (the iCalUID
    /// the service keys a meeting on), so two invitations that share a title and a start time are
    /// never one meeting.
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub invitation: Option<String>,
}

impl Meeting {
    /// Everyone but him: the organizer and every attendee whose address is not one of his.
    pub fn others(&self, mine: &BTreeSet<String>) -> Vec<Person> {
        let mut seen = BTreeSet::new();
        self.organizer.iter().chain(&self.attendees)
            .filter(|p| p.email.contains('@') && !mine.contains(&p.email) && self.invited_as.as_deref() != Some(p.email.as_str()))
            .filter(|p| seen.insert(p.email.clone()))
            .cloned()
            .collect()
    }
}

/// Where a call lives: one company, or his own area under no company ("Not a company call", a
/// normal final state).
#[derive(Debug, Clone, PartialEq, Eq, PartialOrd, Ord, Serialize, Deserialize)]
#[serde(rename_all = "snake_case", tag = "kind", content = "id")]
pub enum Home {
    Company(String),
    Personal,
}

impl Home {
    pub fn company(&self) -> Option<&str> {
        match self {
            Home::Company(id) => Some(id),
            Home::Personal => None,
        }
    }
}

/// What one person is known by.
#[derive(Debug, Clone, PartialEq, Eq, Default, Serialize, Deserialize)]
pub struct Ties {
    #[serde(default)]
    pub name: String,
    #[serde(default)]
    pub homes: BTreeSet<Home>,
}

/// What the ladder has learned: people and meeting series, each from a certain fact or from him.
#[derive(Debug, Clone, PartialEq, Eq, Default, Serialize, Deserialize)]
pub struct Learned {
    #[serde(default)]
    pub people: BTreeMap<String, Ties>,
    #[serde(default)]
    pub series: BTreeMap<String, SeriesHome>,
}

/// A meeting series' home, from which meeting on, and when it last met.
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct SeriesHome {
    pub home: Home,
    #[serde(default)]
    pub last: u64,
    /// The start of the meeting that settled the home: it holds for that meeting and every one
    /// after it, and never reaches back to an earlier one. `last` only says when the series met
    /// (later weeks already in the calendar move it forward, so it is never the bound: review
    /// rv-20261210T234739Z-4587586f-cbc1 #1). Absent in what was saved before: `last` stands in.
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub since: Option<u64>,
}

impl SeriesHome {
    fn holds_for(&self, starts_at: u64) -> bool {
        self.since.unwrap_or(self.last) <= starts_at
    }
}

/// Which rung (or act) decided, with what the reason line needs.
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "snake_case", tag = "rung")]
pub enum Rung {
    /// He has one company: nothing about filing is ever shown.
    OneCompany,
    /// He chose on the prompt or the recording panel.
    Chose,
    /// He started the notes himself inside a company's conversation.
    StartedHere,
    /// His own calendar label or category names the company.
    Label,
    /// An earlier meeting of the same series. `weekly`: it met about a week ago.
    SameMeeting { weekly: bool },
    /// The invitation went to his address at that company.
    OwnAddress,
    /// Someone at the company's own domain is in it.
    OwnPeople { name: String },
    /// An outside person he has only met for that company.
    KnownPerson { name: String },
    /// The invitation names the company.
    Named,
    /// Rich read the notes: plainly about one company. Always a guess.
    Said { clause: String },
    /// He answered the question. `phone`: on his phone.
    Answered { phone: bool },
    /// He pressed That's right on a guess.
    Confirmed,
    /// He moved it here from another company (`from`: its name, or "RichBrief").
    Moved { from: String },
    /// Someone in it he has said is not a company call.
    PersonalPeople { name: String },
}

impl Rung {
    /// The log's word for the rung: never a title, a name or an address.
    pub fn log(&self) -> &'static str {
        match self {
            Rung::OneCompany => "one_company",
            Rung::Chose => "chose",
            Rung::StartedHere => "started_here",
            Rung::Label => "label",
            Rung::SameMeeting { .. } => "same_meeting",
            Rung::OwnAddress => "own_address",
            Rung::OwnPeople { .. } => "own_people",
            Rung::KnownPerson { .. } => "known_person",
            Rung::Named => "named",
            Rung::Said { .. } => "said",
            Rung::Answered { .. } => "answered",
            Rung::Confirmed => "confirmed",
            Rung::Moved { .. } => "moved",
            Rung::PersonalPeople { .. } => "personal_people",
        }
    }

    /// Rich's guess from what was said: the one rung shown with the guess mark.
    pub fn guess(&self) -> bool {
        matches!(self, Rung::Said { .. })
    }
}

/// What the ladder answered for a meeting.
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "snake_case", tag = "outcome")]
pub enum Decision {
    /// Filed under `home` because of `rung`.
    Filed { home: Home, rung: Rung },
    /// Two of his companies: asked once, `first` (the stronger fact's) recommended.
    Two { first: String, second: String, rung: Rung },
    /// Nothing decided: recorded and held, settled after the call.
    Held,
}

/// What the ladder reads besides the meeting.
pub struct Facts<'a> {
    pub companies: &'a [Company],
    pub learned: &'a Learned,
    /// His own addresses (his connected accounts and every address a calendar marked as his).
    pub mine: &'a BTreeSet<String>,
}

const WEEK_MS: u64 = 7 * 24 * 60 * 60 * 1000;

/// Walk the ladder for one invitation (rungs 1 to 6 that read it). A call on no calendar never
/// reaches this: it has nothing to read, and goes to what was said, then the question.
pub fn decide(meeting: &Meeting, facts: &Facts) -> Decision {
    let companies = facts.companies;
    if companies.len() == 1 {
        return Decision::Filed { home: Home::Company(companies[0].id.clone()), rung: Rung::OneCompany };
    }
    if companies.is_empty() {
        return Decision::Filed { home: Home::Personal, rung: Rung::OneCompany };
    }
    let by_id = |id: &str| companies.iter().find(|c| c.id == id);
    // Every rung answers with the companies it names (in its own order), or Personal.
    let named = |ids: Vec<String>, rung: Rung| -> Option<Decision> {
        let mut unique: Vec<String> = Vec::new();
        for id in ids {
            if by_id(&id).is_some() && !unique.contains(&id) {
                unique.push(id);
            }
        }
        match unique.len() {
            0 => None,
            1 => Some(Decision::Filed { home: Home::Company(unique.remove(0)), rung }),
            _ => Some(Decision::Two { first: unique[0].clone(), second: unique[1].clone(), rung }),
        }
    };

    // 1. His own calendar label.
    let by_label: Vec<String> = companies.iter()
        .filter(|c| meeting.labels.iter().any(|l| l.trim().eq_ignore_ascii_case(c.name.trim())))
        .map(|c| c.id.clone()).collect();
    if let Some(d) = named(by_label, Rung::Label) {
        return d;
    }
    // 2. Same meeting as before: an EARLIER meeting of the series (or this one) settled it, so a
    // later week never reaches back and refiles an earlier one.
    if let Some(home) = meeting.series.as_ref().and_then(|s| facts.learned.series.get(s)).filter(|h| h.holds_for(meeting.starts_at)) {
        let still = home.home.company().is_none_or(|id| by_id(id).is_some());
        if still {
            let gap = meeting.starts_at.saturating_sub(home.last);
            let weekly = home.last > 0 && gap > WEEK_MS - WEEK_MS / 7 && gap < WEEK_MS + WEEK_MS / 7;
            return Decision::Filed { home: home.home.clone(), rung: Rung::SameMeeting { weekly } };
        }
    }
    // 3. His own address.
    if let Some(domain) = meeting.invited_as.as_deref().and_then(domain_of).filter(|d| company_domain(d)) {
        let owners: Vec<String> = companies.iter().filter(|c| c.owns(&domain)).map(|c| c.id.clone()).collect();
        if let Some(d) = named(owners, Rung::OwnAddress) {
            return d;
        }
    }
    let others = meeting.others(facts.mine);
    // 4. The company's own people (the organizer first: the sender picked who they were).
    let mut colleagues: Vec<(String, String)> = Vec::new();
    for p in &others {
        let Some(domain) = domain_of(&p.email).filter(|d| company_domain(d)) else { continue };
        for c in companies.iter().filter(|c| c.owns(&domain)) {
            colleagues.push((c.id.clone(), p.said()));
        }
    }
    if let Some((_, name)) = colleagues.first().cloned() {
        if let Some(d) = named(colleagues.iter().map(|(id, _)| id.clone()).collect(), Rung::OwnPeople { name }) {
            return d;
        }
    }
    // 5. Outside people he knows. A person known for two of his companies (an advisor to both)
    // stops deciding on that person alone: someone known for one company decides; with nobody
    // else, that person names both and it is a two-company call (design, "How he sees it").
    let mut known: Vec<(String, String)> = Vec::new();
    let mut shared: Vec<(Vec<String>, String)> = Vec::new();
    let mut personal: Option<String> = None;
    for p in &others {
        let Some(ties) = facts.learned.people.get(&p.email) else { continue };
        let companies_of: Vec<&str> = ties.homes.iter().filter_map(Home::company).filter(|id| by_id(id).is_some()).collect();
        match companies_of.as_slice() {
            [one] => known.push((one.to_string(), p.said())),
            [] if ties.homes.contains(&Home::Personal) => {
                personal.get_or_insert_with(|| p.said());
            }
            [] => {}
            many => shared.push((many.iter().map(|s| s.to_string()).collect(), p.said())),
        }
    }
    if let Some((_, name)) = known.first().cloned() {
        if let Some(d) = named(known.iter().map(|(id, _)| id.clone()).collect(), Rung::KnownPerson { name }) {
            return d;
        }
    }
    if let Some((ids, name)) = shared.first().cloned() {
        if let Some(d) = named(ids, Rung::KnownPerson { name }) {
            return d;
        }
    }
    if let Some(name) = personal {
        return Decision::Filed { home: Home::Personal, rung: Rung::PersonalPeople { name } };
    }
    // 6. Named in the invitation.
    let text = format!("{}\n{}", meeting.title, meeting.text);
    let in_text: Vec<String> = companies.iter().filter(|c| c.named_in(&text)).map(|c| c.id.clone()).collect();
    if let Some(d) = named(in_text, Rung::Named) {
        return d;
    }
    Decision::Held
}

/// Only certainty teaches: rungs 1 to 4 and his own answers, confirmations and moves. A guess
/// (rungs 5 to 7) never becomes evidence for the next guess.
pub fn teaches(rung: &Rung) -> bool {
    matches!(
        rung,
        Rung::Chose | Rung::StartedHere | Rung::Label | Rung::SameMeeting { .. } | Rung::OwnAddress
            | Rung::OwnPeople { .. } | Rung::Answered { .. } | Rung::Confirmed | Rung::Moved { .. }
    )
}

/// What a decision teaches the fact sheets: the meeting's series now lives at `home`, and so do
/// the outside people in it. A person already tied to another company keeps that tie as well (an
/// advisor to two companies ends up known to both, and rung 5 then stops deciding on them alone).
/// `from`, on his move, is the home the call left: a person tied ONLY to it is re-tied, so the
/// next call with them goes where he said.
pub fn teach(learned: &mut Learned, meeting: &Meeting, mine: &BTreeSet<String>, home: &Home, from: Option<&Home>) {
    if let Some(series) = &meeting.series {
        let last = learned.series.get(series).map_or(0, |s| s.last).max(meeting.starts_at);
        learned.series.insert(series.clone(), SeriesHome { home: home.clone(), last, since: Some(meeting.starts_at) });
    }
    for p in meeting.others(mine) {
        let ties = learned.people.entry(p.email.clone()).or_default();
        if ties.name.is_empty() {
            ties.name = p.name.clone();
        }
        if let Some(from) = from {
            if ties.homes.len() == 1 && ties.homes.contains(from) {
                ties.homes.clear();
            }
        }
        if *home == Home::Personal && ties.homes.iter().any(|h| h.company().is_some()) {
            // Someone already known for a company stays theirs: one personal call with a
            // colleague does not make every call with them personal.
            continue;
        }
        if home.company().is_some() {
            ties.homes.remove(&Home::Personal);
        }
        ties.homes.insert(home.clone());
    }
}

/// **What the calendar's own history teaches: only what nothing has said yet** (mid-job review
/// rv-20261210T234739Z-4587586f-cbc1 P1: every sync retaught a series from an older labeled week and
/// overwrote his correction, and replayed an old invitation over his own rule about a person). A
/// series already known keeps its home and a person already known keeps their ties; his answers,
/// confirmations, moves and rules are the only things that change them.
pub fn teach_new(learned: &mut Learned, meeting: &Meeting, mine: &BTreeSet<String>, home: &Home) {
    if let Some(series) = &meeting.series {
        learned.series.entry(series.clone()).or_insert(SeriesHome { home: home.clone(), last: meeting.starts_at, since: Some(meeting.starts_at) });
    }
    for p in meeting.others(mine) {
        let ties = learned.people.entry(p.email.clone()).or_default();
        if ties.homes.is_empty() {
            if ties.name.is_empty() {
                ties.name = p.name.clone();
            }
            ties.homes.insert(home.clone());
        }
    }
}

/// **One invitation on two of his calendars is one meeting** (review P1 #2: the prompt kept the
/// first copy and its decision, and dropped the label on the other copy). The copies' decisions
/// make one: his label on any copy wins; labels naming two different companies, copies naming
/// two different companies (invited at two of his company addresses), or one copy that already
/// names two, are a two-company call, asked once, whatever the copies' order (review
/// rv-20261211T030127Z-9101bd54-076b #3); copies that agree keep their answer.
pub fn merge_copies(decisions: &[&Decision]) -> Decision {
    let named = |only_labels: bool| -> (Vec<String>, Option<Rung>) {
        let mut companies: Vec<String> = Vec::new();
        let mut rung = None;
        for d in decisions {
            let ids: Vec<&String> = match d {
                Decision::Filed { home: Home::Company(id), rung: r } if !only_labels || *r == Rung::Label => {
                    rung.get_or_insert_with(|| r.clone());
                    vec![id]
                }
                Decision::Two { first, second, rung: r } if !only_labels || *r == Rung::Label => {
                    rung.get_or_insert_with(|| r.clone());
                    vec![first, second]
                }
                _ => vec![],
            };
            for id in ids {
                if !companies.contains(id) {
                    companies.push(id.clone());
                }
            }
        }
        (companies, rung)
    };
    let (mut labeled, _) = named(true);
    // Two labels name two companies: neither copy's order recommends one first.
    labeled.sort();
    match labeled.as_slice() {
        [one] => return Decision::Filed { home: Home::Company(one.clone()), rung: Rung::Label },
        [first, second, ..] => return Decision::Two { first: first.clone(), second: second.clone(), rung: Rung::Label },
        [] => {}
    }
    if let Some(two) = decisions.iter().find(|d| matches!(d, Decision::Two { .. })) {
        // A copy that already names two companies: another copy's weaker fact for one of them
        // never settles it.
        return (*two).clone();
    }
    let (companies, rung) = named(false);
    if let [first, second, ..] = companies.as_slice() {
        return Decision::Two { first: first.clone(), second: second.clone(), rung: rung.unwrap_or(Rung::Named) };
    }
    decisions.iter().find(|d| matches!(d, Decision::Filed { .. })).or_else(|| decisions.first()).map(|d| (*d).clone()).unwrap_or(Decision::Held)
}

/// **One calendar sync's decisions** (`call_filing_host.rs` `refresh`): every synced meeting is
/// decided, earliest first, and every one a certain fact decides teaches what nothing has said yet
/// ([`teach_new`]); a meeting the series decided only records that it met again. Copies of one
/// invitation on two of his calendars then carry the copies' one decision.
pub fn decide_calendar(meetings: &BTreeMap<String, Meeting>, companies: &[Company], mine: &BTreeSet<String>, learned: &mut Learned) -> BTreeMap<String, Decision> {
    let mut decided = BTreeMap::new();
    let mut ordered: Vec<(&String, &Meeting)> = meetings.iter().collect();
    ordered.sort_by_key(|(_, m)| m.starts_at);
    for (id, meeting) in ordered {
        let decision = decide(meeting, &Facts { companies, learned, mine });
        if let Decision::Filed { home, rung } = &decision {
            if matches!(rung, Rung::Label | Rung::OwnAddress | Rung::OwnPeople { .. }) {
                teach_new(learned, meeting, mine, home);
            } else if matches!(rung, Rung::SameMeeting { .. }) {
                met_again(learned, meeting);
            }
        }
        decided.insert(id.clone(), decision);
    }
    // One invitation on two of his calendars: every copy carries the copies' one decision,
    // whichever copy the prompt kept. Copies are one invitation by its identity at one start,
    // never by a shared title (review rv-20261211T024857Z-9101bd54-ce8e #2: two companies' own
    // 9:00 "Weekly sync" are two meetings, each decided by itself).
    let mut groups: BTreeMap<(u64, String), Vec<String>> = BTreeMap::new();
    for (id, m) in meetings {
        let invitation = m.invitation.clone().unwrap_or_else(|| id.clone());
        groups.entry((m.starts_at, invitation)).or_default().push(id.clone());
    }
    for ids in groups.values().filter(|ids| ids.len() > 1) {
        let merged = merge_copies(&ids.iter().filter_map(|id| decided.get(id)).collect::<Vec<_>>());
        for id in ids {
            decided.insert(id.clone(), merged.clone());
        }
    }
    decided
}

/// A series that met before is remembered as having met again (so "Same meeting as last week"
/// stays true week after week) without changing its home.
pub fn met_again(learned: &mut Learned, meeting: &Meeting) {
    if let Some(s) = meeting.series.as_ref().and_then(|s| learned.series.get_mut(s)) {
        s.last = s.last.max(meeting.starts_at);
    }
}

/// The one-line reason the filing line and *Your calls* show (round 146 README, "The reason").
pub fn reason(rung: &Rung, home: &Home, companies: &[Company]) -> String {
    let company = home.company().and_then(|id| companies.iter().find(|c| c.id == id));
    let name = company.map_or_else(|| "RichBrief".to_string(), |c| c.name.clone());
    match rung {
        Rung::OneCompany => String::new(),
        Rung::Chose => "You chose it.".into(),
        Rung::StartedHere => "You started it in this company.".into(),
        Rung::Label => format!("Your calendar label says {name}."),
        Rung::SameMeeting { weekly: true } => "Same meeting as last week.".into(),
        Rung::SameMeeting { weekly: false } => "Same meeting as before.".into(),
        Rung::OwnAddress => format!("The invitation went to your {} address.", company.map_or(name.clone(), Company::short)),
        Rung::OwnPeople { name: person } => format!("{person} from {name} is in it."),
        Rung::KnownPerson { name: person } => format!("You have only met {person} for {name}."),
        Rung::Named => format!("The invitation names {name}."),
        Rung::Said { clause } => format!("From what was said: {}.", clause.trim().trim_end_matches('.')),
        Rung::Answered { phone: false } => "You answered Rich's question.".into(),
        Rung::Answered { phone: true } => "You answered Rich's question on your phone.".into(),
        Rung::Confirmed => "You confirmed Rich's guess.".into(),
        Rung::Moved { from } => format!("You moved it here from {from}."),
        Rung::PersonalPeople { name: person } => format!("You said calls with {person} are not company calls."),
    }
}

/// The second line after his own answer, confirmation or move: what Rich will do from now on.
pub fn from_now_on(meeting: &Meeting, mine: &BTreeSet<String>, home: &Home, companies: &[Company]) -> String {
    let whom = meeting.others(mine).into_iter().map(|p| p.said()).collect::<Vec<_>>();
    let who = match whom.as_slice() {
        [] => None,
        [one] => Some(one.clone()),
        [one, two] => Some(format!("{one} and {two}")),
        [one, ..] => Some(format!("{one} and the others in it")),
    };
    let place = home.company().and_then(|id| companies.iter().find(|c| c.id == id)).map(|c| c.name.clone());
    match (who, place) {
        (Some(who), Some(place)) => format!("From now on, calls with {who} go to {place}."),
        (Some(who), None) => format!("From now on, calls with {who} stay in RichBrief, in no company."),
        (None, Some(place)) => format!("From now on, this meeting goes to {place}."),
        (None, None) => "From now on, this meeting stays in RichBrief, in no company.".into(),
    }
}

// ---- Rich's reading of what was said (rung 7) ----------------------------------------------------

/// Rich's answer to "which company was this call about": a company id from the list, or
/// nothing when it was not plainly about one. One line of JSON, `{"company": "<id>" | null,
/// "clause": "..."}`; anything else is nothing (the call is asked about instead).
pub fn read_guess(answer: &str, companies: &[Company]) -> Option<(String, String)> {
    let text = answer.trim();
    let start = text.find('{')?;
    let end = text.rfind('}')?;
    let value: serde_json::Value = serde_json::from_str(text.get(start..=end)?).ok()?;
    let id = value["company"].as_str()?.trim();
    let clause = value["clause"].as_str().unwrap_or("").trim().trim_end_matches('.').to_string();
    let company = companies.iter().find(|c| c.id == id)?;
    let clause = if clause.is_empty() { format!("the call was about {}", company.name) } else { clause };
    Some((company.id.clone(), first_lower(&clause)))
}

fn first_lower(s: &str) -> String {
    let mut chars = s.chars();
    match chars.next() {
        Some(c) if chars.clone().next().is_some_and(char::is_lowercase) => c.to_lowercase().chain(chars).collect(),
        Some(c) => std::iter::once(c).chain(chars).collect(),
        None => String::new(),
    }
}

/// The prompt Rich reads for rung 7: his instruction file, each candidate company's name and
/// one-line description (never another company's memory), and the notes as quoted source.
pub fn guess_prompt(instructions: &str, companies: &[(Company, String)], notes: &str) -> String {
    let list: Vec<serde_json::Value> = companies.iter()
        .map(|(c, about)| serde_json::json!({"id": c.id, "name": c.name, "about": about}))
        .collect();
    format!(
        "{}\n\n<companies>\n{}\n</companies>\n\n<notes>\n{}\n</notes>\n",
        instructions.trim_end(),
        serde_json::Value::Array(list),
        notes.trim_end()
    )
}

/// A company's one-line description for that prompt: the first sentence of its notes that is
/// not a heading, at most 200 characters.
pub fn one_line(company_md: &str) -> String {
    let line = company_md.lines()
        .map(str::trim)
        .find(|l| !l.is_empty() && !l.starts_with('#') && !l.starts_with("---") && !l.starts_with('>'))
        .unwrap_or("");
    let sentence = line.split_inclusive(". ").next().unwrap_or(line).trim();
    sentence.chars().take(200).collect()
}

// ---- every call, where it is and why ---------------------------------------------------------

/// Where a recorded call stands.
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "snake_case", tag = "state")]
pub enum CallState {
    /// In `home` because of `rung`.
    Filed { home: Home, rung: Rung },
    /// Not filed yet: nothing from it is in any company. `two`: the two companies in it, the
    /// recommended first.
    Held {
        #[serde(default)]
        two: Option<(String, String)>,
    },
}

/// One recorded call.
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct Call {
    /// The first recording's session folder name: stable for the call's life.
    pub id: String,
    pub title: String,
    pub starts_at: u64,
    /// The people in it besides him, as the invitation names them.
    #[serde(default)]
    pub people: Vec<Person>,
    /// The invitation, when it was on a calendar.
    #[serde(default)]
    pub meeting: Option<Meeting>,
    /// The meetings folder the call's recordings are in now.
    pub zone: PathBuf,
    pub state: CallState,
    /// Where its notes were said: the meeting's conversation in its company, and the turn.
    #[serde(default)]
    pub thread: Option<String>,
    #[serde(default)]
    pub turn: Option<String>,
    /// Every turn the call's notes were said in, in that conversation (a rejoin says them
    /// again): all of them leave it when the call moves.
    #[serde(default)]
    pub turns: Vec<String>,
    /// Its notes could not be prepared while it was held: said, with Try again, once it is filed.
    #[serde(default)]
    pub failure_pending: bool,
    /// Two of his companies were in it: the other one's id keeps a pointer, never a copy.
    #[serde(default)]
    pub link: Option<String>,
    /// The open company question, while one is.
    #[serde(default)]
    pub question: Option<String>,
    /// The second line after his own answer or move ("Nothing from this call is left in ...
    /// From now on, ...").
    #[serde(default)]
    pub learned: Option<String>,
    /// The notes exist (`brief.md`), so a held call's page can show them and the question may be
    /// asked.
    #[serde(default)]
    pub notes_ready: bool,
    /// Something went wrong moving it: the whole call is still where it was.
    #[serde(default)]
    pub move_failed: Option<String>,
}

impl Call {
    pub fn home(&self) -> Option<&Home> {
        match &self.state {
            CallState::Filed { home, .. } => Some(home),
            CallState::Held { .. } => None,
        }
    }
    /// A guess cannot grant a different company access while the recorder
    /// still holds the old folder. An explicit choice takes effect at once.
    pub fn allows(&self, corpus: &Path, company: Option<&str>) -> bool {
        self.home().and_then(Home::company) == company
            && (self.zone == crate::meeting_notes::meeting_zone(corpus, company)
                || matches!(self.state, CallState::Filed {
                    rung: Rung::Chose | Rung::Answered { .. } | Rung::Confirmed | Rung::Moved { .. }, ..
                }))
    }
    pub fn held(&self) -> bool {
        matches!(self.state, CallState::Held { .. })
    }
    /// Who, for the list: "Maya Chen", "Maya Chen and Tom Okafor", "Maya Chen and 2 others".
    pub fn who(&self) -> String {
        let names: Vec<String> = self.people.iter().map(Person::said).collect();
        match names.as_slice() {
            [] => String::new(),
            [one] => one.clone(),
            [one, two] => format!("{one} and {two}"),
            [one, rest @ ..] => format!("{one} and {} others", rest.len()),
        }
    }
}

/// Where a recording goes, frozen the moment it starts (design, "When it decides": after that only
/// he can change it). Kept in the recording's `meeting.json`, so a relaunch files it the same way.
#[derive(Debug, Clone, PartialEq, Eq, Default, Serialize, Deserialize)]
pub struct Filing {
    /// `None`: held, settled after the call.
    #[serde(default)]
    pub home: Option<Home>,
    #[serde(default)]
    pub rung: Option<Rung>,
    /// Two of his companies in it, the stronger fact's first.
    #[serde(default)]
    pub two: Option<(String, String)>,
    /// The invitation, when the call was on a calendar.
    #[serde(default)]
    pub meeting: Option<Meeting>,
}

impl Filing {
    pub fn held(two: Option<(String, String)>, meeting: Option<Meeting>) -> Filing {
        Filing { home: None, rung: None, two, meeting }
    }
    pub fn of(decision: Decision, meeting: Option<Meeting>) -> Filing {
        match decision {
            Decision::Filed { home, rung } => Filing { home: Some(home), rung: Some(rung), two: None, meeting },
            Decision::Two { first, second, .. } => Filing::held(Some((first, second)), meeting),
            Decision::Held => Filing::held(None, meeting),
        }
    }
}

/// **Move a call's recordings to another meetings folder, all or none** (design piece 4). Each
/// recording folder is renamed into `to` (one volume: a rename is atomic per folder); the first
/// failure renames back every folder already moved, so a call is never in two places or in none.
/// The pipeline's ingest lines for those recordings (`<zone>/_ingest.jsonl`, keyed by the
/// recording's `sessionId`) move with them.
pub fn move_recordings(sessions: &[PathBuf], to: &Path) -> Result<Vec<PathBuf>, String> {
    std::fs::create_dir_all(to).map_err(|e| format!("the meetings folder could not be made: {e}"))?;
    let mut moved: Vec<(PathBuf, PathBuf)> = Vec::new();
    for from in sessions {
        let Some(name) = from.file_name() else { continue };
        let target = to.join(name);
        let done = if target.exists() {
            Err(format!("{} is already there", name.to_string_lossy()))
        } else {
            std::fs::rename(from, &target).map_err(|e| e.to_string())
        };
        if let Err(why) = done {
            for (back_from, back_to) in moved.iter().rev() {
                if let Err(e) = std::fs::rename(back_to, back_from) {
                    return Err(format!("{why}; and putting a recording back failed: {e}"));
                }
            }
            return Err(why);
        }
        moved.push((from.clone(), target));
    }
    if let (Some(from_zone), true) = (sessions.first().and_then(|s| s.parent()), !moved.is_empty()) {
        let ids: Vec<String> = moved.iter().filter_map(|(_, t)| session_id(t)).collect();
        if let Err(e) = move_ingest_lines(from_zone, to, &ids) {
            // All or none: the recordings go back with their record.
            for (back_from, back_to) in moved.iter().rev() {
                if let Err(again) = std::fs::rename(back_to, back_from) {
                    return Err(format!("the ingest record could not move ({e}); and putting a recording back failed: {again}"));
                }
            }
            return Err(format!("the ingest record could not move: {e}"));
        }
    }
    Ok(moved.into_iter().map(|(_, t)| t).collect())
}

/// Put moved recordings back where they were (a later step of the move failed).
pub fn put_back(moved: &[PathBuf], to: &Path) -> Result<(), String> {
    let mut paths = Vec::new();
    for m in moved {
        if let Some(name) = m.file_name() {
            paths.push((m.clone(), to.join(name)));
        }
    }
    let sessions: Vec<PathBuf> = paths.iter().map(|(m, _)| m.clone()).collect();
    move_recordings(&sessions, to).map(|_| ())
}

fn session_id(session: &Path) -> Option<String> {
    let v: serde_json::Value = serde_json::from_slice(&std::fs::read(session.join("session.json")).ok()?).ok()?;
    v["sessionId"].as_str().or(v["id"].as_str()).map(str::to_string)
}

const INGEST: &str = "_ingest.jsonl";

fn move_ingest_lines(from: &Path, to: &Path, ids: &[String]) -> std::io::Result<()> {
    let Ok(text) = std::fs::read_to_string(from.join(INGEST)) else { return Ok(()) };
    let (moving, staying): (Vec<&str>, Vec<&str>) = text.lines().filter(|l| !l.trim().is_empty()).partition(|l| {
        serde_json::from_str::<serde_json::Value>(l).ok()
            .and_then(|v| v["sessionId"].as_str().map(|s| ids.iter().any(|id| id == s)))
            .unwrap_or(false)
    });
    if moving.is_empty() {
        return Ok(());
    }
    // Both files are written beside themselves first, then renamed; the destination's old text is
    // put back if the source cannot be rewritten, so the record is in one place or the other.
    let target_path = to.join(INGEST);
    let before = std::fs::read_to_string(&target_path).ok();
    let mut target_body = before.clone().unwrap_or_default();
    if !target_body.is_empty() && !target_body.ends_with('\n') {
        target_body.push('\n');
    }
    for line in &moving {
        target_body.push_str(line);
        target_body.push('\n');
    }
    let mut source_body = staying.join("\n");
    if !source_body.is_empty() {
        source_body.push('\n');
    }
    let (target_pending, source_pending) = (to.join(".ingest.jsonl.pending"), from.join(".ingest.jsonl.pending"));
    std::fs::write(&target_pending, target_body)?;
    std::fs::write(&source_pending, source_body)?;
    std::fs::rename(&target_pending, &target_path)?;
    if let Err(e) = std::fs::rename(&source_pending, from.join(INGEST)) {
        match before {
            Some(text) => std::fs::write(&target_path, text)?,
            None => std::fs::remove_file(&target_path)?,
        }
        return Err(e);
    }
    Ok(())
}

/// Every call, and the conversation each meeting series keeps in each company.
#[derive(Debug, Clone, PartialEq, Eq, Default, Serialize, Deserialize)]
pub struct Calls {
    #[serde(default)]
    pub calls: Vec<Call>,
    /// `"<company>|<series>"` to the conversation that collects that meeting's notes (the CEO's
    /// decision 2: one conversation per meeting inside the company, a recurring series keeping one).
    #[serde(default)]
    pub series_threads: BTreeMap<String, String>,
}

impl Calls {
    pub fn get(&self, id: &str) -> Option<&Call> {
        self.calls.iter().find(|c| c.id == id)
    }
    pub fn get_mut(&mut self, id: &str) -> Option<&mut Call> {
        self.calls.iter_mut().find(|c| c.id == id)
    }
    pub fn upsert(&mut self, call: Call) {
        match self.get_mut(&call.id) {
            Some(existing) => *existing = call,
            None => self.calls.push(call),
        }
    }
    pub fn series_key(company: &str, series: &str) -> String {
        format!("{company}|{series}")
    }
    /// The call whose notes are this turn.
    pub fn by_turn(&self, turn: &str) -> Option<&Call> {
        self.calls.iter().find(|c| c.turn.as_deref() == Some(turn))
    }
    /// Newest first, for *Your calls*: an open question first of all.
    pub fn listed(&self) -> Vec<&Call> {
        let mut out: Vec<&Call> = self.calls.iter().collect();
        out.sort_by_key(|c| (c.question.is_none(), std::cmp::Reverse(c.starts_at)));
        out
    }
}

fn read_json<T: Default + for<'de> Deserialize<'de>>(path: &Path) -> T {
    std::fs::read(path).ok().and_then(|b| serde_json::from_slice(&b).ok()).unwrap_or_default()
}

fn write_json<T: Serialize>(path: &Path, value: &T) -> std::io::Result<()> {
    let dir = path.parent().ok_or_else(|| std::io::Error::other("no folder"))?;
    std::fs::create_dir_all(dir)?;
    let pending = dir.join(format!(".{}.pending", path.file_name().and_then(|n| n.to_str()).unwrap_or("file")));
    std::fs::write(&pending, serde_json::to_vec_pretty(value).map_err(std::io::Error::other)?)?;
    std::fs::rename(pending, path)
}

pub fn read_learned(corpus: &Path) -> Learned {
    read_json(&folder(corpus).join(FACTS_FILE))
}
pub fn write_learned(corpus: &Path, learned: &Learned) -> std::io::Result<()> {
    write_json(&folder(corpus).join(FACTS_FILE), learned)
}
pub fn read_calls(corpus: &Path) -> Calls {
    checked_calls(corpus).unwrap_or_default()
}

/// Access checks must distinguish legacy recordings from an unreadable filing record.
pub fn checked_calls(corpus: &Path) -> std::io::Result<Calls> {
    match std::fs::read(folder(corpus).join(CALLS_FILE)) {
        Ok(bytes) => serde_json::from_slice(&bytes).map_err(std::io::Error::other),
        Err(e) if e.kind() == std::io::ErrorKind::NotFound => Ok(Calls::default()),
        Err(e) => Err(e),
    }
}
pub fn write_calls(corpus: &Path, calls: &Calls) -> std::io::Result<()> {
    write_json(&folder(corpus).join(CALLS_FILE), calls)
}

/// **Held calls a previous launch never finished filing** (review rv-20261211T014840Z-aec07559-0fae
/// #2): the notes were made, or could not be, and RichOS closed before Rich read them and filed the
/// call or asked the question. Each is its first recording in his own area and whether its notes
/// failed; the next launch takes up the filing exactly where the notes left it. A call whose
/// recordings still need notes is not one: finishing those notes files it.
pub fn unfinished_filing(corpus: &Path) -> Vec<(PathBuf, bool)> {
    use crate::meeting_notes::{meeting_zone, read_facts, read_state, segments, MEETING_FILE};
    let calls = read_calls(corpus);
    let Ok(entries) = std::fs::read_dir(meeting_zone(corpus, None)) else { return Vec::new() };
    let mut firsts: Vec<PathBuf> = entries.flatten().map(|e| e.path())
        .filter(|s| !s.is_symlink() && s.join(MEETING_FILE).is_file()).collect();
    // Session folders are named by their UTC start time, so the name orders them.
    firsts.sort();
    firsts.into_iter().filter_map(|first| {
        let facts = read_facts(&first)?;
        let filing = facts.filing.as_ref()?;
        if facts.continues.is_some() || facts.ended_at == 0 || filing.home.as_ref().is_some_and(|h| h.company().is_some()) {
            return None;
        }
        let states: Vec<_> = segments(&first).iter().map(|s| read_state(s)).collect();
        if states.iter().any(|s| !s.finished()) {
            return None;
        }
        let id = first.file_name()?.to_string_lossy().into_owned();
        let open = calls.get(&id).is_none_or(|c| c.held() && c.question.is_none());
        open.then(|| (first, !states.iter().any(|s| s.delivered || s.filed)))
    }).collect()
}

/// The company question for a held call (round 146, "The question"): the text, and the options
/// in order with the recommended one's index. Every company then *Not a company call*; with two
/// of his companies in it, only those two, the stronger fact's first and recommended.
pub fn question(call: &Call, companies: &[Company], at_line: &str) -> (String, Vec<(String, String)>, Option<usize>) {
    let who = call.who();
    let text = if who.is_empty() {
        format!("Which company was the {at_line} call for?")
    } else {
        format!("Which company was the {at_line} call with {who} for?")
    };
    let mut options: Vec<(String, String)> = Vec::new();
    let mut recommended = None;
    match &call.state {
        CallState::Held { two: Some((first, second)) } => {
            for id in [first, second] {
                if let Some(c) = companies.iter().find(|c| &c.id == id) {
                    options.push((c.name.clone(), String::new()));
                }
            }
            recommended = (!options.is_empty()).then_some(0);
        }
        _ => options.extend(companies.iter().map(|c| (c.name.clone(), String::new()))),
    }
    options.push((NOT_A_COMPANY.to_string(), "It stays in RichBrief, in no company.".to_string()));
    (text, options, recommended)
}

/// The answer that keeps a call in his own area.
pub const NOT_A_COMPANY: &str = "Not a company call";

// ---- Rich's two tools (design piece 5: "that call was for Borealis", "calls with Dana are
// always Borealis"). The words that trigger them live in Rich's instruction files, never here. ----

/// Move a call to the company he names.
pub const FILE_CALL_TOOL: &str = "file_call";
/// Remember which company calls with a person belong to.
pub const CALL_RULE_TOOL: &str = "remember_call_rule";

/// Where Rich's requests wait for the app (the status tools run in a process of their own).
pub fn requests_dir(state_root: &Path) -> PathBuf {
    state_root.join("call-filing").join("requests")
}

/// One request from Rich, scoped to the conversation he made it in.
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct ToolRequest {
    pub id: String,
    pub tool: String,
    pub entity_id: String,
    pub thread_id: String,
    pub arguments: serde_json::Value,
}

/// Leave Rich's request for the app and wait, at most `wait`, for what it did. The arguments are
/// checked here; the app resolves the company and the call and refuses what it cannot.
pub fn tool_request(state_root: &Path, entity: &str, thread: &str, tool: &str, arguments: serde_json::Value, wait: std::time::Duration) -> Result<serde_json::Value, String> {
    let text = |key: &str, max: usize| arguments[key].as_str().map(str::trim).filter(|s| !s.is_empty() && s.len() <= max);
    let notes = tool == crate::brief_changes::TOOL;
    if notes {
        crate::brief_changes::check_arguments(&arguments)?;
    }
    let allowed: &[&str] = if tool == FILE_CALL_TOOL { &["company", "call"] } else { &["company", "person"] };
    if !notes && (!arguments.is_object() || arguments.as_object().is_some_and(|o| o.keys().any(|k| !allowed.contains(&k.as_str())))) {
        return Err(format!("{tool} takes only {}.", allowed.join(" and ")));
    }
    if !notes && text("company", 200).is_none() {
        return Err("Name the company as he said it or \"Not a company call\".".into());
    }
    if tool == CALL_RULE_TOOL && text("person", 300).is_none() {
        return Err("Name the person the rule is about.".into());
    }
    let dir = requests_dir(state_root);
    std::fs::create_dir_all(&dir).map_err(|e| e.to_string())?;
    let request = ToolRequest { id: uuid::Uuid::new_v4().to_string(), tool: tool.into(), entity_id: entity.into(), thread_id: thread.into(), arguments };
    write_json(&dir.join(format!("{}.json", request.id)), &request).map_err(|e| e.to_string())?;
    let done = dir.join(format!("{}.done.json", request.id));
    let until = std::time::Instant::now() + wait;
    while std::time::Instant::now() < until {
        if let Ok(bytes) = std::fs::read(&done) {
            drop(std::fs::remove_file(&done));
            return serde_json::from_slice(&bytes).map_err(|e| e.to_string());
        }
        std::thread::sleep(std::time::Duration::from_millis(100));
    }
    if notes {
        // Never confirmed without the app's answer: a change is said only after its durable write.
        return Ok(serde_json::json!({"status": "unconfirmed", "say": "RichOS has not confirmed the change yet. Do not tell him it is saved; look at brief-changes.json in a moment."}));
    }
    Ok(serde_json::json!({"status": "in_progress", "say": "RichOS is doing it now. The call's filing line shows where it went when it is done."}))
}

/// Rich's requests the app has not answered yet, oldest first.
pub fn pending_requests(state_root: &Path) -> Vec<ToolRequest> {
    let mut out: Vec<(std::time::SystemTime, ToolRequest)> = std::fs::read_dir(requests_dir(state_root)).into_iter().flatten().flatten()
        .filter(|e| e.file_name().to_str().is_some_and(|n| n.ends_with(".json") && !n.ends_with(".done.json") && !n.starts_with('.')))
        .filter_map(|e| {
            let at = e.metadata().and_then(|m| m.modified()).unwrap_or(std::time::UNIX_EPOCH);
            serde_json::from_slice::<ToolRequest>(&std::fs::read(e.path()).ok()?).ok().map(|r| (at, r))
        })
        .collect();
    out.sort_by_key(|(at, _)| *at);
    out.into_iter().map(|(_, r)| r).collect()
}

/// What the app did with a request: the tool reads it and the request is gone.
pub fn answer_request(state_root: &Path, id: &str, result: &serde_json::Value) -> std::io::Result<()> {
    let dir = requests_dir(state_root);
    write_json(&dir.join(format!("{id}.done.json")), result)?;
    std::fs::remove_file(dir.join(format!("{id}.json")))
}

/// The company he named, or his own area for "Not a company call".
pub fn named_home(said: &str, companies: &[Company]) -> Option<Home> {
    let said = said.trim().to_lowercase();
    if ["not a company call", "none", "no company", "personal"].contains(&said.as_str()) {
        return Some(Home::Personal);
    }
    let exact = companies.iter().find(|c| c.name.to_lowercase() == said || c.id == said);
    exact.or_else(|| {
        let near: Vec<&Company> = companies.iter().filter(|c| c.name.to_lowercase().contains(&said) || said.contains(&c.short().to_lowercase())).collect();
        (near.len() == 1).then(|| near[0])
    }).map(|c| Home::Company(c.id.clone()))
}

#[cfg(test)]
mod tests {
    use super::*;

    fn companies() -> Vec<Company> {
        let c = |id: &str, name: &str, d: &[&str]| Company { id: id.into(), name: name.into(), domains: d.iter().map(|s| s.to_string()).collect() };
        vec![
            c("northwind", "Northwind Traders", &["northwind.example"]),
            c("lumen", "Lumen Labs", &["lumenlabs.example"]),
            c("meridian", "Meridian Group", &["meridian.example"]),
        ]
    }
    fn mine() -> BTreeSet<String> {
        ["alex@northwind.example", "alex@lumenlabs.example", "alex.b@gmail.com"].iter().map(|s| s.to_string()).collect()
    }
    fn meeting(invited: &str, people: &[(&str, &str)], title: &str) -> Meeting {
        Meeting {
            series: None,
            title: title.into(),
            invited_as: Some(invited.into()),
            organizer: people.first().map(|(e, n)| Person::new(e, n)),
            attendees: std::iter::once(Person::new(invited, "Alex"))
                .chain(people.iter().map(|(e, n)| Person::new(e, n))).collect(),
            ..Default::default()
        }
    }
    fn decide_with(m: &Meeting, learned: &Learned) -> Decision {
        let cs = companies();
        let mine = mine();
        decide(m, &Facts { companies: &cs, learned, mine: &mine })
    }
    fn filed(id: &str, rung: Rung) -> Decision {
        Decision::Filed { home: Home::Company(id.into()), rung }
    }

    /// The design's table "What you would see", row for row.
    #[test]
    fn the_ladder_files_each_row_of_the_design_table() {
        let none = Learned::default();
        // Weekly sync, invited at the Northwind address, Northwind colleagues in it: rung 3.
        let weekly = meeting("alex@northwind.example", &[("maya@northwind.example", "Maya Chen")], "Weekly sync");
        assert_eq!(decide_with(&weekly, &none), filed("northwind", Rung::OwnAddress));
        // A customer of Lumen he met twice before, invited at an address for everything: rung 5.
        let mut learned = Learned::default();
        learned.people.insert("priya@customer.example".into(), Ties { name: "Priya Shah".into(), homes: [Home::Company("lumen".into())].into() });
        let pilot = meeting("alex.b@gmail.com", &[("priya@customer.example", "Priya Shah")], "Pilot pricing");
        assert_eq!(decide_with(&pilot, &learned), filed("lumen", Rung::KnownPerson { name: "Priya Shah".into() }));
        // A new outside person at an address for everything, "Intro call": held.
        let intro = meeting("alex.b@gmail.com", &[("dana@newco.example", "Dana Li")], "Intro call");
        assert_eq!(decide_with(&intro, &none), Decision::Held);
        // People from two of his companies: one question, the stronger fact's company first.
        let both = meeting("alex.b@gmail.com", &[("maya@northwind.example", "Maya Chen"), ("tom@lumenlabs.example", "Tom Okafor")], "Pricing review");
        assert_eq!(decide_with(&both, &none), Decision::Two { first: "northwind".into(), second: "lumen".into(), rung: Rung::OwnPeople { name: "Maya Chen".into() } });
        // His dentist, after he once said "Not a company call" for them: stays in his own area.
        learned.people.insert("desk@dentist.example".into(), Ties { name: "Dr. Ruiz".into(), homes: [Home::Personal].into() });
        let dentist = meeting("alex.b@gmail.com", &[("desk@dentist.example", "Dr. Ruiz")], "Checkup");
        assert_eq!(decide_with(&dentist, &learned), Decision::Filed { home: Home::Personal, rung: Rung::PersonalPeople { name: "Dr. Ruiz".into() } });
        // One company: that company, always.
        let one = vec![companies().remove(0)];
        let mine = mine();
        assert_eq!(decide(&intro, &Facts { companies: &one, learned: &none, mine: &mine }), filed("northwind", Rung::OneCompany));
    }

    #[test]
    fn each_rung_decides_in_its_order_and_a_label_beats_everything() {
        let mut learned = Learned::default();
        // Rung 1: his label names Meridian, though every other fact says Northwind.
        let mut m = meeting("alex@northwind.example", &[("maya@northwind.example", "Maya Chen")], "Northwind sync");
        m.labels = vec!["Meridian Group".into()];
        assert_eq!(decide_with(&m, &learned), filed("meridian", Rung::Label));
        // Rung 2: the series met under Lumen last week; it beats his Northwind address.
        m.labels.clear();
        m.series = Some("uid-weekly".into());
        m.starts_at = 10 * WEEK_MS;
        learned.series.insert("uid-weekly".into(), SeriesHome { home: Home::Company("lumen".into()), last: 9 * WEEK_MS, since: None });
        assert_eq!(decide_with(&m, &learned), filed("lumen", Rung::SameMeeting { weekly: true }));
        learned.series.get_mut("uid-weekly").unwrap().last = 5 * WEEK_MS;
        assert_eq!(decide_with(&m, &learned), filed("lumen", Rung::SameMeeting { weekly: false }));
        // Rung 4: no address of his at a company, the organizer is at Meridian's domain.
        let m4 = meeting("alex.b@gmail.com", &[("ceo@meridian.example", "Ana Ortiz"), ("x@gmail.com", "")], "Board prep");
        assert_eq!(decide_with(&m4, &Learned::default()), filed("meridian", Rung::OwnPeople { name: "Ana Ortiz".into() }));
        // Rung 6: only the title says which.
        let m6 = meeting("alex.b@gmail.com", &[("new@agency.example", "Kim")], "Lumen launch plan");
        assert_eq!(decide_with(&m6, &Learned::default()), filed("lumen", Rung::Named));
        // "Lumen" inside another word is not the company's name.
        let m6b = meeting("alex.b@gmail.com", &[("new@agency.example", "Kim")], "Illumenation review");
        assert_eq!(decide_with(&m6b, &Learned::default()), Decision::Held);
    }

    /// His correction survives the calendar replaying older weeks, his rule about a person
    /// survives an old invitation, and a later labeled week never refiles an earlier one.
    #[test]
    fn the_calendars_history_never_overrides_what_he_said() {
        let mine = mine();
        let mut learned = Learned::default();
        let mut week = meeting("alex.b@gmail.com", &[("dana@newco.example", "Dana Li")], "Weekly");
        week.series = Some("uid-weekly".into());
        week.starts_at = 10 * WEEK_MS;
        // He moved this week's call to Lumen; the cached older week carries an Acme label.
        teach(&mut learned, &week, &mine, &Home::Company("lumen".into()), Some(&Home::Company("northwind".into())));
        let mut older = week.clone();
        older.starts_at = 9 * WEEK_MS;
        teach_new(&mut learned, &older, &mine, &Home::Company("northwind".into()));
        assert_eq!(learned.series["uid-weekly"].home, Home::Company("lumen".into()));
        assert_eq!(learned.people["dana@newco.example"].homes, [Home::Company("lumen".into())].into());
        let mut next = week.clone();
        next.starts_at = 11 * WEEK_MS;
        assert_eq!(decide_with(&next, &learned), filed("lumen", Rung::SameMeeting { weekly: true }));
        // A series first known from a later week does not reach back to an earlier one.
        let mut fresh = Learned::default();
        fresh.series.insert("uid-other".into(), SeriesHome { home: Home::Company("lumen".into()), last: 20 * WEEK_MS, since: None });
        let mut earlier = meeting("alex.b@gmail.com", &[("kim@agency.example", "Kim")], "Sync");
        earlier.series = Some("uid-other".into());
        earlier.starts_at = 19 * WEEK_MS;
        assert_eq!(decide_with(&earlier, &fresh), Decision::Held);
    }

    #[test]
    fn copies_of_one_invitation_keep_his_label_and_name_two_companies_when_they_differ() {
        let acme = Decision::Filed { home: Home::Company("northwind".into()), rung: Rung::OwnAddress };
        let label = Decision::Filed { home: Home::Company("lumen".into()), rung: Rung::Label };
        let lumen = Decision::Filed { home: Home::Company("lumen".into()), rung: Rung::OwnAddress };
        assert_eq!(merge_copies(&[&acme, &label]), label);
        assert!(matches!(merge_copies(&[&acme, &lumen]), Decision::Two { .. }));
        assert_eq!(merge_copies(&[&acme, &acme]), acme);
        assert_eq!(merge_copies(&[&Decision::Held, &acme]), acme);
    }

    /// Review rv-20261211T030127Z-9101bd54-076b #3: copies of one invitation whose labels name two
    /// of his companies, in either order, are a two-company call, and a copy that already names two
    /// companies stays one when another copy only has a weaker fact for one of them.
    #[test]
    fn copies_naming_two_companies_stay_a_two_company_call_whatever_their_order() {
        let northwind = Decision::Filed { home: Home::Company("northwind".into()), rung: Rung::Label };
        let lumen = Decision::Filed { home: Home::Company("lumen".into()), rung: Rung::Label };
        for copies in [[&northwind, &lumen], [&lumen, &northwind]] {
            let merged = merge_copies(&copies);
            assert!(matches!(&merged, Decision::Two { rung: Rung::Label, first, second }
                if [first.as_str(), second.as_str()].contains(&"northwind") && [first.as_str(), second.as_str()].contains(&"lumen")), "{merged:?}");
        }
        let two = Decision::Two { first: "northwind".into(), second: "lumen".into(), rung: Rung::OwnPeople { name: "Pat".into() } };
        let weak = Decision::Filed { home: Home::Company("lumen".into()), rung: Rung::Named };
        assert_eq!(merge_copies(&[&two, &weak]), two);
        assert_eq!(merge_copies(&[&weak, &two]), two);
    }

    #[test]
    fn a_public_mail_address_never_counts_as_a_company_domain() {
        let mut cs = companies();
        cs[0].domains.insert("gmail.com".into());
        let m = meeting("alex.b@gmail.com", &[("someone@gmail.com", "Someone")], "Chat");
        let mine = mine();
        assert_eq!(decide(&m, &Facts { companies: &cs, learned: &Learned::default(), mine: &mine }), Decision::Held);
        assert!(domains_in_text("Website: https://www.gmail.com and lumenlabs.example").contains("lumenlabs.example"));
        assert!(!domains_in_text("Website: https://www.gmail.com").contains("gmail.com"));
    }

    #[test]
    fn an_advisor_to_two_companies_stops_deciding_on_them_alone() {
        let mut learned = Learned::default();
        let mine = mine();
        let m = meeting("alex.b@gmail.com", &[("sam@advisor.example", "Sam")], "Catch-up");
        teach(&mut learned, &m, &mine, &Home::Company("northwind".into()), None);
        assert_eq!(decide_with(&m, &learned), filed("northwind", Rung::KnownPerson { name: "Sam".into() }));
        teach(&mut learned, &m, &mine, &Home::Company("lumen".into()), None);
        // Known to both: Sam names both companies, so a weaker rung (a title naming one) never
        // files it outright; it is asked as a two-company call.
        let mut titled = m.clone();
        titled.title = "Lumen planning".into();
        assert!(matches!(decide_with(&titled, &learned), Decision::Two { .. }), "{:?}", decide_with(&titled, &learned));
        // Someone known for one company still decides when Sam is in it too.
        learned.people.insert("priya@customer.example".into(), Ties { name: "Priya".into(), homes: [Home::Company("meridian".into())].into() });
        let both = meeting("alex.b@gmail.com", &[("sam@advisor.example", "Sam"), ("priya@customer.example", "Priya")], "Catch-up");
        assert_eq!(decide_with(&both, &learned), filed("meridian", Rung::KnownPerson { name: "Priya".into() }));
    }

    #[test]
    fn only_certainty_teaches_and_a_move_re_ties_the_people_it_moved() {
        for guess in [Rung::KnownPerson { name: "x".into() }, Rung::Named, Rung::Said { clause: "x".into() }, Rung::OneCompany, Rung::PersonalPeople { name: "x".into() }] {
            assert!(!teaches(&guess), "{guess:?} is a guess and teaches nothing");
        }
        for sure in [Rung::Chose, Rung::Label, Rung::OwnAddress, Rung::OwnPeople { name: "x".into() }, Rung::Answered { phone: true }, Rung::Confirmed, Rung::Moved { from: "x".into() }] {
            assert!(teaches(&sure));
        }
        let mine = mine();
        let mut learned = Learned::default();
        let mut m = meeting("alex.b@gmail.com", &[("dana@newco.example", "Dana Li")], "Intro call");
        m.series = Some("uid-intro".into());
        // He answered Lumen, then moved the call to Northwind.
        teach(&mut learned, &m, &mine, &Home::Company("lumen".into()), None);
        teach(&mut learned, &m, &mine, &Home::Company("northwind".into()), Some(&Home::Company("lumen".into())));
        assert_eq!(learned.people["dana@newco.example"].homes, [Home::Company("northwind".into())].into());
        assert_eq!(learned.series["uid-intro"].home, Home::Company("northwind".into()));
        assert_eq!(decide_with(&m, &learned), filed("northwind", Rung::SameMeeting { weekly: false }));
        // His own address is never learned as a person.
        assert!(!learned.people.contains_key("alex.b@gmail.com"));
        // Not a company call: remembered as personal, but a colleague stays a colleague.
        let colleague = meeting("alex.b@gmail.com", &[("dana@newco.example", "Dana Li"), ("dr@clinic.example", "Dr. Ruiz")], "Lunch");
        teach(&mut learned, &colleague, &mine, &Home::Personal, None);
        assert_eq!(learned.people["dana@newco.example"].homes, [Home::Company("northwind".into())].into());
        assert_eq!(learned.people["dr@clinic.example"].homes, [Home::Personal].into());
    }

    /// Review rv-20261210T234739Z-4587586f-cbc1 #1: with later weeks already in the calendar's
    /// cache, his correction of one week of a recurring series still files every week after it
    /// where he said, sync after sync; the sync's meeting-again record never undoes it.
    #[test]
    fn a_series_correction_survives_every_later_sync_with_future_weeks_cached() {
        let cs = companies();
        let mine = mine();
        let (northwind, lumen) = (Home::Company("northwind".into()), Home::Company("lumen".into()));
        let weeks: BTreeMap<String, Meeting> = (1..=3).map(|w| {
            let mut m = meeting("alex@northwind.example", &[("dana@newco.example", "Dana Li")], "Weekly");
            m.series = Some("uid-weekly".into());
            m.starts_at = w * WEEK_MS;
            if w == 1 {
                m.labels = vec!["Northwind Traders".into()];
            }
            (format!("week{w}"), m)
        }).collect();
        let mut learned = Learned::default();
        let first = decide_calendar(&weeks, &cs, &mine, &mut learned);
        assert!(matches!(&first["week2"], Decision::Filed { home, rung: Rung::SameMeeting { .. } } if *home == northwind), "{:?}", first["week2"]);
        // He moves week 1 to Lumen.
        teach(&mut learned, &weeks["week1"], &mine, &lumen, Some(&northwind));
        for sync in 1..=2 {
            let next = decide_calendar(&weeks, &cs, &mine, &mut learned);
            for week in ["week2", "week3"] {
                assert!(matches!(&next[week], Decision::Filed { home, rung: Rung::SameMeeting { .. } } if *home == lumen),
                    "sync {sync}: {week} = {:?}", next[week]);
            }
        }
        // A label on a later week still never reaches back to an earlier one, sync after sync.
        let later: BTreeMap<String, Meeting> = (1..=3).map(|w| {
            let mut m = meeting("alex.b@gmail.com", &[("kim@agency.example", "Kim")], "Sync");
            m.series = Some("uid-later".into());
            m.starts_at = w * WEEK_MS;
            if w == 3 {
                m.labels = vec!["Lumen Labs".into()];
            }
            (format!("week{w}"), m)
        }).collect();
        let mut learned = Learned::default();
        for _ in 0..2 {
            let decided = decide_calendar(&later, &cs, &mine, &mut learned);
            for week in ["week1", "week2"] {
                assert!(!matches!(decided[week], Decision::Filed { rung: Rung::SameMeeting { .. }, .. }), "{week} = {:?}", decided[week]);
            }
        }
        // Review rv-20261211T030127Z-9101bd54-076b #2: next week in the cache never displaces the
        // series' decision for this week (an earlier Northwind-labeled week, a Lumen attendee now).
        let series: BTreeMap<String, Meeting> = (1..=3).map(|w| {
            let mut m = meeting("alex.b@gmail.com", &[("pat@lumenlabs.example", "Pat")], "Sync");
            m.series = Some("uid-this-week".into());
            m.starts_at = w * WEEK_MS;
            if w == 1 {
                m.labels = vec!["Northwind Traders".into()];
                m.attendees.clear();
                m.organizer = None;
            }
            (format!("week{w}"), m)
        }).collect();
        let mut learned = Learned::default();
        for sync in 1..=2 {
            let decided = decide_calendar(&series, &cs, &mine, &mut learned);
            assert!(matches!(&decided["week2"], Decision::Filed { home, rung: Rung::SameMeeting { .. } } if *home == northwind),
                "sync {sync}: this week = {:?}", decided["week2"]);
        }
    }

    #[test]
    fn every_reason_reads_as_the_round_says_it() {
        let cs = companies();
        let nw = Home::Company("northwind".into());
        let r = |rung: Rung| reason(&rung, &nw, &cs);
        assert_eq!(r(Rung::Chose), "You chose it.");
        assert_eq!(r(Rung::StartedHere), "You started it in this company.");
        assert_eq!(r(Rung::Label), "Your calendar label says Northwind Traders.");
        assert_eq!(r(Rung::SameMeeting { weekly: true }), "Same meeting as last week.");
        assert_eq!(r(Rung::OwnAddress), "The invitation went to your Northwind address.");
        assert_eq!(r(Rung::OwnPeople { name: "Maya Chen".into() }), "Maya Chen from Northwind Traders is in it.");
        assert_eq!(r(Rung::KnownPerson { name: "Priya Shah".into() }), "You have only met Priya Shah for Northwind Traders.");
        assert_eq!(r(Rung::Named), "The invitation names Northwind Traders.");
        assert_eq!(r(Rung::Said { clause: "the call was about a pilot and its price per seat.".into() }), "From what was said: the call was about a pilot and its price per seat.");
        assert_eq!(r(Rung::Answered { phone: true }), "You answered Rich's question on your phone.");
        assert_eq!(r(Rung::Confirmed), "You confirmed Rich's guess.");
        assert_eq!(r(Rung::Moved { from: "Lumen Labs".into() }), "You moved it here from Lumen Labs.");
        let m = meeting("alex.b@gmail.com", &[("dana@newco.example", "Dana Li")], "Intro call");
        assert_eq!(from_now_on(&m, &mine(), &nw, &cs), "From now on, calls with Dana Li go to Northwind Traders.");
    }

    #[test]
    fn rich_files_from_what_was_said_only_when_he_names_one_of_the_companies() {
        let cs = companies();
        assert_eq!(read_guess("{\"company\":\"lumen\",\"clause\":\"The call was about a pilot and its price per seat.\"}", &cs),
            Some(("lumen".into(), "the call was about a pilot and its price per seat".into())));
        assert_eq!(read_guess("{\"company\": null, \"clause\": \"\"}", &cs), None);
        assert_eq!(read_guess("{\"company\":\"globex\"}", &cs), None, "a company he does not have is no answer");
        assert_eq!(read_guess("I think Lumen", &cs), None);
    }

    #[test]
    fn the_question_offers_every_company_or_only_the_two_in_it() {
        let cs = companies();
        let mut call = Call {
            id: "s".into(), title: "Intro call".into(), starts_at: 0, people: vec![Person::new("dana@newco.example", "Dana Li")],
            meeting: None, zone: PathBuf::new(), state: CallState::Held { two: None }, thread: None, turn: None, link: None,
            question: None, learned: None, notes_ready: true, move_failed: None, turns: vec![], failure_pending: false,
        };
        let (text, options, rec) = question(&call, &cs, "2:00 PM");
        assert_eq!(text, "Which company was the 2:00 PM call with Dana Li for?");
        assert_eq!(options.iter().map(|o| o.0.as_str()).collect::<Vec<_>>(), ["Northwind Traders", "Lumen Labs", "Meridian Group", NOT_A_COMPANY]);
        assert_eq!(rec, None, "no answer is recommended when Rich has no recommendation");
        call.state = CallState::Held { two: Some(("lumen".into(), "northwind".into())) };
        let (_, options, rec) = question(&call, &cs, "2:00 PM");
        assert_eq!(options.iter().map(|o| o.0.as_str()).collect::<Vec<_>>(), ["Lumen Labs", "Northwind Traders", NOT_A_COMPANY]);
        assert_eq!(rec, Some(0));
    }

    /// A move takes every recording of the call and its ingest lines, and a move that cannot
    /// finish leaves all of it where it was: never in two places or in none.
    #[test]
    fn a_calls_recordings_move_all_or_none() {
        let base = std::env::temp_dir().join(format!("richos-call-move-{}", std::process::id()));
        drop(std::fs::remove_dir_all(&base));
        let (lumen, northwind) = (base.join("lumen"), base.join("northwind"));
        let session = |zone: &Path, name: &str, id: &str| {
            let dir = zone.join(name);
            std::fs::create_dir_all(&dir).unwrap();
            std::fs::write(dir.join("session.json"), format!("{{\"sessionId\":\"{id}\",\"status\":\"closed\"}}")).unwrap();
            std::fs::write(dir.join("brief.md"), "notes").unwrap();
            dir
        };
        let first = session(&lumen, "01-first", "s1");
        let rejoin = session(&lumen, "02-rejoin", "s2");
        let other = session(&lumen, "03-other", "s3");
        std::fs::write(lumen.join(INGEST), "{\"sessionId\":\"s1\",\"runIndex\":0}\n{\"sessionId\":\"s3\",\"runIndex\":0}\n{\"sessionId\":\"s2\",\"runIndex\":0}\n").unwrap();
        let moved = move_recordings(&[first.clone(), rejoin.clone()], &northwind).unwrap();
        assert_eq!(moved, vec![northwind.join("01-first"), northwind.join("02-rejoin")]);
        assert!(!first.exists() && !rejoin.exists() && other.exists());
        assert_eq!(std::fs::read_to_string(northwind.join("01-first/brief.md")).unwrap(), "notes");
        assert_eq!(std::fs::read_to_string(lumen.join(INGEST)).unwrap(), "{\"sessionId\":\"s3\",\"runIndex\":0}\n");
        assert_eq!(std::fs::read_to_string(northwind.join(INGEST)).unwrap().lines().count(), 2);
        // And back again: the companies are exactly as they were.
        put_back(&moved, &lumen).unwrap();
        assert!(first.exists() && rejoin.exists() && !northwind.join("01-first").exists());
        assert_eq!(std::fs::read_to_string(lumen.join(INGEST)).unwrap().lines().count(), 3);
        // The second recording cannot go (its name is taken there): the first comes back.
        std::fs::create_dir_all(northwind.join("02-rejoin")).unwrap();
        assert!(move_recordings(&[first.clone(), rejoin.clone()], &northwind).is_err());
        assert!(first.exists() && rejoin.exists() && !northwind.join("01-first").exists(), "nothing half moved");
        std::fs::remove_dir_all(&base).unwrap();
    }

    /// Rich's request waits for the app, carries only the arguments the tool takes, and comes
    /// back with what the app did; the company he names resolves by name or the short name.
    /// The notes tool rides the same request: the app answers it, and without that answer Rich is
    /// told nothing was confirmed (a change is said only after its durable write).
    #[test]
    fn a_notes_change_goes_to_the_app_and_is_never_saved_without_its_answer() {
        let root = std::env::temp_dir().join(format!("richos-notes-tool-{}", std::process::id()));
        drop(std::fs::remove_dir_all(&root));
        let tool = crate::brief_changes::TOOL;
        assert!(tool_request(&root, "lumen", "thr_1", tool, serde_json::json!({"action": "correct", "before": "a"}), std::time::Duration::ZERO).is_err());
        assert!(tool_request(&root, "lumen", "thr_1", tool, serde_json::json!({"action": "undo", "change": "c1", "company": "other"}), std::time::Duration::ZERO).is_err());
        let unanswered = tool_request(&root, "lumen", "thr_1", tool, serde_json::json!({"action": "undo", "change": "c1"}), std::time::Duration::ZERO).unwrap();
        assert_eq!(unanswered["status"], "unconfirmed");
        let left = pending_requests(&root);
        assert_eq!(left.len(), 1);
        assert_eq!((left[0].tool.as_str(), left[0].entity_id.as_str(), left[0].thread_id.as_str()), (tool, "lumen", "thr_1"));
        std::fs::remove_dir_all(&root).unwrap();
    }

    #[test]
    fn richs_request_reaches_the_app_and_its_answer_comes_back() {
        let root = std::env::temp_dir().join(format!("richos-call-tool-{}", std::process::id()));
        drop(std::fs::remove_dir_all(&root));
        assert!(tool_request(&root, "lumen", "thr_1", FILE_CALL_TOOL, serde_json::json!({"company": "Northwind", "path": "/x"}), std::time::Duration::ZERO).is_err());
        assert!(tool_request(&root, "lumen", "thr_1", CALL_RULE_TOOL, serde_json::json!({"company": "Northwind"}), std::time::Duration::ZERO).is_err());
        let app = {
            let root = root.clone();
            std::thread::spawn(move || {
                for _ in 0..200 {
                    if let Some(r) = pending_requests(&root).pop() {
                        assert_eq!((r.tool.as_str(), r.entity_id.as_str(), r.thread_id.as_str()), (FILE_CALL_TOOL, "lumen", "thr_1"));
                        answer_request(&root, &r.id, &serde_json::json!({"status": "moved"})).unwrap();
                        return;
                    }
                    std::thread::sleep(std::time::Duration::from_millis(20));
                }
            })
        };
        let result = tool_request(&root, "lumen", "thr_1", FILE_CALL_TOOL, serde_json::json!({"company": "Northwind"}), std::time::Duration::from_secs(5)).unwrap();
        app.join().unwrap();
        assert_eq!(result["status"], "moved");
        assert!(pending_requests(&root).is_empty());
        let cs = companies();
        assert_eq!(named_home("Northwind", &cs), Some(Home::Company("northwind".into())));
        assert_eq!(named_home("lumen labs", &cs), Some(Home::Company("lumen".into())));
        assert_eq!(named_home("Not a company call", &cs), Some(Home::Personal));
        assert_eq!(named_home("Globex", &cs), None);
        std::fs::remove_dir_all(&root).unwrap();
    }

    #[test]
    fn a_companys_one_line_and_its_domains_come_from_its_notes() {
        let md = "# Lumen Labs\n\nLumen Labs builds seat-based analytics for retailers. Founded 2019.\n\nWebsite: https://www.lumenlabs.example/about\nLinkedIn: https://linkedin.com/company/lumen\nNotes in brief.md";
        assert_eq!(one_line(md), "Lumen Labs builds seat-based analytics for retailers.");
        assert_eq!(domains_in_text(md), ["lumenlabs.example".to_string()].into());
        assert_eq!(company_domains(md, "Lumen Labs", &BTreeSet::new()), ["lumenlabs.example".to_string()].into());
    }

    /// Only a domain the company owns: its website line, or one of his own addresses the notes
    /// name. A customer's portal mentioned in the notes is the customer's (review P1 #3).
    #[test]
    fn a_customers_link_in_the_notes_never_makes_its_people_the_companys_own() {
        let md = "# Acme\n\nWebsite: https://acme.example\nBiggest customer: Globex, portal at https://portal.globex.example\nAlex runs it from alex@acme-hq.example.";
        let mine: BTreeSet<String> = ["alex@acme-hq.example".to_string(), "alex@gmail.com".to_string()].into();
        assert_eq!(company_domains(md, "Acme", &mine), ["acme-hq.example".to_string(), "acme.example".to_string()].into());
        let cs = vec![Company { id: "acme".into(), name: "Acme".into(), domains: company_domains(md, "Acme", &mine) }, companies().remove(1)];
        let m = meeting("alex@gmail.com", &[("dana@portal.globex.example", "Dana")], "Quarterly check-in");
        assert_eq!(decide(&m, &Facts { companies: &cs, learned: &Learned::default(), mine: &mine }), Decision::Held);
    }

    /// The recheck's own case (`Customer website: customer.example`), and the shapes onboarding's
    /// free-form notes take for the company's own site, each read the way a person would.
    #[test]
    fn only_a_label_naming_the_companys_own_website_gives_it_a_domain() {
        let md = "# Acme\n\n**Website:** https://acme.example\nCustomer website: customer.example\nGlobex domain: globex.example\nPartner site - https://partner.example\nAcme's homepage: acme.io\nOur site (since 2021): acme.co\nThe customer list mentions shop.example as a domain they bought.\n\n## Websites\n\n- acme-store.example\n- Reseller: reseller.example\n\n## Customers\n\n- bigco.example\n";
        let got = company_domains(md, "Acme", &BTreeSet::new());
        let want: BTreeSet<String> = ["acme.example", "acme.io", "acme.co", "acme-store.example"].iter().map(|d| d.to_string()).collect();
        assert_eq!(got, want);
        let mine: BTreeSet<String> = ["alex@gmail.com".to_string()].into();
        let cs = vec![Company { id: "acme".into(), name: "Acme".into(), domains: got }, companies().remove(1)];
        let m = meeting("alex@gmail.com", &[("dana@customer.example", "Dana")], "Quarterly check-in");
        assert_eq!(decide(&m, &Facts { companies: &cs, learned: &Learned::default(), mine: &mine }), Decision::Held);
    }

    /// Review rv-20261211T014840Z-aec07559-0fae #2: RichOS closed after a held call's notes were
    /// made and before it was filed or asked about; the next launch takes up its filing. A call
    /// already asked about, filed, or still waiting for its notes is left alone.
    #[test]
    fn a_held_call_cut_short_by_a_quit_is_filed_at_the_next_launch() {
        use crate::meeting_notes::{meeting_zone, write_facts, write_state, BriefState, MeetingFacts};
        let corpus = std::env::temp_dir().join(format!("richos-call-resume-{}", std::process::id()));
        drop(std::fs::remove_dir_all(&corpus));
        let zone = meeting_zone(&corpus, None);
        let recording = |name: &str, filing: Filing, state: BriefState| {
            let dir = zone.join(name);
            std::fs::create_dir_all(&dir).unwrap();
            write_facts(&dir, &MeetingFacts { started_at: 1, ended_at: 2, filing: Some(filing), ..Default::default() }).unwrap();
            write_state(&dir, &state).unwrap();
            dir
        };
        let delivered = BriefState { delivered: true, ..Default::default() };
        let failed = BriefState { failure_said: true, ..Default::default() };
        // Notes made, RichOS closed before the call reached the record or before its question.
        let unrecorded = recording("2026-12-11T09-00-00Z--a", Filing::held(None, None), BriefState {filed:true,..Default::default()});
        let unasked = recording("2026-12-11T10-00-00Z--b", Filing::held(Some(("lumen".into(), "northwind".into())), None), delivered.clone());
        let no_notes = recording("2026-12-11T11-00-00Z--c", Filing::held(None, None), failed);
        // Asked already; filed already; notes still to make; filed under a company from the start.
        let asked = recording("2026-12-11T12-00-00Z--d", Filing::held(None, None), delivered.clone());
        let filed = recording("2026-12-11T13-00-00Z--e", Filing::held(None, None), delivered.clone());
        recording("2026-12-11T14-00-00Z--f", Filing::held(None, None), BriefState::default());
        let call = |dir: &Path, state: CallState, question: Option<&str>| Call {
            id: dir.file_name().unwrap().to_string_lossy().into_owned(), title: "Call".into(), starts_at: 1,
            people: vec![], meeting: None, zone: zone.clone(), state, thread: None, turn: None, turns: vec![],
            failure_pending: false, link: None, question: question.map(str::to_string), learned: None,
            notes_ready: true, move_failed: None,
        };
        let mut calls = Calls::default();
        calls.upsert(call(&unasked, CallState::Held { two: Some(("lumen".into(), "northwind".into())) }, None));
        calls.upsert(call(&asked, CallState::Held { two: None }, Some("q-1")));
        calls.upsert(call(&filed, CallState::Filed { home: Home::Personal, rung: Rung::Answered { phone: false } }, None));
        write_calls(&corpus, &calls).unwrap();
        assert_eq!(unfinished_filing(&corpus), vec![(unrecorded, false), (unasked, false), (no_notes, true)]);
        std::fs::remove_dir_all(&corpus).unwrap();
    }

    /// The ingest record moves with the recordings or not at all.
    #[test]
    fn a_move_whose_ingest_record_cannot_move_leaves_the_call_where_it_was() {
        let base = std::env::temp_dir().join(format!("richos-call-ingest-{}", std::process::id()));
        drop(std::fs::remove_dir_all(&base));
        let (from, to) = (base.join("from"), base.join("to"));
        let dir = from.join("01-call");
        std::fs::create_dir_all(&dir).unwrap();
        std::fs::write(dir.join("session.json"), "{\"sessionId\":\"s1\"}").unwrap();
        std::fs::write(from.join(INGEST), "{\"sessionId\":\"s1\"}\n").unwrap();
        std::fs::create_dir_all(to.join(INGEST)).unwrap();   // the destination's record cannot be written
        assert!(move_recordings(std::slice::from_ref(&dir), &to).is_err());
        assert!(dir.join("session.json").is_file() && !to.join("01-call").exists());
        assert_eq!(std::fs::read_to_string(from.join(INGEST)).unwrap(), "{\"sessionId\":\"s1\"}\n");
        std::fs::remove_dir_all(&base).unwrap();
    }
}
