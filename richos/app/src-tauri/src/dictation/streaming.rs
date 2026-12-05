//! One local recognizer keeps its loaded weights between recordings. Each
//! recording owns a fresh audio channel, result channel and recognizer session.
use serde::Deserialize;
use std::{
    io::{BufRead, BufReader, Read, Write},
    process::{Child, ChildStdin, Command, Stdio},
    sync::{
        Arc, Mutex, OnceLock,
        atomic::{AtomicBool, Ordering},
        mpsc::{self, Receiver, SyncSender},
    },
    thread::{self, JoinHandle},
    time::{Duration, Instant},
};

#[derive(Default)]
pub struct Models {
    server: Option<Server>,
    retry_at: Option<Instant>,
}

impl Models {
    pub fn prepare(&mut self) {
        if !cfg!(target_arch = "aarch64") {
            return;
        }
        if let Some(server) = &self.server {
            if server.alive() {
                return;
            }
            let was_ready = server.process.ready.load(Ordering::Acquire);
            self.server.take();
            self.retry_at = (!was_ready).then(|| Instant::now() + Duration::from_secs(60));
        }
        if self.retry_at.is_some_and(|at| at > Instant::now()) {
            return;
        }
        if let Some(path) = crate::meetings::companion_path() {
            let mut cmd = Command::new(path);
            cmd.args(["dictation-stream", "--sessions"])
                .env("OS_ACTIVITY_MODE", "disable")
                .stderr(Stdio::null());
            self.server = Server::spawn(cmd);
        }
        if self.server.is_none() {
            self.retry_at = Some(Instant::now() + Duration::from_secs(60));
        }
    }

    pub fn take(&mut self) -> Option<(Stream, SyncSender<Vec<f32>>)> {
        self.prepare();
        self.server.as_ref()?.begin()
    }
}

#[derive(Deserialize)]
struct Packet {
    samples: Option<usize>,
    partial_samples: Option<u64>,
    #[serde(default)]
    text: String,
    #[serde(default)]
    ready: bool,
    #[serde(default)]
    whole_utterance: bool,
}

struct Process {
    child: Mutex<Child>,
    stop: AtomicBool,
    ready: AtomicBool,
    busy: AtomicBool,
}

impl Process {
    fn terminate(&self) {
        self.stop.store(true, Ordering::Release);
        let mut child = self.child.lock().unwrap_or_else(|p| p.into_inner());
        child.kill().ok();
        child.wait().ok();
    }
}

struct Job {
    frames: Receiver<Vec<f32>>,
    state: Arc<Session>,
    result: SyncSender<Packet>,
}

#[derive(Default)]
struct Session {
    canceled: AtomicBool,
    progress: AtomicBool,
    drafts: OnceLock<SyncSender<String>>,
    preview: OnceLock<Preview>,
}

struct Preview {
    started: Instant,
    latest: Mutex<Option<(String, Instant)>>,
}

impl Preview {
    fn publish(&self, frame: &Packet) {
        let Some(samples) = frame.partial_samples else { return; };
        let sampled = Duration::from_secs_f64(samples as f64 / f64::from(richos_voice::vad::SAMPLE_RATE));
        let Some(sampled_at) = self.started.checked_add(sampled).filter(|at| *at <= Instant::now()) else {
            return;
        };
        if let Ok(mut latest) = self.latest.try_lock() {
            *latest = Some((super::live_preview::recent_text(&frame.text), sampled_at));
        }
    }
}

struct Server {
    process: Arc<Process>,
    jobs: Option<SyncSender<Job>>,
    worker: Option<JoinHandle<()>>,
}

fn packet(input: &mut impl BufRead) -> Option<Packet> {
    let mut data = Vec::new();
    match input.take(1_048_577).read_until(b'\n', &mut data).ok()? {
        1..=1_048_576 => serde_json::from_slice(&data).ok(),
        _ => None,
    }
}

// The zero-length frame ends one recording while keeping the model process.
// Returning its stdin lets the next recording use the same private pipe.
fn send_audio(
    mut input: ChildStdin,
    frames: Receiver<Vec<f32>>,
    session: Arc<Session>,
    process: Arc<Process>,
) -> Option<ChildStdin> {
    let mut bytes = Vec::new();
    while !session.canceled.load(Ordering::Acquire) && !process.stop.load(Ordering::Acquire) {
        match frames.recv_timeout(Duration::from_millis(20)) {
            Ok(frame) if !frame.is_empty() => {
                for part in frame.chunks(16_384) {
                    bytes.clear();
                    bytes.extend_from_slice(&(part.len() as u32).to_le_bytes());
                    bytes.extend(part.iter().flat_map(|v| v.to_le_bytes()));
                    input.write_all(&bytes).ok()?;
                }
            }
            Ok(_) | Err(mpsc::RecvTimeoutError::Timeout) => {}
            Err(mpsc::RecvTimeoutError::Disconnected) => break,
        }
    }
    input.write_all(&0u32.to_le_bytes()).ok()?;
    Some(input)
}

