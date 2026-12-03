//! While the speaker continues, keep at most one provider call in flight.
//! An older draft is eligible only after comparison with the finished input.
use super::{automatic, continuation};
use std::collections::VecDeque;
use std::sync::{
    Arc, Condvar, Mutex,
    atomic::{AtomicBool, Ordering},
    mpsc::{self, RecvTimeoutError},
};
use std::thread::{self, JoinHandle};
use std::time::{Duration, Instant};

#[derive(Default)]
struct Progress {
    attempts: u32,
    cloud_results: u32,
    advanced: bool,
    failed: bool,
    active: Option<String>,
    finished: bool,
    results: VecDeque<(String, automatic::Revision)>,
}

// Only finite reasons and counters leave the worker. In particular, attempts
// include local checks and must not be interpreted as billed requests.
#[derive(serde::Serialize)]
pub(super) struct Evidence {
    pub reason: &'static str,
    attempts: u32,
    cloud_results: u32,
    advanced: bool,
    rejected: u32,
    in_flight: bool,
}

impl Evidence {
    pub fn disabled() -> Self {
        Self { reason: "not_started", attempts: 0, cloud_results: 0, advanced: false, rejected: 0, in_flight: false }
    }
}

fn ready_to_prepare(input: &str) -> bool {
    let words: Vec<_> = input.split_whitespace().take(18).collect();
    words.len() >= 10
        || (words.len() >= 8
            && (words.iter().any(|w| {
                w.bytes().any(|b| b.is_ascii_digit()) || w.chars().skip(1).any(char::is_uppercase)
            }) || ["sorry", "scratch", "actually", "instead"]
                .iter()
                .any(|cue| {
                    words.iter().any(|w| {
                        w.trim_matches(|c: char| !c.is_alphabetic())
                            .eq_ignore_ascii_case(cue)
                    })
                })))
}

// The next word may replace something before the pause. Check the spoken
// boundary even if the partial edit dropped the cue or supplied a full stop.
fn pending_correction(input: &str) -> bool {
    let mut words = input
        .rsplit(|c: char| !c.is_alphanumeric() && c != '\'')
        .filter(|word| !word.is_empty())
        .take(2)
        .map(str::to_ascii_lowercase);
    let last = words.next();
    let before = words.next();
    matches!(
        (before.as_deref(), last.as_deref()),
        (_, Some("sorry" | "no" | "actually" | "wait" | "correction"))
            | (Some("i"), Some("mean" | "meant"))
            | (Some("make"), Some("it"))
            | (Some("or"), Some("rather"))
    )
}

// The apparent cue can be an ordinary part of a clause. Only relax the
// pause check when the final text continues that exact phrase and the edit
// kept its last word. The normal alignment and tail checks still apply.
fn ordinary_continuation(input: &str, revision: &str, original: &str) -> bool {
    let Some(tail) = original.strip_prefix(input).and_then(|s| s.strip_prefix(' ')) else {
        return false;
    };
    let mut previous = input.split_whitespace().rev();
    let last = previous.next().unwrap_or_default();
    if revision.trim_end_matches(['.', ',', ' ']).split_whitespace().next_back() != Some(last) {
        return false;
    }
    let before = previous.next().unwrap_or_default();
    let next = tail.split_whitespace().next().unwrap_or_default();
    ordinary_phrase(before, last, next)
}

fn ordinary_phrase(before: &str, last: &str, next: &str) -> bool {
    matches!((before, last, next),
        ("say" | "said" | "saying", "no", "to")
        | (_, "wait", "for" | "until")
        | ("am" | "is" | "was" | "very" | "really" | "so" | "I'm" | "i'm", "sorry", "about" | "for" | "that")
        | (_, "actually", "and" | "but"))
}

