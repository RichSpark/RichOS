//! The second process sees the post-hover image and the pointer only.
//! Its reading must independently match the reviewed series and period.
//! The native host then checks the printed literal at the indicated spot.
use super::Point;
use serde::Deserialize;

#[derive(Debug, Deserialize)]
#[serde(deny_unknown_fields)]
struct Tooltip {
    multiple: bool,
    #[serde(deserialize_with = "super::heading")]
    title: String,
    #[serde(deserialize_with = "super::label")]
    legend: String,
    #[serde(deserialize_with = "super::label")]
    period: String,
    #[serde(default)]
    line: String,
    displayed: String,
    x: u32,
    y: u32,
}

#[derive(Debug, PartialEq)]
pub struct Reading {
    pub(super) multiple: bool,
    pub series: String,
    pub period: String,
    pub line: String,
    pub displayed: String,
}

impl Reading {
    pub(super) fn checked(
        raw: &str,
        point: &Point,
        size: (u32, u32),
        confirm: impl FnOnce(u32, u32, &str, &str) -> bool,
    ) -> Result<Self, &'static str> {
        let mut tip: Tooltip = super::answer::decode(raw)?;
        // Neighboring charts can share every legend entry and category.
        // Either observer can require the extra check. A single chart
        // with a legend does not depend on transcribing its heading.
        let multiple = point.multiple || tip.multiple;
        if multiple && (point.title.is_empty() || point.title != tip.title) {
            return Err("reader chart mismatch");
        }
        // A shared title never excuses two different legend entries.
        // A single printed name can sit where either label normally goes.
        // Only allow a change of source if neither saw another name.
        let same = match (point.legend.is_empty(), tip.legend.is_empty()) {
            (false, false) => point.legend == tip.legend,
            (true, true) => point.title == tip.title,
            (true, false) => {
                (tip.title.is_empty() || tip.title == tip.legend) && point.title == tip.legend
            }
            (false, true) => {
                (point.title.is_empty() || point.title == point.legend) && point.legend == tip.title
            }
        };
        if !same || point.period != tip.period {
            return Err("reader label mismatch");
        }
        if tip.x >= size.0 || tip.y >= size.1 {
            return Err("reader outside chart");
        }
        if tip.displayed.len() > 48
            || tip.displayed.trim() != tip.displayed
            || tip.displayed.chars().any(char::is_control)
            || !tip.displayed.chars().any(char::is_numeric)
        {
            return Err("reader invalid amount");
        }
        // Only the quote depends on a usable transcription of the row.
        if tip.line.len() > 512 || tip.line.chars().any(char::is_control) {
            tip.line.clear();
        }
        // Durations, ratios and units have no common number format.
        // Require a figure and verify the complete literal on screen.
        if !confirm(tip.x, tip.y, &tip.line, &tip.displayed) {
            return Err("local check refused");
        }
        Ok(Self {
            multiple,
            series: point.series().to_owned(),
            period: tip.period,
            line: tip.line,
            displayed: tip.displayed,
        })
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use serde_json::json;

    #[test]
    fn retry_reads_only_the_same_tip_and_pointer_and_never_overrides_a_disagreement() {
        use crate::vision::Proposal;
        use std::cell::Cell;
        let body = r#"
request=sys.stdin.readline()
data=json.loads(request)['message']['content']
assert len(data)==2 and data[0]['source']['data']=='png'
assert json.loads(data[1]['text'])=={'pointer':{'x':10,'y':30},'width':80,'height':100}
path=os.path.join(os.path.dirname(sys.argv[0]),'saved')
if not os.path.exists(path):
    with open(path,'w') as f: f.write(request)
else:
    with open(path) as f: assert f.read()==request
text=json.dumps(dict(x=40,y=10,multiple=False,title='',legend='West',period='Mar',displayed='1,437'))
print(json.dumps(dict(type='system',subtype='init',tools=[],mcp_servers=[])),flush=True)
print(json.dumps(dict(type='assistant',message=dict(model='claude-sonnet-5-6',content=[dict(type='text',text=text)]))),flush=True)
print(json.dumps(dict(type='result',subtype='success',num_turns=1,is_error=False,result=text)),flush=True)
"#;
        let (root, bin, profile, _) = crate::request_classifier::tests::fixture(body);
        let reader = || Proposal::prepare(&bin, &profile);
        let mut target = Point {
            multiple: false,
            x: 10,
            y: 30,
            title: String::new(),
            legend: "West".into(),
            period: "Mar".into(),
        };
        for mode in ["verified", "unclear", "stop", "different"] {
            if mode == "different" {
                target.period = "Apr".into();
            }
            let calls = Cell::new(0);
            let read = reader().unwrap().read(
                &target,
                "png",
                (80, 100),
                || mode == "stop" && calls.get() > 0,
                |_, _, _, amount| {
                    assert_eq!(amount, "1,437");
                    calls.set(calls.get() + 1);
                    mode == "verified" && calls.get() == 2
                },
                || {
                    assert!(matches!(mode, "verified" | "unclear"));
                    reader()
                },
            );
            assert_eq!(read.is_some(), mode == "verified");
            assert_eq!(
                calls.get(),
                match mode {
                    "different" => 0,
                    "stop" => 1,
                    _ => 2,
                }
            );
        }
        std::fs::remove_dir_all(root).unwrap();
    }

