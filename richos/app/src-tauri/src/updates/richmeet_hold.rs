//! One pending, user-requested update. Never change the ordinary audio watcher.
use std::time::{Duration, Instant};

const RECHECK: Duration = Duration::from_secs(15);
const OUTAGE_GRACE: Duration = Duration::from_secs(60);

#[derive(Default)]
pub(super) struct Gate {
    checked: Option<Instant>,
    busy: Option<Instant>,
    resumed: Option<Instant>,
}

impl Gate {
    pub(super) fn observe(&mut self, now: Instant, result: Option<bool>) {
        if let Some(busy) = result {
            self.busy = busy.then_some(now);
            self.resumed = None;
        } else if let Some(last) = self.busy {
            // While local work forbids restart the watcher skips polling.
            // Give the first failed reading after a missed poll one grace
            // period, only if the preceding reading confirmed a call.
            if self.checked == Some(last) && now.saturating_duration_since(last) >= RECHECK * 2 {
                self.resumed = Some(now);
            }
        }
        self.checked = Some(now);
    }

    pub(super) fn held(&self, now: Instant) -> bool {
        self.resumed.or(self.busy).is_some_and(|seen| now.saturating_duration_since(seen) < OUTAGE_GRACE)
    }

    pub(super) fn due(&self, now: Instant, final_check: bool) -> bool {
        final_check || self.checked.is_none_or(|at| now.saturating_duration_since(at) >= RECHECK)
    }
}

pub(super) fn can_stage(armed: bool, busy: bool, meeting: Option<&str>) -> bool {
    !busy || (armed && meeting.is_some())
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn only_a_consented_forward_download_can_wait_prepared_during_a_call() {
        for reason in ["A call is in progress.", "RichBrief is recording or saving a call.",
            "RichBrief is preparing your meeting notes.", "RichOS is checking whether your meeting has finished.",
            "A RichMeet call is in progress."] {
            assert!(can_stage(true,true,Some(reason)), "{reason}");
            assert!(!can_stage(false,true,Some(reason)));
        }
        assert!(!can_stage(true, true, None));
        assert!(can_stage(true, false, None));
    }

    #[test]
    fn a_last_moment_call_overrides_a_recent_clear_answer() {
        let mut gate = Gate::default();
        let now = Instant::now();
        assert!(gate.due(now, false));
        gate.observe(now, Some(false));
        assert!(!gate.held(now));
        assert!(!gate.due(now, false));
        assert!(gate.due(now, true));
        gate.observe(now, Some(true));
        assert!(gate.held(now));
        assert!(gate.due(now + RECHECK, false));
        gate.observe(now + RECHECK, Some(false));
        assert!(!gate.held(now + RECHECK));
    }

    #[test]
    fn first_error_after_local_work_cannot_release_a_known_meeting() {
        let mut gate = Gate::default();
        let start = Instant::now();
        gate.observe(start, Some(true));
        let resume = start + Duration::from_secs(300);
        gate.observe(resume, None);
        gate.observe(resume + Duration::from_secs(3), None);
        assert!(gate.held(resume + Duration::from_secs(3)));
        gate.observe(resume + OUTAGE_GRACE, None);
        assert!(!gate.held(resume + OUTAGE_GRACE));
        gate.observe(resume + OUTAGE_GRACE, Some(true));
        gate.observe(resume + OUTAGE_GRACE * 3, None);
        gate.observe(resume + OUTAGE_GRACE * 3, Some(false));
        assert!(!gate.held(resume + OUTAGE_GRACE * 3));
    }

    #[test]
    fn outages_never_extend_the_last_positive_or_block_a_first_check_forever() {
        let mut gate = Gate::default();
        let now = Instant::now();
        gate.observe(now, None);
        assert!(!gate.held(now));
        gate.observe(now, Some(true));
        gate.observe(now + RECHECK, None);
        assert!(gate.held(now + RECHECK));
        gate.observe(now + OUTAGE_GRACE, None);
        assert!(!gate.held(now + OUTAGE_GRACE));
    }
}
