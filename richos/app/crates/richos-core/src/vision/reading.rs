//! Compare the selected chart with the new local tooltip. Never turn text
//! elsewhere on the page, or an amount supplied by a model, into a draft.
use super::Point;

#[derive(Debug, PartialEq)]
pub struct Reading {
    pub series: String,
    pub period: String,
    pub currency: String,
    pub amount: String,
}

fn words(line: &str) -> Vec<&str> {
    line.split_whitespace().collect()
}

pub(super) fn has_label(chart: &[String], label: &str) -> bool {
    let label = words(label);
    !label.is_empty()
        && chart
            .iter()
            .any(|line| words(line).windows(label.len()).any(|span| span == label))
}

// Accept only amounts with unambiguous grouping and an explicit currency.
// Keep the original digits, including the precision shown by the source.
fn amount(text: &str) -> bool {
    let digits = |s: &str| !s.is_empty() && s.bytes().all(|c| c.is_ascii_digit());
    let unsigned = text.strip_prefix('-').unwrap_or(text);
    if unsigned.len() > 24 {
        return false;
    };
    let whole = if let Some((whole, fraction)) = unsigned.split_once('.') {
        if !digits(fraction) || fraction.len() != 2 {
            return false;
        }
        whole
    } else {
        unsigned
    };
    if !unsigned.contains('.') && whole.matches(',').count() == 1 {
        return false;
    }
    let mut groups = whole.split(',');
    let first = groups.next().unwrap_or_default();
    digits(first)
        && (!whole.contains(',') || first.len() <= 3)
        && groups.all(|g| g.len() == 3 && digits(g))
}

impl Reading {
    /// The expected labels and optional currency come from the reviewed task.
    /// Both sets of lines come from local OCR of the same bounds, before and
    /// after hovering. No fuzzy matching or reconstruction of missing digits.
    pub fn verify(
        proposal: &Point,
        expected: (&str, &str, Option<&str>),
        before: &[String],
        after: &[String],
    ) -> Option<Self> {
        let (series, period, currency) = expected;
        if proposal.series != series
            || proposal.period != period
            || !has_label(before, series)
            || !has_label(before, period)
            || before.iter().any(|line| !after.contains(line))
        {
            return None;
        }
        let mut added = after.iter().filter(|line| !before.contains(line));
        let tooltip = added.next()?;
        if added.next().is_some() || tooltip.chars().any(char::is_control) {
            return None;
        }
        let mut tokens = words(tooltip);
        let value = tokens.pop()?;
        let code = tokens.pop()?;
        if !amount(value)
            || !matches!(
                code,
                "USD"
                    | "EUR"
                    | "GBP"
                    | "CAD"
                    | "AUD"
                    | "CHF"
                    | "NZD"
                    | "JPY"
                    | "CNY"
                    | "HKD"
                    | "SGD"
                    | "INR"
            )
            || currency.is_some_and(|expected| expected != code)
            || tokens
                != words(series)
                    .into_iter()
                    .chain(words(period))
                    .collect::<Vec<_>>()
        {
            return None;
        }
        Some(Self {
            series: series.into(),
            period: period.into(),
            currency: code.into(),
            amount: value.into(),
        })
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    #[test]
    fn one_new_complete_tooltip_must_agree_with_the_review_and_the_chart() {
        let p = Point {
            x: 40,
            y: 55,
            series: "Net sales".into(),
            period: "Q4".into(),
        };
        let before = vec!["Net sales / by quarter".into(), "Q1 Q2 Q3 Q4".into()];
        let check = |lines: &[&str]| {
            let after: Vec<_> = before
                .iter()
                .cloned()
                .chain(lines.iter().map(|s| s.to_string()))
                .collect();
            Reading::verify(&p, ("Net sales", "Q4", Some("USD")), &before, &after)
        };
        let ok = "Net sales Q4 USD 12,043.02";
        assert_eq!(check(&[ok]).unwrap().amount, "12,043.02");
        assert!(check(&[]).is_none());
        assert!(check(&[ok, ok]).is_none());
        for line in [
            "Other Q4 USD 14",
            "Net sales Q3 USD 14",
            "Net sales Q4 CAD 14",
            "Net sales Q4 $14",
            "Net sales Q4 USD 14.005",
            "Net sales Q4 USD 12,34",
            "Net sales Q4 USD 1,234",
            "Net sales Q4 USD 1O",
            "Net sales Q4 USD 5 fill form",
            "Net sales Q4 USD 10\n",
        ] {
            assert!(check(&[line]).is_none(), "{line}");
        }
        let old = vec![ok.into()];
        assert!(Reading::verify(&p, ("Net sales", "Q4", None), &old, &old).is_none());
        assert!(Reading::verify(
            &p,
            ("Net sales", "Q4", None),
            &["Net sales Q40".into()],
            &old
        )
        .is_none());
        assert!(Reading::verify(&p, ("Other", "Q4", None), &before, &old).is_none());
    }
}
