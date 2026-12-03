//! Undo the last edit using the existing expiring draft. Never synthesize
//! Command-Z, which might undo unrelated work in another application.
use super::{draft_now, insert, timings, v_code_on_main, Draft, Phase, Tool};
use std::sync::atomic::AtomicBool;

fn with_edges(inserted: &str, original: &str) -> String {
    let start = inserted.len() - inserted.trim_start().len();
    let end = inserted.trim_end().len();
    if start >= end {
        return original.to_owned();
    }
    format!(
        "{}{}{}",
        &inserted[..start],
        original.trim(),
        &inserted[end..]
    )
}

impl Tool {
    pub(super) fn original_draft(&mut self) -> Option<Draft> {
        if !self.settings.on || self.secure.is_some() {
            return None;
        }
        let draft = self.drafts.cleanup_subject(draft_now())?;
        (!draft.original.trim().is_empty() && draft.original.trim() != draft.text.trim())
            .then(|| draft.clone())
    }

    pub(super) fn restore_original(&mut self) {
        if self.assistance.is_some()
            || self.cleaner_target.is_some()
            || matches!(
                self.session.phase(),
                Phase::Listening { .. } | Phase::Writing
            )
        {
            timings::feedback(self.capture_seq, "restore_original", "busy");
            return;
        }
        let Some(draft) = self.original_draft() else {
            timings::feedback(self.capture_seq, "restore_original", "no_eligible_draft");
            return;
        };
        self.learning_count = None;
        let replacement = with_edges(&draft.text, &draft.original);
        let result = self
            .cleanup_anchor
            .as_ref()
            .filter(|a| Some(a.source_range()) == draft.range && a.original == draft.text)
            .and_then(|a| {
                a.replace(
                    &replacement,
                    v_code_on_main(&self.app),
                    &AtomicBool::new(false),
                )
                .ok()
            });
        let outcome = match result {
            Some(insert::Replacement::Replaced { text, anchor }) => {
                self.drafts
                    .revised(text, anchor.as_ref().map(|a| a.source_range()), draft_now());
                self.cleanup_anchor = anchor;
                self.close_menu();
                "restored"
            }
            Some(insert::Replacement::Check) => {
                // Dispatch was uncertain. Never retry automatically.
                self.cleanup_anchor = None;
                self.menu_act("original", None);
                "check_destination"
            }
            _ => {
                // No exact target. Offer Copy without touching the clipboard.
                self.menu_act("original", None);
                "copy_offered"
            }
        };
        timings::feedback(self.capture_seq, "restore_original", outcome);
    }
}

#[test]
fn original_keeps_document_spacing_once() {
    assert_eq!(with_edges(" edited ", "  initial  "), " initial ");
    assert_eq!(with_edges("edited", "initial"), "initial");
    assert_eq!(with_edges("改訂\n", "本文"), "本文\n");
}
