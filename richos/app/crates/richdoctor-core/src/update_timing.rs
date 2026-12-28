//! Bounded update phase timings. No paths, URLs or vendor error text enter the log.
use std::path::Path;

pub(crate) const LOG: &str = "update-timing.log";

/// The phase of [`QUIT_PARTS`]' rows.
pub const QUIT: &str = "quit";
/// The parts of an update's quit, in the order they are timed, and `total` (from the quit's
/// request to the end of the process). `reached` is the request to the start of the cleanup;
/// `leases`, `reviews` and `codex` run side by side and `children` is what they took together.
pub const QUIT_PARTS: [&str; 16] = [
    "reached", "voice", "meetings", "writing", "monitor", "quota", "search", "work", "leases",
    "reviews", "codex", "children", "sweep", "usage", "runtime", "total",
];

pub fn record(
    root: &Path,
    at_ms: u64,
    attempt: u64,
    phase: &'static str,
    outcome: &'static str,
    elapsed_ms: u64,
    build: &str,
) {
    crate::richpass_log::append_bounded(
        root,
        LOG,
        at_ms,
        &format!(
            "update build={build} pid={} attempt={attempt} phase={phase} outcome={outcome} elapsed_ms={elapsed_ms}",
            std::process::id()
        ),
    );
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn update_timing_keeps_one_old_log_and_writes_the_new_record() {
        let stamp = crate::util::hex(&crate::util::random_bytes(8).unwrap());
        let root = std::env::temp_dir().join(format!("richos-update-timing-{stamp}"));
        std::fs::create_dir(&root).unwrap();
        let prior = vec![b'x'; 64 * 1024];
        std::fs::write(root.join(LOG), &prior).unwrap();
        record(&root, 3000, 9, "installing", "ready", 5740, "1.3.1");
        let active = std::fs::read_to_string(root.join(LOG));
        let rotated = std::fs::read(root.join(format!("{LOG}.1")));
        std::fs::remove_dir_all(root).unwrap();
        assert_eq!(rotated.unwrap(), prior);
        assert!(active.unwrap().contains("attempt=9 phase=installing outcome=ready elapsed_ms=5740"));
    }
}
