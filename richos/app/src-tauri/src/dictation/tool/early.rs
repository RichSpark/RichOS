//! While the speaker continues, keep at most one provider call in flight.
//! An older draft is eligible only after comparison with the finished input.
use super::{automatic, continuation};
use std::collections::VecDeque;
use std::sync::{
    Arc, Mutex,
    atomic::{AtomicBool, Ordering},
    mpsc::{self, RecvTimeoutError},
};
use std::thread::{self, JoinHandle};
use std::time::{Duration, Instant};

pub(super) struct Early {
    results: Arc<Mutex<VecDeque<(String, automatic::Revision)>>>,
    stop: Arc<AtomicBool>,
    worker: Option<JoinHandle<()>>,
}

impl Early {
    pub fn start(
        revise: impl Fn(&str, &AtomicBool) -> Option<automatic::Revision> + Send + 'static,
    ) -> Option<(Self, mpsc::SyncSender<String>)> {
        let (feed, drafts) = mpsc::sync_channel::<String>(16);
        let results = Arc::new(Mutex::new(VecDeque::with_capacity(3)));
        let stop = Arc::new(AtomicBool::new(false));
        let flag = stop.clone();
        let cache = results.clone();
        let worker = thread::Builder::new()
            .name("dictation-early-cleanup".into())
            .spawn(move || {
                let mut last_call = None;
                let mut latest = None;
                while !flag.load(Ordering::Acquire) {
                    match drafts.recv_timeout(Duration::from_millis(40)) {
                        Ok(input) => latest = Some(drafts.try_iter().last().unwrap_or(input)),
                        Err(RecvTimeoutError::Disconnected) => break,
                        Err(RecvTimeoutError::Timeout) => {}
                    }
                    if last_call.is_some_and(|t: Instant| t.elapsed() < Duration::from_secs(6)) {
                        continue;
                    }
                    let Some(input) = latest.take() else {
                        continue;
                    };
                    if input.split_whitespace().count() < 18 {
                        continue;
                    }
                    last_call = Some(Instant::now());
                    let Some(revision) = revise(&input, &flag) else {
                        break;
                    };
                    if revision.provider_failure.is_some() {
                        break;
                    }
                    let mut completed = cache.lock().unwrap_or_else(|p| p.into_inner());
                    if completed.len() == 3 {
                        completed.pop_front();
                    }
                    completed.push_back((input, revision));
                }
            })
            .ok()?;
        Some((
            Self {
                results,
                stop,
                worker: Some(worker),
            },
            feed,
        ))
    }

    pub fn resolve(mut self, original: &str) -> Option<automatic::Revision> {
        self.cancel();
        let mut results = self.results.lock().unwrap_or_else(|p| p.into_inner());
        while let Some((input, mut revision)) = results.pop_back() {
            if let Some(text) = continuation::complete(&input, &revision.text, original)
                .or_else(|| super::sentence_reuse::complete(&input, &revision.text, original)) {
                revision.text = text;
                return Some(revision);
            }
        }
        None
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
    fn uses_the_completed_request_only_for_the_matching_recording() {
        let partial = "Please let the team know that the prototype will be ready for the next review on day 18.";
        for (rest, expected) in [
            (" Make that 20.", Some("Ready on day 20.")),
            (" Send it to Lee.", None),
        ] {
            let (mut early, feed) = Early::start(|_, _| {
                Some(automatic::Revision {
                    request: "one".into(),
                        on_device: false, used_formatter: false, used_codex: false,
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
            let result = early.resolve(&format!("{partial}{rest}"));
            assert_eq!(result.as_ref().map(|r| r.text.as_str()), expected);
        }
    }
}