impl Server {
    fn spawn(mut cmd: Command) -> Option<Self> {
        let mut child = cmd
            .stdin(Stdio::piped())
            .stdout(Stdio::piped())
            .spawn()
            .ok()?;
        let mut input = child.stdin.take()?;
        let mut output = BufReader::new(child.stdout.take()?);
        let process = Arc::new(Process {
            child: Mutex::new(child),
            stop: AtomicBool::new(false),
            ready: AtomicBool::new(false),
            busy: AtomicBool::new(false),
        });
        let (sender, jobs) = mpsc::sync_channel::<Job>(1);
        let owner = Arc::clone(&process);
        let worker = thread::Builder::new()
            .name("dictation-model".into())
            .spawn(move || {
                let run = || -> Option<()> {
                    if !packet(&mut output)?.ready {
                        return None;
                    }
                    owner.ready.store(true, Ordering::Release);
                    while let Ok(job) = jobs.recv() {
                        if owner.stop.load(Ordering::Acquire) {
                            break;
                        }
                        let state = job.state.clone();
                        let p = owner.clone();
                        let writer = thread::Builder::new()
                            .name("dictation-stream-input".into())
                            .spawn(move || send_audio(input, job.frames, state, p))
                            .ok()?;
                        let final_packet = loop {
                            let Some(frame) = packet(&mut output) else {
                                break None;
                            };
                            if frame.samples.is_some() {
                                break Some(frame);
                            }
                            if frame.text.is_empty() {
                                break None;
                            }
                            job.state.progress.store(true, Ordering::Release);
                            if !job.state.canceled.load(Ordering::Acquire) {
                                if let Some(preview) = job.state.preview.get() {
                                    preview.publish(&frame);
                                }
                                if let Some(feed) = job.state.drafts.get() {
                                    feed.try_send(frame.text).ok();
                                }
                            }
                        };
                        if final_packet.is_none() {
                            owner.terminate();
                            writer.join().ok();
                            return None;
                        }
                        input = writer.join().ok()??;
                        owner.busy.store(false, Ordering::Release);
                        job.result.send(final_packet?).ok();
                    }
                    Some(())
                };
                run();
                owner.terminate();
            });
        match worker {
            Ok(worker) => Some(Self {
                process,
                jobs: Some(sender),
                worker: Some(worker),
            }),
            Err(_) => {
                process.terminate();
                None
            }
        }
    }

    fn alive(&self) -> bool {
        !self.process.stop.load(Ordering::Acquire)
            && matches!(
                self.process
                    .child
                    .lock()
                    .unwrap_or_else(|p| p.into_inner())
                    .try_wait(),
                Ok(None)
            )
    }

    fn begin(&self) -> Option<(Stream, SyncSender<Vec<f32>>)> {
        let jobs = self.jobs.as_ref()?;
        if self
            .process
            .busy
            .compare_exchange(false, true, Ordering::AcqRel, Ordering::Acquire)
            .is_err()
        {
            return None;
        }
        // Buffer audio collected during initial Core ML compilation. A stalled
        // decoder still cannot block the microphone or the canonical recording.
        let (feed, frames) = mpsc::sync_channel(2048);
        let (result, output) = mpsc::sync_channel(1);
        let state = Arc::new(Session::default());
        if jobs
            .try_send(Job {
                frames,
                state: state.clone(),
                result,
            })
            .is_err()
        {
            self.process.busy.store(false, Ordering::Release);
            return None;
        }
        Some((
            Stream {
                ready_at_start: self.process.ready.load(Ordering::Acquire),
                state,
                process: self.process.clone(),
                output,
            },
            feed,
        ))
    }
}

impl Drop for Server {
    fn drop(&mut self) {
        self.jobs.take();
        self.process.terminate();
        if let Some(worker) = self.worker.take() {
            worker.join().ok();
        }
    }
}

pub struct Recognition {
    pub text: String,
    pub whole_utterance: bool,
}

pub struct Stream {
    pub ready_at_start: bool,
    state: Arc<Session>,
    process: Arc<Process>,
    output: Receiver<Packet>,
}

impl Stream {
    pub fn attach(&self, sender: SyncSender<String>) {
        self.state.drafts.set(sender).ok();
    }

    pub fn enable_preview(&self) {
        self.state.preview.get_or_init(|| Preview { started: Instant::now(), latest: Mutex::new(None) });
    }

