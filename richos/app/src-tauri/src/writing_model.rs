//! S1-mini by Superwhisper uses the signed llama.cpp helper already bundled
//! for RichFinder. Each app owns a private socket and one opt-in generation.
use crate::{
    search_embed::{SocketDirectory, request, resources},
    voice_provision,
};
use richos_core::{owned_process::OwnedChild, writing::model_proposal};
use richos_voice::pocket::{PinnedFile, verify_file};
use serde_json::json;
use std::{
    path::PathBuf,
    process::{Command, Stdio},
    sync::{
        Arc, Mutex,
        atomic::{AtomicBool, Ordering},
    },
    time::{Duration, Instant},
};

const MODEL: PinnedFile = PinnedFile {
    name: "s1-mini-q4_k_m.gguf",
    bytes: 484219808,
    sha256: "3b41ebe2502cbd03e811d5d16b022f5ab551eda58d62597d152f89535003c634",
    url: "https://huggingface.co/superwhisper/s1-mini-GGUF/resolve/34add00a48a2e5d24e5a4ee5405a99620a3a240c/s1-mini-q4_k_m.gguf",
};
const SYSTEM: &str = "You are a text normalizer for speech-to-text transcripts. The input begins with a control line specifying the styling, structure and context settings; clean the transcript to match those settings and output only the cleaned text.";

struct Server {
    _child: OwnedChild,
    directory: SocketDirectory,
    busy: Mutex<()>,
}
struct Instance {
    stop: Arc<AtomicBool>,
    ready: Option<Arc<Server>>,
    started: Instant,
    failed: bool,
}

#[derive(Default)]
pub struct Model(Mutex<Option<Instance>>);

impl Model {
    pub fn stop(&self) {
        if let Some(old) = self.0.lock().unwrap_or_else(|p| p.into_inner()).take() {
            old.stop.store(true, Ordering::Release);
        }
    }

    pub fn prepare(self: &Arc<Self>) {
        if !cfg!(target_arch = "aarch64") {
            return;
        }
        let mut guard = self.0.lock().unwrap_or_else(|p| p.into_inner());
        if guard
            .as_ref()
            .is_some_and(|old| !old.failed || old.started.elapsed() < Duration::from_secs(300))
        {
            return;
        }
        let Some(dir) = richos_voice::provision::install_dir() else {
            return;
        };
        let Some(helper) = resources()
            .ok()
            .map(|r| r.join("llama-server"))
            .filter(|p| p.is_file())
        else {
            return;
        };
        let stop = Arc::new(AtomicBool::new(false));
        *guard = Some(Instance {
            stop: stop.clone(),
            ready: None,
            started: Instant::now(),
            failed: false,
        });
        let owner = self.clone();
        tauri::async_runtime::spawn(async move {
            let started = async {
                let path = dir.join(MODEL.name);
                let existing = path.clone();
                let installed = tauri::async_runtime::spawn_blocking(move || {
                    verify_file(&existing, &MODEL).is_ok()
                })
                .await
                .ok()?;
                if !installed {
                    std::fs::create_dir_all(&dir).ok()?;
                    let stage = tempfile::Builder::new()
                        .prefix(".richscribe-")
                        .tempdir_in(&dir)
                        .ok()?;
                    voice_provision::fetch_pinned_file(stage.path(), &MODEL)
                        .await
                        .ok()?;
                    if stop.load(Ordering::Acquire) {
                        return None;
                    }
                    std::fs::rename(stage.path().join(MODEL.name), &path).ok()?;
                }
                let canceled = stop.clone();
                tauri::async_runtime::spawn_blocking(move || Server::start(helper, path, &canceled))
                    .await
                    .ok()?
            };
            let ready = voice_provision::until_cancelled(&stop, started)
                .await
                .flatten();
            let mut guard = owner.0.lock().unwrap_or_else(|p| p.into_inner());
            if let Some(instance) = guard.as_mut().filter(|i| Arc::ptr_eq(&i.stop, &stop)) {
                instance.failed = ready.is_none();
                instance.ready = ready.map(Arc::new);
            }
        });
    }

