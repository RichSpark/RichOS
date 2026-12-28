//! One durable visual assignment per original user turn. No background worker,
//! replay of input or deserializable permission. Only the host keeps the Job.
use super::{
    Assignment, AssignmentError as Error, AssignmentKind, AssignmentState as State, Registration,
};
use crate::{
    entity::ThreadBinding,
    ledger::{Ledger, Source, TurnState},
};
use sha2::{Digest, Sha256};
use std::path::{Path, PathBuf};

const FORM: &str = "form-edit-";
pub(super) fn reserved(id: &str) -> bool {
    id.starts_with(PREFIX) || id.starts_with(FORM)
}
const PREFIX: &str = "chart-draft-";
const UNAVAILABLE: &str = "This chart request is no longer current.";
const MOVING: &str = "The pointer may have moved. No draft was started.";
const CREATING: &str = "A new document may already exist. Check TextEdit before trying again.";

pub struct Job {
    state: PathBuf,
    binding: ThreadBinding,
    turn: String,
    id: String,
    digest: String,
    prefix: &'static str,
    field_count: usize,
    next_field: usize,
}

pub(crate) fn owns(record: &Assignment) -> bool {
    record
        .obligation_id
        .strip_prefix(PREFIX)
        .or_else(|| record.obligation_id.strip_prefix(FORM))
        .is_some_and(|turn| {
            !turn.is_empty()
                && record.instruction_ledger_ref == format!("ledger:{}:{}", record.thread_id, turn)
        })
}

pub fn turn(record: &Assignment) -> Option<&str> {
    if !owns(record) {
        return None;
    }
    record
        .obligation_id
        .strip_prefix(PREFIX)
        .or_else(|| record.obligation_id.strip_prefix(FORM))
}

pub(super) fn interruption(row: &Assignment) -> &str {
    let state = row.state;
    if row.obligation_id.starts_with(FORM) {
        return match state {
            // Each step was recorded under the assignment lock before
            // dispatch. Never infer success or replay it after interruption.
            State::Preparing | State::Running => &row.detail,
            _ => "Stopped before editing.",
        };
    }
    match state {
        State::Running => CREATING,
        State::Preparing => MOVING,
        _ => "The chart request stopped before moving the pointer or creating a draft.",
    }
}

// Only the in-memory owner could deliver a native operation. At launch
// that owner is gone. Preserve the last possible effect, never recreate it.
fn close(row: &mut Assignment) {
    if owns(row) && row.state.is_open() {
        row.detail = interruption(row).into();
        row.state = State::Interrupted;
        row.updated_at_ms = super::now_ms();
    }
}

pub(crate) fn retire_orphans(state: &Path) -> usize {
    let Ok(scan) = super::scan_open(state) else {
        return 1;
    };
    scan.unreadable.len()
        + scan
            .rows
            .iter()
            .filter(|row| owns(row))
            .filter(|row| {
                super::update(state, &row.entity_id, &row.thread_id, &row.id, close).is_err()
            })
            .count()
}

impl Job {
    pub fn register(
        state: &Path,
        ledger: &Ledger,
        binding: &ThreadBinding,
        turn: &str,
    ) -> Result<Self, Error> {
        Self::register_task(state, ledger, binding, turn, PREFIX)
    }

    pub fn register_form(
        state: &Path,
        ledger: &Ledger,
        binding: &ThreadBinding,
        turn: &str,
        count: usize,
    ) -> Result<Self, Error> {
        if !(1..=crate::vision::form::MAX_FIELDS).contains(&count) {
            return Err(Error(UNAVAILABLE.into()));
        }
        let mut job = Self::register_task(state, ledger, binding, turn, FORM)?;
        job.field_count = count;
        Ok(job)
    }

