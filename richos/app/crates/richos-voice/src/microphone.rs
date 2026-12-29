//! Which of the Mac's sound inputs RichOS listens to.
//!
//! It is the Mac's own default input, until someone who is not being heard picks another one from
//! the line that says so. That pick is RichOS's alone (Talk to Rich, RichScribe and RichBrief) and
//! never changes the Mac's sound setting. The newest choice wins, wherever it was made: once the
//! Mac's default input changes, the pick is forgotten for good ([`follow_the_mac`]), so changing it
//! back later does not bring the pick back. An input that is no longer connected is never waited for.
//!
//! Inputs are kept by CoreAudio's device UID, never by `AudioObjectID`, which macOS hands to
//! another device after a replug (`capture.rs`, machine note).

use crate::capture::{self, CaptureError};
use cpal::traits::{DeviceTrait, HostTrait};
use serde::{Deserialize, Serialize};
use std::path::Path;
use std::sync::atomic::AtomicBool;

/// The file in RichOS's data folder that holds the pick.
pub const FILE: &str = "microphone.json";

/// One sound input, as macOS names it.
#[derive(Debug, Clone, PartialEq, Eq, Serialize)]
pub struct Input {
    pub id: String,
    pub name: String,
}

/// What RichOS is listening to and what else is connected, for the line that says it hears nothing.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct Listening {
    pub input: Input,
    pub others: Vec<Input>,
}

/// The input picked in RichOS, and the Mac's default input it was picked instead of.
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct Choice {
    pub input: String,
    pub instead_of: String,
}

impl Choice {
    /// The pick to use now, given the Mac's default input: none once that default has changed.
    pub fn standing(self, default_input: &str) -> Option<String> {
        (self.instead_of == default_input).then_some(self.input)
    }
}

/// The pick in RichOS's data folder. A file that cannot be read is no pick.
pub fn choice(data_dir: &Path) -> Option<Choice> {
    serde_json::from_slice(&std::fs::read(data_dir.join(FILE)).ok()?).ok()
}

fn forget(data_dir: &Path) -> std::io::Result<()> {
    match std::fs::remove_file(data_dir.join(FILE)) {
        Err(e) if e.kind() != std::io::ErrorKind::NotFound => Err(e),
        _ => Ok(()),
    }
}

/// A pick that will not open is forgotten, so the next try opens the Mac's own input and, where
/// that one is silent, offers the others again. Otherwise it would refuse every try from then on.
pub(crate) fn unless_it_opened<T>(data_dir: &Path, opened: Result<T, CaptureError>) -> Result<T, CaptureError> {
    if !matches!(opened, Ok(_) | Err(CaptureError::WindowClosed)) {
        if let Err(e) = forget(data_dir) {
            eprintln!("[richos-voice] a microphone pick that does not open could not be forgotten: {e}");
        }
    }
    opened
}

/// Keep the pick. Picking the Mac's own default input again is no pick at all.
fn keep(data_dir: &Path, input: &str, default_input: &str) -> std::io::Result<()> {
    if input == default_input {
        return forget(data_dir);
    }
    std::fs::write(data_dir.join(FILE), serde_json::to_vec(&Choice { input: input.into(), instead_of: default_input.into() })?)
}

/// The Mac's default input is `default_input` now: a pick made instead of another one is over.
fn forget_older(data_dir: &Path, default_input: &str) {
    if choice(data_dir).is_some_and(|pick| pick.instead_of != default_input) {
        if let Err(e) = forget(data_dir) {
            eprintln!("[richos-voice] the older microphone pick could not be forgotten: {e}");
        }
    }
}

/// Watch the Mac's default input for as long as RichOS runs and forget a pick it supersedes, also
/// while nothing is listening. Called again, it does nothing.
#[cfg(target_os = "macos")]
pub fn follow_the_mac(data_dir: &Path) {
    use std::ffi::c_void;
    use std::path::PathBuf;
    use std::sync::OnceLock;

    #[repr(C)]
    struct Address {
        selector: u32,
        scope: u32,
        element: u32,
    }
    type Listener = extern "C" fn(u32, u32, *const Address, *mut c_void) -> i32;
    #[link(name = "CoreAudio", kind = "framework")]
    extern "C" {
        fn AudioObjectAddPropertyListener(object: u32, address: *const Address, listener: Listener, client: *mut c_void) -> i32;
    }
    /// `kAudioObjectSystemObject`, `kAudioHardwarePropertyDefaultInputDevice`,
    /// `kAudioObjectPropertyScopeGlobal`, `kAudioObjectPropertyElementMain`.
    const SYSTEM: u32 = 1;
    const DEFAULT_INPUT: Address =
        Address { selector: u32::from_be_bytes(*b"dIn "), scope: u32::from_be_bytes(*b"glob"), element: 0 };

    static DATA_DIR: OnceLock<PathBuf> = OnceLock::new();
    extern "C" fn changed(_: u32, _: u32, _: *const Address, _: *mut c_void) -> i32 {
        let default_input = cpal::default_host().default_input_device().and_then(|d| uid(&d));
        if let (Some(data_dir), Some(default_input)) = (DATA_DIR.get(), default_input) {
            forget_older(data_dir, &default_input);
        }
        0
    }

    if DATA_DIR.set(data_dir.to_owned()).is_err() {
        return;
    }
    // SAFETY: the address is a constant, the listener is a plain function that lives as long as the
    // process, and it takes no client data. CoreAudio copies the address.
    let status = unsafe { AudioObjectAddPropertyListener(SYSTEM, &DEFAULT_INPUT, changed, std::ptr::null_mut()) };
    if status != 0 {
        eprintln!("[richos-voice] the Mac's default input is not watched (OSStatus {status})");
    }
    // It may have changed since RichOS last ran.
    changed(SYSTEM, 1, &DEFAULT_INPUT, std::ptr::null_mut());
}

