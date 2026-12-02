//! Local streaming recognition through the bundled capture companion. The
//! existing recording remains authoritative if the helper misses any samples.
use serde::Deserialize;
use std::{
    io::{BufRead, BufReader, Read, Write},
    process::{Child, Command, Stdio},
    sync::{
        Arc, OnceLock,
        atomic::{AtomicBool, Ordering},
        mpsc::{self, Receiver, SyncSender},
    },
    thread::{self, JoinHandle},
    time::{Duration, Instant},
};

fn companion(action: &str) -> Option<Command> {
    if !cfg!(target_arch = "aarch64") {
        return None;
    }
    let mut cmd = Command::new(crate::meetings::companion_path()?);
    cmd.arg(action)
        .env("OS_ACTIVITY_MODE", "disable")
        .stderr(Stdio::null());
    Some(cmd)
}

#[derive(Default)]
pub struct Models {
    standby: Option<(Stream, SyncSender<Vec<f32>>)>,
    retry_at: Option<Instant>,
}

impl Models {
    pub fn prepare(&mut self) {
        if let Some((stream, _)) = self.standby.as_mut() {
            if matches!(stream.child.try_wait(), Ok(None)) {
                return;
            }
            self.standby.take();
            self.retry_at = Some(Instant::now() + Duration::from_secs(60));
        }
        if self.retry_at.is_some_and(|at| at > Instant::now()) {
            return;
        }
        self.standby = companion("dictation-stream").and_then(|mut command| {
            command.arg("--standby");
            Stream::spawn(command)
        });
        if self.standby.is_none() {
            self.retry_at = Some(Instant::now() + Duration::from_secs(60));
        }
    }

    pub fn take(&mut self) -> Option<(Stream, SyncSender<Vec<f32>>)> {
        self.prepare();
        if self.standby.as_ref()?.0.cached.load(Ordering::Acquire) {
            self.standby.take()
        } else {
            None
        }
    }
}

#[derive(Deserialize)]
struct Transcript {
    samples: Option<usize>,
    #[serde(default)]
    text: String,
    #[serde(default)]
    cached: bool,
}

pub struct Stream {
    child: Child,
    cached: Arc<AtomicBool>,
    progress: Arc<AtomicBool>,
    drafts: Arc<OnceLock<SyncSender<String>>>,
    stop: Arc<AtomicBool>,
    writer: Option<JoinHandle<()>>,
    reader: Option<JoinHandle<()>>,
    result: Receiver<Option<Transcript>>,
}

impl Stream {
    pub fn attach(&self, sender: SyncSender<String>) {
        self.drafts.set(sender).ok();
    }

    fn spawn(mut command: Command) -> Option<(Self, SyncSender<Vec<f32>>)> {
        let mut child = command
            .stdin(Stdio::piped())
            .stdout(Stdio::piped())
            .spawn()
            .ok()?;
        let mut input = child.stdin.take()?;
        let output = child.stdout.take()?;
        // A slow or unavailable helper cannot backpressure microphone capture.
        let (feed, frames) = mpsc::sync_channel::<Vec<f32>>(1024);
        let (reply, result) = mpsc::sync_channel(1);
        let stop = Arc::new(AtomicBool::new(false));
        let canceled = stop.clone();
        let cached = Arc::new(AtomicBool::new(false));
        let progress = Arc::new(AtomicBool::new(false));
        let drafts = Arc::new(OnceLock::<SyncSender<String>>::new());
        let mut stream = Self {
            child,
            cached: cached.clone(),
            progress: progress.clone(),
            drafts: drafts.clone(),
            stop,
            writer: None,
            reader: None,
            result,
        };
        stream.writer = Some(
            thread::Builder::new()
                .name("dictation-stream-input".into())
                .spawn(move || {
                    let mut bytes = Vec::new();
                    while !canceled.load(Ordering::Acquire) {
                        let frame = match frames.recv_timeout(Duration::from_millis(20)) {
                            Ok(frame) => frame,
                            Err(mpsc::RecvTimeoutError::Timeout) => continue,
                            Err(mpsc::RecvTimeoutError::Disconnected) => break,
                        };
                        bytes.clear();
                        bytes.extend(frame.iter().flat_map(|sample| sample.to_le_bytes()));
                        if input.write_all(&bytes).is_err() {
                            break;
                        }
                    }
                })
                .ok()?,
        );
        stream.reader = Some(
            thread::Builder::new()
                .name("dictation-stream-output".into())
                .spawn(move || {
                    let mut reader = BufReader::new(output);
                    let response = loop {
                        let mut frame = Vec::new();
                        match (&mut reader).take(1_048_577).read_until(b'\n', &mut frame) {
                            Ok(1..=1_048_576) => {}
                            _ => break None,
                        }
                        let Ok(packet) = serde_json::from_slice::<Transcript>(&frame) else {
                            break None;
                        };
                        if packet.cached {
                            cached.store(true, Ordering::Release);
                            continue;
                        }
                        if packet.samples.is_some() {
                            break Some(packet);
                        }
                        if packet.text.is_empty() {
                            break None;
                        }
                        progress.store(true, Ordering::Release);
                        if let Some(feed) = drafts.get() {
                            feed.try_send(packet.text).ok();
                        }
                    };
                    reply.send(response).ok();
                })
                .ok()?,
        );
        Some((stream, feed))
    }

