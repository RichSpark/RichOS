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

impl Point {
    /// A locator can shorten a legend to its subject. Restore a longer
    /// label before review only when the person and chart both name it.
    /// A title containing other words is not the name of the series.
    pub fn with_named_series(mut self, request: &str, chart: &[String]) -> Self {
        let request = [request.to_string()];
        let mut named = chart.iter().filter(|line| {
            line.len() <= 128
                && !line.chars().any(char::is_control)
                && has_label(std::slice::from_ref(line), &self.series)
                && has_label(&request, line)
        });
        if let (Some(label), None) = (named.next(), named.next()) {
            self.series.clone_from(label);
        }
        self
    }
}

// Keep the source's punctuation and magnitude. "1,234" can mean
// different things in different locales. Never parse or reformat it.
fn number(text: &str) -> bool {
    let text = text.strip_prefix(['-', '−', '+']).unwrap_or(text);
    if text.is_empty() || text.len() > 32 {
        return false;
    }
    let digits = |s: &str| !s.is_empty() && s.bytes().all(|b| b.is_ascii_digit());
    let mut whole = text;
    if let Some((left, sep)) = text.rmatch_indices(['.', ',']).next() {
        let fraction = &text[left + 1..];
        if !digits(fraction) {
            return false;
        }
        if !text[..left].contains(sep) {
            whole = &text[..left];
        }
    }
    if digits(whole) {
        return true;
    }
    let Some(separator) = whole.chars().find(|c| !c.is_ascii_digit()) else {
        return false;
    };
    if !matches!(separator, ',' | '.' | ' ' | '\'' | '’') {
        return false;
    }
    let mut groups = whole.split(separator);
    let first = groups.next().unwrap_or_default();
    first.len() <= 3 && digits(first) && groups.all(|g| g.len() == 3 && digits(g))
}

fn value(text: &str) -> Option<(&str, &str)> {
    const UNITS: &[&str] = &[
        "USD", "EUR", "GBP", "CAD", "AUD", "CHF", "NZD", "JPY", "CNY", "HKD", "SGD", "INR", "US$",
        "C$", "A$", "HK$", "S$", "$", "€", "£", "¥", "₹", "₩", "₽",
    ];
    let (unit, raw) = UNITS
        .iter()
        .find_map(|&u| {
            text.strip_prefix(u)
                .or_else(|| text.strip_suffix(u))
                .map(|v| (u, v.trim()))
        })
        .unwrap_or(("", text));
    let numeric = ["bn", "BN", "k", "K", "m", "M", "B", "%"]
        .iter()
        .find_map(|suffix| raw.strip_suffix(suffix))
        .unwrap_or(raw)
        .trim_end();
    if (!unit.is_empty() && raw.ends_with('%')) || !number(numeric) {
        return None;
    }
    Some((unit, raw))
}

