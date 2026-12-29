//! Which of the Mac's sound inputs RichOS listens to.
//!
//! It is the Mac's own default input, until someone who is not being heard picks another one from
//! the line that says so. That pick is RichOS's alone (Talk to Rich, RichScribe and RichBrief) and
//! never changes the Mac's sound setting. It holds for as long as the Mac's default is still the
//! input it replaced: choosing another input in System Settings afterwards is the newer choice, so
//! RichOS follows it. An input that is no longer connected is never waited for either.
//!
//! Inputs are kept by CoreAudio's device UID, never by `AudioObjectID`, which macOS hands to
//! another device after a replug (`capture.rs`, machine note).

use cpal::traits::{DeviceTrait, HostTrait};
use serde::{Deserialize, Serialize};
use std::path::Path;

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

/// Keep the pick. Picking the Mac's own default input again is no pick at all.
fn keep(data_dir: &Path, input: &str, default_input: &str) -> std::io::Result<()> {
    let file = data_dir.join(FILE);
    if input == default_input {
        return match std::fs::remove_file(file) {
            Err(e) if e.kind() != std::io::ErrorKind::NotFound => Err(e),
            _ => Ok(()),
        };
    }
    std::fs::write(file, serde_json::to_vec(&Choice { input: input.into(), instead_of: default_input.into() })?)
}

/// Listen to the input with this id from the next time RichOS opens the microphone.
pub fn choose(data_dir: &Path, input: &str) -> Result<(), String> {
    let default_input = cpal::default_host()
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
        keep(&dir, "capture-card", "capture-card").unwrap();
        assert_eq!(choice(&dir), None);
        keep(&dir, "capture-card", "capture-card").unwrap();
        std::fs::write(dir.join(FILE), b"not json").unwrap();
        assert_eq!(choice(&dir), None);
        std::fs::remove_dir_all(&dir).unwrap();
    }
}