    fn register_task(
        state: &Path,
        ledger: &Ledger,
        binding: &ThreadBinding,
        turn: &str,
        prefix: &'static str,
    ) -> Result<Self, Error> {
        let entity = binding.entity_id().to_string();
        let thread = binding.thread_id();
        let original = ledger
            .thread_turn_scoped(binding, turn)
            .ok()
            .flatten()
            .filter(|t| {
                !t.pressed
                    && !t.quarantined
                    && !t.voice_note
                    && t.superseded_by.is_none()
                    && t.stop_requested_at.is_none()
                    && matches!(t.source, Source::Text | Source::Jam)
                    && matches!(
                        t.state,
                        TurnState::Received | TurnState::InFlight | TurnState::Completed
                    )
            })
            .ok_or_else(|| Error(UNAVAILABLE.into()))?;
        let reference = format!("ledger:{thread}:{turn}");
        let digest = format!("{:x}", Sha256::digest(original.user_text.as_bytes()));
        // A replay can have identical text but has no original PromptReceived.
        crate::work_host::verified_instruction(state, &entity, thread, &reference, &digest)
            .map_err(|s| Error(s.into()))?;
        let _lock = super::lock_updates(state, &entity, thread)?;
        if super::read_all(state, &entity, thread)?
            .iter()
            .any(|row| row.instruction_ledger_ref == reference)
        {
            return Err(Error(
                "This request already has an assignment. Check its result.".into(),
            ));
        }
        let receipt = super::register_locked(
            state,
            &Registration {
                entity_id: entity,
                thread_id: thread.into(),
                obligation_id: format!("{prefix}{turn}"),
                instruction_ledger_ref: reference,
                instruction_sha256: digest.clone(),
                title: if prefix == FORM {
                    "Update selected form fields"
                } else {
                    "Read the selected chart into a new TextEdit draft"
                }
                .into(),
                repositories: vec![],
                needs_screen: true,
            },
            AssignmentKind::Task,
        )?;
        Ok(Self {
            state: state.into(),
            binding: binding.clone(),
            turn: turn.into(),
            id: receipt.id,
            digest,
            prefix,
            field_count: 0,
            next_field: 0,
        })
    }

    pub fn id(&self) -> &str {
        &self.id
    }

    fn valid(&self, record: &Assignment, ledger: &Ledger) -> bool {
        let thread = self.binding.thread_id();
        record.id == self.id
            && record.entity_id == self.binding.entity_id().as_str()
            && record.thread_id == thread
            && record.obligation_id == format!("{}{}", self.prefix, self.turn)
            && record.instruction_ledger_ref == format!("ledger:{thread}:{}", self.turn)
            && record.instruction_sha256 == self.digest
            && record.user_stop_requested_at_ms.is_none()
            && ledger
                .thread_turn_scoped(&self.binding, &self.turn)
                .ok()
                .flatten()
                .is_some_and(|turn| {
                    turn.superseded_by.is_none()
                        && turn.stop_requested_at.is_none()
                        && matches!(
                            turn.state,
                            TurnState::Received | TurnState::InFlight | TurnState::Completed
                        )
                })
    }

    fn transition(
        &self,
        ledger: &Ledger,
        from: State,
        to: State,
        detail: &str,
    ) -> Result<(), Error> {
        let entity = self.binding.entity_id().as_str();
        let thread = self.binding.thread_id();
        let _lock = super::lock_updates(&self.state, entity, thread)?;
        let mut record = super::read(&self.state, entity, thread, &self.id)?;
        if !self.valid(&record, ledger) || record.state != from {
            return Err(Error(UNAVAILABLE.into()));
        }
        record.state = to;
        record.detail = super::sanitize_line(detail)?;
        record.updated_at_ms = super::now_ms();
        super::write(
            &super::folder(&self.state, entity, thread)?.join(format!("{}.json", self.id)),
            &record,
        )
    }

    /// Read the assignment again at each input boundary. Another control
    /// (including Quit) can stop work outside the review that started it.
    pub fn live(&self, ledger: &Ledger) -> bool {
        super::read(
            &self.state,
            self.binding.entity_id().as_str(),
            self.binding.thread_id(),
            &self.id,
        )
        .is_ok_and(|record| self.valid(&record, ledger) && record.state.is_open())
    }

