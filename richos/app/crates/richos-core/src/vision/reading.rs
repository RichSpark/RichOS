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

// The full literal is verified against pixels and copied unchanged to
// TextEdit. Split off a leading currency for the receipt only. A unit or
// scale word is part of the value, regardless of the language or locale.
fn value(text: &str) -> Option<(&str, String)> {
    let (open, close) = (text.starts_with('('), text.ends_with(')'));
    if open != close {
        return None;
    }
    let inner = if open { &text[1..text.len() - 1] } else { text };
    let first = inner.find(char::is_numeric)?;
    let last = inner.rfind(char::is_numeric)?;
    if inner[first..last].chars().any(|c| {
        !c.is_numeric() && !c.is_whitespace() && !matches!(c, '.' | ',' | '\'' | '’')
    }) {
        return None;
    }
    let prefix = inner[..first].trim();
    let currency = prefix.trim_start_matches(['-', '−', '+']).trim();
    if currency.is_empty()
        || !(currency.ends_with('$')
            || (currency.len() == 3 && currency.bytes().all(|c| c.is_ascii_uppercase()))
            || (currency.chars().count() == 1 && !currency.starts_with(char::is_alphanumeric)))
    {
        return Some(("", text.to_owned()));
    }
    Some((currency, text.replacen(currency, "", 1).replace("( ", "(").trim().to_owned()))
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
            ("Sales", "Q3", "48,242 units"),
            ("Sales", "Q3", "38 hours"),
            ("Sales", "Q3", "$1.2 million"),
            ("Sales", "Q3", "($1,234)"),
            ("Sales", "Q3", "1 234,50 tonnes"),
            ("Sales", "Q3", "٤٢ ألف"),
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
