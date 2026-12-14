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
        let bytes = serde_json::to_vec(&(company, &self.event, meeting, &notes))
            .map_err(|_| HISTORY_ERROR)?;
        Ok(Linked {
            notes,
            version: format!("{:x}", Sha256::digest(bytes)),
        })
    }
}

impl CallFiling {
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
        let calls = cf::read_calls(&corpus);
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
        assert!(edited.notes[0].text.as_ref().unwrap().ends_with("Tuesday.\n"));
        bc::undo(&folder, &saved.change.id, bc::Source::Rich, 2).unwrap();
        assert_eq!(first, read());
        std::fs::rename(&folder, folder.with_file_name("moved")).unwrap();
        assert!(invitation
            .read_linked(&history, corpus, &Calls::default())
            .is_err());
    }
}
