//! A proposed chart point and an independent comparison of the local text.
pub(crate) mod calls;
pub mod form;
mod reading;
mod review;
use crate::{
    engine_profile::EngineProfile,
    request_classifier::{visual_timing, Provider},
};
pub use reading::Reading;
pub use review::Review;
use serde::{Deserialize, Serialize};
use serde_json::{json, Value};
use std::{
    path::Path,
    time::{Duration, Instant},
};

const INSTRUCTIONS: &str = include_str!("../../../../engine/app/vision.md");
const UNAVAILABLE: &str = "I couldn’t check that chart. Nothing was changed.";
const UNCLEAR: &str =
    "I couldn’t identify a single data point. Try a crop with the title and labels visible.";

// A visual gap has no reliable space count. Keep the words, case,
// punctuation and positions of the gaps. Never apply this to amounts.
fn label<'de, D: serde::Deserializer<'de>>(source: D) -> Result<String, D::Error> {
    chart_label(String::deserialize(source)?, 128)
}

// A long title is context when the printed legend identifies the series.
// A wrapped line represents a visual gap, not part of the quoted amount.
fn heading<'de, D: serde::Deserializer<'de>>(source: D) -> Result<String, D::Error> {
    let text = String::deserialize(source)?;
    chart_label(text.replace(['\r', '\n'], " "), 4096)
}

fn chart_label<E: serde::de::Error>(text: String, limit: usize) -> Result<String, E> {
    if text.len() > limit || text.trim() != text || text.chars().any(char::is_control) {
        return Err(E::custom("invalid chart label"));
    }
    if text.contains("  ") {
        Ok(text
            .split(' ')
            .filter(|word| !word.is_empty())
            .collect::<Vec<_>>()
            .join(" "))
    } else {
        Ok(text)
    }
}

#[derive(Debug, Deserialize, Serialize, PartialEq)]
#[serde(deny_unknown_fields)]
pub struct Point {
    multiple: bool,
    pub x: u32,
    pub y: u32,
    #[serde(deserialize_with = "heading")]
    title: String,
    #[serde(deserialize_with = "label")]
    legend: String,
    #[serde(deserialize_with = "label")]
    pub period: String,
}

impl Point {
    // Never let a tooltip nickname replace a printed legend or chart title.
    // The two processes transcribe these labels independently.
    fn series(&self) -> &str {
        if self.legend.is_empty() {
            &self.title
        } else {
            &self.legend
        }
    }
}

fn point(raw: &str, width: u32, height: u32) -> Result<Point, &'static str> {
    let p: Point = serde_json::from_str(raw).map_err(|_| UNCLEAR)?;
    if p.x == 0
        || p.y == 0
        || p.x >= width.saturating_sub(1)
        || p.y >= height.saturating_sub(1)
        || (p.multiple && p.title.is_empty())
        || p.series().is_empty()
        || p.series().len() > 128
        || p.period.is_empty()
    {
        return Err(UNCLEAR);
    }
    Ok(p)
}

fn response(frame: &Value) -> Result<String, String> {
    if frame["subtype"] != "success" || frame["num_turns"] != 1 || frame["is_error"] != false {
        return Err(UNAVAILABLE.into());
    }
    frame["result"]
        .as_str()
        .map(str::to_owned)
        .ok_or_else(|| UNAVAILABLE.into())
}

/// Start only when a person chooses a chart. This process has no image,
/// request or tools. Dropping it cancels the launch. Consume it on the
/// corresponding Send so two selections never share provider history.
pub struct Proposal(crate::request_classifier::Live, u64);

