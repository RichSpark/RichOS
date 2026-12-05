//! One optional revision inside the final dictation worker. The IPC reader
//! delivers results directly so Cancel and shutdown can join that worker.
use super::{insert, store, Hub, ToolMessage};
use richos_core::writing::{self, Failure, Mode};
use serde_json::{json, Value};
use std::{
    path::Path,
    sync::{
        atomic::{AtomicBool, Ordering},
        mpsc::{self, RecvTimeoutError, Sender},
        Mutex,
    },
    time::{Duration, Instant},
};

pub(super) type Replies = Mutex<Option<Pending>>;

#[derive(Debug, PartialEq, Eq)]
pub(super) struct Revision {
    pub request: String,
    pub on_device: bool,
    pub used_formatter: bool,
    pub used_codex: bool,
    pub used_fable: bool,
    pub reused_quota_rejection: bool,
    pub text: String,
    pub context_ms: Option<u64>,
    pub spelling_hints: Option<u64>,
    pub locally_corrected: bool,
    pub memory_ready: bool,
    pub document_context: bool,
    pub provider_failure: Option<Failure>,
    pub provider_ms: Option<u64>,
}

pub(super) struct Pending {
    client: u64,
    id: String,
    answer: Sender<Result<Revision, Failure>>,
}

pub(super) fn reply(replies: &Replies, client: u64, id: &str, payload: &Value) {
    let mut pending = replies.lock().unwrap_or_else(|p| p.into_inner());
    if pending
        .as_ref()
        .is_none_or(|entry| entry.client != client || entry.id != id)
    {
        return;
    }
    let result = match payload["text"].as_str() {
        Some(text) => Ok(Revision {
            request: id.to_owned(),
            on_device: payload["onDevice"].as_bool().unwrap_or(false),
            used_codex: payload["usedCodex"].as_bool().unwrap_or(false),
            used_fable: payload["usedFable"].as_bool().unwrap_or(false),
            reused_quota_rejection: payload["reusedQuotaRejection"].as_bool().unwrap_or(false),
            used_formatter: payload["usedFormatter"].as_bool().unwrap_or(false),
            text: text.to_owned(),
            context_ms: payload["contextMs"].as_u64(),
            spelling_hints: payload["spellingHints"].as_u64(),
            locally_corrected: payload["locallyCorrected"].as_bool().unwrap_or(false),
            memory_ready: payload["memoryReady"].as_bool().unwrap_or(false),
            document_context: payload["documentContext"].as_bool().unwrap_or(false),
            provider_failure: serde_json::from_value(payload["reason"].clone()).ok(),
            provider_ms: payload["readyToResultMs"].as_u64(),
        }),
        None => Err(serde_json::from_value(payload["reason"].clone()).unwrap_or(Failure::Invalid)),
    };
    if let Some(entry) = pending.take() {
        entry.answer.send(result).ok();
    }
}

pub(super) struct Cleanup<'a> {
    pub hub: &'a Hub,
    pub client: Option<u64>,
    pub replies: &'a Replies,
    pub consent: &'a store::WritingConsent,
    pub capture_seq: u64,
    pub company: Option<&'a str>,
    pub richos_target: bool,
    pub during_capture: bool,
}