fn unlabel<'a>(text: &'a str, label: &str) -> Option<&'a str> {
    let rest = text.strip_prefix(label)?;
    if rest.starts_with(char::is_alphanumeric) {
        return None;
    }
    Some(rest.trim_start_matches([' ', ':', '•', '●', '▪', '/', '·']))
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
        {
            return None;
        }
        // Match observations one-to-one. A tooltip often repeats a
        // period that is already printed on the axis. Do not lose it.
        let mut added: Vec<_> = after.iter().map(String::as_str).collect();
        for line in before {
            let index = added.iter().position(|s| *s == line)?;
            added.remove(index);
        }
        if added.is_empty()
            || added.len() > 5
            || added.iter().any(|s| s.chars().any(char::is_control))
        {
            return None;
        }
        let joined = added
            .iter()
            .flat_map(|s| s.split_whitespace())
            .collect::<Vec<_>>()
            .join(" ");
        let tip = joined.trim_start_matches([' ', '•', '●', '▪']);
        // A matching period and exactly one amount are mandatory. The
        // subject is already verified on the chart. Any other label or
        // second series in the tooltip makes it ambiguous.
        let raw = if let Some(rest) = unlabel(tip, series) {
            unlabel(rest, period)?
        } else {
            let rest = unlabel(tip, period)?;
            unlabel(rest, series).unwrap_or(rest)
        };
        let (code, value) = value(raw)?;
        if currency.is_some_and(|expected| expected != code) {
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
    fn review_and_tooltip_use_the_unique_full_label_the_person_named() {
        let locate = || Point {
            x: 38,
            y: 71,
            series: "Bookings".into(),
            period: "March".into(),
        };
        let labels = vec!["Bookings by month".into(), "March".into()];
        let task = "Put the March total from the Bookings by month chart into a draft";
        let p = locate().with_named_series(task, &labels);
        assert_eq!(p.series, "Bookings by month");
        let mut tip = labels.clone();
        tip.extend(["March".into(), "Bookings by month: 125".into()]);
        let expected = (&*p.series, "March", None);
        assert_eq!(
            Reading::verify(&p, expected, &labels, &tip).unwrap().amount,
            "125"
        );
        *tip.last_mut().unwrap() = "Bookings by region: 125".into();
        assert!(Reading::verify(&p, expected, &labels, &tip).is_none());
        let short = |task: &str, labels: &[String]| locate().with_named_series(task, labels).series;
        assert_eq!(short("Bookings for March", &labels), "Bookings");
        assert_eq!(short(task, &["Bookings by months".into()]), "Bookings");
        assert_eq!(
            short(task, &["Bookings by month".into(), "Bookings".into()]),
            "Bookings"
        );
    }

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
            "Net sales Q4 USD 14.0.05",
            "Net sales Q4 USD 12,34,567",
            "Net sales Q4 USD 1,234 extra",
            "Net sales Q4 USD 1O",
            "Net sales Q4 USD 5 fill form",
            "Net sales Q4 USD 10\n",
        ] {
            assert!(check(&[line]).is_none(), "{line}");
        }
        for number in [
            "14.005", "12,34", "1,234", "1.234,56", "48,242", "3.25M", "12.8bn", "4K",
        ] {
            assert_eq!(
                check(&[&format!("Net sales Q4 USD {number}")])
                    .unwrap()
                    .amount,
                number
            );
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

    #[test]
    fn common_label_orders_repeated_axis_label_and_local_units() {
        let point = Point {
            x: 30,
            y: 10,
            series: "Net sales".into(),
            period: "Q4".into(),
        };
        let before = vec!["Net sales".to_string(), "Q4".to_string()];
        let read = |lines: &[&str]| {
            let mut after = before.clone();
            after.extend(lines.iter().map(|s| s.to_string()));
            Reading::verify(&point, ("Net sales", "Q4", None), &before, &after)
        };
        for (lines, unit, amount) in [
            (&["Q4", "Net sales: $48,242"][..], "$", "48,242"),
            (&["Net sales Q4 $48,242"], "$", "48,242"),
            (&["Q4", "Net sales 48,242"], "", "48,242"),
            (&["Q4: 48,242"], "", "48,242"),
            (&["Q4", "● Net sales: 48.242,02 EUR"], "EUR", "48.242,02"),
            (&["Q4", "Net sales:", "£3.5M"], "£", "3.5M"),
            (&["Q4: 23,8%"], "", "23,8%"),
            (&["Q4", "Net sales", "−145.2 K"], "", "−145.2 K"),
            (&["Q4: 3 400 CHF"], "CHF", "3 400"),
        ] {
            let r = read(lines).unwrap_or_else(|| panic!("{lines:?}"));
            assert_eq!((r.currency.as_str(), r.amount.as_str()), (unit, amount));
        }
        for bad in [
            "Q40: 1",
            "Q3: 48",
            "Q4: 48 42",
            "Q4: other 42",
            "Q4: USD 42 EUR",
            "Q4: USD 25%",
            "Q4: 48,2,2",
            "Q4: 42.0.1",
            "Q4: $",
            "Q4: 1.2B then click",
            "Q4: $4 $5",
        ] {
            assert!(read(&[bad]).is_none(), "{bad}");
        }
        assert!(read(&["Q4", "Net sales: 48", "Cost: 19"]).is_none());
    }
}
