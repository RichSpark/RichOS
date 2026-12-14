//! The just-ended recording owns its receipt until another panel needs the space.
use super::*;

impl Meetings {
    pub(super) fn show_saved(&self, dir: &Path, facts: &MeetingFacts, generation: u64) {
        let session = crate::call_filing_host::call_id(dir);
        let call = facts.continues.clone().unwrap_or_else(|| session.clone());
        let company = facts.entity.clone();
        {
            let mut inner = self.inner.lock().unwrap();
            // A recorder can finish draining after the next meeting starts.
            if inner.prompt_number != generation
                || inner.audio_busy()
                || inner.view != PanelView::Hidden
            {
                return;
            }
            inner.view = PanelView::Saved {
                call,
                company,
                session,
                ready: false,
                failed: false,
            };
            inner.saved_until = None;
        }
        self.ensure_panel();
        self.emit_saved();
    }

    pub(super) fn show_retained(
        &self,
        call: String,
        company: Option<String>,
        started_at: u64,
        stopped_at: u64,
    ) {
        {
            let mut inner = self.inner.lock().unwrap();
            if inner.audio_busy() || inner.view != PanelView::Hidden {
                return;
            }
            inner.view = PanelView::Retained {
                call,
                company,
                started_at,
                stopped_at,
            };
            inner.saved_until = None;
        }
        self.emit_saved();
    }

    pub(super) fn saved_result(&self, dir: &Path, ready: bool, failed: bool) {
        {
            let mut inner = self.inner.lock().unwrap();
            if !set_result(&mut inner.view, dir, ready, failed) {
                return;
            }
            // Normally the next prompt replaces this panel. Only make way
            // for the one-time comparison when the first notes are ready.
            inner.saved_until = comparison_due(ready, inner.comparison_pending);
        }
        self.emit_saved();
    }

    pub(super) fn expire_saved(&self) {
        {
            let mut inner = self.inner.lock().unwrap();
            if !matches!(
                inner.view,
                PanelView::Saved { .. } | PanelView::Retained { .. }
            ) || inner.saved_until.is_none_or(|at| Instant::now() < at)
            {
                return;
            }
            inner.view = PanelView::Hidden;
        }
        self.emit_saved();
    }

    pub(super) fn emit_saved(&self) {
        logged(
            "saved recording",
            self.app.emit_to(PANEL, EVENT_PANEL, self.panel_view()),
        );
    }
}

#[richos_command::command]
pub fn meeting_open_saved(app: AppHandle, call: String) -> Result<(), String> {
    let m = meetings(&app)?;
    let company = {
        let mut inner = m.inner.lock().unwrap();
        let (PanelView::Saved {
            call: current,
            company,
            ..
        }
        | PanelView::Retained {
            call: current,
            company,
            ..
        }) = &inner.view
        else {
            return Ok(());
        };
        if current != &call {
            return Ok(());
        }
        let company = company.clone();
        inner.view = PanelView::Hidden;
        company
    };
    m.emit_saved();
    open_call_window(
        app,
        "saved-call",
        serde_json::json!({"id":call,"companyId":company}),
    )
}

fn comparison_due(ready: bool, pending: bool) -> Option<Instant> {
    (ready && pending).then(|| Instant::now() + Duration::from_secs(2))
}

fn set_result(view: &mut PanelView, dir: &Path, ready: bool, failed: bool) -> bool {
    let PanelView::Saved {
        session,
        ready: r,
        failed: f,
        ..
    } = view
    else {
        return false;
    };
    if *session != crate::call_filing_host::call_id(dir) {
        return false;
    }
    *r = ready;
    *f = failed;
    true
}

#[cfg(test)]
mod tests {
    use super::*;
    #[test]
    fn routine_and_failed_receipts_stay_until_another_prompt_or_open() {
        assert!(comparison_due(false, false).is_none());
        assert!(comparison_due(false, true).is_none());
        assert!(comparison_due(true, false).is_none());
        assert!(comparison_due(true, true).is_some());
    }
    #[test]
    fn previous_part_cannot_flip_the_current_receipt_to_ready() {
        let mut panel = PanelView::Saved {
            call: "first".into(),
            company: Some("acme".into()),
            session: "second".into(),
            ready: false,
            failed: false,
        };
        assert!(!set_result(&mut panel, Path::new("first"), true, false));
        assert!(set_result(&mut panel, Path::new("second"), false, true));
        assert_eq!(
            serde_json::to_value(&panel).unwrap(),
            serde_json::json!({"view":"saved","call":"first","company":"acme","ready":false,"failed":true})
        );
        assert!(set_result(&mut panel, Path::new("second"), true, false));
        assert!(matches!(
            panel,
            PanelView::Saved {
                ready: true,
                failed: false,
                ..
            }
        ));
        assert!(!set_result(
            &mut PanelView::Hidden,
            Path::new("second"),
            true,
            false
        ));
    }
}
