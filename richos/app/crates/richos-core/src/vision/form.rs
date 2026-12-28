//! Only the proposed text from the current request crosses the tool boundary.
//! The Mac identifies the selected controls and keeps their actual values local.
use serde::{Deserialize, Serialize};
use serde_json::{json, Value};

pub(crate) const TOOL: &str = "review_form";
pub(crate) const QUALIFIED: &str = "mcp__richos_status__review_form";
pub const MAX_FIELDS: usize = 6;

#[derive(Clone, Debug, Serialize, Deserialize, PartialEq, Eq)]
#[serde(deny_unknown_fields)]
pub struct Field {
    name: String,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    from: Option<String>,
    to: String,
}
#[derive(Clone, Debug, Serialize, Deserialize, PartialEq, Eq)]
#[serde(deny_unknown_fields)]
pub struct Form {
    #[serde(default, skip_serializing_if = "Option::is_none")]
    record: Option<String>,
    fields: Vec<Field>,
}

// One visible line and one insertion. Invisible direction changes could
// disguise the reviewed value. Ordinary punctuation is retained verbatim.
fn text(s: &str) -> bool {
    !s.is_empty() && s.trim() == s && s.chars().count() <= 80 &&
        !s.chars().any(|c| c.is_control() || matches!(c, '\u{061c}'|'\u{200b}'..='\u{200f}'|'\u{2028}'..='\u{202e}'|'\u{2060}'..='\u{206f}'|'\u{feff}'))
}

// Additional protection for pages that incorrectly expose credentials
// as ordinary text. The native check also rejects secure and non-text roles.
fn pin_code(name: &str) -> bool {
    name.eq_ignore_ascii_case("PIN Code") || name.eq_ignore_ascii_case("Pincode")
}

fn sensitive(s: &str) -> bool {
    let lower = s.to_lowercase();
    let words: Vec<_> = lower
        .split(|c: char| !c.is_alphanumeric())
        .filter(|w| !w.is_empty())
        .collect();
    // Match complete terms, including plurals and numbered fields.
    // Some credentials are also written as compounds (Kreditkartennummer).
    // Secretary is not a secret and shipping is not a PIN.
    words.is_empty()
        || (1..=3).any(|size| {
            words.windows(size).any(|part| {
                let joined = part.concat();
                let term = joined.trim_end_matches(|c: char| c.is_ascii_digit());
                let term = term.strip_suffix('s').unwrap_or(term);
                [
                    "password",
                    "passwort",
                    "kartennummer",
                    "kennwort",
                    "secret",
                    "token",
                    "apikey",
                    "密码",
                    "パスワード",
                ]
                .iter()
                .any(|suffix| term.ends_with(suffix))
                    || matches!(
                        term,
                        "pin"
                            | "cvv"
                            | "cvc"
                            | "otp"
                            | "iban"
                            | "ssn"
                            | "selector"
                            | "passcode"
                            | "passphrase"
                            | "privatekey"
                            | "securitycode"
                            | "verificationcode"
                            | "onetimecode"
                            | "cardnumber"
                            | "creditcard"
                            | "accountnumber"
                            | "routingnumber"
                            | "sicherheitscode"
                            | "motdepasse"
                            | "contraseña"
                            | "senha"
                            | "пароль"
                    )
            })
        })
}

/// A placeholder can't authorize a credential under a different name.
/// A field without another label is identified by its placeholder alone.
pub fn safe_placeholder_label(label: &str) -> bool {
    label.is_empty() || (text(label) && !sensitive(label) && !pin_code(label))
}

fn mentions(original: &str, s: &str) -> bool {
    original.match_indices(s).any(|(start, part)| {
        !original[..start]
            .chars()
            .next_back()
            .is_some_and(char::is_alphanumeric)
            && !original[start + part.len()..]
                .chars()
                .next()
                .is_some_and(char::is_alphanumeric)
    })
}

impl Form {
    pub fn count(&self) -> usize {
        self.fields.len()
    }
    pub fn label(&self, index: usize) -> &str {
        &self.fields[index].name
    }
    fn valid(&self) -> bool {
        (1..=MAX_FIELDS).contains(&self.count())
            && self.record.as_deref().is_none_or(text)
            && self.fields.iter().enumerate().all(|(i, f)| {
                text(&f.name)
                    && (pin_code(&f.name) || !sensitive(&f.name))
                    && text(&f.to)
                    && f.from.as_deref().is_none_or(text)
                    && !self.fields[..i]
                        .iter()
                        .any(|p| p.name.to_lowercase() == f.name.to_lowercase())
            })
    }

    pub fn draft(&self) -> String {
        let mut draft = format!(
            "{} · Draft only. Nothing entered.",
            self.record.as_deref().unwrap_or("Selected form")
        );
        for field in &self.fields {
            draft.push_str(&format!("\n{} → {}", field.name, field.to));
        }
        draft
    }

    pub fn matches(&self, request: &str) -> bool {
        let original = request.to_lowercase();
        let label = |s: &str| mentions(&original, &s.to_lowercase());
        self.valid()
            && self.record.as_deref().is_none_or(label)
            && self.fields.iter().all(|f| {
                // WooCommerce uses PIN Code for an Indian postcode. Require
                // postal context in the user's own request, never just a
                // plausible label or a six-digit authentication code.
                label(&f.name)
                    && (!pin_code(&f.name)
                        || (f.to.len() == 6
                            && f.to.bytes().all(|b| b.is_ascii_digit())
                            && [
                                "address", "postal", "postcode", "shipping", "city", "district",
                            ]
                            .iter()
                            .any(|word| label(word))))
                    && f.from.as_deref().is_none_or(|s| mentions(request, s))
                    && mentions(request, &f.to)
            })
    }
}

