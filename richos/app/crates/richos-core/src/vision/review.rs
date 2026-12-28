//! The review owns the point, the original local labels and the canonical
//! site. None of these come back from the approval button.
use super::{Point, Reading};
use crate::assignment::{chart::Job, AssignmentError};
use crate::{
    read_view::{SpineReader, SpineView},
    Ledger,
};

pub struct Review {
    job: Job,
    point: Point,
    site: String,
}

impl Review {
    /// The host derives the site from the bound browser page. Accept only a
    /// host name, never credentials, a path, query, fragment or page title.
    pub fn new(
        job: Job,
        ledger: &Ledger,
        point: Point,
        site: String,
    ) -> Result<Self, AssignmentError> {
        if site.len() > 253
            || site.split('.').any(|part| {
                part.is_empty()
                    || part.len() > 63
                    || part.starts_with('-')
                    || part.ends_with('-')
                    || part
                        .bytes()
                        .any(|c| !c.is_ascii_alphanumeric() && c != b'-')
            })
        {
            job.interrupted()?;
            return Err(AssignmentError(
                "The chart labels or site could not be confirmed.".into(),
            ));
        }
        if let Err(err) = job.ready(ledger) {
            job.interrupted()?;
            return Err(err);
        }
        Ok(Self { job, point, site })
    }

    pub fn job(&self) -> &Job {
        &self.job
    }
    pub fn subject(&self) -> String {
        let point = &self.point;
        let series = format!("{} · {}", point.series(), point.period);
        if point.title.is_empty() || point.title == point.series() {
            return series;
        }
        let mut title: String = point.title.chars().take(80).collect();
        if title.len() < point.title.len() {
            title.push('…');
        }
        format!("{title} · {series}")
    }
    pub fn point(&self) -> &Point {
        &self.point
    }
    pub fn site(&self) -> &str {
        &self.site
    }
    pub fn cancel(self) -> Result<(), AssignmentError> {
        self.job.interrupted()
    }