    #[test]
    fn adjacent_bars_missing_identity_or_other_period_cannot_supply_the_amount() {
        let point = Point {
            multiple: false,
            x: 10,
            y: 30,
            title: "Quarterly".into(),
            legend: "Net sales".into(),
            period: "Q2".into(),
        };
        let tip = json!({"multiple":false,"x":40,"y":10,"title":"Quarterly","legend":"Net sales","period":"Q2","line":"Net sales: -$1,234 (+12% vs Q3)","displayed":"-$1,234"});
        for (key, other) in [
            ("legend", json!("Costs")),
            ("legend", json!("")),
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
                Reading::checked(&bad.to_string(), &point, (80, 100), |_, _, _, _| panic!())
                    .is_err()
            );
        }
        for invalid in ["".to_owned(), "bad\nrow".to_owned(), "a".repeat(513)] {
            let mut no_quote = tip.clone();
            no_quote["line"] = json!(invalid);
            let read = Reading::checked(
                &no_quote.to_string(),
                &point,
                (80, 100),
                |_, _, line, amount| line.is_empty() && amount == "-$1,234",
            )
            .unwrap();
            assert!(read.line.is_empty());
        }
        let s = tip.to_string();
        assert_eq!(
            Reading::checked(&s, &point, (80, 100), |_, _, _, _| false),
            Err("local check refused")
        );
        for (input, reason) in [
            ("{}".to_owned(), "answer empty"),
            ("not JSON".to_owned(), "answer not readable"),
            (s.replace("Net sales", "Costs"), "reader label mismatch"),
            (s.replace("\"x\":40", "\"x\":80"), "reader outside chart"),
        ] {
            assert_eq!(
                Reading::checked(&input, &point, (80, 100), |_, _, _, _| panic!()),
                Err(reason)
            );
        }
        let fenced = format!("```json\n{s}\n```");
        let good = Reading::checked(&fenced, &point, (80, 100), |x, y, line, t| {
            assert_eq!(line, "Net sales: -$1,234 (+12% vs Q3)");
            (x, y, t) == (40, 10, "-$1,234")
        })
        .unwrap();
        assert_eq!(good.displayed, "-$1,234");
    }

    #[test]
    fn either_observer_can_distinguish_adjacent_charts_with_the_same_legend() {
        let mut target = Point {
            multiple: false,
            x: 20,
            y: 30,
            title: "US".into(),
            legend: "Revenue".into(),
            period: "Q3".into(),
        };
        for (first, second) in [(false, false), (true, false), (false, true), (true, true)] {
            target.multiple = first;
            for title in ["Canada", "", "US"] {
                let tip = json!({"multiple":second,"x":25,"y":12,"title":title,"legend":"Revenue",
                    "period":"Q3","line":"Q3: 530","displayed":"530"});
                let expected = title == "US" || !(first || second);
                let result =
                    Reading::checked(&tip.to_string(), &target, (80, 100), |_, _, _, _| {
                        assert!(expected);
                        true
                    });
                assert_eq!(result.is_ok(), expected);
                if let Ok(read) = result {
                    assert_eq!(read.multiple, first || second);
                }
            }
        }
    }

    #[test]
    fn tooltip_may_use_a_short_name_but_the_chart_identity_must_match() {
        let mut target = Point {
            multiple: false,
            x: 40,
            y: 30,
            title: "East / Monthly sales".into(),
            legend: String::new(),
            period: "May".into(),
        };
        let mut tip = json!({"multiple":false,"x":60,"y":10,"title":target.title,"legend":"","period":"May",
                            "line":"East May USD 120","displayed":"USD 120"});
        tip["title"] = json!("East   /   Monthly sales");
        let reading = Reading::checked(&tip.to_string(), &target, (100, 80), |_, _, row, value| {
            row == "East May USD 120" && value == "USD 120"
        })
        .unwrap();
        assert_eq!(reading.series, target.title);
        let mut repeated = tip.clone();
        repeated["title"] = json!("East   /   Monthly\nsales");
        repeated["legend"] = json!(target.title);
        assert!(
            Reading::checked(&repeated.to_string(), &target, (100, 80), |_, _, _, _| true).is_ok()
        );
        target.legend = target.title.clone();
        assert!(Reading::checked(&tip.to_string(), &target, (100, 80), |_, _, _, _| true).is_ok());
        target.legend.clear();
        for (field, value) in [
            ("legend", "East"),
            ("title", "East"),
            ("title", "East / Monthlysales"),
            ("title", "East / Monthly Sales"),
            ("title", "East Monthly sales"),
            ("period", "March"),
        ] {
            let mut other = tip.clone();
            other[field] = json!(value);
            assert_eq!(
                Reading::checked(
                    &other.to_string(),
                    &target,
                    (100, 80),
                    |_, _, _, _| panic!()
                ),
                Err("reader label mismatch")
            );
        }
        tip.as_object_mut().unwrap().remove("legend");
        assert!(
            Reading::checked(&tip.to_string(), &target, (100, 80), |_, _, _, _| panic!()).is_err()
        );
    }

    #[test]
    fn a_lone_printed_name_can_be_attributed_to_either_source() {
        for (title, legend) in [("Orders", ""), ("", "Orders")] {
            let target = Point {
                multiple: false,
                x: 40,
                y: 30,
                title: title.into(),
                legend: legend.into(),
                period: "May".into(),
            };
            let mut tip = json!({"multiple":false,"x":60,"y":10,"title":legend,"legend":title,"period":"May",
                                "line":"Orders: 15","displayed":"15"});
            let read =
                Reading::checked(&tip.to_string(), &target, (100, 80), |_, _, _, a| a == "15")
                    .unwrap();
            assert_eq!(read.series, "Orders");
            for key in ["period", if title.is_empty() { "legend" } else { "title" }] {
                let mut other = tip.clone();
                other[key] = json!("Another");
                assert!(Reading::checked(
                    &other.to_string(),
                    &target,
                    (100, 80),
                    |_, _, _, _| panic!()
                )
                .is_err());
            }
            tip[if title.is_empty() { "title" } else { "legend" }] = json!("Orders %");
            assert!(
                Reading::checked(&tip.to_string(), &target, (100, 80), |_, _, _, _| panic!())
                    .is_err()
            );
        }
    }

    #[test]
    fn only_the_independent_axis_and_series_must_match() {
        for (name, period, amount) in [
            ("2025", "Mar 2026", "€5.653,43"),
            ("Sales", "Q3", "48,242"),
            ("Sales", "Q3", "48,242 units"),
            ("Sales", "Q3", "38 hours"),
            ("Sales", "Q3", "1m 23s"),
            ("Sales", "Q3", "2h 30m"),
            ("Sales", "Q3", "2:35"),
            ("Sales", "Q3", "4.5/5"),
            ("Sales", "Q3", "1,234 m²"),
            ("Sales", "Q3", "1,234 tCO2e"),
            ("Sales", "Q3", "48,242 (thousands)"),
            ("Sales", "Q3", "$1.2 million"),
            ("Sales", "Q3", "($1,234)"),
            ("Sales", "Q3", "1 234,50 tonnes"),
            ("Sales", "Q3", "٤٢ ألف"),
            ("Net sales", "Q2", "43.6%"),
        ] {
            let raw =
                json!({"multiple":false,"x":85,"y":42,"title":"","legend":name,"period":period,"line":amount,"displayed":amount}).to_string();
            let point = Point {
                multiple: false,
                x: 50,
                y: 32,
                title: String::new(),
                legend: name.into(),
                period: period.into(),
            };
            assert_eq!(
                Reading::checked(&raw, &point, (100, 100), |_, _, line, v| line == amount
                    && v == amount)
                .unwrap()
                .displayed,
                amount
            );
        }
    }
}