    pub fn finish(self, samples: usize, stop: &AtomicBool) -> Option<String> {
        let start = Instant::now();
        // A virtual or CPU-bound Mac can take longer to flush its final windows.
        // A recognizer already returning words stays faster than decoding the
        // entire recording a second time. A silent helper gets a shorter bound.
        let deadline = if self.progress.load(Ordering::Acquire) {
            Duration::from_secs(3)
        } else {
            Duration::from_millis(650)
        };
        while start.elapsed() < deadline && !stop.load(Ordering::Acquire) {
            match self.result.recv_timeout(Duration::from_millis(20)) {
                Ok(Some(result)) if result.samples == Some(samples) => return Some(result.text),
                Err(mpsc::RecvTimeoutError::Timeout) => continue,
                _ => break,
            }
        }
        None
    }
}

impl Drop for Stream {
    fn drop(&mut self) {
        self.stop.store(true, Ordering::Release);
        self.child.kill().ok();
        self.child.wait().ok();
        if let Some(task) = self.reader.take() {
            task.join().ok();
        }
        if let Some(task) = self.writer.take() {
            task.join().ok();
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    fn helper(script: &str) -> (Stream, SyncSender<Vec<f32>>) {
        let mut command = Command::new("/bin/sh");
        command.args(["-c", script]);
        Stream::spawn(command).unwrap()
    }

    #[test]
    fn a_prepared_helper_accepts_its_grant_only_when_capture_claims_it() {
        let (stream, input) = helper(
            r#"printf '{"cached":true}\n'; bytes=$(wc -c); printf '{"text":"partial"}\n{"samples":%s,"text":"final"}' "$((bytes / 4))""#,
        );
        let (feed, received) = mpsc::sync_channel(1);
        stream.attach(feed);
        input.send(vec![0.0]).unwrap();
        drop(input);
        assert_eq!(received.recv().unwrap(), "partial");
        assert!(stream.cached.load(Ordering::Acquire));
        assert_eq!(
            stream.finish(1, &AtomicBool::new(false)).as_deref(),
            Some("final")
        );
    }

    #[test]
    fn collects_every_sample_before_using_the_transcript() {
        let (stream, input) =
            helper(r#"bytes=$(wc -c); printf '{"samples":%s,"text":"hello"}' "$((bytes / 4))""#);
        input.send(vec![0.25, -0.5]).unwrap();
        input.send(vec![1.0]).unwrap();
        drop(input);
        assert_eq!(
            stream.finish(3, &AtomicBool::new(false)).as_deref(),
            Some("hello")
        );
    }

    #[test]
    fn rejects_partial_and_invalid_transcripts() {
        for script in [
            r#"printf '{"samples":1,"text":"partial"}'"#,
            "printf broken",
        ] {
            let (stream, input) = helper(script);
            drop(input);
            assert_eq!(stream.finish(2, &AtomicBool::new(false)), None);
        }
    }

    #[test]
    fn cancel_reaps_a_helper_while_the_capture_channel_is_open() {
        let (stream, _input) = helper("exec cat");
        assert_eq!(stream.finish(1, &AtomicBool::new(true)), None);
    }
}