// A correction may begin entirely after the prepared input, or straddle
// the cut. Check the proposed output of every join, without turning a
// possible cue into an instruction to delete words locally.
fn unresolved_join(text: &str) -> bool {
    if richos_core::writing::contains_retraction(text) {
        return true;
    }
    let lower = text.to_ascii_lowercase();
    let mut previous = "";
    let mut words = lower.split(|c: char| !c.is_alphanumeric() && c != '\'')
        .filter(|s| !s.is_empty()).peekable();
    while let Some(word) = words.next() {
        if matches!((previous, word), ("make", "it") | ("i", "mean"))
            || (matches!(word, "no" | "sorry" | "actually" | "wait" | "correction")
                && !ordinary_phrase(previous, word, words.peek().copied().unwrap_or_default()))
        {
            return true;
        }
        previous = word;
    }
    false
}

fn complete(input: &str, revision: &str, original: &str) -> Option<String> {
    if super::aligned_tail::same_speech(input, original) {
        let edit = revision.trim_end();
        if original.ends_with('?') && !edit.ends_with('?') && !edit.contains('\n') {
            return Some(format!("{}?", edit.trim_end_matches(['.', '!'])));
        }
        return Some(revision.into());
    }
    if (pending_correction(input) && !ordinary_continuation(input, revision, original))
        || richos_core::writing::model_proposal::needs_full_edit(original)
    {
        return None;
    }
    continuation::complete(input, revision, original)
        .or_else(|| super::sentence_reuse::complete(input, revision, original))
        .or_else(|| super::aligned_tail::complete(input, revision, original))
        // A fluent suffix may just supply the missing replacement value.
        // If the joined result still says the correction, edit the full input.
        .filter(|joined| !unresolved_join(joined))
}

// Give a newly completed short utterance one earlier opportunity. A local
// result costs no provider turn. Never start concurrent edits or relax the
// final comparison. The ordinary six-second interval still applies thereafter.
fn due(elapsed: Duration, advanced: bool, input: &str) -> bool {
    elapsed >= Duration::from_secs(6)
        || (!advanced && elapsed >= Duration::from_secs(3)
            && input.len() <= 600 && input.split_whitespace().count() <= 100
            && input.trim_end().ends_with(['.', '?', '!']) && !pending_correction(input))
}

pub(super) struct Early {
    progress: Arc<(Mutex<Progress>, Condvar)>,
    stop: Arc<AtomicBool>,
    worker: Option<JoinHandle<()>>,
}

impl Early {
    pub fn start(
        revise: impl Fn(&str, &AtomicBool) -> Option<automatic::Revision> + Send + 'static,
    ) -> Option<(Self, mpsc::SyncSender<String>)> {
        let (feed, drafts) = mpsc::sync_channel::<String>(16);
        let progress = Arc::new((Mutex::new(Progress::default()), Condvar::new()));
        let stop = Arc::new(AtomicBool::new(false));
        let flag = stop.clone();
        let worker_progress = progress.clone();
        let worker = thread::Builder::new()
            .name("dictation-early-cleanup".into())
            .spawn(move || {
                let mut last_provider = None;
                let mut advanced = false;
                let mut latest = None;
                while !flag.load(Ordering::Acquire) {
                    match drafts.recv_timeout(Duration::from_millis(40)) {
                        Ok(input) => latest = Some(drafts.try_iter().last().unwrap_or(input)),
                        Err(RecvTimeoutError::Disconnected) => break,
                        Err(RecvTimeoutError::Timeout) => {}
                    }
                    if last_provider.is_some_and(|t: Instant| latest.as_deref().is_none_or(|input| !due(t.elapsed(), advanced, input)))
                    {
                        continue;
                    }
                    let Some(input) = latest.take() else {
                        continue;
                    };
                    if !ready_to_prepare(&input) {
                        continue;
                    }
                    let (lock, changed) = &*worker_progress;
                    {
                        let mut pending = lock.lock().unwrap_or_else(|p| p.into_inner());
                        if pending.finished {
                            break;
                        }
                        if pending.results.iter().any(|(previous, _)| previous == &input) {
                            continue;
                        }
                        pending.attempts += 1;
                        pending.active = Some(input.clone());
                    }
                    let began = Instant::now();
                    let result = revise(&input, &flag).filter(|r| r.provider_failure.is_none());
                    let mut pending = lock.lock().unwrap_or_else(|p| p.into_inner());
                    pending.active = None;
                    changed.notify_all();
                    let Some(revision) = result else {
                        pending.failed = true;
                        break;
                    };
                    // Local formatting consumes no subscription turn. A later
                    // partial can start a provider request as soon as it needs one.
                    if !revision.on_device {
                        pending.cloud_results += 1;
                        advanced |= last_provider.is_some_and(|t| began.duration_since(t) < Duration::from_secs(6));
                        pending.advanced = advanced;
                        last_provider = Some(began);
                    }
                    if pending.results.len() == 3 {
                        pending.results.pop_front();
                    }
                    pending.results.push_back((input, revision));
                    if pending.finished {
                        break;
                    }
                }
            })
            .ok()?;
        Some((
            Self {
                progress,
                stop,
                worker: Some(worker),
            },
            feed,
        ))
    }