/// Listen to the input with this id from the next time RichOS opens the microphone. It is opened
/// once first: one that does not open is not chosen, and RichOS goes on with the one it has.
pub fn choose(data_dir: &Path, input: &str) -> Result<(), String> {
    let host = cpal::default_host();
    let device = host
        .input_devices()
        .map_err(|e| e.to_string())?
        .find(|d| uid(d).as_deref() == Some(input))
        .ok_or("it is not connected any more")?;
    drop(capture::open_device(&device, &AtomicBool::new(false), |_| {}).map_err(|e| e.to_string())?);
    let default_input = host
        .default_input_device()
        .and_then(|d| uid(&d))
        .ok_or("the Mac has no default input")?;
    keep(data_dir, input, &default_input).map_err(|e| e.to_string())
}

fn uid(device: &cpal::Device) -> Option<String> {
    device.id().ok().map(|id| id.1)
}

/// The device as macOS names it.
pub(crate) fn named(device: &cpal::Device) -> Option<Input> {
    Some(Input { id: uid(device)?, name: device.description().ok()?.name().trim().to_owned() })
}

/// The device to open: the standing pick if it is connected, otherwise the Mac's default input.
pub(crate) fn device(host: &cpal::Host, data_dir: Option<&Path>) -> Option<cpal::Device> {
    let default_input = host.default_input_device()?;
    let picked = data_dir
        .and_then(choice)
        .zip(uid(&default_input))
        .and_then(|(choice, default_input)| choice.standing(&default_input))
        .and_then(|picked| host.input_devices().ok()?.find(|d| uid(d).as_deref() == Some(&*picked)));
    Some(picked.unwrap_or(default_input))
}

/// Every input connected now. Opens nothing.
pub(crate) fn connected() -> Vec<Input> {
    cpal::default_host().input_devices().map(|all| all.filter_map(|d| named(&d)).collect()).unwrap_or_default()
}

impl Listening {
    pub fn to(input: Input, connected: Vec<Input>) -> Listening {
        let mut listening = Listening { input, others: Vec::new() };
        listening.follow(connected);
        listening
    }

    /// Take what is connected now: a microphone plugged in while the line is up is offered on it,
    /// one unplugged is not. True when the offer changed.
    pub fn follow(&mut self, mut connected: Vec<Input>) -> bool {
        connected.retain(|other| other.id != self.input.id);
        let changed = connected != self.others;
        self.others = connected;
        changed
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    /// INVARIANT: an input that refuses to open is not chosen again by itself; closing the window
    /// while it opens says nothing about it.
    #[test]
    fn a_pick_that_does_not_open_is_forgotten() {
        let dir = std::env::temp_dir().join(format!("richos-microphone-refused-{}", std::process::id()));
        std::fs::create_dir_all(&dir).unwrap();
        keep(&dir, "desk-mic", "capture-card").unwrap();
        assert!(unless_it_opened(&dir, Ok(())).is_ok());
        assert!(unless_it_opened::<()>(&dir, Err(CaptureError::WindowClosed)).is_err());
        assert!(choice(&dir).is_some());
        assert!(unless_it_opened::<()>(&dir, Err(CaptureError::BuildStream("refused".into()))).is_err());
        assert_eq!(choice(&dir), None);
        std::fs::remove_dir_all(&dir).unwrap();
    }

    /// INVARIANT: the offer follows what is connected while the line is up, and says so only when
    /// it changed.
    #[test]
    fn a_microphone_plugged_in_later_is_offered_and_an_unplugged_one_is_not() {
        let input = |id: &str| Input { id: id.into(), name: id.into() };
        let mut listening = Listening::to(input("capture-card"), vec![input("capture-card")]);
        assert_eq!(listening.others, []);
        assert!(listening.follow(vec![input("capture-card"), input("usb-mic")]));
        assert_eq!(listening.others, [input("usb-mic")]);
        assert!(!listening.follow(vec![input("capture-card"), input("usb-mic")]));
        assert!(listening.follow(vec![input("capture-card")]));
        assert_eq!(listening.others, []);
    }

    /// INVARIANT: a pick is for the input it replaced. Choosing another input in System Settings
    /// afterwards wins, and picking the Mac's own input again leaves no pick behind.
    #[test]
    fn a_pick_holds_until_the_macs_own_input_changes() {
        let dir = std::env::temp_dir().join(format!("richos-microphone-{}", std::process::id()));
        std::fs::create_dir_all(&dir).unwrap();
        assert_eq!(choice(&dir), None);
        keep(&dir, "desk-mic", "capture-card").unwrap();
        assert_eq!(choice(&dir).unwrap().standing("capture-card").as_deref(), Some("desk-mic"));
        assert_eq!(choice(&dir).unwrap().standing("headset"), None, "the Mac's newer setting wins");
        // And it keeps winning when the Mac is set back to the input the pick once replaced.
        forget_older(&dir, "capture-card");
        assert!(choice(&dir).is_some(), "nothing newer was chosen yet");
        forget_older(&dir, "headset");
        forget_older(&dir, "capture-card");
        assert_eq!(choice(&dir), None, "an older pick came back");
        keep(&dir, "desk-mic", "capture-card").unwrap();
        keep(&dir, "capture-card", "capture-card").unwrap();
        assert_eq!(choice(&dir), None);
        keep(&dir, "capture-card", "capture-card").unwrap();
        std::fs::write(dir.join(FILE), b"not json").unwrap();
        assert_eq!(choice(&dir), None);
        std::fs::remove_dir_all(&dir).unwrap();
    }
}