    /// A lost creation response must stay uncertain even if the helper exits.
    pub fn interrupted(self) -> Result<(), Error> {
        super::update(
            &self.state,
            self.binding.entity_id().as_str(),
            self.binding.thread_id(),
            &self.id,
            |row| {
                if row.instruction_sha256 == self.digest {
                    close(row);
                }
            },
        )
        .map(|_| ())
    }
    pub fn form_review(&self, ledger: &Ledger) -> Result<(), Error> {
        if self.prefix != FORM {
            return Err(Error(UNAVAILABLE.into()));
        }
        self.transition(
            ledger,
            State::Registered,
            State::Blocked,
            "Waiting for review of the selected fields.",
        )
    }

    pub fn before_field(&mut self, ledger: &Ledger, index: usize) -> Result<(), Error> {
        if self.prefix != FORM || index != self.next_field || index >= self.field_count {
            return Err(Error(UNAVAILABLE.into()));
        }
        let from = if index == 0 { State::Blocked } else { State::Running };
        let detail = format!("Field {} of {} may have changed. Check it before continuing. Verified changes before this field: {index}.", index+1, self.field_count);
        self.transition(ledger,from,State::Running,&detail)?;
        self.next_field += 1;
        Ok(())
    }

    pub fn keep_draft(self, ledger:&Ledger, text:&str) -> Result<(), Error> {
        if self.prefix != FORM {return Err(Error(UNAVAILABLE.into()));}
        let detail = text.replace('\n', " · ");
        let status = if detail.chars().count()<=160 { detail.as_str() } else {
            "Draft in this conversation only. I didn’t edit the page."
        };
        self.transition(ledger,State::Blocked,State::Settled,status)
    }