    #[cfg(test)]
    fn resolve(
        self,
        original: &str,
        canceled: &AtomicBool,
        deadline: Instant,
    ) -> Option<automatic::Revision> {
        self.resolve_observed(original, canceled, deadline, &mut Evidence::disabled())
    }

    pub fn resolve_observed(
        self,
        original: &str,
        canceled: &AtomicBool,
        deadline: Instant,
        evidence: &mut Evidence,
    ) -> Option<automatic::Revision> {
        // Stop scheduling partials. A request that already covers the ending can
        // complete under the final request's original deadline.
        let (lock, changed) = &*self.progress;
        let mut progress = lock.lock().unwrap_or_else(|p| p.into_inner());
        progress.finished = true;
        changed.notify_all();
        let mut wait_until = None;
        evidence.in_flight = progress.active.is_some();
        evidence.reason = "no_candidate";
        loop {
            evidence.attempts = progress.attempts;
            evidence.cloud_results = progress.cloud_results;
            evidence.advanced = progress.advanced;
            if progress.failed { evidence.reason = "preparation_failed"; }
            while let Some((input, mut revision)) = progress.results.pop_back() {
                if let Some(text) = complete(&input, &revision.text, original) {
                    evidence.reason = if super::aligned_tail::same_speech(&input, original) {
                        "matching_draft"
                    } else {
                        "verified_join"
                    };
                    revision.text = text;
                    return Some(revision);
                }
                evidence.rejected += 1;
                evidence.reason = "unsafe_join";
            }
            let input = progress.active.as_deref()?;
            let until = *wait_until.get_or_insert_with(|| {
                if super::aligned_tail::same_speech(input, original) {
                    deadline
                } else if complete(input, input, original).is_some() {
                    // This partial already covers the final words or has a verified
                    // continuation. Leave half of the remaining budget for a new
                    // edit if the provider rewrites the candidate alignment.
                    let now = Instant::now();
                    now + deadline.saturating_duration_since(now) / 2
                } else {
                    evidence.reason = "superseded";
                    Instant::now()
                }
            });
            if canceled.load(Ordering::Acquire) {
                evidence.reason = "canceled";
                return None;
            }
            let Some(left) = until.checked_duration_since(Instant::now()) else {
                if evidence.reason != "superseded" { evidence.reason = "wait_expired"; }
                return None;
            };
            progress = changed
                .wait_timeout(progress, left.min(Duration::from_millis(40)))
                .unwrap_or_else(|p| p.into_inner())
                .0;
        }
    }

    fn cancel(&mut self) {
        self.stop.store(true, Ordering::Release);
        if let Some(worker) = self.worker.take() {
            worker.join().ok();
        }
    }
}

