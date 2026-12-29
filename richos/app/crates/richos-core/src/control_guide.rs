//! A conversation may offer a known setting by ID and describe its path. The panel and selector always come from the current build.
use serde::{Deserialize, Serialize};
use serde_json::{json, Value};
use std::{collections::BTreeMap, sync::OnceLock};

pub(crate) const MARK: &str = "mark_capture";
pub(crate) const MARK_QUALIFIED: &str = "mcp__richos_status__mark_capture";
pub(crate) const TOOL: &str = "show_control";
pub(crate) const QUALIFIED: &str = "mcp__richos_status__show_control";

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct Target {
    pub id: String,
    pub panel: String,
    pub selector: String,
    #[serde(default,skip_serializing_if="Option::is_none")]
    pub line: Option<String>,
    // Rich is guiding the person through steps in another app, one capture at a time.
    #[serde(default,skip_serializing_if="std::ops::Not::not")]
    pub steps: bool,
    #[serde(default,skip_serializing_if="Option::is_none")]
    pub form: Option<crate::vision::form::Form>,
}

fn controls() -> &'static BTreeMap<String, [String; 3]> {
    static TABLE: OnceLock<BTreeMap<String, [String; 3]>> = OnceLock::new();
    TABLE.get_or_init(|| {
        serde_json::from_str(include_str!("../../../ui/vision-controls.json"))
            .expect("shipped settings table")
    })
}

pub(crate) const ROUTED: &str = "richos.setting_offer";

pub(crate) fn ids() -> Vec<&'static String> {
    controls().keys().collect()
}

pub(crate) fn routed(choice: &str) -> Option<&str> {
    if choice == "select_chart" { return Some("select-chart"); }
    choice.strip_prefix("show_control:").filter(|id| controls().contains_key(*id))
}

pub(crate) fn tool() -> Value {
    let mut options = ids().into_iter().map(String::as_str).collect::<Vec<_>>();
    options.push("select-chart");
    json!({
        "name":TOOL, "description":"Offer a Show me button for one RichOS setting or select-chart for a chart to TextEdit request. Nothing opens or changes until the person chooses. No screen or setting values are read.",
        "inputSchema":{"type":"object","additionalProperties":false,"required":["id"],
            "properties":{"id":{"type":"string","enum":options}}},
        "annotations":{"readOnlyHint":true,"destructiveHint":false,"idempotentHint":true,"openWorldHint":false}
    })
}

#[derive(Deserialize)]
#[serde(deny_unknown_fields)]
struct Offer {
    id: String,
}

pub(crate) fn offer(arguments: Value) -> Result<Value, String> {
    let Offer { id } = serde_json::from_value(arguments).map_err(|_| "Supply one setting ID.")?;
    if lookup(&id).is_none() {
        return Err("Unknown setting.".into());
    }
    Ok(json!({"id":id,"setting_path":location(&id)}))
}

pub(crate) fn mark_tool() -> Value {
    json!({
        "name":MARK,
        "description":"Use request=true to offer a RichGlance capture button. Otherwise use line to point at an exact visible phrase in the one screenshot attached to this request. A sentence that runs over several lines of the picture is one phrase: give all of it, with a space where a line ends. Call once for each thing the person asked about. A request only. The Mac independently checks the sent copy and can decline. Never say you marked or pointed at anything. Give the location in words. If unreadable, skip this tool. No screen access, input, opening or editing.",
        "inputSchema":{"type":"object","additionalProperties":false,"oneOf":[{"required":["line"]},{"required":["request"]}],
            "properties":{"request":{"type":"boolean","const":true},"line":{"type":"string","minLength":2,"maxLength":320},
                "steps":{"type":"boolean","description":"With line. True only while guiding the person through steps in another app, where they need a new capture after this one. Never for a document or a question answered by this picture."}}},
        "annotations":{"readOnlyHint":true,"destructiveHint":false,"idempotentHint":true,"openWorldHint":false}
    })
}

#[derive(Deserialize, Serialize)]
#[serde(deny_unknown_fields)]
struct Mark {
    line: String,
    #[serde(default,skip_serializing_if="std::ops::Not::not")]
    steps: bool,
}

pub(crate) fn mark(arguments: Value) -> Result<Value,String> {
    if arguments == json!({"request":true}) {return Ok(arguments)}
    let m:Mark = serde_json::from_value(arguments).map_err(|_|"Supply just the visible words.")?;
    if m.line.trim()!=m.line || !(2..=320).contains(&m.line.chars().count()) || m.line.chars().any(char::is_control) {
        return Err("Choose one phrase of at most 320 characters visible on the capture, without line breaks.".into());
    }
    Ok(json!(m))
}