    pub fn take_preview(&self, now: Instant, max_age: Duration) -> Option<(String, Instant)> {
        let (text, sampled_at) = self.state.preview.get()?.latest.try_lock().ok()?.take()?;
        (now.saturating_duration_since(sampled_at) <= max_age).then_some((text, sampled_at))
    }

    pub fn finish(self, samples: usize, cancel: &AtomicBool) -> Option<Recognition> {
        let warm = self.process.ready.load(Ordering::Acquire);
        let deadline = if self.state.progress.load(Ordering::Acquire) {
            Duration::from_secs(3)
        } else if warm {
            Duration::from_millis(650)
        } else {
            Duration::ZERO
        };
        let started = Instant::now();
        while started.elapsed() < deadline && !cancel.load(Ordering::Acquire) {
            match self.output.recv_timeout(Duration::from_millis(15)) {
                Ok(frame) if frame.samples == Some(samples) => {
                    return Some(Recognition {
                        text: frame.text,
                        whole_utterance: frame.whole_utterance,
                    });
                }
                Err(mpsc::RecvTimeoutError::Timeout) => continue,
                _ => return None,
            }
        }
        // Keep downloading or compiling after a very short first dictation.
        // A ready decoder that really hung must be reaped before reuse.
        if warm && !cancel.load(Ordering::Acquire) {
            self.process.terminate();
        }
        None
    }
}

impl Drop for Stream {
    fn drop(&mut self) {
        self.state.canceled.store(true, Ordering::Release);
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    const HELPER: &str = r#"
import json,struct,sys
emit=lambda value: print(json.dumps(value),flush=True)
emit({'ready':True})
while True:
  n=0
  while True:
    header=sys.stdin.buffer.read(4)
    if len(header)!=4:sys.exit()
    count=struct.unpack('<I',header)[0]
    if count==0:break
    assert len(sys.stdin.buffer.read(count*4))==count*4
    n+=count
    emit({'text':'draft'})
  emit({'samples':n,'text':str(n)})
"#;
    fn server(script: &str) -> Server {
        let mut cmd = Command::new("python3");
        cmd.args(["-B", "-c", script]);
        Server::spawn(cmd).unwrap()
    }
    fn record(server: &Server, n: usize, want: usize) -> Option<String> {
        let (stream, feed) = server.begin().unwrap();
        let (drafts, received) = mpsc::sync_channel(1);
        stream.attach(drafts);
        feed.send(vec![0.; n]).unwrap();
        drop(feed);
        assert_eq!(received.recv().unwrap(), "draft");
        stream.finish(want, &AtomicBool::new(false)).map(|r| r.text)
    }
    #[test]
    fn keeps_one_process_for_two_independent_complete_recordings() {
        let server = server(HELPER);
        assert_eq!(record(&server, 3, 3).as_deref(), Some("3"));
        assert_eq!(record(&server, 5, 5).as_deref(), Some("5"));
        assert!(server.alive());
    }
    #[test]
    fn preview_only_uses_a_fresh_unconsumed_audio_position() {
        let server = server(HELPER);
        let (stream, _feed) = server.begin().unwrap();
        let now = Instant::now();
        let started = now - Duration::from_secs(10);
        assert!(stream.state.preview.set(Preview { started, latest: Mutex::new(None) }).is_ok());
        let preview = stream.state.preview.get().unwrap();
        let frame = |position| Packet {
            samples: None, partial_samples: position, text: "draft".into(), ready: false, whole_utterance: false,
        };
        let max_age = Duration::from_secs(3);
        preview.publish(&frame(Some(16_000)));
        assert!(stream.take_preview(now, max_age).is_none(), "a newly received old audio prefix is stale");
        preview.publish(&frame(None));
        assert!(stream.take_preview(now, max_age).is_none(), "a packet without an audio position cannot replace a caption");
        preview.publish(&frame(Some(9 * 16_000)));
        assert_eq!(stream.take_preview(now, max_age), Some(("draft".into(), now - Duration::from_secs(1))));
        assert!(stream.take_preview(now, max_age).is_none());
    }

    #[test]
    fn never_accepts_missing_audio_or_lends_an_active_session() {
        let server = server(HELPER);
        let (lease, _feed) = server.begin().unwrap();
        assert!(server.begin().is_none());
        drop(lease);
        drop(server);
        let another = super::tests::server(HELPER);
        assert_eq!(record(&another, 2, 3), None);
    }
    #[test]
    fn shutdown_reaps_a_child_even_before_its_ready_message() {
        let mut cmd = Command::new("cat");
        cmd.stdin(Stdio::piped());
        let server = Server::spawn(cmd).unwrap();
        let (stream, _feed) = server.begin().unwrap();
        assert!(stream.finish(1, &AtomicBool::new(true)).is_none());
        drop(server);
    }
}
