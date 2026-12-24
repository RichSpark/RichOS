//! One pending, user-requested update. Never change the ordinary audio watcher.
use std::time::{Duration, Instant};

const RECHECK: Duration = Duration::from_secs(15);
const OUTAGE_GRACE: Duration = Duration::from_secs(60);

#[derive(Default)]
pub(super) struct Gate {
    checked: Option<Instant>,
    busy: Option<Instant>,
    resumed: Option<Instant>,
    last_launch: Option<std::time::SystemTime>,
}

impl Gate {
    // A stale negative cannot describe a call that started during local work.
    // Each new launch or missed polling interval can hide a different call.
    // Regular retries of the same failed check must not extend the hold.
    pub(super) fn observe_launch(
        &mut self,
        now: Instant,
        result: Option<bool>,
        launch: Option<std::time::SystemTime>,
    ) {
        let new_launch = launch.is_some_and(|stamp| self.last_launch.is_none_or(|last| stamp > last));
        if new_launch {
            self.last_launch = launch;
        }
        self.observe(now, result);
        if new_launch && result.is_none() {
            self.resumed = Some(now);
        }
    }

    pub(super) fn observe(&mut self, now: Instant, result: Option<bool>) {
        if let Some(busy) = result {
            self.busy = busy.then_some(now);
            self.resumed = None;
        } else if self.checked.is_some_and(|last| {
            let gap = now.saturating_duration_since(last);
            gap > OUTAGE_GRACE || (self.busy == Some(last) && gap >= RECHECK * 2)
        }) {
            self.resumed = Some(now);
        }
        self.checked = Some(now);
    }

    pub(super) fn held(&self, now: Instant) -> bool {
        self.resumed.or(self.busy).is_some_and(|seen| now.saturating_duration_since(seen) < OUTAGE_GRACE)
    }

    pub(super) fn reason(&self, now: Instant) -> Option<&'static str> {
        self.held(now).then_some(if self.resumed.is_some() {
            "RichOS is checking whether your meeting has finished."
        } else {
            "A RichMeet call is in progress."
        })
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
    fn missed_polls_and_local_launch_hold_one_bounded_grace() {
        let start = Instant::now();
        for earlier in [true, false] {
            let mut gate = Gate::default();
            gate.observe(start, Some(earlier));
            if earlier {
                gate.observe(start + RECHECK, None);
            }
            let resume = start + Duration::from_secs(300);
            gate.observe(resume, None);
            gate.observe(resume + Duration::from_secs(3), None);
            assert!(gate.held(resume + Duration::from_secs(3)));
            gate.observe(resume + OUTAGE_GRACE, None);
            assert!(!gate.held(resume + OUTAGE_GRACE));
            // A gap of exactly 60 seconds is still the same outage.
            gate.observe(resume + OUTAGE_GRACE * 2, None);
            assert!(!gate.held(resume + OUTAGE_GRACE * 2));
            let later = resume + OUTAGE_GRACE * 4;
            gate.observe(later, None);
            assert!(gate.held(later));
            gate.observe(later + RECHECK, Some(false));
            assert!(!gate.held(later + RECHECK));
        }
    }

    #[test]
    fn a_later_launch_gets_its_own_grace_during_an_outage() {
        let start = Instant::now();
        let opened = std::time::SystemTime::now();
        let mut gate = Gate::default();
        gate.observe_launch(start, None, Some(opened));
        for poll in 1..=4 {
            gate.observe_launch(start + RECHECK * poll, None, Some(opened));
        }
        let later = start + OUTAGE_GRACE;
        assert!(!gate.held(later));
        gate.observe_launch(later, None, Some(opened + OUTAGE_GRACE));
        assert!(gate.held(later));
        gate.observe_launch(later + RECHECK, None, Some(opened));
        gate.observe_launch(later + RECHECK * 2, None, Some(opened + OUTAGE_GRACE));
        assert!(!gate.held(later + OUTAGE_GRACE));
    }

    #[test]
    fn a_second_gap_after_local_work_gets_a_bounded_recheck() {
        let start = Instant::now();
        let mut gate = Gate::default();
        gate.observe(start, Some(false));
        let first = start + Duration::from_secs(300);
        gate.observe(first, None);
        assert!(gate.held(first));
        let later = first + Duration::from_secs(295);
        assert!(!gate.held(later));
        gate.observe(later, None);
        assert!(gate.held(later));
        for poll in 1..=4 {
            gate.observe(later + RECHECK * poll, None);
        }
        assert!(!gate.held(later + OUTAGE_GRACE));
    }

    #[test]
    fn one_launch_cannot_keep_a_download_waiting_indefinitely() {
        let now = Instant::now();
        let opened = std::time::SystemTime::now();
        let mut gate = Gate::default();
        gate.observe(now, Some(false));
        gate.observe_launch(now, None, Some(opened));
        assert_eq!(gate.reason(now), Some("RichOS is checking whether your meeting has finished."));
        assert!(gate.held(now + Duration::from_secs(3)));
        gate.observe_launch(now + OUTAGE_GRACE, None, Some(opened));
        assert!(!gate.held(now + OUTAGE_GRACE));
        gate.observe_launch(now + OUTAGE_GRACE, Some(false), Some(opened));
        gate.observe_launch(now + OUTAGE_GRACE, None, Some(opened));
        assert!(!gate.held(now + OUTAGE_GRACE));
        gate.observe_launch(now + OUTAGE_GRACE, None, Some(opened + RECHECK));
        assert!(gate.held(now + OUTAGE_GRACE));
        gate.observe(now + OUTAGE_GRACE, Some(false));
        assert!(!gate.held(now + OUTAGE_GRACE));
    }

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