    /// The caller retains the actual objects, checks the grant at dispatch
    /// and supplies fresh ledger views. Approval is consumed even on error.
    pub fn allow_once(
        self,
        current: impl Fn() -> bool,
        reader: &SpineReader,
        sample: impl FnOnce(&Point, &dyn Fn() -> bool) -> Option<Reading>,
        create_and_verify: impl FnOnce(&str, &dyn Fn() -> bool) -> bool,
    ) -> Result<(String, Reading), AssignmentError> {
        let stopped = || AssignmentError("The chart is no longer current.".into());
        let live = || current() && self.job.live(reader.snapshot().ledger());
        let result = (|| {
            if !live() {
                return Err(stopped());
            }
            self.job.before_hover(reader.snapshot().ledger())?;
            if !live() {
                return Err(stopped());
            }
            let r = sample(&self.point, &live)
                .filter(|r|r.series==self.point.series() && r.period==self.point.period)
                .ok_or_else(|| if live() {
                    AssignmentError("I couldn’t verify the tooltip. Which series and period did you mean? No draft was started.".into())
                } else {stopped()})?;
            if !live() {
                return Err(stopped());
            }
            // Preserve the identifying title when copying a figure from
            // one of several charts. Never truncate it in the draft.
            let source = if r.multiple && self.point.title != r.series {
                format!("{} · {}", self.point.title, r.series)
            } else {
                r.series.clone()
            };
            let text = format!(
                "{source} · {} · {}\nFrom {}",
                r.period, r.displayed, self.site
            );
            // The assignment detail is capped at 160 characters. Never
            // write a value whose source would be lost from the receipt.
            if text.replace('\n', " · ").chars().count() > 160 {
                return Err(AssignmentError(
                    "The full source would not fit on the draft receipt.".into(),
                ));
            }
            self.job.before_creation(reader.snapshot().ledger())?;
            if !live() || !create_and_verify(&text, &live) {
                return Err(AssignmentError(
                    "Check TextEdit before trying again. A new document may already exist.".into(),
                ));
            }
            Ok((text, r))
        })();
        match result {
            Ok((text, reading)) => {
                self.job
                    .verified(reader.snapshot().ledger(), &text.replace('\n', " · "))?;
                Ok((text, reading))
            }
            Err(error) => {
                self.job.interrupted()?;
                Err(error)
            }
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::{entity::EntityId, Source, Spine};
    use std::cell::Cell;

    #[test]
    fn review_binds_site_period_subject_and_one_new_draft() {
        for case in [
            "ok",
            "multiple",
            "site",
            "label",
            "uncertain",
            "stop",
            "lost",
            "expired",
        ] {
            let root = std::env::temp_dir().join(crate::util::new_id("chart-review"));
            std::fs::create_dir_all(&root).unwrap();
            let state = root.join("engine-state");
            let mut ledger = Ledger::open(root.join("conversation-ledger.jsonl")).unwrap();
            let entity = EntityId::parse("company").unwrap();
            let thread = ledger.create_thread("Chart", &entity).unwrap();
            let binding = ledger.thread_binding(&thread).unwrap();
            let turn = ledger
                .record_prompt_received(&binding, "Read Q4 into a draft", Source::Text)
                .unwrap();
            let job = Job::register(&state, &ledger, &binding, &turn).unwrap();
            let id = job.id().to_owned();
            let point = Point {
                multiple: false,
                x: 40,
                y: 15,
                title: "Quarterly sales".into(),
                legend: "West".into(),
                period: "Q4".into(),
            };
            let site = if case == "site" {
                "user:password@site.org/path#data"
            } else {
                "sales.example.org"
            };
            let review = Review::new(job, &ledger, point, site.into());
            let mut spine = Spine::new(ledger);
            let reader = spine.reader();
            let moved = Cell::new(0);
            let written = Cell::new(0);
            let result = review.and_then(|card| {
                assert_eq!(card.subject(), "Quarterly sales · West · Q4");
                card.allow_once(
                    || case != "expired",
                    &reader,
                    |point, live| {
                        assert_eq!((point.x, point.y), (40, 15));
                        assert!(live());
                        moved.set(moved.get() + 1);
                        if case == "stop" {
                            crate::assignment::record_user_stop(&state, "company", &thread, &id)
                                .unwrap();
                            assert!(!live());
                        }
                        if case == "uncertain" {
                            return None;
                        }
                        Some(Reading {
                            multiple: case == "multiple",
                            series: if case == "label" { "East" } else { "West" }.into(),
                            period: "Q4".into(),
                            line: "Sales: USD 4200".into(),
                            displayed: "USD 4200".into(),
                        })
                    },
                    |text, live| {
                        assert!(live());
                        let prefix = if case == "multiple" {
                            "Quarterly sales · "
                        } else {
                            ""
                        };
                        assert_eq!(
                            text,
                            format!("{prefix}West · Q4 · USD 4200\nFrom sales.example.org")
                        );
                        written.set(written.get() + 1);
                        case != "lost"
                    },
                )
            });
            assert_eq!(result.is_ok(), matches!(case, "ok" | "multiple"), "{case}");
            if let Ok((text, read)) = &result {
                assert_eq!(read.displayed, "USD 4200");
                assert_eq!(read.period, "Q4");
                assert!(text.contains(&read.displayed));
            }
            assert_eq!(moved.get(), i32::from(!matches!(case, "site" | "expired")));
            assert_eq!(
                written.get(),
                i32::from(matches!(case, "ok" | "multiple" | "lost"))
            );
            let row = crate::assignment::read(&state, "company", &thread, &id).unwrap();
            assert!(!row.accepts_input());
            if case == "lost" {
                assert!(row.detail.contains("Check TextEdit"));
            }
            assert!(Job::register(&state, spine.ledger(), &binding, &turn).is_err());
            drop(spine);
            std::fs::remove_dir_all(root).unwrap();
        }
    }
}
