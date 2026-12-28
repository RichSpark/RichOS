//! Accept one answer with optional presentation around it. Deserialize
//! directly to the strict target type so duplicate keys still fail.
use super::Point;
use serde::de::DeserializeOwned;

pub(super) fn decode<T: DeserializeOwned>(raw: &str) -> Result<T, &'static str> {
    let raw = raw.trim();
    if raw.is_empty() {
        return Err("answer empty");
    }
    let start = raw.find('{').ok_or("answer not readable")?;
    let mut lead = raw[..start].trim_end();
    let mut body = &raw[start..];
    if let Some((prefix, language)) = lead.split_once("```") {
        if !language.is_empty() && !language.eq_ignore_ascii_case("json") {
            return Err("answer not readable");
        }
        lead = prefix.trim_end();
        body = body
            .strip_suffix("```")
            .ok_or("answer not readable")?
            .trim_end();
    }
    if lead.len() > 80
        || !lead
            .chars()
            .all(|c| c.is_alphabetic() || matches!(c, ' ' | ':'))
    {
        return Err("answer not readable");
    }
    if body
        .strip_suffix('}')
        .is_some_and(|s| s[1..].trim().is_empty())
    {
        return Err("answer empty");
    }
    serde_json::from_str(body).map_err(|e| {
        if e.is_data() && e.to_string().starts_with("missing field ") {
            "answer missing field"
        } else {
            "answer not readable"
        }
    })
}

pub(super) fn point(raw: &str, width: u32, height: u32) -> Result<Point, &'static str> {
    let p: Point = decode(raw)?;
    if p.x == 0 || p.y == 0 || p.x >= width.saturating_sub(1) || p.y >= height.saturating_sub(1) {
        return Err("point outside");
    }
    if (p.multiple && p.title.is_empty())
        || p.series().is_empty()
        || p.series().len() > 128
        || p.period.is_empty()
    {
        return Err("answer invalid label");
    }
    Ok(p)
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn one_answer_even_when_wrapped() {
        let valid = r#"{"multiple":false,"x":12,"y":15,"title":"Test","legend":"","period":"Nov"}"#;
        let parse = decode::<Point>;
        let expected = parse(valid).unwrap();
        for input in [
            format!("```json\n{valid}\n```"),
            format!("Answer: {valid}"),
            format!("Here is the result:\n```\n{valid}\n```"),
        ] {
            assert_eq!(parse(&input).unwrap(), expected);
        }
        for input in [
            format!("{valid} {valid}"),
            format!("Answer: [{valid}]"),
            format!("```json\n{valid}"),
            format!("{valid} or another"),
            format!("Answer: {}", valid.replace("12", "12,\"x\":5")),
            format!("Answer: {}", valid.replace("12", "12,\"extra\":5")),
        ] {
            assert!(parse(&input).is_err());
        }
        assert_eq!(parse("  "), Err("answer empty"));
        assert_eq!(parse("Answer: { }"), Err("answer empty"));
        assert_eq!(parse(r#"{"x":2}"#), Err("answer missing field"));
        assert_eq!(parse("broken"), Err("answer not readable"));
    }
}
