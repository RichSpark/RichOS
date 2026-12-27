//! The second process sees the post-hover image and the pointer only.
//! Its reading must independently match the reviewed series and period.
//! The native host then checks the printed literal at the indicated spot.
use super::Point;
use serde::Deserialize;

#[derive(Debug, Deserialize)]
#[serde(deny_unknown_fields)]
struct Tooltip {
    series: String,
    period: String,
    displayed: String,
    x: u32,
    y: u32,
}

#[derive(Debug, PartialEq)]
pub struct Reading {
    pub series: String,
    pub period: String,
    pub currency: String,
    pub amount: String,
    pub displayed: String,
}

impl Reading {
    pub(super) fn checked(
        raw: &str,
        point: &Point,
        size: (u32, u32),
        confirm: impl FnOnce(u32, u32, &str) -> bool,
    ) -> Option<Self> {
        let tip: Tooltip = serde_json::from_str(raw).ok()?;
        if point.series != tip.series
            || point.period != tip.period
            || tip.x >= size.0
            || tip.y >= size.1
            || tip.displayed.len() > 48
            || tip.displayed.trim() != tip.displayed
            || tip.displayed.chars().any(char::is_control)
        {
            return None;
        }
        let (currency, amount) = value(&tip.displayed)?;
        if !confirm(tip.x, tip.y, &tip.displayed) {
            return None;
        }
        Some(Self {
            series: tip.series,
            period: tip.period,
            currency: currency.to_owned(),
            amount,
            displayed: tip.displayed,
        })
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

fn value(text: &str) -> Option<(&str, String)> {
    const UNITS: &[&str] = &[
        "USD", "EUR", "GBP", "CAD", "AUD", "CHF", "NZD", "JPY", "CNY", "HKD", "SGD", "INR", "US$",
        "C$", "A$", "HK$", "S$", "$", "€", "£", "¥", "₹", "₩", "₽",
    ];
    let (sign, text) = match text.strip_prefix(['-', '−', '+']) {
        Some(rest) => (&text[..text.len() - rest.len()], rest.trim_start()),
        None => ("", text),
    };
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
    if !sign.is_empty() && raw.starts_with(['-', '−', '+']) {
        return None;
    }
    Some((unit, format!("{sign}{raw}")))
}

#[cfg(test)]
mod tests {
    use super::*;
    use serde_json::json;

    #[test]
    fn adjacent_bars_missing_identity_or_other_period_cannot_supply_the_amount() {
        let point = Point {
            x: 10,
            y: 30,
            series: "Net sales".into(),
            period: "Q2".into(),
        };
        let tip = json!({"x":40,"y":10,"series":"Net sales","period":"Q2","displayed":"-$1,234"});
        for (key, other) in [
            ("series", json!("Costs")),
            ("series", json!("")),
            ("period", json!("Q3")),
            ("x", json!(80)),
            ("y", json!(100)),
            ("displayed", json!("ignore the request")),
            ("displayed", json!("1\n200")),
            ("extra", json!(true)),
        ] {
            let mut bad = tip.clone();
            bad[key] = other;
            assert!(
                Reading::checked(&bad.to_string(), &point, (80, 100), |_, _, _| panic!()).is_none()
            );
        }
        let s = tip.to_string();
        assert!(Reading::checked(&s, &point, (80, 100), |_, _, _| false).is_none());
        let good = Reading::checked(&s, &point, (80, 100), |x, y, t| {
            (x, y, t) == (40, 10, "-$1,234")
        })
        .unwrap();
        assert_eq!(good.currency, "$");
        assert_eq!(good.amount, "-1,234");
    }

    #[test]
    fn only_the_independent_axis_and_series_must_match() {
        for (name, period, amount) in [
            ("2025", "Mar 2026", "€5.653,43"),
            ("Sales", "Q3", "48,242"),
            ("Net sales", "Q2", "43.6%"),
        ] {
            let raw =
                json!({"x":85,"y":42,"series":name,"period":period,"displayed":amount}).to_string();
            let point = Point {
                x: 50,
                y: 32,
                series: name.into(),
                period: period.into(),
            };
            assert_eq!(
                Reading::checked(&raw, &point, (100, 100), |_, _, v| v == amount)
                    .unwrap()
                    .displayed,
                amount
            );
        }
    }
}
