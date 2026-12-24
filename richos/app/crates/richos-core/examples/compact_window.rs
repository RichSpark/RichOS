//! Nightly probe. Keep the lease's settings and model selection, replacing the
//! interactive stream and plugin hooks with one local, non-persistent command.
use richos_core::{
    config::ModelChoice,
    engine_profile::EngineProfile,
    native::{child_args, lease_model_args, resolve_claude_bin_checked, LeaseRole},
    runtime::EngineRuntime,
};
use std::path::Path;
use std::process::{Command, Stdio};

fn probe(root: &Path) -> Result<(), Box<dyn std::error::Error>> {
    let bin = resolve_claude_bin_checked()?;
    let engine = Path::new(env!("CARGO_MANIFEST_DIR"))
        .ancestors()
        .nth(3)
        .unwrap()
        .join("engine");
    let runtime = EngineRuntime {
        root: root.join("runtime"),
        git: "/usr/bin/git".into(),
        python: root.join("python"),
        node: root.join("node"),
        versions: Default::default(),
    };
    // No personal files, login environment or account overrides can supply a missing pin.
    let mut profile =
        EngineProfile::prepare_with_settings(&engine, root, runtime, Default::default())?;
    let mut lease = Command::new(&bin);
    profile.configure(&mut lease, &bin, "probe", &root.join("scope.json"));
    lease.args(child_args("probe"));
    let args: Vec<_> = lease.get_args().collect();
    let flag = |name: &str| {
        let pairs: Vec<_> = args.windows(2).filter(|pair| pair[0] == name).collect();
        assert_eq!(pairs.len(), 1, "expected one {name} in the lease");
        pairs[0]
    };
    let settings = flag("--settings");
    let sources = flag("--setting-sources");
    assert!(sources[1].is_empty(), "lease reads external settings");
    let json: serde_json::Value = serde_json::from_str(settings[1].to_str().unwrap())?;
    let mut failed = Vec::new();
    for model in ModelChoice::OFFERED {
        profile.lease_models.rich = model;
        let selection = lease_model_args(LeaseRole::Conversation, Some(&profile));
        assert!(selection
            .windows(2)
            .any(|args| args == ["--model", model.cli_alias()]));
        let output = Command::new(&bin)
            .current_dir(root)
            .env_remove("CLAUDE_CODE_AUTO_COMPACT_WINDOW")
            .env_remove("CLAUDECODE")
            .args(["--print", "/autocompact", "--no-session-persistence"])
            .args(sources)
            .args(settings)
            .args(selection)
            .stdin(Stdio::null())
            .output()?;
        let text = String::from_utf8(output.stdout)?;
        let report = window_report(&text).unwrap_or("missing or ambiguous window report");
        // An unpinned model can also report 1m. Require both the exact input and its source.
        let pinned = output.status.success()
            && json["autoCompactWindow"] == 1_000_000
            && from_settings(report);
        println!("{}: {} ({})", model.cli_alias(), report, output.status);
        if !pinned {
            failed.push(model.cli_alias());
        }
    }
    if !failed.is_empty() {
        return Err(format!(
            "expected 1m tokens (from settings) for {}",
            failed.join(", ")
        )
        .into());
    }
    Ok(())
}

fn main() -> Result<(), Box<dyn std::error::Error>> {
    let root = std::env::temp_dir().join(format!("richos-compact-{}", uuid::Uuid::new_v4()));
    std::fs::create_dir(&root)?;
    let result = probe(&root);
    std::fs::remove_dir_all(root)?;
    result
}

// The CLI appends help paragraphs. Only the window line states the source.
fn window_report(text: &str) -> Option<&str> {
    let mut reports = text
        .lines()
        .filter(|line| line.starts_with("Auto-compact window for "));
    let report = reports.next()?;
    reports.next().is_none().then_some(report)
}

fn from_settings(report: &str) -> bool {
    report.ends_with(": 1m tokens (from settings)")
}

#[test]
fn only_a_single_explicit_one_million_token_report_passes() {
    let pinned = "Auto-compact window for Fixture: 1m tokens (from settings)";
    let default = "Auto-compact window for Fixture: 1m tokens (default for this model)";
    let accepted = |text: &str| window_report(text).is_some_and(from_settings);
    assert!(accepted(&format!("{pinned}\nMore help follows.")));
    assert!(!accepted(default));
    assert!(!accepted(&format!("{default}\n{pinned}")));
    assert!(!accepted(&pinned.replace("1m", "400k")));
    assert!(!accepted(
        &pinned.replace("settings", "CLAUDE_CODE_AUTO_COMPACT_WINDOW")
    ));
    assert!(!accepted("1m tokens (from settings)"));
}