impl Cleanup<'_> {
    pub fn revise(
        &self,
        original: &str,
        data_dir: &Path,
        stop: &AtomicBool,
        destination: &insert::Destination,
    ) -> Result<Revision, Failure> {
        self.revise_before(original, data_dir, stop, destination, Instant::now() + writing::DEADLINE)
    }

    pub fn revise_before(&self, original: &str, data_dir: &Path, stop: &AtomicBool,
        destination: &insert::Destination, deadline: Instant) -> Result<Revision, Failure> {
        writing::validate(Mode::Cleanup, original, "")?;
        self.request(original, None, data_dir, stop, destination, deadline)
    }

    pub fn confirm(
        &self, original: &str, mut revision: Revision, data_dir: &Path,
        stop: &AtomicBool, destination: &insert::Destination,
    ) -> Option<Revision> {
        let confirmed = self.request(original, Some(&revision), data_dir, stop, destination, Instant::now() + Duration::from_millis(250)).ok()?;
        revision.text = confirmed.text;
        revision.locally_corrected |= confirmed.locally_corrected;
        revision.memory_ready |= confirmed.memory_ready;
        revision.document_context |= confirmed.document_context;
        if let Some(ms) = confirmed.context_ms {
            revision.context_ms = Some(revision.context_ms.unwrap_or(0).saturating_add(ms));
        }
        Some(revision)
    }

    fn request(&self, original: &str, prepared: Option<&Revision>, data_dir: &Path, stop: &AtomicBool,
        destination: &insert::Destination, deadline: Instant) -> Result<Revision, Failure> {
        if Instant::now() >= deadline { return Err(Failure::Timeout); }
        let client = self.client.ok_or(Failure::Unavailable)?;
        if stop.load(Ordering::Acquire) || !self.still_allowed(data_dir) {
            return Err(Failure::Canceled);
        }
        let id = richos_core::cleaner::capture_id();
        let document = if !self.richos_target && self.company.is_none() { destination.local_document() } else { None };
        let (answer, response) = mpsc::channel();
        *self.replies.lock().unwrap_or_else(|p| p.into_inner()) = Some(Pending {
            client,
            id: id.clone(),
            answer,
        });
        let sent = self.hub.send_to(
            client,
            &ToolMessage::Writing {
                id: id.clone(),
                action: if prepared.is_some() { "automatic-confirm" } else { "automatic" }.into(),
                payload: json!({
                    "dataDir": data_dir, "account": self.consent.account,
                    "destination": self.consent.destination, "original": original,
                    "company": self.company, "richosTarget": self.richos_target,
                    "document": document,
                    "captureSeq": self.capture_seq, "duringCapture": self.during_capture,
                    "preparedId": prepared.map(|r| &r.request), "proposal": prepared.map(|r| &r.text),
                    "budgetMs": deadline.saturating_duration_since(Instant::now()).as_millis(),
                }),
            },
        );
        let result = if sent {
            loop {
                if stop.load(Ordering::Acquire) {
                    break Err(Failure::Canceled);
                }
                let Some(left) = deadline.checked_duration_since(Instant::now()) else {
                    break Err(Failure::Timeout);
                };
                match response.recv_timeout(left.min(Duration::from_millis(40))) {
                    Ok(result) => break result,
                    Err(RecvTimeoutError::Disconnected) => break Err(Failure::Unavailable),
                    Err(RecvTimeoutError::Timeout) => {}
                }
            }
        } else {
            Err(Failure::Unavailable)
        };
        self.replies
            .lock()
            .unwrap_or_else(|p| p.into_inner())
            .take();
        if matches!(result, Err(Failure::Canceled | Failure::Timeout)) {
            self.hub.send_to(
                client,
                &ToolMessage::Writing {
                    id,
                    action: "cancel".into(),
                    payload: json!({}),
                },
            );
        }
        if !self.still_allowed(data_dir) {
            return Err(Failure::Canceled);
        }
        result
    }

    pub(super) fn still_allowed(&self, data_dir: &Path) -> bool {
        store::read(data_dir).is_ok_and(|settings| {
            settings.on && settings.automatic_cleanup_consent.as_ref() == Some(self.consent)
                && (!self.during_capture || settings.cleanup_during_capture)
        })
    }
}

pub(super) fn only_fillers(text: &str) -> bool {
    !text.is_empty()
        && text.split_whitespace().all(|word| {
            let word = word.trim_matches(|ch: char| !ch.is_alphanumeric());
            matches!(
                word,
                "um" | "Um" | "umm" | "Umm" | "uh" | "Uh" | "uhh" | "Uhh" | "erm" | "Erm"
            )
        })
}

pub(super) fn usable(text: &str) -> bool {
    !text.trim().is_empty()
        && text.chars().count() <= writing::MAX_CHARACTERS
        && !text
            .chars()
            .any(|ch| (ch.is_control() && ch != '\n') || matches!(ch, '\u{2028}' | '\u{2029}'))
}

pub(super) fn for_delivery(text: String, supports_multiline: impl FnOnce() -> bool) -> Result<String, Failure> {
    if !usable(&text) {
        return Err(Failure::Invalid);
    }
    if text.contains('\n') && !supports_multiline() {
        return Ok(text.lines().map(str::trim).filter(|line| !line.is_empty()).collect::<Vec<_>>().join(" "));
    }
    Ok(text)
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn a_single_line_field_keeps_the_cleaned_words_without_paragraph_breaks() {
        let revised = "Hello,\n\nThanks for writing.\n1. First item.\n2. Second item.";
        assert_eq!(for_delivery(revised.into(), || true).unwrap(), revised);
        assert_eq!(for_delivery(revised.into(), || false).unwrap(),
            "Hello, Thanks for writing. 1. First item. 2. Second item.");
        assert_eq!(for_delivery("word\u{000d}".into(), || true), Err(Failure::Invalid));
        assert_eq!(for_delivery("Hello.".into(), || panic!("single-line revision needs no AX query")).unwrap(), "Hello.");
    }

    #[test]
    fn only_unambiguous_filler_only_transcripts_skip_the_provider() {
        assert!(only_fillers("Um, uh."));
        assert!(!only_fillers("Uh, yes."));
        assert!(!only_fillers("UH"));
        assert!(!only_fillers("um2"));
        assert!(!only_fillers("Mm-hmm."));
    }

    #[test]
    fn only_the_owner_of_the_current_operation_can_publish_a_revision() {
        let (answer, response) = mpsc::channel();
        let replies = Mutex::new(Some(Pending {
            client: 1,
            id: "live".into(),
            answer,
        }));
        reply(&replies, 2, "live", &json!({"text": "Other connection"}));
        reply(&replies, 1, "old", &json!({"text": "Canceled operation"}));
        assert!(matches!(
            response.try_recv(),
            Err(mpsc::TryRecvError::Empty)
        ));
        reply(&replies, 1, "live", &json!({"text": "Current revision"}));
        assert_eq!(
            response.try_recv().unwrap().unwrap().text,
            "Current revision"
        );
        assert!(replies.lock().unwrap().is_none());
    }
}
