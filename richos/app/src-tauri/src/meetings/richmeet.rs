//! Label a browser prompt once, without assigning a calendar event or changing consent.
use std::{fs, path::Path};

fn read(path: &Path) -> Option<serde_json::Value> {
    let meta = fs::symlink_metadata(path).ok()?;
    if !meta.is_file() || meta.len() > 16384 {
        return None;
    }
    serde_json::from_slice(&fs::read(path).ok()?).ok()
}

pub(super) fn take(marker: &Path, app: &str, company: Option<&str>, now: u64) -> Option<String> {
    if !matches!(
        app,
        "Google Chrome"
            | "Safari"
            | "com.apple.Safari"
            | "Firefox"
            | "org.mozilla.firefox"
            | "Microsoft Edge"
            | "com.microsoft.edgemac"
            | "Brave Browser"
            | "com.brave.Browser"
            | "Arc"
            | "company.thebrowser.Browser"
    ) {
        return None;
    }
    let dir = marker.parent()?.join("engine-state/richmeet");
    let file = dir.join("launch.json");
    let launch = read(&file)?;
    let age = now.checked_sub(launch.get("at")?.as_u64()?)?;
    if age >= 120_000 {
        fs::remove_file(file).ok()?;
        return None;
    }
    // A second meeting launched in this window leaves a timestamp alone.
    let reference = launch.get("reference")?.as_str()?;
    fs::remove_file(file).ok()?;
    if company? != launch.get("company")?.as_str()?
        || reference.len() != 32
        || !reference
            .bytes()
            .all(|b| b.is_ascii_alphanumeric() || matches!(b, b'-' | b'_'))
    {
        return None;
    }
    let record = read(&dir.join(reference))?;
    if record.get("canceled").is_some() || record.get("link")?.as_str()?.is_empty() {
        return None;
    }
    let title = record.get("title")?.as_str()?.trim();
    if title.is_empty() || title.chars().count() > 160 || title.chars().any(char::is_control) {
        return None;
    }
    Some(title.to_owned())
}

#[cfg(test)]
mod tests {
    use super::*;
    use serde_json::json;

    #[test]
    fn only_one_recent_browser_prompt_for_this_company_gets_the_title() {
        let tmp = tempfile::tempdir().unwrap();
        let marker = tmp.path().join("meeting-notes.json");
        let dir = tmp.path().join("engine-state/richmeet");
        fs::create_dir_all(&dir).unwrap();
        let reference = "q".repeat(32);
        let launch = |id: &str| {
            fs::write(
                dir.join("launch.json"),
                json!({"reference":id,"at":1000,"company":"left"}).to_string(),
            )
            .unwrap()
        };
        let prompt = |app, company, now| take(&marker, app, Some(company), now);
        let record = |title: &str| {
            fs::write(
                dir.join(&reference),
                json!({"title":title,"link":"shared"}).to_string(),
            )
            .unwrap()
        };
        record("Studio plans");
        launch(&reference);
        assert_eq!(prompt("Zoom", "left", 2000), None);
        assert_eq!(
            prompt("Google Chrome", "left", 2000).as_deref(),
            Some("Studio plans")
        );
        assert_eq!(prompt("Google Chrome", "left", 2001), None);
        for (company, now) in [("left", 121000), ("left", 999), ("right", 1100)] {
            launch(&reference);
            assert_eq!(prompt("Safari", company, now), None);
        }
        for id in ["../not-a-record", "recovery", ""] {
            launch(id);
            assert_eq!(prompt("Firefox", "left", 2000), None);
        }
        for title in ["", "Title\nmore", &"a".repeat(161)] {
            launch(&reference);
            record(title);
            assert_eq!(prompt("Firefox", "left", 2000), None);
        }
        launch(&reference);
        fs::write(
            dir.join(&reference),
            r#"{"canceled":true,"link":"shared","title":"Old"}"#,
        )
        .unwrap();
        assert_eq!(prompt("Firefox", "left", 2000), None);
    }
}