impl Drop for Early {
    fn drop(&mut self) {
        self.cancel();
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn only_one_finished_short_draft_can_advance_the_normal_interval() {
        let short = "Please send the final version of the report to the team.";
        assert!(!due(Duration::from_millis(2999),false,short));
        assert!(due(Duration::from_secs(3),false,short));
        assert!(!due(Duration::from_secs(3),true,short));
        assert!(due(Duration::from_secs(6),true,short));
        for input in [short.trim_end_matches('.'),"Thursday, I mean.",&short.repeat(12)] {
            assert!(!due(Duration::from_secs(4),false,input));
        }
    }

    #[test]
    fn every_boundary_around_a_late_correction_keeps_only_the_settled_value() {
        for (whole, old, new) in [
            ("We need 3 laptops for the new hires in the office, make it 4.", "3", "4"),
            ("Please order twelve chairs for the conference room next week. Make it fourteen.", "twelve", "fourteen"),
            ("Meet me on Thursday at the office for the review, I mean Friday.", "Thursday", "Friday"),
            ("Meet me on Thursday at the office for the review, sorry, Friday.", "Thursday", "Friday"),
            ("Set the timer for 20 minutes for the pasta, no, 25 minutes.", "20", "25"),
            ("We meet on Tuesday in the office beside the park, or rather Wednesday.", "Tuesday", "Wednesday"),
        ] {
            for (end, _) in whole.match_indices(' ') {
                let partial = &whole[..end];
                for edit in [partial.to_owned(), format!("{}.", partial.trim_end_matches([',', '.']))] {
                    if let Some(joined) = complete(partial, &edit, whole) {
                        assert!(!joined.contains(old) && joined.contains(new),
                            "unsafe join at {partial:?} with {edit:?} produced {joined:?}");
                    }
                }
            }
        }
    }

    #[test]
    fn ordinary_continuations_after_a_pause_can_still_reuse_the_edit() {
        for (prefix, tail) in [
            ("The new design in the lobby looks great actually", " and the team agrees with it."),
            ("I really have to say no", " to the offer from the team."),
            ("We told the team that we would wait", " for the rest of the group."),
            ("Please tell the team that I am sorry", " about the delay this morning."),
        ] {
            let final_text = format!("{prefix}{tail}");
            assert_eq!(complete(prefix, prefix, &final_text).as_deref(), Some(final_text.as_str()), "{prefix}");
        }
    }

    #[test]
    fn a_late_correction_cannot_be_appended_to_a_prepared_sentence() {
        let draft = "Meet me on Thursday at the office for the quarterly review.";
        for tail in ["Change that to Friday.", "Never mind, meet me on Monday."] {
            assert!(complete(draft, draft, &format!("{draft} {tail}")).is_none());
        }
    }

    #[test]
    fn a_pause_after_a_correction_cue_requires_the_complete_draft() {
        for (partial, rest) in [
            ("Meet me on Thursday at the office for the review, I mean", " Friday."),
            ("Meet me on Thursday at the office for the quarterly review. I mean", " Friday."),
            ("Meet me on Thursday at the office for the review, sorry", ", Friday."),
            ("We need 3 laptops for the new hires in the office, make it", " 4."),
            ("Set the timer for 20 minutes for the pasta, no", ", 25 minutes."),
            ("Please reserve the larger room for the afternoon. Sorry,", " the smaller room."),
        ] {
            for edit in [partial.to_owned(), format!("{partial}.")] {
                assert!(complete(partial, &edit, &format!("{partial}{rest}")).is_none(),
                    "unsafe reuse of {edit:?} before {rest:?}");
            }
        }
        let whole = "I am sorry, but the office is closed.";
        assert_eq!(complete(whole, whole, whole).as_deref(), Some(whole));
    }

    #[test]
    fn a_partial_ending_mid_correction_cannot_leave_both_values_in_the_result() {
        let draft = "Set the timer for 20 minutes, actually make it";
        let original = format!("{draft} 25.");
        assert!(complete(draft, draft, &original).is_none());
        assert!(complete(draft, &format!("{draft}."), &original).is_none());
        let draft = "Let us book red, no wait, blue for the first meeting and";
        let edited = "Let us book blue for the first meeting and";
        let tail = " bring the reports.";
        assert_eq!(
            complete(draft, edited, &format!("{draft}{tail}")),
            Some(format!("{edited}{tail}"))
        );
    }

    #[test]
    fn a_local_draft_allows_the_next_cloud_candidate_without_throttling() {
        let first = "We have 40 seats available for our visitors today.";
        let second = "We have 40 seats available for our visitors today. Actually make that 30.";
        let (seen, ready) = mpsc::channel();
        let (go, permit) = mpsc::channel();
        let (mut early, feed) = Early::start(move |s, _| {
            let local = s == first;
            if local {
                seen.send(()).unwrap();
                permit.recv().unwrap();
            }
            Some(automatic::Revision {
                request: s.into(),
                text: s.into(),
                on_device: local,
                used_formatter: false,
                used_codex: !local,
                reused_quota_rejection: false,
                used_fable: false,
                context_ms: None,
                spelling_hints: None,
                locally_corrected: false,
                memory_ready: false,
                document_context: false,
                provider_failure: None,
                provider_ms: Some(0),
            })
        })
        .unwrap();
        feed.send(first.into()).unwrap();
        ready.recv().unwrap();
        feed.send(second.into()).unwrap();
        drop(feed);
        go.send(()).unwrap();
        early.worker.take().unwrap().join().unwrap();
        let mut evidence = Evidence::disabled();
        let result = early
            .resolve_observed(second, &AtomicBool::new(false), Instant::now(), &mut evidence)
            .unwrap();
        assert_eq!(evidence.reason, "matching_draft");
        assert_eq!((evidence.attempts, evidence.cloud_results), (2, 1));
        assert!(!serde_json::to_string(&evidence).unwrap().contains("seats"));
        assert_eq!(result.request, second);
        assert!(result.used_codex);
    }

    #[test]
    fn finish_joins_the_matching_request_that_has_already_started() {
        let input = "We have 42 packages ready for shipping today.";
        let (began, started) = mpsc::channel();
        let (release, held) = mpsc::channel();
        let (early, feed) = Early::start(move |s, _| {
            began.send(()).unwrap();
            held.recv().unwrap();
            Some(automatic::Revision {
                request: "pending".into(),
                text: s.into(),
                on_device: false,
                used_formatter: false,
                used_codex: false,
                reused_quota_rejection: false,
                used_fable: false,
                context_ms: None,
                spelling_hints: None,
                locally_corrected: false,
                memory_ready: false,
                document_context: false,
                provider_failure: None,
                provider_ms: Some(1),
            })
        })
        .unwrap();
        feed.send(input.into()).unwrap();
        started.recv().unwrap();
        let watch = early.progress.clone();
        let owner = thread::spawn(move || {
            early.resolve(
                input,
                &AtomicBool::new(false),
                Instant::now() + richos_core::writing::DEADLINE,
            )
        });
        let (lock, changed) = &*watch;
        let guard = changed
            .wait_while(lock.lock().unwrap(), |s| !s.finished)
            .unwrap();
        drop(guard);
        release.send(()).unwrap();
        assert_eq!(owner.join().unwrap().unwrap().request, "pending");
    }

    #[test]
    fn uses_the_completed_request_only_for_the_matching_recording() {
        let partial = "Please let the team know that the prototype will be ready for the next review on day 18.";
        for (rest, expected) in [
            (" Make that 20.", Some("Ready on day 20.")),
            (" Send it to Lee.", None),
        ] {
            let (mut early, feed) = Early::start(|_, _| {
                Some(automatic::Revision {
                    request: "one".into(),
                    on_device: false,
                    used_formatter: false,
                    used_codex: false,
                reused_quota_rejection: false,
                used_fable: false,
                    text: "Ready on day 18.".into(),
                    context_ms: None,
                    spelling_hints: None,
                    locally_corrected: false,
                    memory_ready: false,
                    document_context: false,
                    provider_failure: None,
                    provider_ms: Some(1),
                })
            })
            .unwrap();
            feed.send(partial.into()).unwrap();
            drop(feed);
            early.worker.take().unwrap().join().unwrap();
            let result = early.resolve(
                &format!("{partial}{rest}"),
                &AtomicBool::new(false),
                Instant::now(),
            );
            assert_eq!(result.as_ref().map(|r| r.text.as_str()), expected);
        }
    }
}