pub(crate) fn mark_target(payload:&Value)->Option<Target>{
    let m=mark(serde_json::from_str(result_text(payload)?).ok()?).ok()?;
    if m["request"]==true {
        return Some(Target{id:"request-capture".into(),panel:"request".into(),selector:String::new(),line:None,steps:false,form:None});
    }
    Some(Target{id:"capture".into(),panel:"capture".into(),selector:String::new(),
        form:None, line:Some(m["line"].as_str()?.to_owned()), steps:m["steps"]==true})
}

pub(crate) fn form_target(payload:&Value)->Option<Target>{
    let form=crate::vision::form::proposal(serde_json::from_str(result_text(payload)?).ok()?)?;
    Some(Target{id:"review-form".into(),panel:"form".into(),selector:String::new(),line:None,steps:false,form:Some(form)})
}

pub(crate) fn target(payload: &Value) -> Option<Target> {
    let raw=result_text(payload)?;
    // Old receipts only have the ID. Never use a returned path for navigation.
    let mut reply:Value=serde_json::from_str(raw).ok()?;
    drop(reply.as_object_mut()?.remove("setting_path"));
    let Offer { id } = serde_json::from_value(reply).ok()?;
    lookup(&id)
}

fn result_text(payload: &Value) -> Option<&str> {
    let block = &payload["block"];
    if block["type"] != "tool_result" || block["is_error"].as_bool().unwrap_or(false) {
        return None;
    }
    let content = &block["content"];
    let raw = match content.as_array().map(Vec::as_slice) {
        Some([part]) if part["type"] == "text" => part["text"].as_str()?,
        None => content.as_str()?,
        _ => return None,
    };
    Some(raw)
}

pub(crate) fn location(id: &str) -> Option<&'static str> {
    controls().get(id).map(|entry| entry[2].as_str())
}

pub(crate) fn lookup(id: &str) -> Option<Target> {
    if id == "select-chart" {
        return Some(Target { id:id.into(), panel:"chart".into(), selector:String::new(), line:None, steps:false, form:None });
    }
    let id = id.to_owned();
    let [panel, selector, _] = controls().get(&id)?.clone();
    Some(Target {
        id,
        panel,
        selector,
        line: None,
        steps: false,
        form: None,
    })
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn control_ids_only_and_no_action_parameters() {
        assert_eq!(location("richscribe-automatic-cleanup"), Some("Settings > RichScribe > More options > Clean up automatically"));
        assert_eq!(location("unknown"), None);
        let ids = &tool()["inputSchema"]["properties"]["id"]["enum"];
        for id in ids.as_array().unwrap() {
            let reply = offer(json!({"id":id})).unwrap();
            if id == "select-chart" { assert!(reply["setting_path"].is_null()); } else { assert!(reply["setting_path"].as_str().unwrap().contains(" > ")); }
            let payload = json!({"block":{"type":"tool_result","content":[{"type":"text","text":reply.to_string()}]}});
            assert_eq!(target(&payload).unwrap().id, id.as_str().unwrap());
        }
        for bad in [
            json!({}),
            json!({"id":"#dict-switch"}),
            json!({"id":"theme","click":true}),
            json!({"id":"theme","selector":"button"}),
            json!({"id":"theme","thread_id":"other"}),
        ] {
            assert!(offer(bad).is_err());
        }
    }
}

#[cfg(test)]
mod mark_tests {
    use super::*;
    #[test]
    fn mark_accepts_only_one_phrase_never_a_selector_or_input() {
        let request=mark(json!({"request":true})).unwrap();
        let payload=json!({"block":{"type":"tool_result","content":request.to_string()}});
        assert_eq!(mark_target(&payload).unwrap().panel,"request");
        for body in [json!({"request":false}),json!({"request":true,"line":"Terms"}),json!({"line":"Terms","click":true}),json!({"request":true,"steps":true}),json!({"selector":"#password"}),
            json!({"line":"Terms\nPay"}),json!({"line":""}),json!({"line":"a".repeat(321)})] {
            assert!(mark(body).is_err());
        }
        assert!(mark(json!({"line":"a".repeat(320)})).is_ok(), "a whole sentence of a contract");
        let result=mark(json!({"line":"Payment terms"})).unwrap();
        let frame=json!({"block":{"type":"tool_result","content":result.to_string()}});
        let answer=mark_target(&frame).unwrap();
        assert_eq!(answer.line.as_deref(),Some("Payment terms"));
        assert!(answer.selector.is_empty());
        assert!(!answer.steps && serde_json::to_value(&answer).unwrap().get("steps").is_none());
        let guided=mark(json!({"line":"Payment terms","steps":true})).unwrap();
        let guided=mark_target(&json!({"block":{"type":"tool_result","content":guided.to_string()}})).unwrap();
        assert!(guided.steps);
        assert!(target(&frame).is_none());
    }
}