pub(crate) fn tool() -> Value {
    let value = json!({"type":"string","minLength":1,"maxLength":80});
    json!({"name":TOOL,"description":"Offer one local review of changes to one to six ordinary text fields on the selected page. Copy the labels and new values verbatim from this message. Only include record for a named record or an explicit page heading. Copy its exact name without surrounding descriptive words. Omit record for a general form description. Include previous values only when supplied. No secret fields, menus, checkboxes, buttons or submission. This tool cannot read or change a form.",
    "inputSchema":{"type":"object","required":["fields"],"additionalProperties":false,"properties":{
        "record":value,"fields":{"type":"array","minItems":1,"maxItems":MAX_FIELDS,"items":{
            "type":"object","required":["name","to"],"additionalProperties":false,
            "properties":{"name":value,"from":value,"to":value}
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
    fn placeholders_preserve_the_underlying_credential_check() {
        for label in ["", "Name *", "Email:", "Company secretary"] {
            assert!(safe_placeholder_label(label));
        }
        for label in ["Client secret", "PIN Code", "Password *", "Security code", "Name\nAPI key"] {
            assert!(!safe_placeholder_label(label));
        }
    }

    #[test]
    fn one_to_six_named_fields_without_old_values() {
        let fields = json!([
            {"name":"Phone","to":"+1 (202) 555-4567"},
            {"name":"Email","to":"a+b@example.org"},
            {"name":"Payment terms","to":"Net 14"},
            {"name":"Renewal date","to":"2027-02-14"},
            {"name":"Company","to":"North & West"},
            {"name":"Reference","to":"A & B / № 5: (test)"}
        ]);
        let request="Phone +1 (202) 555-4567, Email a+b@example.org, Payment terms Net 14, Renewal date 2027-02-14, Company North & West, Reference A & B / № 5: (test)";
        let list = fields.as_array().unwrap();
        for n in 1..=6 {
            let form = proposal(json!({"fields":&list[..n]})).unwrap();
            assert_eq!(form.count(), n);
            assert!(form.matches(request));
            assert!(!form.matches(&request.replace("4567", "45670")));
            assert!(!form.matches(&request.replace("Phone", "Fax")));
            assert!(!form.draft().contains("null"));
        }
        let mut seven = list.clone();
        seven.push(json!({"name":"Extra","to":"Add"}));
        assert!(proposal(json!({"fields":seven})).is_none());
        assert!(proposal(json!({"fields":[]})).is_none());
        for to in ["", "a\nb", "text\u{202e}edit", "   "] {
            assert!(proposal(json!({"fields":[{"name":"Name","to":to}]})).is_none());
        }
    }

    #[test]
    fn distinguish_credential_terms_from_ordinary_job_titles() {
        for name in [
            "Secretary",
            "Company secretary",
            "Shipping address",
            "Secretariat",
        ] {
            assert!(proposal(json!({"fields":[{"name":name,"to":"Ada"}]})).is_some());
        }
        for name in [
            "Secret",
            "Client secret",
            "clientSecret",
            "NewPassword",
            "Passwords",
            "Password2",
            "API keys",
            "Access tokens",
            "Credit cards",
            "Kreditkartennummer",
            "PINs",
            "Property PIN",
            "确认密码",
            "Name of API key",
            "One-time code",
            "PIN Required question",
            "Credit card number",
            "Security code (Optional)",
        ] {
            assert!(proposal(json!({"fields":[{"name":name,"to":"Ada"}]})).is_none());
        }
    }

    #[test]
    fn postal_pin_needs_address_context_in_the_original_request() {
        let pin = |to: &str| proposal(json!({"fields":[{"name":"PIN Code","to":to}]})).unwrap();
        assert!(pin("560001").matches("For my shipping address set PIN Code to 560001."));
        assert!(!pin("560001").matches("Set PIN Code to 560001."));
        assert!(!pin("1234").matches("Set PIN Code to 1234 in this address."));
    }

    #[test]
    fn form_cannot_name_a_secret_action_or_unrequested_value() {
        let request="On Atlas's supplier record change City from Leeds to York and Postcode from LS1 1AA to YO1 7AA.";
        let mut pair = json!({"record":"Atlas","fields":[{"name":"City","from":"Leeds","to":"York"},{"name":"Postcode","from":"LS1 1AA","to":"YO1 7AA"}]});
        let valid = proposal(pair.clone()).unwrap();
        assert!(valid.matches(request));
        assert!(!valid.matches(&request.replace("York", "Yorkshire")));
        assert!(!valid.matches(&request.replace("Atlas", "Another")));
        for name in [
            "Password",
            "Token",
            "city",
            "Card number",
            "selector",
            "Security code",
            "API key",
            "Passcode",
            "PIN (Optional)",
            "CVV (Required) *",
        ] {
            pair["fields"][1]["name"] = json!(name);
            assert!(proposal(pair.clone()).is_none());
        }
        let mut street = json!(valid);
        street["fields"][0] =
            json!({"name":"Address","from":"2 Main Street","to":"245 North Wellington Boulevard"});
        let question = "On Atlas change Address from 2 Main Street to 245 North Wellington Boulevard and Postcode from LS1 1AA to YO1 7AA.";
        assert!(proposal(street.clone()).unwrap().matches(question));
        street["fields"][0]["to"] = json!("x".repeat(81));
        assert!(proposal(street).is_none());
        let mut extra = json!(valid);
        extra["submit"] = json!(true);
        assert!(proposal(extra).is_none());
    }
}