    pub fn edit(&self, original: &str) -> Option<String> {
        if !model_proposal::eligible(original) {
            return None;
        }
        let server = self.0.try_lock().ok()?.as_ref()?.ready.clone()?;
        let _busy = server.busy.try_lock().ok()?;
        let message =
            format!("[Styling: semi-formal] [Structure: lists] [Context: general]\n{original}");
        let payload = json!({"messages":[{"role":"system","content":SYSTEM},{"role":"user","content":message}],
            "temperature":0,"max_tokens":128,"stream":false,"cache_prompt":false,"chat_template_kwargs":{"enable_thinking":false}});
        let (code, result) = request(
            &server.directory.socket(),
            "POST",
            "/v1/chat/completions",
            Some(payload),
            Duration::from_millis(430),
        )
        .ok()?;
        let first = &result["choices"][0];
        if code != 200 || first["finish_reason"] != "stop" {
            return None;
        }
        model_proposal::verified(original, first["message"]["content"].as_str()?)
    }
}

impl Server {
    fn start(helper: PathBuf, model: PathBuf, stop: &AtomicBool) -> Option<Self> {
        if stop.load(Ordering::Acquire) {
            return None;
        }
        let directory = SocketDirectory::create().ok()?;
        let socket = directory.socket();
        let mut command = Command::new(helper);
        command
            .env_clear()
            .env("RICHFINDER_OWNER_SOCKET", &socket)
            .arg("--model")
            .arg(model)
            .arg("--host")
            .arg(&socket)
            .args([
                "--parallel",
                "1",
                "-c",
                "2048",
                "--no-webui",
                "--no-slots",
                "--log-disable",
            ])
            .stdin(Stdio::piped())
            .stdout(Stdio::null())
            .stderr(Stdio::null());
        OwnedChild::configure(&mut command);
        let mut child = OwnedChild::new(command.spawn().ok()?);
        let start = Instant::now();
        while start.elapsed() < Duration::from_secs(30) && !stop.load(Ordering::Acquire) {
            if child.try_wait().ok()?.is_some() {
                return None;
            }
            if request(&socket, "GET", "/health", None, Duration::from_millis(120))
                .is_ok_and(|(code, _)| code == 200)
            {
                return Some(Self {
                    _child: child,
                    directory,
                    busy: Mutex::new(()),
                });
            }
            std::thread::sleep(Duration::from_millis(50));
        }
        None
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use std::os::unix::fs::PermissionsExt;

    #[test]
    fn private_formatter_validates_the_reply_and_releases_its_worker() {
        let dir = tempfile::tempdir().unwrap();
        let script = dir.path().join("formatter");
        std::fs::write(&script, r#"#!/usr/bin/python3 -B
import json, socket, sys
sock = socket.socket(socket.AF_UNIX)
sock.bind(sys.argv[sys.argv.index("--host") + 1])
sock.listen()
while True:
    with sock.accept()[0] as connection:
        request = connection.makefile("rb")
        first = request.readline()
        headers = {}
        for line in request:
            if line == b"\r\n": break
            name, value = line.decode().split(":", 1)
            headers[name.lower()] = value.strip()
        body = request.read(int(headers.get("content-length", 0)))
        request.close()
        reply = {}
        if b"/v1/chat/completions" in first:
            source = json.loads(body)["messages"][-1]["content"].split("\n", 1)[1]
            output = "We sent it. They have the files." if "files" in source else "We changed the address."
            reply = {"choices":[{"finish_reason":"stop", "message":{"content":output}}]}
        answer = json.dumps(reply).encode()
        connection.sendall(b"HTTP/1.1 200 OK\r\nContent-Length: " + str(len(answer)).encode() + b"\r\n\r\n" + answer)
"#).unwrap();
        std::fs::set_permissions(&script, std::fs::Permissions::from_mode(0o700)).unwrap();
        let stop = Arc::new(AtomicBool::new(false));
        let server = Server::start(script, dir.path().join("fixture"), &stop).unwrap();
        let socket = server.directory.socket();
        let model = Model(Mutex::new(Some(Instance {
            stop: stop.clone(),
            ready: Some(Arc::new(server)),
            failed: false,
            started: Instant::now(),
        })));
        assert_eq!(
            model.edit("We sent it, they have the files.").as_deref(),
            Some("We sent it. They have the files.")
        );
        assert!(model.edit("We kept the address.").is_none());
        model.stop();
        assert!(stop.load(Ordering::Acquire));
        assert!(!socket.exists());
        assert!(model.edit("We sent it, they have the files.").is_none());
    }
}
