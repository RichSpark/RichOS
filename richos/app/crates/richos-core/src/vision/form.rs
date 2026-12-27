//! Propose two ordinary address edits from the original message. No selectors,
//! coordinates, live values or permissions travel through the tool.
use serde::{Deserialize, Serialize};
use serde_json::{json, Value};

pub(crate) const TOOL: &str = "review_form";
pub(crate) const QUALIFIED: &str = "mcp__richos_status__review_form";
const LABELS: &[&str] = &[
    "City",
    "Postcode",
    "Postal code",
    "ZIP code",
    "County",
    "State",
    "Province",
    "Country",
    "Town",
    "Address",
    "Address line 1",
    "Address line 2",
];
#[derive(Clone, Debug, Serialize, Deserialize, PartialEq, Eq)]
#[serde(deny_unknown_fields)]
pub struct Field {
    name: String,
    from: String,
    to: String,
}
#[derive(Clone, Debug, Serialize, Deserialize, PartialEq, Eq)]
#[serde(deny_unknown_fields)]
pub struct Form {
    record: String,
    fields: [Field; 2],
}

fn text(s: &str) -> bool {
    !s.is_empty()
        && s.trim() == s
        && s.chars().count() <= 80
        && s.chars()
            .all(|c| c.is_alphanumeric() || " .,'’&/-#".contains(c))
}
impl Form {
    fn valid(&self) -> bool {
        text(&self.record)
            && self.fields[0].name != self.fields[1].name
            && self.fields.iter().all(|f| {
                LABELS.contains(&f.name.as_str()) && text(&f.from) && text(&f.to) && f.to != f.from
            })
    }
    pub fn draft(&self) -> String {
        let [a,b] = &self.fields;
        format!("{} · Draft only. Nothing entered.\n{}  {} → {}\n{}  {} → {}",
            self.record,a.name,a.from,a.to,b.name,b.from,b.to)
    }
    pub fn matches(&self, request: &str) -> bool {
        let original = request.to_lowercase();
        let contains = |s: &str| {
            original
                .match_indices(&s.to_lowercase())
                .any(|(start, part)| {
                    !original[..start]
                        .chars()
                        .next_back()
                        .is_some_and(char::is_alphanumeric)
                        && !original[start + part.len()..]
                            .chars()
                            .next()
                            .is_some_and(char::is_alphanumeric)
                })
        };
        self.valid()
            && contains(&self.record)
            && self
                .fields
                .iter()
                .all(|f| contains(&f.name) && contains(&f.from) && contains(&f.to))
    }
}

pub(crate) fn tool() -> Value {
    let value = json!({"type":"string","minLength":1,"maxLength":80});
    json!({"name":TOOL,"description":"Offer a local review for two address field changes explicitly named in the current user message. Copy the record, both labels and both old and new values verbatim. No form access, typing, saving or submission.",
    "inputSchema":{"type":"object","required":["record","fields"],"additionalProperties":false,"properties":{
        "record":value,"fields":{"type":"array","minItems":2,"maxItems":2,"items":{
            "type":"object","required":["name","from","to"],"additionalProperties":false,
            "properties":{"name":{"type":"string","enum":LABELS},"from":value,"to":value}
        }}}},
    "annotations":{"readOnlyHint":true,"destructiveHint":false,"idempotentHint":true,"openWorldHint":false}})
}

pub(crate) fn proposal(input: Value) -> Option<Form> {
    serde_json::from_value::<Form>(input)
        .ok()
        .filter(Form::valid)
}

#[cfg(test)]
mod tests {
    use super::*;
    #[test]
    fn form_cannot_name_a_secret_action_or_unrequested_value() {
        let request="On Atlas's supplier record change City from Leeds to York and Postcode from LS1 1AA to YO1 7AA.";
        let mut pair = json!({"record":"Atlas","fields":[{"name":"City","from":"Leeds","to":"York"},{"name":"Postcode","from":"LS1 1AA","to":"YO1 7AA"}]});
        let valid = proposal(pair.clone()).unwrap();
        assert!(valid.matches(request));
        assert!(!valid.matches(&request.replace("York", "Yorkshire")));
        assert!(!valid.matches(&request.replace("Atlas", "Another")));
        for name in ["Password", "Token", "City", "Card number", "selector"] {
            pair["fields"][1]["name"] = json!(name);
            assert!(proposal(pair.clone()).is_none());
        }
        let mut street = json!(valid);
        street["fields"][0] = json!({"name":"Address","from":"2 Main Street","to":"245 North Wellington Boulevard"});
        let question = "On Atlas change Address from 2 Main Street to 245 North Wellington Boulevard and Postcode from LS1 1AA to YO1 7AA.";
        assert!(proposal(street.clone()).unwrap().matches(question));
        street["fields"][0]["to"] = json!("x".repeat(81));
        assert!(proposal(street).is_none());
        let mut extra = json!(valid);
        extra["submit"] = json!(true);
        assert!(proposal(extra).is_none());
    }
}