impl Proposal {
    pub fn prepare(bin: &Path, profile: &EngineProfile) -> Result<Self, &'static str> {
        use std::sync::atomic::{AtomicU64, Ordering};
        static NEXT: AtomicU64 = AtomicU64::new(1);
        Self::start(bin, profile, NEXT.fetch_add(1, Ordering::Relaxed))
    }

    /// Only a local timing ID is shared between the two processes.
    pub fn reader(&self, bin: &Path, profile: &EngineProfile) -> Result<Self, &'static str> {
        Self::start(bin, profile, self.1)
    }

    fn start(bin: &Path, profile: &EngineProfile, id: u64) -> Result<Self, &'static str> {
        Provider::new(bin, profile, "app/vision.md", "vision")
            .visual(INSTRUCTIONS)
            .map(|live| Self(live, id))
            .map_err(|_| UNAVAILABLE)
    }

    /// The host checks the recipient and the selected revision before Send.
    /// A point relative to this PNG gives no authority to move the pointer.
    pub fn locate(
        self,
        task: &str,
        png_base64: &str,
        size: (u32, u32),
        canceled: impl Fn() -> bool,
    ) -> Result<Point, &'static str> {
        if task.trim().is_empty() || task.len() > 4096 {
            return Err(UNAVAILABLE);
        }
        let (width, height) = size;
        let data = json!({"request":task,"width":width,"height":height});
        let start = Instant::now();
        let id = self.1;
        let result = self
            .image(png_base64, size, data, canceled)
            .and_then(|raw| point(&raw, width, height));
        visual_timing(
            id,
            if result.is_ok() {
                "proposal located"
            } else {
                "proposal unavailable"
            },
            start.elapsed(),
        );
        result
    }

    pub fn sample<T>(&self, hover: impl FnOnce() -> Option<T>) -> Option<T> {
        let start = Instant::now();
        let tip = hover();
        visual_timing(
            self.1,
            if tip.is_some() {
                "sample ready"
            } else {
                "sample unavailable"
            },
            start.elapsed(),
        );
        tip
    }

    /// Use a separate, single-turn, tool-free process. The question and
    /// first answer never travel to the independent reader.
    pub fn read(
        self,
        point: &Point,
        png: &str,
        size: (u32, u32),
        canceled: impl Fn() -> bool,
        confirm: impl FnOnce(u32, u32, &str, &str) -> bool,
    ) -> Option<Reading> {
        let data = json!({"pointer":{"x":point.x,"y":point.y},"width":size.0,"height":size.1});
        let start = Instant::now();
        let id = self.1;
        let answer = self.image(png, size, data, &canceled);
        let reading = if canceled() {
            Err("reader stopped")
        } else {
            answer
                .map_err(|_| "reader unavailable")
                .and_then(|raw| Reading::checked(&raw, point, size, confirm))
        };
        visual_timing(
            id,
            reading.as_ref().err().copied().unwrap_or("amount verified"),
            start.elapsed(),
        );
        reading.ok()
    }

    fn image(
        self,
        png_base64: &str,
        size: (u32, u32),
        data: Value,
        canceled: impl Fn() -> bool,
    ) -> Result<String, &'static str> {
        if canceled()
            || png_base64.is_empty()
            || png_base64.len() > 6 * 1024 * 1024
            || size.0 < 3
            || size.1 < 3
        {
            return Err(UNAVAILABLE);
        }
        let started = Instant::now();
        let mut live = self.0;
        let request = json!({"type":"user","message":{"role":"user","content":[
            {"type":"image","source":{"type":"base64","media_type":"image/png","data":png_base64}},
            {"type":"text","text":data.to_string()}
        ]}});
        let result = live.exchange(
            request.to_string(),
            started + Duration::from_secs(20),
            &canceled,
            response,
        );
        match result {
            Ok(raw) if live.verified_empty_tools && !canceled() => Ok(raw),
            _ => Err(UNAVAILABLE),
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn a_wrapped_heading_does_not_override_a_printed_legend() {
        let title = "Monthly orders across regions ".repeat(8) + "\nfor this year";
        let mut raw = serde_json::json!({"multiple":false,"title":title,"legend":"West","period":"May","x":12,"y":22});
        let target = point(&raw.to_string(), 50, 50).unwrap();
        assert_eq!(target.series(), "West");
        assert!(target.title.ends_with("regions for this year"));
        raw["legend"] = serde_json::json!("");
        assert!(point(&raw.to_string(), 50, 50).is_err());
    }

    #[test]
    fn only_one_interior_point_and_plain_labels() {
        let valid = r#"{"multiple":false,"x":26,"y":40,"title":"","legend":"Sales","period":"Q4"}"#;
        assert!(point(valid, 28, 42).is_ok());
        assert!(point(valid, 27, 42).is_err());
        assert!(point(valid, 28, 41).is_err());
        for raw in [
            "{}",
            "[]",
            &valid.replace("false", "true"),
            &valid.replace("multiple", "other"),
            &valid.replace("26", "-1"),
            &valid.replace("26", "0"),
            &valid.replace("26", "2.5"),
            &valid.replace("Q4", " "),
            &valid.replace("Sales", ""),
            &valid.replace("Sales", " Sales"),
            &valid.replace("Sales", "Bad\\nlabel"),
            &valid.replace("26", "26, \"click\":true"),
            &valid.replace("26", "26, \"x\":3"),
        ] {
            assert!(point(raw, 100, 100).is_err());
        }
    }

    #[test]
    fn single_image_exchange_requires_empty_tools_and_no_servers() {
        for (tools, servers, chosen, actual, success) in [
            ("[]", "[]", "fable", "claude-sonnet-5-6", true),
            ("[]", "[]", "opus", "claude-sonnet-5-6", true),
            ("[]", "[]", "fable", "claude-fable-5-2", false),
            ("[]", "[]", "fable", "claude-opus-5-5", false),
            ("['Write']", "[]", "fable", "claude-sonnet-5-6", false),
            ("[]", "[{}]", "fable", "claude-sonnet-5-6", false),
            ("None", "[]", "fable", "claude-sonnet-5-6", false),
        ] {
            let body = r#"
assert sys.argv[sys.argv.index('--model')+1]=='sonnet'
assert sys.argv[sys.argv.index('--tools')+1]==''
assert '--no-session-persistence' in sys.argv and '--strict-mcp-config' in sys.argv
parts=json.loads(sys.stdin.readline())['message']['content']
assert len(parts)==2 and len(parts[0]['source']['data'])==80000
data=json.loads(parts[1]['text'])
if 'pointer' in data:
    assert data=={'width':800,'height':440,'pointer':{'x':405,'y':125}}
else:
    assert data=={'width':800,'height':440,'request':'read Q4'}
print(json.dumps(dict(type='system',subtype='init',tools=TOOLS,mcp_servers=SERVERS)),flush=True)
text=json.dumps(dict(x=405,y=125,multiple=False,title='',legend='Sales',period='Q4'))
if 'pointer' in data: text=json.dumps(dict(x=380,y=115,multiple=False,title='',legend='Sales',period='Q4',line='Sales: 1,437',displayed='1,437'))
print(json.dumps(dict(type='assistant',message=dict(model='ACTUAL',content=[dict(type='text',text=text)]))),flush=True)
print(json.dumps(dict(type='result',subtype='success',num_turns=1,is_error=False,result=text)),flush=True)
"#.replace("TOOLS", tools).replace("SERVERS", servers).replace("ACTUAL",actual);
            let (root, bin, mut profile, _) = crate::request_classifier::tests::fixture(&body);
            profile.lease_models.rich = crate::config::ModelChoice::parse(chosen).unwrap();
            let run = |stop| {
                Proposal::prepare(&bin, &profile).unwrap().locate(
                    "read Q4",
                    &"a".repeat(80000),
                    (800, 440),
                    || stop,
                )
            };
            assert_eq!(run(true), Err(UNAVAILABLE));
            let located = run(false);
            assert_eq!(located.is_ok(), success);
            if let Ok(point) = located {
                let provider = Proposal::prepare(&bin, &profile).unwrap();
                assert!(provider.sample(|| Some(())).is_some());
                let read = provider.read(
                    &point,
                    &"a".repeat(80000),
                    (800, 440),
                    || false,
                    |x, y, line, t| (x, y, line, t) == (380, 115, "Sales: 1,437", "1,437"),
                );
                assert_eq!(read.unwrap().displayed, "1,437");
                let report = crate::recent_routing_timings().unwrap();
                assert!(
                    report.contains("RichVision sample ready")
                        && report.contains("RichVision amount verified")
                );
                assert!(!report.contains("Sales") && !report.contains("1,437"));
            }
            let diagnostics = crate::request_classifier::recent_routing_timings().unwrap();
            assert!(diagnostics.contains("RichVision proposal"));
            assert!(!diagnostics.contains("read Q4"));
            std::fs::remove_dir_all(root).unwrap();
        }
    }
}
