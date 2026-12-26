//! Only calls linked to the invitation in its current company. The list
//! may suggest title matches too. Evidence never comes from those alone.
use super::*;
use serde::Serialize;
use sha2::{Digest, Sha256};

#[derive(Debug, PartialEq, Serialize)]
#[serde(rename_all = "camelCase")]
pub(crate) struct Note {
    pub id: String,
    pub at: u64,
    pub title: String,
    pub text: Option<String>,
    pub partial: bool,
}

#[derive(Debug, PartialEq)]
pub(crate) struct Linked {
    pub notes: Vec<Note>,
    pub version: String,
}

impl Earlier {
    fn read_linked(
        &self,
        history: &History,
        corpus: &Path,
        filing: &Calls,
    ) -> Result<Linked, String> {
        let company = self.company.as_deref().ok_or(HISTORY_ERROR)?;
        let meeting = self.meeting.as_ref().ok_or(HISTORY_ERROR)?;
        if self.reason.is_some() || history.unavailable > 0 {
            return Err(HISTORY_ERROR.into());
        }
        let mut notes = Vec::new();
        for row in history
            .calls
            .iter()
            .rev()
            .filter(|row| row.linked_to(company, &self.event, meeting, &self.mine))
        {
            let file = filing.get(&row.id);
            let first = row
                .current_folder(corpus, file)
                .map_err(|_| HISTORY_ERROR)?;
            bc::recover(&first).map_err(|_| HISTORY_ERROR)?;
            let text = row
                .brief(corpus, file)
                .map_err(|_| HISTORY_ERROR)?
                .filter(|text| !text.trim().is_empty());
            notes.push(Note {
                id: row.id.clone(),
                at: row.facts.started_at,
                title: row.title.clone(),
                text,
                partial: row.interrupted || row.missing_transcripts > 0,
            });
        }
        // A change of calendar identity can change who counts as a guest
        // even when the invitation and the notes themselves are unchanged.
        let guests = meeting.others(&self.mine);
        let bytes = serde_json::to_vec(&(company, &self.event, meeting, guests, &notes))
            .map_err(|_| HISTORY_ERROR)?;
        Ok(Linked {
            notes,
            version: format!("{:x}", Sha256::digest(bytes)),
        })
    }
}

impl CallFiling {
    pub(crate) fn briefing_scope(
        &self,
        event: &richos_core::meeting_calendar::CalendarMeeting,
    ) -> Option<(String, String, Vec<String>, bool)> {
        let companies = self.companies();
        let external = self.external(&event.event_id, event.starts_at, &companies);
        let target = self
            .upcoming
            .lock()
            .ok()?
            .earlier(Some(&event.event_id), &companies);
        let company = target.company?;
        let label = companies.iter().find(|c| c.id == company)?.name.clone();
        let people = target
            .meeting?
            .others(&target.mine)
            .iter()
            .map(|p| p.said())
            .collect();
        Some((company, label, people, external))
    }

    pub(crate) fn linked_for(
        &self,
        event: &str,
        start: u64,
        company: &str,
    ) -> Result<Linked, String> {
        let scope = || {
            let companies = self.companies();
            self.upcoming
                .lock()
                .unwrap()
                .earlier(Some(event), &companies)
        };
        let target = scope();
        if target.company.as_deref() != Some(company)
            || target.meeting.as_ref().map(|m| m.starts_at) != Some(start)
        {
            return Err(HISTORY_ERROR.into());
        }
        self.linked_notes(&target, scope)
    }

    fn linked_notes(
        &self,
        target: &Earlier,
        scope: impl Fn() -> Earlier,
    ) -> Result<Linked, String> {
        if self.history.lock().unwrap().is_none() {
            self.history_rows()?;
        }
        let history = self.history.lock().unwrap().clone().ok_or(HISTORY_ERROR)?;
        let corpus = self.corpus();
        let calls = cf::checked_calls(&corpus).map_err(|_| HISTORY_ERROR)?;
        let linked = target.read_linked(&history, &corpus, &calls)?;
        if scope() != *target
            || self
                .history
                .lock()
                .unwrap()
                .as_ref()
                .is_none_or(|h| !Arc::ptr_eq(h, &history))
            || {
                let moving = self.moving.lock().unwrap();
                linked
                    .notes
                    .iter()
                    .any(|note| moving.contains_key(&note.id))
            }
        {
            return Err(HISTORY_ERROR.into());
        }
        Ok(linked)
    }
}