    pub fn form_complete(self, ledger: &Ledger) -> Result<&'static str, Error> {
        if self.prefix != FORM || self.next_field != self.field_count {
            return Err(Error(UNAVAILABLE.into()));
        }
        let detail="I checked the new values on the page. I didn’t press Save or Submit. The site may have saved the changes automatically.";
        self.verified(ledger, detail)?;
        Ok(detail)
    }

    pub(crate) fn ready(&self, ledger: &Ledger) -> Result<(), Error> {
        self.transition(
            ledger,
            State::Registered,
            State::Blocked,
            "Waiting for you to review the chart and draft.",
        )
    }
    pub(crate) fn before_hover(&self, ledger: &Ledger) -> Result<(), Error> {
        self.transition(ledger, State::Blocked, State::Preparing, MOVING)
    }
    pub(crate) fn before_creation(&self, ledger: &Ledger) -> Result<(), Error> {
        self.transition(ledger, State::Preparing, State::Running, CREATING)
    }
    pub(crate) fn verified(self, ledger: &Ledger, detail: &str) -> Result<(), Error> {
        self.transition(ledger, State::Running, State::Settled, detail)
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    #[test]
    fn chart_is_bound_to_one_original_turn_and_never_repeats_an_effect() {
        let root = std::env::temp_dir().join(crate::util::new_id("chart-job"));
        std::fs::create_dir_all(&root).unwrap();
        let state = root.join("engine-state");
        let mut ledger = Ledger::open(root.join("conversation-ledger.jsonl")).unwrap();
        let company = crate::entity::EntityId::parse("company").unwrap();
        let thread = ledger.create_thread("chart", &company).unwrap();
        let b = ledger.thread_binding(&thread).unwrap();
        let other = ledger.create_thread("other", &company).unwrap();
        let turn = ledger
            .record_prompt_received(&b, "Read chart into a draft", Source::Text)
            .unwrap();
        assert!(Job::register(
            &state,
            &ledger,
            &ledger.thread_binding(&other).unwrap(),
            &turn
        )
        .is_err());
        ledger.mark_turn_started(&turn, "conversation").unwrap();
        ledger.complete_turn(&turn, "end_turn").unwrap();
        let job = Job::register(&state, &ledger, &b, &turn).unwrap();
        assert!(job.before_hover(&ledger).is_err());
        job.ready(&ledger).unwrap();
        assert!(job.before_creation(&ledger).is_err());
        job.before_hover(&ledger).unwrap();
        assert!(job.before_hover(&ledger).is_err());
        job.before_creation(&ledger).unwrap();
        assert!(job.before_creation(&ledger).is_err());
        let record = super::super::read(&state, "company", &thread, job.id()).unwrap();
        assert!(owns(&record));
        assert_eq!(record.detail, CREATING);
        job.verified(&ledger, "The new document contains the verified figure.")
            .unwrap();
        assert!(Job::register(&state, &ledger, &b, &turn).is_err());
        let next = ledger
            .record_prompt_received(&b, "Read a second chart", Source::Text)
            .unwrap();
        let job = Job::register(&state, &ledger, &b, &next).unwrap();
        job.ready(&ledger).unwrap();
        super::super::record_user_stop(&state, "company", &thread, job.id()).unwrap();
        assert!(job.before_hover(&ledger).is_err());
        let replay = ledger.replay_turn(&b, &next).unwrap();
        assert!(Job::register(&state, &ledger, &b, &replay).is_err());
        let third = ledger
            .record_prompt_received(&b, "New chart draft", Source::Text)
            .unwrap();
        let job = Job::register(&state, &ledger, &b, &third).unwrap();
        let id = job.id().to_owned();
        job.ready(&ledger).unwrap();
        job.before_hover(&ledger).unwrap();
        job.before_creation(&ledger).unwrap();
        drop(job);
        assert_eq!(crate::recovery::reconcile(&state).chart_recovery_errors, 0);
        assert_eq!(crate::recovery::reconcile(&state).chart_recovery_errors, 0);
        let uncertain = super::super::read(&state, "company", &thread, &id).unwrap();
        assert_eq!(uncertain.state, State::Interrupted);
        assert_eq!(uncertain.detail, CREATING);
        assert!(!uncertain.accepts_input());
        assert!(uncertain.user_stop_requested_at_ms.is_none());
        let done = super::super::read(&state, "company", &thread, &record.id).unwrap();
        assert_eq!(done.state, State::Settled);
        let fourth = ledger
            .record_prompt_received(&b, "Read a chart", Source::Text)
            .unwrap();
        let job = Job::register(&state, &ledger, &b, &fourth).unwrap();
        job.ready(&ledger).unwrap();
        let id = job.id().to_owned();
        job.interrupted().unwrap();
        let stopped = super::super::read(&state, "company", &thread, &id).unwrap();
        assert_eq!(stopped.detail, interruption(&stopped));
        assert!(Job::register(&state, &ledger, &b, &third).is_err());
        let edit = ledger
            .record_prompt_received(&b, "Update both address fields", Source::Text)
            .unwrap();
        let mut job = Job::register_form(&state, &ledger, &b, &edit, 2).unwrap();
        assert!(Job::register(&state, &ledger, &b, &edit).is_err());
        assert!(job.before_field(&ledger, 0).is_err());
        job.form_review(&ledger).unwrap();
        assert!(job.before_field(&ledger, 1).is_err());
        job.before_field(&ledger, 0).unwrap();
        assert!(job.before_field(&ledger, 0).is_err());
        let id = job.id().to_owned();
        job.interrupted().unwrap();
        let partial = super::super::read(&state, "company", &thread, &id).unwrap();
        assert!(partial.detail.starts_with("Field 1 of 2 may have changed"));
        assert_eq!(super::turn(&partial), Some(edit.as_str()));
        assert!(Job::register_form(&state, &ledger, &b, &edit, 2).is_err());
        for n in [1, 6] {
            let turn = ledger.record_prompt_received(&b, "Change the selected fields", Source::Text).unwrap();
            let mut job = Job::register_form(&state, &ledger, &b, &turn, n).unwrap();
            job.form_review(&ledger).unwrap();
            for i in 0..n {
                assert!(job.before_field(&ledger,i+1).is_err());
                job.before_field(&ledger,i).unwrap();
                assert!(job.before_field(&ledger,i).is_err());
            }
            assert!(job.before_field(&ledger,n).is_err());
            assert!(job.form_complete(&ledger).is_ok());
        }
        drop(ledger);
        std::fs::remove_dir_all(root).unwrap();
    }
}