// Use the just-filed call as the invitation for a retrospective comparison.
// No calendar connection is needed. A company or title alone cannot link calls.
impl CallFiling {
    pub(crate) fn through_call(&self, company: &str, id: &str) -> Option<Linked> {
        if self.history.lock().ok()?.is_none() {
            self.history_rows().ok()?;
        }
        let history = self.history.lock().ok()?.clone()?;
        let row = history
            .calls
            .iter()
            .find(|r| r.id == id && r.company.as_deref() == Some(company))?;
        if row.ended_at == 0 || row.interrupted || row.missing_transcripts != 0 {
            return None;
        }
        let mut invitation = row
            .facts
            .filing
            .as_ref()
            .and_then(|f| f.meeting.clone())
            .unwrap_or_default();
        invitation.starts_at = row.ended_at.checked_add(1)?;
        let event = row.facts.event_id.clone().unwrap_or_default();
        let target = Earlier {
            company: Some(company.to_owned()),
            meeting: Some(invitation),
            event,
            mine: self.upcoming.lock().ok()?.mine.clone(),
            reason: None,
        };
        let corpus = self.corpus();
        let filing = cf::checked_calls(&corpus).ok()?;
        let linked = target.read_linked(&history, &corpus, &filing).ok()?;
        // Use only complete, current evidence. No truncated or reordered history.
        if linked.notes.len() < 2
            || linked.notes.last()?.id != id
            || linked.notes.iter().any(|n| n.partial || n.text.is_none())
            || self
                .history
                .lock()
                .ok()?
                .as_ref()
                .is_none_or(|h| !Arc::ptr_eq(h, &history))
            || !self.companies().iter().any(|c| c.id == company)
        {
            return None;
        }
        let moving = self.moving.lock().ok()?;
        if linked.notes.iter().any(|n| moving.contains_key(&n.id)) {
            return None;
        }
        Some(linked)
    }
}
#[cfg(test)]
mod tests {
    use super::*;
    #[test]
    fn chronological_full_briefs_change_on_edit_and_undo_without_title_or_company_leaks() {
        let root = tempfile::tempdir().unwrap();
        let corpus = root.path();
        let companies = ["a", "b"].map(|id| Company {
            id: id.into(),
            name: id.into(),
            domains: Default::default(),
        });
        let meeting = Meeting {
            title: "Orchid pricing".into(),
            starts_at: 200,
            ..Default::default()
        };
        let invitation = Earlier {
            company: Some("a".into()),
            event: "one".into(),
            meeting: Some(meeting.clone()),
            mine: Default::default(),
            reason: None,
        };
        for (id, co, event, at) in [
            ("old", "a", "one", 10),
            ("new", "a", "one", 90),
            ("other", "b", "one", 20),
            ("title", "a", "", 40),
        ] {
            let dir = meeting_notes::meeting_zone(corpus, Some(co)).join(id);
            std::fs::create_dir_all(&dir).unwrap();
            let facts = MeetingFacts {
                entity: Some(co.into()),
                title: Some(meeting.title.clone()),
                event_id: Some(event.into()),
                started_at: at,
                ended_at: at + 5,
                ..Default::default()
            };
            meeting_notes::write_facts(&dir, &facts).unwrap();
            if id != "new" {
                std::fs::write(
                    dir.join(meeting_notes::BRIEF_FILE),
                    format!("{}\nTerms due Friday.\n", "Notes. ".repeat(500)),
                )
                .unwrap();
            }
        }
        let history = History::read(corpus, &companies).unwrap();
        let read = || {
            invitation
                .read_linked(&history, corpus, &Calls::default())
                .unwrap()
        };
        let first = read();
        let mut moved = Earlier {
            company: invitation.company.clone(),
            event: invitation.event.clone(),
            meeting: Some(meeting.clone()),
            mine: Default::default(),
            reason: None,
        };
        moved.meeting.as_mut().unwrap().starts_at += 1;
        let rescheduled = moved
            .read_linked(&history, corpus, &Calls::default())
            .unwrap();
        assert_ne!(first.version, rescheduled.version);
        assert_eq!(
            first
                .notes
                .iter()
                .map(|n| n.id.as_str())
                .collect::<Vec<_>>(),
            ["old", "new"]
        );
        assert!(first.notes[1].text.is_none());
        assert!(first.notes[0].text.as_ref().unwrap().ends_with("Friday.\n"));
        let folder = meeting_notes::meeting_zone(corpus, Some("a")).join("old");
        let saved = bc::correct(&folder, "Friday", "Tuesday", bc::Source::Rich, None, 1).unwrap();
        let edited = read();
        assert_ne!(first.version, edited.version);
        assert!(edited.notes[0]
            .text
            .as_ref()
            .unwrap()
            .ends_with("Tuesday.\n"));
        bc::undo(&folder, &saved.change.id, bc::Source::Rich, 2).unwrap();
        assert_eq!(first, read());
        std::fs::rename(&folder, folder.with_file_name("moved")).unwrap();
        assert!(invitation
            .read_linked(&history, corpus, &Calls::default())
            .is_err());
    }
}
