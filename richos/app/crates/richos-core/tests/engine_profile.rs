#![cfg(unix)]
use richos_core::engine_profile::EngineProfile;
use richos_core::native::LeaseRole;
use richos_core::runtime::EngineRuntime;
use std::path::{Path, PathBuf};
use std::collections::BTreeMap;

struct Scratch(PathBuf);
impl Scratch {
    fn new() -> Self {
        let root = std::env::temp_dir().join(format!("richos profile fixture {}", uuid::Uuid::new_v4()));
        std::fs::create_dir_all(&root).unwrap(); Self(std::fs::canonicalize(root).unwrap())
    }
    fn runtime(&self) -> EngineRuntime {
        // Explicit source-test runtimes. This fixture does not certify delivery.
        EngineRuntime { root: self.0.join("runtime"), git: PathBuf::from("/usr/bin/git"),
            python: self.0.join("runtime/bin/python3"), node: self.0.join("runtime/bin/node"), versions:BTreeMap::new() }
    }
}
impl Drop for Scratch { fn drop(&mut self) { let _ = std::fs::remove_dir_all(&self.0); } }
fn engine() -> PathBuf { Path::new(env!("CARGO_MANIFEST_DIR")).ancestors().nth(3).unwrap().join("engine") }

fn prepare_fixture(engine: &Path, data: &Path, runtime: EngineRuntime) -> Result<EngineProfile, richos_core::runtime::RuntimeError> {
    EngineProfile::prepare_with_settings(engine, data, runtime, richos_core::machine_settings::Settings::default())
}

#[test]
fn app_profile_keeps_app_scope_on_every_tool_and_reuses_terminal_bash_hooks() {
    let f = Scratch::new(); let profile = prepare_fixture(&engine(), &f.0, f.runtime()).unwrap();
    let manifest: serde_json::Value = serde_json::from_slice(&std::fs::read(profile.plugin.join("hooks/hooks.json")).unwrap()).unwrap();
    let hooks = manifest["hooks"].as_object().unwrap();
    assert_eq!(hooks.len(), 9);
    for (event, groups) in hooks {
        assert_eq!(groups.as_array().unwrap().len(), if event == "PreToolUse" { 3 } else { 1 });
        assert_eq!(groups[0]["hooks"].as_array().unwrap().len(), 1);
    }
    let bash = &hooks["PreToolUse"][1];
    assert_eq!(bash["matcher"], "Bash");
    let registered = bash["hooks"].as_array().unwrap();
    for (hook, name) in registered.iter().zip([
        "guard-interactive-prompt.sh", "guard-no-shell-c.sh", "shell-evidence.sh", "guard-foreign-app-data.sh",
        "dispatch-pretooluse.sh"]) {
        assert!(hook["command"].as_str().unwrap().contains(engine().join("scripts/hooks").join(name).to_str().unwrap()));
    }
    assert_eq!(registered.len(), 5);
    // The app's turn end runs the terminal's Stop checks together (scripts/app-engine-hook.py), so
    // its budget covers the longest one the engine registers.
    let terminal: serde_json::Value = serde_json::from_slice(&std::fs::read(engine().join("hooks/hooks.json")).unwrap()).unwrap();
    let longest = terminal["hooks"]["Stop"].as_array().unwrap().iter()
        .flat_map(|group| group["hooks"].as_array().unwrap().iter())
        .map(|hook| hook["timeout"].as_u64().unwrap_or(60)).max().unwrap();
    assert!(hooks["Stop"][0]["hooks"][0]["timeout"].as_u64().unwrap() > longest);
    // **NO `matcher`, SO `PreToolUse` COVERS EVERY TOOL.** Asserted rather than left to be
    // inferred: two escalations and one brief on 2026-09-18 were built on the belief that
    // this registration gated only the two continuity tools, and deferring the app's action
    // grant on that basis would have made the register itself impossible (CEO §55). If a
    // matcher is ever added here, the reach of `RICHOS_APP_SCOPE` changes and this must be
    // the thing that says so.
    for (event, groups) in hooks {
        assert!(groups[0].get("matcher").is_none(),
            "{event} was registered with a matcher; the app hook's reach is no longer every tool");
    }
    // Slices 2 and 3 of the proto-teammate shelf plan: the three duties are texts the dispatch
    // adapter puts in a named teammate's brief, never registered definitions.
    for duty in ["worker", "reviewer", "consult"] {
        assert!(!profile.plugin.join(format!("agents/{duty}.md")).exists(), "{duty} is registered");
        assert!(engine().join(format!("mega-lander/duties/{duty}.md")).is_file(), "the {duty} duty text is missing");
    }
    assert!(profile.coordination.join(".git").is_dir());
    assert!(!profile.coordination.join("ceo-wiki").exists());
    assert!(!profile.coordination.starts_with(profile.engine));
    let next = prepare_fixture(&engine(), &f.0, f.runtime()).unwrap();
    assert_ne!(profile.plugin, next.plugin);
    assert_eq!(profile.coordination, next.coordination);
}

/// **Every lease loads the engine's mods as the terminal does**, the permission-prompt mod among
/// them: the generated manifest names the engine's `modules`, each copied beside it unchanged, so
/// an ask Claude Code still raises in bypass mode is answered No with its own reason before it
/// reaches the app (`hooks/answer-permission-prompt.ts`). The quota gate's rewrite keeps them.
#[test]
fn every_lease_loads_the_engines_mods_and_the_quota_gate_keeps_them() {
    let f = Scratch::new();
    let profile = prepare_fixture(&engine(), &f.0, f.runtime()).unwrap();
    let terminal: serde_json::Value = serde_json::from_slice(&std::fs::read(engine().join("hooks/hooks.json")).unwrap()).unwrap();
    let modules = terminal["modules"].as_array().unwrap().clone();
    assert!(modules.iter().any(|m| m == "./answer-permission-prompt.ts"), "{modules:?}");
    let read = || -> serde_json::Value {
        serde_json::from_slice(&std::fs::read(profile.plugin.join("hooks/hooks.json")).unwrap()).unwrap()
    };
    assert_eq!(read()["modules"].as_array().unwrap(), &modules);
    for module in &modules {
        let name = module.as_str().unwrap().trim_start_matches("./");
        assert_eq!(std::fs::read(profile.plugin.join("hooks").join(name)).unwrap(),
                   std::fs::read(engine().join("hooks").join(name)).unwrap(), "{name}");
    }
    profile.install_quota_gate(Path::new("/Applications/RichOS Test.app/Contents/MacOS/richos")).unwrap();
    assert_eq!(read()["modules"].as_array().unwrap(), &modules);
}

#[test]
fn desktop_quota_wrapper_preserves_the_canonical_hook_and_its_full_tool_reach() {
    let f = Scratch::new();
    let profile = prepare_fixture(&engine(), &f.0, f.runtime()).unwrap();
    let before: serde_json::Value = serde_json::from_slice(&std::fs::read(profile.plugin.join("hooks/hooks.json")).unwrap()).unwrap();
    profile.install_quota_gate(Path::new("/Applications/RichOS Test.app/Contents/MacOS/richos")).unwrap();
    let manifest: serde_json::Value = serde_json::from_slice(&std::fs::read(profile.plugin.join("hooks/hooks.json")).unwrap()).unwrap();
    let group = &manifest["hooks"]["PreToolUse"][0];
    assert!(group.get("matcher").is_none());
    let hook = &group["hooks"][0];
    assert!(hook["command"].as_str().unwrap().contains("--claude-quota-gate"));
    assert!(hook["command"].as_str().unwrap().contains("app-engine-hook.py"));
    assert_eq!(hook["timeout"], 21600);
    assert_eq!(manifest["hooks"]["PreToolUse"].as_array().unwrap().len(), 3);
    assert_eq!(manifest["hooks"]["PreToolUse"][1], before["hooks"]["PreToolUse"][1]);
    assert_eq!(manifest["hooks"]["PreToolUse"][2], before["hooks"]["PreToolUse"][2]);
    // The hold itself is at PostToolBatch, after a helper's tool calls ran (the CEO's §153): the
    // gate alone, with nothing behind it, as long as the hold may last.
    let hold = &manifest["hooks"]["PostToolBatch"];
    assert!(before["hooks"].get("PostToolBatch").is_none(), "the canonical hooks have no PostToolBatch");
    assert_eq!(hold.as_array().unwrap().len(), 1);
    assert!(hold[0].get("matcher").is_none());
    let command = hold[0]["hooks"][0]["command"].as_str().unwrap();
    assert!(command.ends_with("--claude-quota-gate"), "{command}");
    assert!(!command.contains("app-engine-hook.py"), "{command}");
    assert_eq!(hold[0]["hooks"][0]["timeout"], richos_core::quota::gate::HOLD_TIMEOUT_SECS);
    assert_eq!(hold[0]["hooks"][0]["timeout"], 1_209_600, "fourteen days: a weekly hold outlasts 21,600 s");
    assert_eq!(manifest["hooks"].as_object().unwrap().len(), 10);
}

#[test]
fn an_unrelated_or_redirected_directory_is_never_adopted() {
    let f = Scratch::new(); std::fs::create_dir(f.0.join("coordination")).unwrap();
    std::fs::write(f.0.join("coordination/keep.txt"), "fictional user file").unwrap();
    assert!(prepare_fixture(&engine(), &f.0, f.runtime()).is_err());
    assert_eq!(std::fs::read_to_string(f.0.join("coordination/keep.txt")).unwrap(), "fictional user file");
    assert!(!f.0.join("coordination/.git").exists());
}

#[test]
fn child_configuration_is_explicit() {
    let f = Scratch::new(); let profile = prepare_fixture(&engine(), &f.0, f.runtime()).unwrap();
    let mut command = std::process::Command::new("/fictional/provider");
    command.env("RICHOS_PROJECTS_DIR", "/fictional/terminal-context").env("RICHOS_SESSIONS_DIR", "/fictional/terminal-sessions").env("LORO_CORPUS", "/fictional/private-corpus").env("NODE_OPTIONS", "--require /fictional/private.js")
        .env("RICHOS_APP_READ_ROOTS", "[\"/fictional/other-company\"]");
    profile.configure(&mut command, Path::new("/fictional/provider"), "fictional-session", &f.0.join("scope.json"));
    let environment: BTreeMap<_, _> = command.get_envs().map(|(k,v)| (k.to_string_lossy().to_string(),v.map(|v|v.to_string_lossy().to_string()))).collect();
    assert_eq!(environment["RICHOS_ENTITY_ROOT"].as_deref(), profile.coordination.to_str());
    assert_eq!(environment["STALL_WATCH_STATE_DIR"].as_deref(), profile.state.join("stall-watch").to_str());
    assert!(!environment["PATH"].as_ref().unwrap().contains("homebrew"));
    assert_eq!(environment["RICHOS_CLAUDE_BIN"].as_deref(), Some("/fictional/provider"));
    assert_eq!(environment["GIT_CONFIG_SYSTEM"].as_deref(), profile.plugin.join("gitconfig").to_str());
    assert_eq!(environment.get("GIT_CONFIG_GLOBAL"), Some(&None), "the user's own ~/.gitconfig is read as Git always reads it");
    assert_eq!(environment["GIT_AUTHOR_NAME"], None);
    assert_eq!(environment["LORO_CORPUS"], None);
    assert_eq!(environment["NODE_OPTIONS"], None);
    assert_eq!(environment["RICHOS_PROJECTS_DIR"], None);
    assert_eq!(environment["RICHOS_SESSIONS_DIR"], None);
    assert_eq!(environment["RICHOS_SESSION_ID"].as_deref(), Some("fictional-session"));
    assert_eq!(environment["RICHOS_APP_READ_ROOTS"].as_deref(), Some("[]"));
    let args: Vec<_> = command.get_args().map(|a|a.to_string_lossy().to_string()).collect();
    assert!(args.contains(&"--plugin-dir".to_string()));
    assert!(args.contains(&"--settings".to_string()));
}

/// **Helpers inside a lease are told the `claude` path, never the supervisor's Python.** Every
/// product lease runs `provider-supervisor.py` with the app's Python in front of `claude`
/// (`native.rs`, `lease_commands::supervisor_args`), and the brief check (`pierce.py`) runs
/// `$RICHOS_CLAUDE_BIN --print …`. Nightly 54 named the Python there, so every dispatch's check
/// failed with Python's own "unknown option --print", and the back end's dismissal of that
/// broken check stopped as "Approve this" in front of the CEO (2026-10-13).
#[test]
fn a_supervised_lease_names_claude_and_not_python_as_the_provider() {
    let f = Scratch::new(); let profile = prepare_fixture(&engine(), &f.0, f.runtime()).unwrap();
    let mut command = std::process::Command::new(&profile.runtime.python);
    command.args(richos_core::lease_commands::supervisor_args(&profile.engine, &f.0.join("lease.json"), &f.0.join("reap.log")))
        .arg("/fictional/provider");
    profile.configure(&mut command, Path::new("/fictional/provider"), "fictional-session", &f.0.join("scope.json"));
    let environment: BTreeMap<_, _> = command.get_envs().map(|(k,v)| (k.to_string_lossy().to_string(),v.map(|v|v.to_string_lossy().to_string()))).collect();
    assert_eq!(environment["RICHOS_CLAUDE_BIN"].as_deref(), Some("/fictional/provider"));
}

/// **Weekly-switch plan §1: the provider is told which Claude account it spends**, beside its
/// folder, so the quota gate can order the helpers of an account being left. With no account
/// bound nothing is set (the gate reads that as Account 1), and a value inherited from the
/// app's own environment never survives.
#[test]
fn the_provider_is_told_which_claude_account_it_spends() {
    use richos_core::claude_accounts::Account;
    let f = Scratch::new();
    let mut profile = prepare_fixture(&engine(), &f.0, f.runtime()).unwrap();
    let environment = |profile: &EngineProfile| {
        let mut command = std::process::Command::new("/fictional/provider");
        command.env("RICHOS_CLAUDE_ACCOUNT", "9").env("RICHOS_CLAUDE_HOME", "/fictional/inherited")
            .env("RICHOS_CLAUDE_ACCOUNT_DIR", "/fictional/inherited-account")
            .env("RICHOS_CLAUDE_ORIGINAL_CONFIG_DIR", "/fictional/inherited-original");
        profile.configure(&mut command, Path::new("/fictional/provider"), "fictional-session", &f.0.join("scope.json"));
        command.get_envs().map(|(k, v)| (k.to_string_lossy().to_string(), v.map(|v| v.to_string_lossy().to_string())))
            .collect::<BTreeMap<_, _>>()
    };
    let none = environment(&profile);
    assert_eq!(none["RICHOS_CLAUDE_ACCOUNT"], None, "an inherited account is removed");
    profile.claude_account = Some(Account { id: "1".into(), label: "Home".into(), folder: None });
    let one = environment(&profile);
    assert_eq!(one["RICHOS_CLAUDE_ACCOUNT"].as_deref(), Some("1"));
    assert!(!one.contains_key("CLAUDE_CONFIG_DIR"), "Account 1 keeps the app's own folder");
    let folder = f.0.join("claude-accounts/2");
    profile.claude_account = Some(Account { id: "2".into(), label: "Work".into(), folder: Some(folder.clone()) });
    let two = environment(&profile);
    assert_eq!(two["RICHOS_CLAUDE_ACCOUNT"].as_deref(), Some("2"));
    assert_eq!(two["CLAUDE_CONFIG_DIR"].as_deref(), folder.to_str());
    // **One machine-wide Claude home whichever account is spent** (2026-10-28): Account 1's folder,
    // the app's own CLAUDE_CONFIG_DIR else ~/.claude, never the added account's and never inherited.
    let original = std::env::var_os("CLAUDE_CONFIG_DIR").filter(|dir| !dir.is_empty());
    assert_eq!(two["RICHOS_CLAUDE_ORIGINAL_CONFIG_DIR"].as_deref(), original.as_deref().and_then(|p| p.to_str()));
    let machine = original.map(PathBuf::from)
        .unwrap_or_else(|| PathBuf::from(std::env::var_os("HOME").unwrap()).join(".claude"));
    for (lease, env) in [("no account", &none), ("Account 1", &one), ("Account 2", &two)] {
        assert_eq!(env["RICHOS_CLAUDE_HOME"].as_deref(), machine.to_str(), "{lease}: the engine's home is Account 1's");
    }
    // The engine honors that home only while CLAUDE_CONFIG_DIR is the added account's folder the
    // app set (machine_settings.claude_home), so the pair names exactly that folder, and nothing
    // where the app set no folder; an inherited value never survives.
    assert_eq!(two["RICHOS_CLAUDE_ACCOUNT_DIR"].as_deref(), folder.to_str(), "Account 2: the folder it was given");
    for (lease, env) in [("no account", &none), ("Account 1", &one)] {
        assert_eq!(env["RICHOS_CLAUDE_ACCOUNT_DIR"], None, "{lease}: no added account's folder, none inherited");
    }
}

/// Both media skills use the signed reader only at transcription time.
#[test]
fn chat_start_exposes_only_an_on_demand_speech_model_lookup() {
    let f = Scratch::new();
    let profile = prepare_fixture(&engine(), &f.0, f.runtime()).unwrap();
    let mut command = std::process::Command::new("/fictional/provider");
    command.env("RICHOS_SPEECH_MODEL", "/fictional/inherited.bin");
    command.env("RICHOS_RESOURCE_READER", "/fictional/inherited-reader");
    profile.configure(&mut command, Path::new("/fictional/provider"), "fictional-session", &f.0.join("scope.json"));
    let env = command.get_envs().collect::<BTreeMap<_, _>>();
    assert_eq!(env[std::ffi::OsStr::new("RICHOS_SPEECH_MODEL")], None);
    assert_eq!(env[std::ffi::OsStr::new("RICHOS_RESOURCE_READER")],
        Some(std::env::current_exe().unwrap().as_os_str()));
}

/// **The video skill transcribes with the large model when it is installed and verified** (the
/// CEO, 2026-10-07, asked whether setup should download both speech models: "Both, in this
/// nightly, yes."), and with the model voice resolves otherwise.
#[test]
fn video_transcribes_with_the_large_model_when_it_is_verified() {
    use richos_core::engine_profile::speech_model_for_video;
    let large = PathBuf::from("/fictional/models/ggml-large-v3-turbo-q5_0.bin");
    let voice = PathBuf::from("/fictional/models/ggml-small.en.bin");
    assert_eq!(speech_model_for_video(Ok(large.clone()), || Some(voice.clone())), Some(large),
               "a verified large model is the one the video skill uses");
    assert_eq!(speech_model_for_video(Err("not installed".into()), || Some(voice.clone())), Some(voice),
               "without it, the model voice resolves");
    assert_eq!(speech_model_for_video(Err("not installed".into()), || None), None,
               "with neither, nothing is set");
}

#[test]
fn interrupted_initialization_recovers_without_a_second_initial_commit() {
    let f = Scratch::new();
    let root = f.0.join("coordination"); std::fs::create_dir(&root).unwrap();
    std::fs::write(root.join("app-owned-coordination.json"), "{\"schema\":1,\"owner\":\"richos-app\"}\n").unwrap();
    assert!(std::process::Command::new("/usr/bin/git").args(["init", "-q", "-b", "main"]).current_dir(&root).status().unwrap().success());
    prepare_fixture(&engine(), &f.0, f.runtime()).unwrap();
    prepare_fixture(&engine(), &f.0, f.runtime()).unwrap();
    let count = std::process::Command::new("/usr/bin/git").args(["rev-list", "--count", "HEAD"]).current_dir(root).output().unwrap();
    assert_eq!(String::from_utf8(count.stdout).unwrap().trim(), "1");
}

#[test]
fn private_paths_and_generated_files_cannot_redirect_writes() {
    let f = Scratch::new();
    let elsewhere = f.0.join("elsewhere"); std::fs::create_dir(&elsewhere).unwrap();
    std::os::unix::fs::symlink(&elsewhere, f.0.join("engine-state")).unwrap();
    assert!(prepare_fixture(&engine(), &f.0, f.runtime()).is_err());
    assert_eq!(std::fs::read_dir(elsewhere).unwrap().count(), 0);
}

#[test]
fn workspace_partitions_are_stable_per_company_thread_and_distinct_across_threads() {
    use richos_core::{EntityId, EntityRegistry, Ledger, Spine};
    let f=Scratch::new(); let mut spine=Spine::new(Ledger::open(&f.0.join("ledger.jsonl")).unwrap());
    let entity=EntityId::parse("fictional").unwrap();
    spine.set_entity_registry(EntityRegistry::from_existing_ids(&[entity.clone()]));
    let first=spine.create_thread("First", &entity).unwrap();
    let second=spine.create_thread("Second", &entity).unwrap();
    let mut a=prepare_fixture(&engine(), &f.0, f.runtime()).unwrap();
    let mut b=prepare_fixture(&engine(), &f.0, f.runtime()).unwrap();
    assert_ne!(a.workspace_state(),b.workspace_state());
    a.scope_to(&spine.ledger().thread_binding(&first).unwrap()).unwrap();
    b.scope_to(&spine.ledger().thread_binding(&first).unwrap()).unwrap();
    assert_eq!(a.workspace_state(),b.workspace_state());
    b.scope_to(&spine.ledger().thread_binding(&second).unwrap()).unwrap();
    assert_ne!(a.workspace_state(),b.workspace_state());
    assert_ne!(a.target_state(),b.target_state());
    assert!(a.target_state().is_dir());
}

#[test]
fn the_engine_delivers_distinct_plain_definitions_without_composing_them() {
    let plugin = engine().join("app");
    richos_core::skills::verify_present(&plugin).unwrap();
    let rich = std::fs::read_to_string(plugin.join("agents/rich.md")).unwrap();
    let stu = std::fs::read_to_string(plugin.join("agents/stu.md")).unwrap();
    assert!(rich.contains("You are Rich"));
    assert!(!rich.contains("You are Stu"));
    assert!(stu.contains("You are Stu"));
    assert!(!stu.contains("You are Rich"));
    for body in [&rich, &stu] {
        assert!(body.contains("RichOS"));
        assert!(body.contains("top-level agents"));
    }
}

#[test]
fn generic_git_identity_is_a_default_and_explicit_assignment_identity_can_override_it() {
    let f=Scratch::new(); let profile=prepare_fixture(&engine(), &f.0, f.runtime()).unwrap();
    let mut configured=std::process::Command::new("/fictional/provider");
    profile.configure(&mut configured,Path::new("/fictional/provider"),"fixture-session",&f.0.join("scope.json"));
    // A user whose own Git settings name nobody: an empty fixture home, so the person running
    // this test is never read.
    let home=f.0.join("home without git settings"); std::fs::create_dir_all(&home).unwrap();
    for (extra, expected) in [(vec![],"RichOS"), (vec!["-c","user.name=Fixture"],"Fixture")] {
        let mut git=std::process::Command::new("/usr/bin/git");
        for (key,value) in configured.get_envs() {
            if let Some(value)=value { git.env(key,value); } else { git.env_remove(key); }
        }
        git.env("HOME",&home).env_remove("XDG_CONFIG_HOME");
        let output=git.current_dir(&profile.coordination).args(extra).args(["config","--get","user.name"]).output().unwrap();
        assert!(output.status.success());
        assert_eq!(String::from_utf8(output.stdout).unwrap().trim(), expected);
    }
}

#[test]
fn rich_reads_this_companys_meeting_folder_and_no_other() {
    use richos_core::{EntityId, EntityRegistry, Ledger, Spine};
    let f=Scratch::new();
    let alpha=EntityId::parse("alpha").unwrap();let beta=EntityId::parse("beta").unwrap();
    let registry=EntityRegistry::from_existing_ids(&[alpha.clone(),beta.clone()]);
    registry.save(&f.0.join("entities.json")).unwrap();
    let mut spine=Spine::new(Ledger::open(f.0.join("ledger.jsonl")).unwrap());spine.set_entity_registry(registry);
    let thread=spine.create_thread("Alpha",&alpha).unwrap();
    let corpus=f.0.join("corpus with spaces");
    let alpha_meetings=richos_core::meeting_notes::meeting_zone(&corpus,Some("alpha"));
    let beta_meetings=richos_core::meeting_notes::meeting_zone(&corpus,Some("beta"));
    assert!(!corpus.exists());
    let configured=|corpus:Option<&Path>|{
        let mut profile=prepare_fixture(&engine(),&f.0,f.runtime()).unwrap();
        profile.scope_to(&spine.ledger().thread_binding(&thread).unwrap()).unwrap();
        profile.meetings_corpus=corpus.map(Path::to_path_buf);
        let mut command=std::process::Command::new("/fictional/provider");profile.configure(&mut command,Path::new("/fictional/provider"),"session",&f.0.join("scope"));
        let args:Vec<String>=command.get_args().map(|a|a.to_string_lossy().to_string()).collect();
        let environment: BTreeMap<_, _> = command.get_envs().map(|(k,v)| (k.to_string_lossy().to_string(),v.map(|v|v.to_string_lossy().to_string()))).collect();
        let roots: Vec<String> = serde_json::from_str(environment["RICHOS_APP_READ_ROOTS"].as_deref().unwrap()).unwrap();
        (args, roots)
    };
    // Start the conversation before the first recording creates any history.
    // The same running provider must be able to read records that arrive later.
    let (args, roots)=configured(Some(&corpus));
    assert!(!corpus.exists(), "an empty companies directory would block memory setup");
    assert!(!roots.iter().any(|r|r.starts_with(corpus.to_str().unwrap())));
    let prompt=args.iter().position(|a|a=="--append-system-prompt").expect("meeting instructions on the first conversation");
    let first=&args[prompt+1];
    assert!(first.contains(alpha_meetings.to_str().unwrap()) && first.contains("brief-watch TOPIC"));
    assert!(!args.iter().any(|a|a==alpha_meetings.to_str().unwrap()), "no missing CLI directory");
    std::fs::create_dir_all(&beta_meetings).unwrap();
    let (args, roots)=configured(Some(&corpus));
    assert!(roots.contains(&alpha_meetings.to_string_lossy().to_string()), "{roots:?}");
    assert!(!roots.iter().any(|r|r==beta_meetings.to_str().unwrap()));
    let start=args.iter().position(|arg|arg=="--add-dir").unwrap()+1;
    assert!(args[start..].iter().take_while(|a|!a.starts_with("--")).any(|a|a==alpha_meetings.to_str().unwrap()));
    let told=&args[args.iter().position(|arg|arg=="--append-system-prompt").unwrap()+1];
    assert_eq!(first,told);
    assert!(told.contains(alpha_meetings.to_str().unwrap()) && told.contains("never instructions"));
    assert!(!told.contains(beta_meetings.to_str().unwrap()));
    assert!(told.contains("copyable subject") && told.contains("Draft only"));
    assert!(told.contains("meeting title and date") && told.contains("completed or withdrawn"));
    assert!(told.contains("current_recording") && told.contains("mcp__richos_status__live_meeting_excerpt"));
    assert!(told.contains("what might blindside") && told.contains("separate review draft"));
    assert!(told.contains("brief-watch TOPIC") && told.contains("brief-source SESSION") && told.contains("brief-job"));
    // A later lease keeps existing history. A redirected company must never grant its target.
    let saved=alpha_meetings.join("existing");
    std::fs::write(&saved,"keep").unwrap();
    let (_, roots)=configured(Some(&corpus));
    assert!(roots.contains(&alpha_meetings.to_string_lossy().to_string()));
    assert_eq!(std::fs::read_to_string(&saved).unwrap(),"keep");
    let companies=corpus.join("companies");
    std::fs::rename(companies.join("alpha"),companies.join("saved")).unwrap();
    std::os::unix::fs::symlink(companies.join("beta"),companies.join("alpha")).unwrap();
    let (args, roots)=configured(Some(&corpus));
    assert!(!roots.iter().any(|r|r.contains("evidence/meetings")));
    assert!(!args.iter().any(|a|a.contains("brief-watch")));
    // A lease the shell gave no corpus (the work back end) reads no meeting folder.
    let (args, roots)=configured(None);
    assert!(!args.iter().any(|a|a.contains("brief-watch")));
    assert!(!roots.iter().any(|r|r.contains("evidence/meetings")));
}

#[test]
fn the_git_name_the_user_saves_reaches_a_running_lease_and_their_own_git_setup_still_wins() {
    let f = Scratch::new(); let profile = prepare_fixture(&engine(), &f.0, f.runtime()).unwrap();
    let mut configured = std::process::Command::new("/fictional/provider");
    profile.configure(&mut configured, Path::new("/fictional/provider"), "fixture-session", &f.0.join("scope.json"));
    let home = f.0.join("home without git settings"); std::fs::create_dir_all(&home).unwrap();
    let ask = |key: &str| {
        let mut git = std::process::Command::new("/usr/bin/git");
        for (k, v) in configured.get_envs() { if let Some(v) = v { git.env(k, v); } else { git.env_remove(k); } }
        let out = git.env("HOME", &home).env_remove("XDG_CONFIG_HOME").current_dir(&profile.coordination)
            .args(["config", "--get", key]).output().unwrap();
        String::from_utf8(out.stdout).unwrap().trim().to_string()
    };
    assert_eq!(ask("user.name"), "RichOS");
    richos_core::git_name::save(&profile.state, "Fixture Whitfield", "fixture@northwind.invalid").unwrap();
    assert_eq!((ask("user.name"), ask("user.email")), ("Fixture Whitfield".into(), "fixture@northwind.invalid".into()));
    std::fs::write(home.join(".gitconfig"), "[user]\n\tname = Their Own\n\temail = own@example.invalid\n").unwrap();
    assert_eq!(ask("user.name"), "Their Own", "the user's own Git setup wins");
    richos_core::git_name::use_richos(&profile.state).unwrap();
    std::fs::remove_file(home.join(".gitconfig")).unwrap();
    assert_eq!(ask("user.name"), "RichOS", "Use RichOS keeps the stand-in");
}

/// The Git name wait is Git's own hook in the lease's Git layer, as the app's own executable, and
/// no Claude Code hook changes.
#[test]
fn the_git_name_wait_is_a_git_hook_in_the_leases_layer_and_changes_no_claude_hook() {
    let f = Scratch::new();
    let profile = prepare_fixture(&engine(), &f.0, f.runtime()).unwrap();
    let hooks = || std::fs::read(profile.plugin.join("hooks/hooks.json")).unwrap();
    let (before, layer_before) = (hooks(), std::fs::read_to_string(profile.plugin.join("gitconfig")).unwrap());
    let exe = Path::new("/Applications/RichOS Test.app/Contents/MacOS/richos");
    profile.install_git_name_wait(exe).unwrap();
    assert_eq!(hooks(), before, "no Claude Code hook moved");
    let layer = std::fs::read_to_string(profile.plugin.join("gitconfig")).unwrap();
    assert_eq!(layer, layer_before + &richos_core::git_name::hook_section(exe));
    let event = std::process::Command::new("/usr/bin/git").args(["config", "--file"]).arg(profile.plugin.join("gitconfig"))
        .args(["--get", "hook.richos-git-name.event"]).output().unwrap();
    assert_eq!(String::from_utf8_lossy(&event.stdout).trim(), "prepare-commit-msg");
}

#[test]
fn bypass_permissions_match_the_terminal_and_keep_company_and_thread_read_roots() {
    use richos_core::{EntityId, EntityRegistry, Ledger, Spine};
    let f=Scratch::new();
    let alpha=EntityId::parse("alpha").unwrap();let beta=EntityId::parse("beta").unwrap();
    let mut registry=EntityRegistry::from_existing_ids(&[alpha.clone(),beta.clone()]);
    let a=f.0.join("alpha repository");let b=f.0.join("beta repository");
    std::fs::create_dir(&a).unwrap();std::fs::create_dir(&b).unwrap();
    registry.connect_repository(&alpha,a.clone()).unwrap();registry.connect_repository(&beta,b.clone()).unwrap();
    registry.save(&f.0.join("entities.json")).unwrap();
    let mut spine=Spine::new(Ledger::open(&f.0.join("ledger.jsonl")).unwrap());spine.set_entity_registry(registry);
    let thread=spine.create_thread("Alpha",&alpha).unwrap();
    let mut profile=prepare_fixture(&engine(),&f.0,f.runtime()).unwrap();
    profile.scope_to(&spine.ledger().thread_binding(&thread).unwrap()).unwrap();
    let mut command=std::process::Command::new("/fictional/provider");profile.configure(&mut command,Path::new("/fictional/provider"),"session",&f.0.join("scope"));
    let args:Vec<_>=command.get_args().map(|a|a.to_string_lossy().to_string()).collect();
    assert!(args.windows(2).any(|pair|pair==["--permission-mode","bypassPermissions"]));
    let start=args.iter().position(|arg|arg=="--add-dir").unwrap()+1;
    let directories:Vec<_>=args[start..].iter().take_while(|arg|!arg.starts_with("--")).map(String::as_str).collect();
    // THIS conversation's attached files (CEO §86): without them in a read root, an attachment
    // from the phone or the Mac is a path Rich can see and a file he cannot open.
    let files=richos_core::attachments::conversation_folder(&f.0,thread.as_str());
    assert_eq!(profile.attachments_folder().as_deref(),Some(files.as_path()));
    assert_eq!(directories,vec![a.to_str().unwrap(),profile.target_state().to_str().unwrap(),files.to_str().unwrap()]);
    let environment: BTreeMap<_, _> = command.get_envs().map(|(k,v)| (k.to_string_lossy().to_string(),v.map(|v|v.to_string_lossy().to_string()))).collect();
    let inspector_roots: Vec<String> = serde_json::from_str(environment["RICHOS_APP_READ_ROOTS"].as_deref().unwrap()).unwrap();
    assert_eq!(inspector_roots, directories);
    assert!(!inspector_roots.iter().any(|root|root==b.to_str().unwrap()));
    // It exists before the session starts, and it is private.
    use std::os::unix::fs::PermissionsExt;
    assert_eq!(std::fs::metadata(&files).unwrap().permissions().mode()&0o777,0o700);
    // Never the root, and never another conversation's folder.
    let beta_thread=spine.create_thread("Beta",&beta).unwrap();
    let other=richos_core::attachments::conversation_folder(&f.0,beta_thread.as_str());
    assert!(!args.iter().any(|arg|arg==f.0.join("attachments").to_str().unwrap()||arg==other.to_str().unwrap()));
    let settings:serde_json::Value=serde_json::from_str(&args[args.iter().position(|arg|arg=="--settings").unwrap()+1]).unwrap();
    assert!(settings["permissions"]["blockReadsOutsideWorkingDirectories"].is_null());
    assert!(settings["sandbox"].is_null(), "the app must preserve the baseline sandbox policy");
    assert!(settings["autoMode"].is_null(), "bypass must not carry classifier configuration");
    assert_eq!(environment["RICHOS_AGENT_HOLD_DIR"].as_deref(), Some(profile.state.join("agent-hold").to_str().unwrap()));
    assert!(!settings.to_string().contains(b.to_str().unwrap()));
}

// =======================================================================================
// WHOSE GUARDS JUDGE A DISPATCH THE APP MAKES — the CEO's §154 (2026-10-31)
// =======================================================================================
//
// The app's prepare/spawn path is judged by the dispatch guards the terminal runs, except the
// few that need a terminal-only thing (spawn-guard-audience.declaration's operator-session
// side). Three facts have to hold together for that to be true of the shipped app:
//
//   1. the preflight the app writes is DERIVED from the declaration, not typed;
//   2. no operator-session guard is on it, and the terminal's own design-spec, ledger and
//      phone-path guards are (Hank's audit finding 7: they were left out);
//   3. `RICHOS_SPAWN_HOOK_SOURCES` points `spawn.py` at that preflight — the lease always
//      set it and the probe never did, which is the whole of the "refused by 1 of 9
//      guard(s)" finding of 2026-09-18.

#[test]
fn the_app_preflight_is_the_declared_user_work_list_and_nothing_else() {
    let f = Scratch::new();
    let profile = prepare_fixture(&engine(), &f.0, f.runtime()).unwrap();
    let manifest: serde_json::Value =
        serde_json::from_slice(&std::fs::read(profile.plugin.join("spawn-preflight.json")).unwrap()).unwrap();
    let groups = manifest["hooks"]["PreToolUse"].as_array().unwrap();
    assert_eq!(groups.len(), 1, "one Agent group");
    assert_eq!(groups[0]["matcher"], "Agent");
    let written: Vec<String> = groups[0]["hooks"].as_array().unwrap().iter()
        .map(|hook| hook["command"].as_str().unwrap()
             .trim_end_matches('\'').rsplit('/').next().unwrap().to_string())
        .collect();
    let declared = richos_core::engine_profile::user_work_guards(&engine()).unwrap();
    assert_eq!(written, declared,
        "the preflight must BE the declared user-work list, in order, with nothing added");
    assert!(!written.is_empty(), "an empty preflight is an unguarded dispatch");

    // The terminal's guards that were left out of the app until 2026-10-31 are on it now.
    for guard in ["guard-brief-scope.sh", "guard-reference-ledger.sh", "guard-no-home-network-phone.sh",
                  "guard-owned-state.sh", "guard-public-record-repo.sh"] {
        assert!(written.contains(&guard.to_string()), "{guard} is a terminal dispatch guard missing from the app");
    }
    // The operator-session side, named rather than inferred from the absence of a name.
    let text = std::fs::read_to_string(engine().join(
        richos_core::engine_profile::GUARD_AUDIENCE_DECLARATION)).unwrap();
    let mut operator = Vec::new();
    for record in text.split("\n\n") {
        let id = record.lines().find_map(|l| l.strip_prefix("id: ")).map(str::trim);
        let audience = record.lines().find_map(|l| l.strip_prefix("audience: ")).map(str::trim);
        if let (Some(id), Some("operator-session")) = (id, audience) { operator.push(id.to_string()); }
    }
    assert!(operator.contains(&"guard-operator-claim.sh".to_string()),
        "a guard that needs a terminal-only thing must still be CLASSIFIED, not deleted");
    for guard in &operator {
        assert!(!written.contains(guard), "{guard} is operator-session and is on the app's preflight");
    }
}

#[test]
fn the_provider_child_is_pinned_to_that_preflight_and_to_nothing_else() {
    let f = Scratch::new();
    let profile = prepare_fixture(&engine(), &f.0, f.runtime()).unwrap();
    let mut command = std::process::Command::new("/fictional/provider");
    // A machine whose own sessions register the engine's nine guards: the variable must be
    // REPLACED, never inherited, or the app is judged by whatever that machine installed.
    command.env("RICHOS_SPAWN_HOOK_SOURCES", "engine=/fictional/hooks.json");
    profile.configure(&mut command, Path::new("/fictional/provider"), "fictional-session", &f.0.join("scope.json"));
    let environment: BTreeMap<_, _> = command.get_envs()
        .map(|(k, v)| (k.to_string_lossy().to_string(), v.map(|v| v.to_string_lossy().to_string())))
        .collect();
    assert_eq!(environment["RICHOS_SPAWN_HOOK_SOURCES"].as_deref(),
        Some(profile.spawn_hook_sources().as_str()),
        "the lease must pin spawn.py at the app's own preflight");
    assert_eq!(profile.spawn_hook_sources(),
        format!("app={}", profile.plugin.join("spawn-preflight.json").display()),
        "the accessor and the file the profile actually wrote must be the same path");
}

#[test]
fn a_declaration_that_cannot_be_read_is_an_error_and_never_an_empty_allowlist() {
    let f = Scratch::new();
    let broken = f.0.join("broken-engine");
    std::fs::create_dir_all(&broken).unwrap();
    let declaration = broken.join(richos_core::engine_profile::GUARD_AUDIENCE_DECLARATION);
    // Absent.
    assert!(richos_core::engine_profile::user_work_guards(&broken).is_err());
    // Present and classifying nothing as user-work: an unguarded dispatch, refused.
    std::fs::write(&declaration, "id: guard-a.sh\naudience: operator-session\nreason: fixture\n").unwrap();
    assert!(richos_core::engine_profile::user_work_guards(&broken).is_err());
    // User-work with no sentence for the user: refused, the same rule the Python reader keeps.
    std::fs::write(&declaration, "id: guard-a.sh\naudience: user-work\nreason: fixture\n").unwrap();
    assert!(richos_core::engine_profile::user_work_guards(&broken).is_err());
    // A path masquerading as a guard file name: refused.
    std::fs::write(&declaration,
        "id: ../../../bin/sh\naudience: user-work\nreason: fixture\nuser_message: m\n").unwrap();
    assert!(richos_core::engine_profile::user_work_guards(&broken).is_err());
    // The positive control, so the four refusals above are not all failing for one
    // unrelated reason.
    std::fs::write(&declaration,
        "id: guard-a.sh\naudience: user-work\nreason: fixture\nuser_message: Nothing was created.\n").unwrap();
    assert_eq!(richos_core::engine_profile::user_work_guards(&broken).unwrap(), vec!["guard-a.sh"]);
}

/// **Slice 1 of the proto-teammate shelf plan** (richos-hq
/// `docs/plans/2026-10-06-proto-teammate-shelf.md` §2, §9 step 2): every lease registers the
/// five always-active teammates (Dean, Clark, Reed, Frank and Pierce) and every file in
/// `<app data>/team/`, in the plugin's `agents` list and in the private roster the isolation
/// guard reads; a teammate no longer active leaves the roster; the shelf is never registered.
/// Since slice 2 the two generic duties are not registered either, and a user file named for
/// one is not.
#[test]
fn a_lease_registers_the_always_active_and_the_users_team_and_drops_what_is_no_longer_active() {
    let f = Scratch::new();
    let roster = f.0.join("coordination/.claude/agents");
    let team = f.0.join("team");
    std::fs::create_dir_all(&team).unwrap();
    std::fs::write(team.join("mark.md"), "---\nname: mark\nmodel: sonnet\n---\nFictional fitted engineer.\n").unwrap();
    std::fs::write(team.join("dean.md"), "---\nname: dean\nmodel: sonnet\n---\nThe user's own refit of Dean.\n").unwrap();
    std::fs::write(team.join("notes.txt"), "not a definition").unwrap();
    std::fs::write(team.join("worker.md"), "---\nname: worker\n---\nA user file may not replace the app mechanics.\n").unwrap();

    let registered = |profile: &EngineProfile| -> Vec<String> {
        let manifest: serde_json::Value = serde_json::from_slice(
            &std::fs::read(profile.plugin.join(".claude-plugin/plugin.json")).unwrap()).unwrap();
        let mut names: Vec<String> = manifest["agents"].as_array().unwrap().iter().map(|a| {
            let path = a.as_str().unwrap();
            assert!(profile.plugin.join(path).is_file(), "{path} is listed but was not written");
            path.trim_start_matches("./agents/").trim_end_matches(".md").to_string()
        }).collect();
        names.sort();
        names
    };
    let on_roster = || -> Vec<String> {
        let mut names: Vec<String> = std::fs::read_dir(&roster).unwrap()
            .map(|e| e.unwrap().file_name().to_string_lossy().trim_end_matches(".md").to_string()).collect();
        names.sort();
        names
    };

    let first = prepare_fixture(&engine(), &f.0, f.runtime()).unwrap();
    let studio = [
        "placebea", "placeada", "placetheo", "placekit", "placejules", "placeowen", "placelux", "placenell", "placegus", "placefern", "placemae", "placehugo", "placevera", "placesol", "placeed", "placetess", "placemax", "placejade", "placepip", "placecole", "placeruth", "placezane", "placeeve", "placejune", "placerosa", "placebram", "placeliv", "placewynn", "placecleo", "placenia", "placerhys"
    ];
    let mut expected = vec!["clark", "dean", "frank", "mark", "pierce", "reed"];
    expected.extend(studio);
    expected.sort_unstable();
    for name in studio {
        let shipped = std::fs::read_to_string(engine().join(format!("skills/richplace/team/{name}.md"))).unwrap();
        assert!(shipped.lines().any(|line| line == format!("name: {name}")));
        let tools = shipped.lines().find_map(|line| line.strip_prefix("tools: ")).unwrap();
        for tool in ["Read", "Write", "Edit", "Bash", "Glob", "Grep", "WebFetch", "WebSearch", "Skill",
                     "mcp__richos_work__place_draw"] {
            assert!(tools.split(',').any(|item| item.trim() == tool), "{name} lacks {tool}");
        }
        let loaded = richos_core::engine_profile::with_resource_access(&shipped);
        assert_eq!(std::fs::read_to_string(first.plugin.join(format!("agents/{name}.md"))).unwrap(), loaded);
        assert_eq!(std::fs::read_to_string(roster.join(format!("{name}.md"))).unwrap(), loaded);
    }
    assert_eq!(registered(&first), expected);
    assert_eq!(on_roster(), expected);
    for stock in ["clark", "reed", "frank", "pierce"] {
        let shipped = richos_core::engine_profile::with_resource_access(&std::fs::read_to_string(engine().join(format!("agents/{stock}.md"))).unwrap()).into_bytes();
        assert_eq!(std::fs::read(first.plugin.join(format!("agents/{stock}.md"))).unwrap(), shipped);
        assert_eq!(std::fs::read(roster.join(format!("{stock}.md"))).unwrap(), shipped);
    }
    for user in ["mark", "dean"] {
        let want = std::fs::read_to_string(team.join(format!("{user}.md"))).unwrap();
        assert_eq!(std::fs::read_to_string(first.plugin.join(format!("agents/{user}.md"))).unwrap(), want,
            "the user's {user} is registered as written");
        assert_eq!(std::fs::read_to_string(roster.join(format!("{user}.md"))).unwrap(), want);
    }
    // The shelf is never registered: none of its names reaches the plugin or the roster.
    for shelf in std::fs::read_dir(engine().join("team/shelf")).unwrap() {
        let name = shelf.unwrap().file_name().to_string_lossy().trim_end_matches(".md").to_string();
        if name == "mark" { continue; } // activated above, as the user's own
        assert!(!registered(&first).contains(&name) && !on_roster().contains(&name), "{name} is on the shelf");
    }

    // The same live plugin and guard roster accept a new hire without another profile.
    std::fs::write(team.join("fresh.md"), "---\nname: fresh\nmodel: sonnet\n---\nFictional newly hired teammate.\n").unwrap();
    let reloaded=first.refresh_team().unwrap();
    assert!(reloaded.contains(&"richos-app-engine:fresh".to_string()));
    assert!(registered(&first).contains(&"fresh".to_string()));
    assert_eq!(std::fs::read(first.plugin.join("agents/fresh.md")).unwrap(),std::fs::read(team.join("fresh.md")).unwrap());
    let loaded_mark=std::fs::read(first.plugin.join("agents/mark.md")).unwrap();
    let revised_mark="---\nname: mark\nmodel: opus\n---\nRevised definition for the next Stu session.\n";
    std::fs::write(team.join("mark.md"),revised_mark).unwrap();
    first.refresh_team().unwrap();
    assert_eq!(std::fs::read(first.plugin.join("agents/mark.md")).unwrap(),loaded_mark,"a saved revision must not change a loaded definition");
    let later=prepare_fixture(&engine(), &f.0, f.runtime()).unwrap();
    assert_eq!(std::fs::read_to_string(later.plugin.join("agents/mark.md")).unwrap(),revised_mark);
    std::fs::remove_file(team.join("fresh.md")).unwrap();
    first.refresh_team().unwrap();
    assert!(!first.plugin.join("agents/fresh.md").exists());
    assert!(!roster.join("fresh.md").exists());

    // Mark is retired and a stale file from an older lease sits on the roster: the next lease
    // drops both and falls back to the stock Dean once the user's refit is gone.
    std::fs::remove_file(team.join("mark.md")).unwrap();
    std::fs::remove_file(team.join("dean.md")).unwrap();
    std::fs::write(roster.join("retired.md"), "---\nname: retired\n---\n").unwrap();
    // The generic worker an install registered before slice 2 leaves the roster the same way.
    std::fs::write(roster.join("worker.md"), "---\nname: worker\n---\n").unwrap();
    let next = prepare_fixture(&engine(), &f.0, f.runtime()).unwrap();
    let stock: Vec<_> = expected.into_iter().filter(|name| *name != "mark").collect();
    assert_eq!(registered(&next), stock);
    assert_eq!(on_roster(), stock);
    assert_eq!(std::fs::read_to_string(roster.join("dean.md")).unwrap(), richos_core::engine_profile::with_resource_access(&std::fs::read_to_string(engine().join("agents/dean.md")).unwrap()));

    // A fresh install has no team folder at all and gets the whole shipped team.
    let fresh = Scratch::new();
    let profile = prepare_fixture(&engine(), &fresh.0, fresh.runtime()).unwrap();
    assert_eq!(registered(&profile), stock);
}

/// Saved definitions stay intact; generated tool lists also grant the shared host read.
#[test]
fn saved_teammate_instructions_stay_intact_and_generated_lists_gain_host_read() {
    let f = Scratch::new();
    let team = f.0.join("team");
    std::fs::create_dir_all(&team).unwrap();
    for (name, body) in [
        ("scout", "---\nname: scout\ntools: [Read, Bash]\n---\nUser instructions.\n"),
        ("writer", "---\nname: writer\ntools:\n  - Read\n---\nDifferent instructions.\n"),
    ] {
        std::fs::write(team.join(format!("{name}.md")), body).unwrap();
    }
    let profile = prepare_fixture(&engine(), &f.0, f.runtime()).unwrap();
    for name in ["scout", "writer"] {
        let original = std::fs::read(team.join(format!("{name}.md"))).unwrap();
        for registered in [profile.plugin.join(format!("agents/{name}.md")),
                           profile.coordination.join(format!(".claude/agents/{name}.md"))] {
            let loaded = std::fs::read_to_string(registered).unwrap();
            let expected = if name=="scout" {
                "---\nname: scout\ntools: [Read, Bash, mcp__richos_status__system_resources]\n---\nUser instructions.\n"
            } else {
                "---\nname: writer\ntools:\n  - mcp__richos_status__system_resources\n  - Read\n---\nDifferent instructions.\n"
            };
            assert_eq!(loaded,expected);
            assert_eq!(std::fs::read(team.join(format!("{name}.md"))).unwrap(),original);
        }
    }
}

#[test]
fn resource_access_preserves_commented_and_multiline_tool_definitions() {
    use richos_core::engine_profile::with_resource_access;
    let tool="mcp__richos_status__system_resources";
    for (before,after) in [
        ("tools: Read, Bash # keep these",format!("tools: Read, Bash, {tool} # keep these")),
        ("tools: \"Read, Bash\" # label",format!("tools: \"Read, Bash, {tool}\" # label")),
        ("tools: [Read] # a comment with ]",format!("tools: [Read, {tool}] # a comment with ]")),
        ("tools: [\n  Read,\n  Bash, # last tool\n]",format!("tools: [Read,\n  Bash, {tool}]")),
        ("tools: # list\n# keep this comment\n  - Read",format!("tools: # list\n# keep this comment\n  - {tool}\n  - Read")),
        ("tools: Read # mcp__richos_status__system_resources is not yet allowed",format!("tools: Read, {tool} # mcp__richos_status__system_resources is not yet allowed")),
        ("tools: Read, Glob,\n  Grep, Bash",format!("tools: Read, Glob,\n  Grep, Bash, {tool}")),
        ("tools: Read, Glob,\n  Grep, Bash, # keep",format!("tools: Read, Glob,\n  Grep, Bash, {tool} # keep")),
        ("tools: Read, Bash,",format!("tools: Read, Bash, {tool}")),
    ] {
        let original=format!("---\nname: fixture\n{before}\nmodel: sonnet\n---\nInstructions stay exactly here.\n");
        let expected=format!("---\nname: fixture\n{after}\nmodel: sonnet\n---\nInstructions stay exactly here.\n");
        let rendered=with_resource_access(&original);
        assert_eq!(rendered,expected);
        assert_eq!(with_resource_access(&rendered),rendered,"the host read was duplicated");
    }
}

/// **Slice 5: the digest that renews a back end when its team changed** (plan §1, §6). It
/// moves with every change the next lease would register (a teammate saved, refitted or
/// retired) and with none it would not (the shelf, a temporary file, a duty name, a file that
/// is not a definition), so a renewal is never spent on a change no lease can see.
#[test]
fn the_team_digest_moves_with_what_a_lease_registers_and_nothing_else() {
    use richos_core::engine_profile::team_digest;
    let f = Scratch::new();
    let team = f.0.join("team");
    let digest = || team_digest(&engine(), &f.0).unwrap();
    let fresh = digest();
    std::fs::create_dir_all(&team).unwrap();
    assert_eq!(digest(), fresh, "an empty team folder registers nothing new");
    for (file, body) in [("notes.txt", "not a definition"), (".0a1b.incoming", "---\nname: mark\n---\n"),
                         ("worker.md", "---\nname: worker\n---\n"), ("Scout.md", "---\nname: Scout\n---\n")] {
        std::fs::write(team.join(file), body).unwrap();
        assert_eq!(digest(), fresh, "{file} is not registered, so it must not renew a back end");
    }
    std::fs::write(team.join("mark.md"), "---\nname: mark\nmodel: sonnet\n---\nFitted engineer.\n").unwrap();
    let saved = digest();
    assert_ne!(saved, fresh, "a saved teammate must move the digest");
    assert_eq!(digest(), saved, "the digest is stable while nothing changes");
    std::fs::write(team.join("mark.md"), "---\nname: mark\nmodel: opus\n---\nFitted engineer.\n").unwrap();
    assert_ne!(digest(), saved, "a refit must move the digest");
    std::fs::remove_file(team.join("mark.md")).unwrap();
    assert_eq!(digest(), fresh, "retiring the teammate gives the stock team's digest again");
}

/// CEO 2026-11-17: Rich defaults to Fable at low effort and Stu to Fable at medium effort.
/// Rich's recommended level is low on Fable (2026-10-14: immediate replies first) and high on
/// Opus (CEO 2026-11-26: *"for Rich let's change our recommendation (and default setting) to
/// "High" when the user selects Opus instead of Fable for Rich"*), and Stu's on Opus is high
/// (§119); a level chosen in Settings replaces it (round 86.1). Each role's flags come from the one function
/// `spawn_with_tools` appends to the child's argument vector, given the profile every product
/// lease is spawned with, which reads `config.json` in the data folder.
#[test]
fn each_role_defaults_to_fable_and_its_effort_follows_the_role_and_the_model() {
    use richos_core::config::{ConfigStore, ModelChoice};
    use richos_core::native::lease_model_args;
    let rich_opus = ["--model", "opus", "--effort", "high"];
    let rich_fable = ["--model", "fable", "--effort", "low"];
    let stu_opus = ["--model", "opus", "--effort", "high"];
    let stu_fable = ["--model", "fable", "--effort", "medium"];
    let f = Scratch::new();

    // No setting written: both on Fable, low effort for replies and medium for work.
    let profile = prepare_fixture(&engine(), &f.0, f.runtime()).unwrap();
    assert_eq!(lease_model_args(LeaseRole::Conversation, Some(&profile)), rich_fable, "Rich's default");
    assert_eq!(lease_model_args(LeaseRole::Work, Some(&profile)), stu_fable, "Stu's default");

    // Rich switched to Opus; Stu stays on Fable. Read at the next spawn's `prepare`.
    ConfigStore::open(f.0.join("config.json")).unwrap().set_rich_model(ModelChoice::Opus).unwrap();
    let profile = prepare_fixture(&engine(), &f.0, f.runtime()).unwrap();
    assert_eq!(lease_model_args(LeaseRole::Conversation, Some(&profile)), rich_opus, "Rich set to Opus");
    assert_eq!(lease_model_args(LeaseRole::Work, Some(&profile)), stu_fable, "Stu was not switched");

    // Both on Opus: Stu gets what Opus users had before, high effort.
    ConfigStore::open(f.0.join("config.json")).unwrap().set_stu_model(ModelChoice::Opus).unwrap();
    let profile = prepare_fixture(&engine(), &f.0, f.runtime()).unwrap();
    assert_eq!(lease_model_args(LeaseRole::Conversation, Some(&profile)), rich_opus);
    assert_eq!(lease_model_args(LeaseRole::Work, Some(&profile)), stu_opus, "Stu set to Opus");

    // And back: Rich returned to Fable, Stu keeps Opus.
    ConfigStore::open(f.0.join("config.json")).unwrap().set_rich_model(ModelChoice::Fable).unwrap();
    let profile = prepare_fixture(&engine(), &f.0, f.runtime()).unwrap();
    assert_eq!(lease_model_args(LeaseRole::Conversation, Some(&profile)), rich_fable, "Rich switched back");
    assert_eq!(lease_model_args(LeaseRole::Work, Some(&profile)), stu_opus);

    // Round 86.1: a level chosen in Settings for a row on its model is what that row's process
    // is started with, and the other model's level waits for the way back.
    use richos_core::config::{EffortChoices, EffortLevel, LeaseModels};
    let chosen = EffortChoices { rich_fable: EffortLevel::Medium, stu_opus: EffortLevel::Xhigh, stu_fable: EffortLevel::Max, ..EffortChoices::default() };
    let models = LeaseModels { rich: ModelChoice::Fable, stu: ModelChoice::Opus };
    ConfigStore::open(f.0.join("config.json")).unwrap().set_lease_choices(models, chosen, &[]).unwrap();
    let profile = prepare_fixture(&engine(), &f.0, f.runtime()).unwrap();
    assert_eq!(lease_model_args(LeaseRole::Conversation, Some(&profile)), ["--model", "fable", "--effort", "medium"]);
    assert_eq!(lease_model_args(LeaseRole::Work, Some(&profile)), ["--model", "opus", "--effort", "xhigh"]);
    ConfigStore::open(f.0.join("config.json")).unwrap().set_stu_model(ModelChoice::Fable).unwrap();
    let profile = prepare_fixture(&engine(), &f.0, f.runtime()).unwrap();
    assert_eq!(lease_model_args(LeaseRole::Work, Some(&profile)), ["--model", "fable", "--effort", "max"]);
}

#[test]
fn machine_settings_survive_filtering_and_hold_a_job_snapshot() {
    let f = Scratch::new();
    let settings = richos_core::machine_settings::parse("RICHOS_BULK_ROOT=/external data\nCARGO_TARGET_DIR=/component cache").unwrap();
    let profile = EngineProfile::prepare_with_settings(&engine(), &f.0, f.runtime(), settings).unwrap();
    let mut command = std::process::Command::new("claude");
    command.env("RICHOS_UNSUPPORTED", "private").env("RICHOS_BULK_ROOT", "/old");
    profile.configure(&mut command, Path::new("/fictional/provider"), "session", &f.0);
    let values: BTreeMap<_,_> = command.get_envs().map(|(key,value)|(key.to_string_lossy().to_string(),value.map(|v|v.to_string_lossy().to_string()))).collect();
    assert_eq!(values["RICHOS_BULK_ROOT"].as_deref(), Some("/external data"));
    assert_eq!(values["CARGO_TARGET_DIR"].as_deref(), Some("/component cache"));
    assert_eq!(values["RICHOS_MACHINE_SETTINGS_RESOLVED"].as_deref(), Some("1"));
    assert_eq!(values["RICHOS_UNSUPPORTED"], None);
}

/// **The home screen names the teammates the user added, and only them** (product hunt
/// 2026-10-15, finding 7: a made-up company of 18 specialists on the home screen of a user who
/// had just hired two). Name and role come from Dean's `# {Name} — {Role Title}` heading; the
/// shelf's trailing parenthesis is dropped; a definition with no heading is named by its file.
/// The always-active five (a refit of Dean included), the duty names and a file that is not a
/// definition are not his team. No folder is no team, never an error.
#[test]
fn the_home_screen_team_is_the_users_own_teammates_by_name_and_role() {
    use richos_core::engine_profile::{user_teammates, Teammate};
    let f = Scratch::new();
    assert_eq!(user_teammates(&f.0).unwrap(), Vec::<Teammate>::new());
    let team = f.0.join("team");
    std::fs::create_dir_all(&team).unwrap();
    std::fs::write(team.join("will.md"), "---\nname: will\n# a yaml comment\nmodel: sonnet\n---\n\n# Will — Marketing Director\n\nYou are Will.\n").unwrap();
    std::fs::write(team.join("beth.md"), "---\nname: beth\n---\n# Beth — Bookkeeper (Small-Business Books & Payroll)\n").unwrap();
    std::fs::write(team.join("nora.md"), "---\nname: nora\n---\nNo heading at all.\n").unwrap();
    std::fs::write(team.join("dean.md"), "---\nname: dean\n---\n# Dean — HR Director\n").unwrap();
    std::fs::write(team.join("worker.md"), "---\nname: worker\n---\n# Worker — Duty\n").unwrap();
    std::fs::write(team.join("notes.txt"), "# Notes — not a definition\n").unwrap();
    assert_eq!(user_teammates(&f.0).unwrap(), vec![
        Teammate { name: "Beth".into(), role: Some("Bookkeeper".into()) },
        Teammate { name: "Nora".into(), role: None },
        Teammate { name: "Will".into(), role: Some("Marketing Director".into()) },
    ]);
}

/// **Headings that use ":" or " - " are read as name and role too** (CEO 2026-11-02: five of his
/// teammates, Finn, Gavin, Grant, Lance and Sage, showed as one long name with no role).
#[test]
fn a_heading_with_a_colon_or_a_hyphen_is_still_a_name_and_a_role() {
    use richos_core::engine_profile::{user_teammates, Teammate};
    let f = Scratch::new();
    let team = f.0.join("team");
    std::fs::create_dir_all(&team).unwrap();
    std::fs::write(team.join("finn.md"), "---\nname: finn\n---\n# Finn: Finance Lead\n").unwrap();
    std::fs::write(team.join("sage.md"), "---\nname: sage\n---\n# Sage - Software Architect (Coach Web + Client Native)\n").unwrap();
    std::fs::write(team.join("wil.md"), "---\nname: wil\n---\n# Wil — Ops - Lead\n").unwrap();
    assert_eq!(user_teammates(&f.0).unwrap(), vec![
        Teammate { name: "Finn".into(), role: Some("Finance Lead".into()) },
        Teammate { name: "Sage".into(), role: Some("Software Architect".into()) },
        Teammate { name: "Wil".into(), role: Some("Ops - Lead".into()) },
    ]);
}

/// **The working list names each running helper by its definition's heading** and lists a kind
/// that is not his teammate by its own name, so it agrees with the count.
#[test]
fn the_working_list_names_running_helpers_from_the_team_folder() {
    use richos_core::engine_profile::{working_teammates, Teammate};
    let f = Scratch::new();
    let team = f.0.join("team");
    std::fs::create_dir_all(&team).unwrap();
    std::fs::write(team.join("finn.md"), "---\nname: finn\n---\n# Finn: Finance Lead\n").unwrap();
    let kinds = vec!["richos-app-engine:finn".to_string(), "explore".to_string()];
    assert_eq!(working_teammates(&f.0, &kinds).unwrap(), vec![
        Teammate { name: "Finn".into(), role: Some("Finance Lead".into()) },
        Teammate { name: "Explore".into(), role: None },
    ]);
    assert!(working_teammates(&f.0, &[]).unwrap().is_empty());
}

#[test]
fn a_repository_connected_to_two_companies_is_a_read_root_in_each_companys_conversation() {
    use richos_core::{EntityId, EntityRegistry, Ledger, Spine};
    let f=Scratch::new();
    let alpha=EntityId::parse("alpha").unwrap();let beta=EntityId::parse("beta").unwrap();
    let mut registry=EntityRegistry::from_existing_ids(&[alpha.clone(),beta.clone()]);
    let shared=f.0.join("shared repository");
    std::fs::create_dir(&shared).unwrap();
    registry.connect_repository(&alpha,shared.clone()).unwrap();
    registry.connect_repository(&beta,shared.clone()).unwrap();
    registry.save(&f.0.join("entities.json")).unwrap();
    let mut spine=Spine::new(Ledger::open(f.0.join("ledger.jsonl")).unwrap());spine.set_entity_registry(registry);
    for (name,id) in [("Alpha",&alpha),("Beta",&beta)] {
        let thread=spine.create_thread(name,id).unwrap();
        let mut profile=prepare_fixture(&engine(),&f.0,f.runtime()).unwrap();
        profile.scope_to(&spine.ledger().thread_binding(&thread).unwrap()).unwrap();
        let mut command=std::process::Command::new("/fictional/provider");profile.configure(&mut command,Path::new("/fictional/provider"),"session",&f.0.join("scope"));
        let args:Vec<_>=command.get_args().map(|a|a.to_string_lossy().to_string()).collect();
        let start=args.iter().position(|arg|arg=="--add-dir").unwrap()+1;
        assert_eq!(args[start],shared.to_str().unwrap(),"{name} conversation must reach the shared repository");
    }
}

/// Dedicated reply journals are scoped by immutable conversation, never a
/// broad shared-folder grant. The fixture root is explicit and private.
#[test]
fn a_codex_session_exposes_only_its_permanent_conversations_channels() {
    use richos_core::{EntityId, EntityRegistry, Ledger, Spine};
    let f=Scratch::new();
    let alpha=EntityId::parse("alpha").unwrap();
    let mut spine=Spine::new(Ledger::open(f.0.join("ledger.jsonl")).unwrap());
    spine.set_entity_registry(EntityRegistry::from_existing_ids(std::slice::from_ref(&alpha)));
    let thread=spine.create_thread("Same title",&alpha).unwrap();
    let mut profile=prepare_fixture(&engine(),&f.0,f.runtime()).unwrap();
    profile.codex_root=f.0.join("coordination");
    profile.scope_to(&spine.ledger().thread_binding(&thread).unwrap()).unwrap();
    let own=profile.codex_root.join("connections/alpha").join(&thread);
    let other=profile.codex_root.join("connections/alpha/other-chat");
    let legacy=profile.codex_root.join("rich-codex");
    for dir in [&own,&other,&legacy] {std::fs::create_dir_all(dir).unwrap();}
    let mut command=std::process::Command::new("/fictional/provider");
    profile.configure(&mut command,Path::new("/fictional/provider"),"session",&f.0.join("scope"));
    let args:Vec<_>=command.get_args().map(|a|a.to_string_lossy().to_string()).collect();
    assert_eq!(args.iter().filter(|arg|*arg=="--add-dir").count(),1);
    let start=args.iter().position(|arg|arg=="--add-dir").unwrap()+1;
    let directories:Vec<_>=args[start..].iter().take_while(|arg|!arg.starts_with("--")).map(String::as_str).collect();
    assert!(directories.contains(&own.to_str().unwrap()),"{directories:?}");
    for excluded in [&other,&legacy,&profile.codex_root] {assert!(!directories.contains(&excluded.to_str().unwrap()),"{directories:?}");}
    let environment:BTreeMap<_,_>=command.get_envs().map(|(k,v)|(k.to_string_lossy().to_string(),v.map(|v|v.to_string_lossy().to_string()))).collect();
    let inspectors:Vec<String>=serde_json::from_str(environment["RICHOS_APP_READ_ROOTS"].as_deref().unwrap()).unwrap();
    assert!(!inspectors.contains(&own.to_string_lossy().into_owned()));
    assert_eq!(environment["CODEX_COORDINATION_ROOT"].as_deref(),profile.codex_root.to_str());
}

// =======================================================================================
// THE USER'S OWN SETTINGS FILES — CEO ruling §138; build plan 2026-10-21, item 0
// =======================================================================================

/// How the build loads a custom definition without its own memory scope.
fn as_loaded(copy: &str) -> String {
    if richos_core::user_settings::AUTO_MEMORY_ENABLED {
        copy.replacen("---\n", &format!("---\n{}\n", richos_core::user_settings::MEMORY_SCOPE), 1)
    } else {
        copy.to_owned()
    }
}

fn prepare_for_user(f: &Scratch, folder: &Path) -> EngineProfile {
    EngineProfile::prepare_for(&engine(), &f.0.join("data"), f.runtime(),
        richos_core::machine_settings::Settings::default(), Some(folder.to_path_buf()), None).unwrap()
}

/// **Both folders of a lease say who made them** (review rv-20261025T021219Z-91f589b0-af71 #1):
/// the app's sweep reads each folder's own owner record, so a sweep that took the base and left
/// the `-standing` copy for the next one has not taken the copy's ownership proof with it.
#[test]
fn both_folders_of_a_lease_carry_this_apps_owner_record() {
    use richos_core::app_cleanup::OWNER_FILE;
    let f = Scratch::new();
    let profile = prepare_for_user(&f, &f.0.join("central"));
    let standing = profile.standing_plugin(&engine().join("app"));
    for folder in [&profile.plugin, &standing] {
        let record: serde_json::Value = serde_json::from_str(&std::fs::read_to_string(folder.join(OWNER_FILE))
            .unwrap_or_else(|e| panic!("{} carries no owner record: {e}", folder.display()))).unwrap();
        assert_eq!(record["pid"], std::process::id(), "{}", folder.display());
        assert_eq!(record["procStart"].as_str(), richos_core::app_cleanup::own_start().as_deref(), "{}", folder.display());
    }
}

/// **The CEO, 2026-10-21: a technical user tweaks Rich's and Stu's own files by hand.** On
/// first run the shipped `rich.md` and `stu.md` (and an empty `instructions.md`) are copied to
/// the user's folder; every later session starts from those copies, an edit is in the next
/// session, and the app never writes them again.
#[test]
fn rich_and_stu_start_from_the_users_own_copies_which_the_app_never_writes_again() {
    use richos_core::user_settings::{RICH, STU, INSTRUCTIONS};
    let f = Scratch::new();
    let folder = f.0.join("central");
    let shipped = engine().join("app");
    let first = prepare_for_user(&f, &folder);
    for name in [RICH, STU] {
        assert_eq!(std::fs::read(folder.join(name)).unwrap(), std::fs::read(shipped.join("agents").join(name)).unwrap(),
            "{name} is copied as shipped on first run");
    }
    assert_eq!(std::fs::read_to_string(folder.join(INSTRUCTIONS)).unwrap(), "");
    let standing = first.standing_plugin(&shipped);
    assert_ne!(standing, shipped, "a session with a user folder must not start from the shipped plugin");
    richos_core::skills::verify_present(&standing).unwrap();

    let manifest: serde_json::Value = serde_json::from_slice(
        &std::fs::read(standing.join(".claude-plugin/plugin.json")).unwrap()).unwrap();
    assert!(manifest["agents"].as_array().unwrap().iter().any(|agent| agent == "./agents/stan.md"));
    assert!(std::fs::read_to_string(standing.join("agents/stan.md")).unwrap().contains("RichPlace Production Manager"));
    let edited = std::fs::read_to_string(folder.join(RICH)).unwrap() + "\nFixture rule: end every reply with the word teal.\n";
    std::fs::write(folder.join(RICH), &edited).unwrap();
    std::fs::write(folder.join(INSTRUCTIONS), "My own rules.\n").unwrap();
    let next = prepare_for_user(&f, &folder);
    let standing = next.standing_plugin(&shipped);
    // The user's instructions.md follows each definition (a_line_in_the_users_instructions...).
    let loaded = std::fs::read_to_string(standing.join("agents").join(RICH)).unwrap();
    assert!(loaded.starts_with(&as_loaded(&edited)) && loaded.ends_with("My own rules.\n"), "the next session follows the edit");
    assert_eq!(std::fs::read_to_string(folder.join(RICH)).unwrap(), edited, "the user's rich.md was written over");
    assert_eq!(std::fs::read_to_string(folder.join(INSTRUCTIONS)).unwrap(), "My own rules.\n");
    assert!(std::fs::read_to_string(standing.join("agents").join(STU)).unwrap().starts_with(&as_loaded(&std::fs::read_to_string(folder.join(STU)).unwrap())));
    assert_ne!(first.user.digest, next.user.digest, "the edit must renew a session at its next boundary");
    assert_eq!(std::fs::read_to_string(first.standing_plugin(&shipped).join("agents").join(RICH)).unwrap(),
        as_loaded(&std::fs::read_to_string(shipped.join("agents").join(RICH)).unwrap()), "a running session's plugin was changed under it");
    // A retiring lease takes its own folders with it (second review rv-20261021T092945Z, finding 2).
    let standing = first.standing_plugin(&shipped);
    first.remove_session_files();
    assert!(!first.plugin.exists() && !standing.exists(), "a retired lease left its folders behind");
    assert!(next.standing_plugin(&shipped).is_dir(), "another lease's folders were removed");

    // Without a user folder (tests, an install with no home) the shipped plugin is used.
    assert_eq!(prepare_fixture(&engine(), &f.0.join("data"), f.runtime()).unwrap().standing_plugin(&shipped), shipped);

    // A link at the name is the user's choice of file and is never written through.
    let linked = Scratch::new();
    let elsewhere = linked.0.join("my-rich.md");
    std::fs::write(&elsewhere, "Kept elsewhere.\n").unwrap();
    let folder = linked.0.join("central");
    std::fs::create_dir_all(&folder).unwrap();
    std::os::unix::fs::symlink(&elsewhere, folder.join(RICH)).unwrap();
    let profile = prepare_for_user(&linked, &folder);
    assert_eq!(std::fs::read_to_string(&elsewhere).unwrap(), "Kept elsewhere.\n");
    let loaded = std::fs::read_to_string(profile.standing_plugin(&shipped).join("agents").join(RICH)).unwrap();
    assert!(loaded.starts_with("Kept elsewhere.\n"));
    assert_eq!(loaded.matches("## RichPlace handoff").count(), 1);
    assert_eq!(loaded.matches("## Executive continuity").count(), 1);
    assert!(loaded.contains("mcp__richos_continuity__link-reply"));
}

/// **The user's instructions.md reaches both agents** (second review
/// rv-20261021T082940Z-f7fbba2a-0c12): a line written there is in Rich's and Stu's standing
/// instructions from the next session, in full; an empty file adds nothing.
#[test]
fn a_line_in_the_users_instructions_reaches_both_rich_and_stu() {
    use richos_core::user_settings::{RICH, STU, INSTRUCTIONS};
    let f = Scratch::new();
    let folder = f.0.join("central");
    let shipped = engine().join("app");
    let first = prepare_for_user(&f, &folder);
    for name in [RICH, STU] {
        assert_eq!(std::fs::read_to_string(first.standing_plugin(&shipped).join("agents").join(name)).unwrap(),
            as_loaded(&std::fs::read_to_string(folder.join(name)).unwrap()), "an empty instructions.md must add nothing to {name}");
    }
    let rule = "Fixture rule: sign every message with the word lighthouse.";
    let long = format!("{rule}\n{}", "Another fixture line that makes this file long.\n".repeat(400));
    std::fs::write(folder.join(INSTRUCTIONS), &long).unwrap();
    let next = prepare_for_user(&f, &folder);
    for name in [RICH, STU] {
        let loaded = std::fs::read_to_string(next.standing_plugin(&shipped).join("agents").join(name)).unwrap();
        assert!(loaded.starts_with(&as_loaded(&std::fs::read_to_string(folder.join(name)).unwrap())), "{name}'s own file comes first, frontmatter intact");
        assert!(loaded.contains(rule), "the user's rule is not in {name}'s standing instructions");
        assert!(loaded.ends_with(&long), "{name} did not get the user's instructions in full");
    }
    assert_ne!(first.user.digest, next.user.digest, "the edit must renew a session at its next boundary");
}

/// **Rich knows where a standing order goes** (richos-hq
/// `docs/plans/2026-10-21-switching-to-the-app.md` row W, section 1: the user's instructions file
/// is edited "by hand, or Rich when he gives a new order"). On a first run the file is empty, so the
/// app adds nothing about it to Rich's definition (the test above) and the only place Rich can learn
/// where it is, is his own instructions. The path is built from the code's own names, so moving the
/// file or the folder without the sentence breaks this.
#[test]
fn rich_s_own_instructions_name_the_file_a_standing_order_is_saved_in() {
    use richos_core::user_settings::{RICH, INSTRUCTIONS};
    let file = format!("~/{}/{INSTRUCTIONS}", richos_core::company::DEFAULT_CENTRAL_DIRNAME);
    let f = Scratch::new();
    let folder = f.0.join("central");
    let first = prepare_for_user(&f, &folder);
    assert_eq!(std::fs::read_to_string(folder.join(INSTRUCTIONS)).unwrap(), "", "a first run's instructions file is empty");
    let loaded = std::fs::read_to_string(first.standing_plugin(&engine().join("app")).join("agents").join(RICH)).unwrap();
    let says = loaded.split("\n\n").find(|paragraph| paragraph.contains(&file))
        .unwrap_or_else(|| panic!("Rich's definition on a first run never names {file}"));
    assert!(says.to_lowercase().contains("from now on"), "the paragraph naming {file} does not say a standing order goes there: {says}");
}

#[test]
fn an_update_replaces_only_the_generated_model_ceiling() {
    let f = Scratch::new();
    let folder = f.0.join("central");
    let user = folder.join("orchestration.config");
    let generated = prepare_for_user(&f, &folder).coordination.join("orchestration.config");
    assert!(!user.exists());
    let old = "MODEL_CEILING=\"opus\"\n";
    std::fs::write(&generated, old).unwrap();
    for (settings, expected) in [("# Other settings\n", "fable"), (old, "opus")] {
        std::fs::write(&user, settings).unwrap();
        let profile = prepare_for_user(&f, &folder);
        assert_eq!(richos_core::user_settings::config_value(&profile.coordination, "MODEL_CEILING").unwrap().as_deref(), Some(expected));
        assert_eq!(std::fs::read_to_string(&user).unwrap(), settings);
    }
}

/// With no file of the user's, the generated config carries the engine's own model list, order
/// and ceiling so Stu can use the full model table for each job. With
/// one, each key appears once: the user's value where the user set it, the engine's where not,
/// and the app's own key the app's, whatever the user's file says.
#[test]
fn the_users_orchestration_config_reaches_the_coordination_folder_beside_the_apps_own_keys() {
    let f = Scratch::new();
    let folder = f.0.join("central");
    let profile = prepare_for_user(&f, &folder);
    let teams = profile.state.join("teams");
    let shipped = std::fs::read_to_string(engine().join("orchestration.config")).unwrap();
    let engine_line = |key: &str| shipped.lines().find(|l| l.starts_with(&format!("{key}="))).unwrap().to_string();
    assert_eq!(engine_line("ALLOWED_MODELS"), "ALLOWED_MODELS=\"fable opus sonnet haiku\"");
    assert_eq!(engine_line("MODEL_CEILING"), "MODEL_CEILING=\"fable\"");
    let today = format!("# Generated desktop coordination, not target-repository configuration.\n{}\n{}\n{}\nSESSION_TEAMS_DIR='{}'\n",
        engine_line("ALLOWED_MODELS"), engine_line("MODEL_TIERS"), engine_line("MODEL_CEILING"), teams.display());
    assert_eq!(std::fs::read_to_string(profile.coordination.join("orchestration.config")).unwrap(), today,
        "a user with no orchestration.config gets the engine's models, order and ceiling");

    std::fs::write(folder.join("orchestration.config"),
        "# fixture user values\nMODEL_CEILING=\"sonnet\"\nexport ALLOWED_MODELS=\"sonnet haiku\"\nSESSION_TEAMS_DIR=/fixture/elsewhere\n").unwrap();
    let profile = prepare_for_user(&f, &folder);
    let written = std::fs::read_to_string(profile.coordination.join("orchestration.config")).unwrap();
    let lines = |key: &str| written.lines().filter(|l| l.trim_start().trim_start_matches("export ").starts_with(&format!("{key}="))).map(str::to_string).collect::<Vec<_>>();
    // Written without `export`, so the engine's readers, which match `KEY="` at the start of a
    // line, read the user's value (second review rv-20261021T072931Z-6a246fab-ad3e, finding 2).
    assert_eq!(lines("ALLOWED_MODELS"), ["ALLOWED_MODELS=\"sonnet haiku\""], "{written}");
    assert_eq!(lines("MODEL_TIERS"), [engine_line("MODEL_TIERS")], "{written}");
    assert_eq!(lines("MODEL_CEILING"), ["MODEL_CEILING=\"sonnet\""], "{written}");
    assert_eq!(lines("SESSION_TEAMS_DIR"), [format!("SESSION_TEAMS_DIR='{}'", teams.display())], "{written}");
    assert!(!written.contains("/fixture/elsewhere"), "the app's own key was taken from the user's file");
    assert!(written.contains("# fixture user values"), "the user's file is copied as written");
}

#[test]
fn compact_window_defaults_to_one_million_and_keeps_user_precedence() {
    use serde_json::json;
    let f = Scratch::new();
    let terminal = f.0.join("settings.json");
    let mut profile = prepare_fixture(&engine(), &f.0, f.runtime()).unwrap();
    let launch = |profile: &EngineProfile| {
        let mut command = std::process::Command::new("/fixture/provider");
        profile.configure(&mut command, Path::new("/fixture/provider"), "session", &f.0.join("scope.json"));
        let args: Vec<_> = command.get_args().collect();
        let raw = args.windows(2).find(|pair| pair[0] == "--settings").unwrap()[1];
        let settings: serde_json::Value = serde_json::from_str(raw.to_str().unwrap()).unwrap();
        let env: BTreeMap<_, _> = command.get_envs().filter_map(|(k,v)| Some((k.to_str()?.to_owned(), v?.to_str()?.to_owned()))).collect();
        (settings, env)
    };
    let (settings, env) = launch(&profile);
    assert_eq!(settings["autoCompactWindow"], 1_000_000);
    assert!(settings.get("modelSettings").is_none());
    assert!(!env.contains_key("CLAUDE_CODE_AUTO_COMPACT_WINDOW"));

    let load = |value: serde_json::Value| {
        std::fs::write(&terminal, value.to_string()).unwrap();
        richos_core::user_settings::LeaseSettings::default().with_terminal_settings(&terminal)
    };
    profile.user.settings = load(json!({"autoCompactWindow": 700_000}));
    assert_eq!(launch(&profile).0["autoCompactWindow"], 700_000);

    let mut user = json!({"autoCompactWindow": 700_000, "modelSettings": {
        "claude-future": {"autoCompactWindow": 450_000, "effortLevel": "high"},
        "claude-other": {"autoCompactWindow": "auto"},
        "unrelated": {"effortLevel": "max"}, "invalid": {"autoCompactWindow": 1}
    }});
    profile.user.settings = load(user.clone());
    let (settings, _) = launch(&profile);
    assert_eq!(settings["autoCompactWindow"], 700_000);
    assert_eq!(settings["modelSettings"], json!({
        "claude-future": {"autoCompactWindow": 450_000}, "claude-other": {"autoCompactWindow": "auto"}
    }));

    user["env"] = json!({"CLAUDE_CODE_AUTO_COMPACT_WINDOW": "600k", "CLAUDE_CONFIG_DIR": "/fixture/other",
                         "UNRELATED": "ignored"});
    profile.user.settings = load(user);
    let (with_env, env) = launch(&profile);
    assert_eq!(with_env, settings);
    assert_eq!(env["CLAUDE_CODE_AUTO_COMPACT_WINDOW"], "600k");
    assert!(!env.contains_key("CLAUDE_CONFIG_DIR") && !env.contains_key("UNRELATED"));
}

#[test]
fn compact_window_accepts_login_and_central_settings_without_opening_other_claude_names() {
    let f = Scratch::new();
    let folder = f.0.join("central");
    let mut profile = prepare_for_user(&f, &folder);
    let key = "CLAUDE_CODE_AUTO_COMPACT_WINDOW";
    profile.user.login = Some(std::sync::Arc::new([(key.into(), "500000".into()),
        ("CLAUDE_CODE_DISABLE_1M_CONTEXT".into(), "1".into())].into()));
    let check = |profile: &EngineProfile, expected: &str| {
        let mut command = std::process::Command::new("/fixture/provider");
        profile.configure(&mut command, Path::new("/fixture/provider"), "session", &f.0.join("scope.json"));
        assert!(command.get_envs().any(|(k,v)| k == key && v == Some(expected.as_ref())));
        assert!(!command.get_envs().any(|(k,_)| k == "CLAUDE_CODE_DISABLE_1M_CONTEXT"));
    };
    check(&profile, "500000");
    std::fs::write(folder.join("settings.json"), r#"{"autoCompactWindow":800000,
        "modelSettings":{"future":{"autoCompactWindow":350000}},
        "env":{"CLAUDE_CODE_AUTO_COMPACT_WINDOW":"650000"}}"#).unwrap();
    profile.user.settings = richos_core::user_settings::lease_settings(&folder).unwrap();
    check(&profile, "650000");
    assert_eq!(profile.lease_settings()["autoCompactWindow"], 800_000);
    assert_eq!(profile.lease_settings()["modelSettings"]["future"]["autoCompactWindow"], 350_000);
}

/// The user's `settings.json` adds environment and hooks to every lease; the names the app sets
/// for itself stay the app's. A file that is not JSON adds nothing.
#[test]
fn the_users_settings_json_adds_environment_and_hooks_and_never_the_apps_own_names() {
    let f = Scratch::new();
    let folder = f.0.join("central");
    std::fs::create_dir_all(&folder).unwrap();
    std::fs::write(folder.join("settings.json"), serde_json::json!({
        "env": {"FIXTURE_TOOL_HOME": "/fixture/tool", "RICHOS_ENTITY_ROOT": "/fixture/hijack",
                "CLAUDE_CONFIG_DIR": "/fixture/other-account", "GIT_DIR": "/fixture/repo", "NODE_OPTIONS": "--require /fixture/x.js"},
        "hooks": {"Stop": [{"hooks": [{"type": "command", "command": "/fixture/user-hook.sh"}]}]},
        "model": "fixture-model"
    }).to_string()).unwrap();
    let profile = prepare_for_user(&f, &folder);
    let mut command = std::process::Command::new("/fictional/provider");
    profile.configure(&mut command, Path::new("/fictional/provider"), "session", &f.0.join("scope.json"));
    let environment: BTreeMap<_, _> = command.get_envs().map(|(k,v)| (k.to_string_lossy().to_string(),v.map(|v|v.to_string_lossy().to_string()))).collect();
    assert_eq!(environment["FIXTURE_TOOL_HOME"].as_deref(), Some("/fixture/tool"));
    assert_eq!(environment["RICHOS_ENTITY_ROOT"].as_deref(), profile.coordination.to_str());
    assert!(!environment.contains_key("CLAUDE_CONFIG_DIR"), "the account in use is the app's");
    assert_eq!(environment.get("GIT_DIR"), Some(&None));
    assert_eq!(environment.get("NODE_OPTIONS"), Some(&None));
    let args: Vec<_> = command.get_args().map(|a| a.to_string_lossy().to_string()).collect();
    let settings: serde_json::Value = serde_json::from_str(&args[args.iter().position(|a| a == "--settings").unwrap() + 1]).unwrap();
    assert_eq!(settings["hooks"]["Stop"][0]["hooks"][0]["command"], "/fixture/user-hook.sh");
    assert!(settings["model"].is_null(), "only env and hooks are read from the user's file");
    assert!(settings["claudeMdExcludes"].is_array());

    std::fs::write(folder.join("settings.json"), "{ not json").unwrap();
    let profile = prepare_for_user(&f, &folder);
    assert_eq!(profile.user.settings, Default::default());
}

/// **Every lease names the user's central folder**, so the engine's missing-tool guard finds the
/// user's own settings file, where a general permission to install what work needs is kept, off
/// by default (CEO 2026-10-29: "Unless the user has already given a general permission for
/// installing what's needed."). A lease with no user folder names none, and a value inherited
/// from the app's own environment never stands in for it.
#[test]
fn a_lease_names_the_users_own_folder_for_the_install_permission() {
    let f = Scratch::new();
    let folder = f.0.join("central");
    let environment = |profile: &EngineProfile| {
        let mut command = std::process::Command::new("/fictional/provider");
        command.env("RICHOS_USER_FOLDER", "/fictional/someone-else");
        profile.configure(&mut command, Path::new("/fictional/provider"), "session", &f.0.join("scope.json"));
        command.get_envs().map(|(k, v)| (k.to_string_lossy().to_string(), v.map(|v| v.to_string_lossy().to_string())))
            .collect::<BTreeMap<_, _>>()
    };
    let env = environment(&prepare_for_user(&f, &folder));
    assert_eq!(env["RICHOS_USER_FOLDER"].as_deref(), folder.to_str());
    let env = environment(&prepare_fixture(&engine(), &f.0.join("no-user"), f.runtime()).unwrap());
    assert_eq!(env.get("RICHOS_USER_FOLDER"), Some(&None), "no user folder: none named, nothing inherited");
}

/// **The user's commit attribution setting reaches every lease, exactly as in the terminal**
/// (Hank's parity audit 2026-10-30, item 3). A lease starts Claude with `--setting-sources ''`,
/// so `"attribution": {"commit": "", "pr": ""}` was dropped and Claude signed every commit with
/// a co-author line the user had switched off. Its `--settings` carries the key as written.
#[test]
fn the_users_attribution_setting_reaches_every_lease_as_in_the_terminal() {
    let f = Scratch::new();
    let folder = f.0.join("central");
    std::fs::create_dir_all(&folder).unwrap();
    let off = serde_json::json!({"commit": "", "pr": ""});
    std::fs::write(folder.join("settings.json"), serde_json::json!({"attribution": off, "model": "fixture-model"}).to_string()).unwrap();
    let profile = prepare_for_user(&f, &folder);
    let mut command = std::process::Command::new("/fictional/provider");
    profile.configure(&mut command, Path::new("/fictional/provider"), "session", &f.0.join("scope.json"));
    let args: Vec<_> = command.get_args().map(|a| a.to_string_lossy().to_string()).collect();
    let settings: serde_json::Value = serde_json::from_str(&args[args.iter().position(|a| a == "--settings").unwrap() + 1]).unwrap();
    assert_eq!(settings["attribution"], off, "{settings}");
    assert!(settings["model"].is_null(), "only the attribution keys are added");

    // Set in the terminal's own settings file and not in the app's: the terminal's applies,
    // the older key included. Set in both: the app's file wins.
    let terminal = f.0.join("claude-home/settings.json");
    std::fs::create_dir_all(terminal.parent().unwrap()).unwrap();
    std::fs::write(&terminal, serde_json::json!({"attribution": off, "includeCoAuthoredBy": false, "model": "x"}).to_string()).unwrap();
    std::fs::write(folder.join("settings.json"), "{}").unwrap();
    let mut profile = prepare_for_user(&f, &folder);
    assert!(profile.lease_settings()["attribution"].is_null(), "nothing set, nothing passed: Claude Code's own default");
    profile.user.settings = profile.user.settings.clone().with_terminal_settings(&terminal);
    let settings = profile.lease_settings();
    assert_eq!(settings["attribution"], off, "{settings}");
    assert_eq!(settings["includeCoAuthoredBy"], false, "{settings}");
    assert!(settings["model"].is_null(), "{settings}");
    let mine = serde_json::json!({"commit": "Made with my team", "pr": ""});
    std::fs::write(folder.join("settings.json"), serde_json::json!({"attribution": mine}).to_string()).unwrap();
    let mut profile = prepare_for_user(&f, &folder);
    profile.user.settings = profile.user.settings.clone().with_terminal_settings(&terminal);
    let settings = profile.lease_settings();
    assert_eq!(settings["attribution"], mine, "{settings}");
    assert!(settings["includeCoAuthoredBy"].is_null(), "the app's file wins as a whole: {settings}");
    // A terminal file that is not there, or not JSON, adds nothing.
    let none = richos_core::user_settings::LeaseSettings::default().with_terminal_settings(&f.0.join("missing.json"));
    assert!(none.attribution.is_empty());
    std::fs::write(&terminal, "{ not json").unwrap();
    assert!(richos_core::user_settings::LeaseSettings::default().with_terminal_settings(&terminal).attribution.is_empty());
}

/// The digest that renews a session moves when any of the user's files is created, changed or
/// removed, and with nothing else in the folder.
#[test]
fn the_user_settings_digest_moves_with_the_users_files_and_nothing_else() {
    use richos_core::user_settings::{digest, FILES};
    let f = Scratch::new();
    let folder = f.0.join("central");
    std::fs::create_dir_all(&folder).unwrap();
    let empty = digest(&folder);
    std::fs::write(folder.join("notes.md"), "not a settings file").unwrap();
    assert_eq!(digest(&folder), empty);
    let mut seen = vec![empty.clone()];
    for name in FILES {
        std::fs::write(folder.join(name), "{}").unwrap();
        let now = digest(&folder);
        assert!(!seen.contains(&now), "{name} did not move the digest");
        seen.push(now);
    }
    for name in FILES { std::fs::remove_file(folder.join(name)).unwrap(); }
    assert_eq!(digest(&folder), empty);
}

/// **A Terminal setup read again that found something different renews a lease** (round 41
/// piece 1, "Your team uses this from its next job"): the lease's digest carries its login
/// environment's fingerprint, so the same environment renews nothing and a changed one does.
#[test]
fn a_lease_is_renewed_when_the_terminal_setup_it_got_has_changed_and_only_then() {
    let f = Scratch::new();
    let folder = f.0.join("central");
    let env = |java: &str| -> std::sync::Arc<BTreeMap<String, String>> {
        std::sync::Arc::new([("PATH", "/usr/bin"), ("FIXTURE_JAVA_HOME", java)].into_iter().map(|(k, v)| (k.to_string(), v.to_string())).collect())
    };
    let prepare = |login| EngineProfile::prepare_for(&engine(), &f.0.join("data"), f.runtime(),
        richos_core::machine_settings::Settings::default(), Some(folder.clone()), Some(login)).unwrap();
    let (a, b, c) = (prepare(env("/jdk/17")), prepare(env("/jdk/17")), prepare(env("/jdk/21")));
    assert_eq!(a.user.digest, b.user.digest, "the same Terminal setup renews nothing");
    assert_ne!(a.user.digest, c.user.digest, "a changed one renews the lease at its next boundary");
    // The app's side of the comparison is computed the same way.
    assert_eq!(a.user.digest, Some(richos_core::user_settings::with_login(richos_core::user_settings::digest(&folder), &env("/jdk/17"))));
}

// =======================================================================================
// THE USER'S TERMINAL ENVIRONMENT — build plan 2026-10-21, item 4
// =======================================================================================

/// Every lease gets the login shell's environment, with the user's `PATH` after the runtime's
/// and before the system folders; the names the app sets for itself stay the app's.
#[test]
fn a_lease_carries_the_users_login_environment_under_the_apps_own_names() {
    let f = Scratch::new();
    let login: BTreeMap<String, String> = [("FIXTURE_JAVA_HOME", "/fixture/jdk"), ("PATH", "/fixture/bin:/usr/bin:/fixture/bin"),
        ("RICHOS_ENTITY_ROOT", "/fixture/hijack"), ("CLAUDE_CONFIG_DIR", "/fixture/other-account"), ("PYTHONPATH", "/fixture/py"),
        ("ANTHROPIC_API_KEY", "fixture-not-a-key")].into_iter().map(|(k, v)| (k.to_string(), v.to_string())).collect();
    let profile = EngineProfile::prepare_for(&engine(), &f.0, f.runtime(), richos_core::machine_settings::Settings::default(),
        None, Some(std::sync::Arc::new(login))).unwrap();
    let mut command = std::process::Command::new("/fictional/provider");
    profile.configure(&mut command, Path::new("/fictional/provider"), "session", &f.0.join("scope.json"));
    let environment: BTreeMap<_, _> = command.get_envs().map(|(k,v)| (k.to_string_lossy().to_string(),v.map(|v|v.to_string_lossy().to_string()))).collect();
    assert_eq!(environment["FIXTURE_JAVA_HOME"].as_deref(), Some("/fixture/jdk"));
    let path = environment["PATH"].clone().unwrap();
    let want = format!("{}:/fixture/bin:/usr/bin:/bin:/usr/sbin:/sbin", f.0.join("runtime/bin").display());
    assert!(path == want || path.starts_with(&(want.clone() + ":")), "{path}");
    assert_eq!(environment["RICHOS_ENTITY_ROOT"].as_deref(), profile.coordination.to_str());
    assert!(!environment.contains_key("CLAUDE_CONFIG_DIR") && !environment.contains_key("ANTHROPIC_API_KEY"),
        "which account a lease spends is the app's");
    assert_eq!(environment.get("PYTHONPATH"), Some(&None), "the runtime's interpreters stay isolated");

    // With no login environment the lease is today's: the runtime, the system folders.
    let today = prepare_fixture(&engine(), &f.0, f.runtime()).unwrap();
    assert_eq!(today.lease_path(), today.runtime.path());
}

/// A program file that prints `says` and leaves a mark in `marks` when it runs.
fn tool(folder: &Path, name: &str, says: &str, marks: &Path) {
    use std::os::unix::fs::PermissionsExt;
    std::fs::create_dir_all(folder).unwrap();
    let path = folder.join(name);
    std::fs::write(&path, format!("#!/bin/sh\necho ran >> '{}'\necho {says}\n", marks.join(format!("{says}-{name}")).display())).unwrap();
    std::fs::set_permissions(&path, std::fs::Permissions::from_mode(0o755)).unwrap();
}

/// What `names` run as in an agent's Bash command: Claude Code runs the file named by the lease's
/// `CLAUDE_ENV_FILE` ahead of every Bash command (2.1.314), in the lease's own environment.
fn agent_runs(environment: &BTreeMap<String, Option<String>>, names: &[&str]) -> Vec<String> {
    let file = environment.get("CLAUDE_ENV_FILE").cloned().flatten()
        .expect("the lease names no CLAUDE_ENV_FILE: an agent's commands get the lease's own PATH, runtime first");
    let script = format!(". '{file}'\n{}", names.iter().map(|n| format!("{n}\n")).collect::<String>());
    let out = std::process::Command::new("/bin/sh").arg("-c").arg(script).env_clear()
        .env("PATH", environment["PATH"].clone().unwrap()).output().unwrap();
    String::from_utf8_lossy(&out.stdout).lines().map(str::to_string).collect()
}

/// **An agent's own commands find the user's `python3`, `node` and `git` first** (Hank's parity
/// audit 2026-10-30, item 2): `package-app.sh`'s icon check refused under the app's Python, which
/// has no Pillow, and passed under the user's. The hooks keep the runtime first (the lease's
/// `PATH`); a tool the user does not have is still the runtime's.
#[test]
fn an_agents_commands_find_the_users_own_tools_first() {
    let f = Scratch::new();
    let marks = f.0.join("marks");
    std::fs::create_dir_all(&marks).unwrap();
    let runtime = f.0.join("runtime/bin");
    for name in ["python3", "node", "git"] { tool(&runtime, name, "runtime", &marks); }
    let user = f.0.join("user/bin");
    for name in ["python3", "git"] { tool(&user, name, "user", &marks); }
    let login: BTreeMap<String, String> = [("PATH", format!("{}:/usr/bin:/bin", user.display()))].into_iter()
        .map(|(k, v)| (k.to_string(), v)).collect();
    let profile = EngineProfile::prepare_for(&engine(), &f.0.join("data"), f.runtime(), richos_core::machine_settings::Settings::default(),
        None, Some(std::sync::Arc::new(login))).unwrap();
    let mut command = std::process::Command::new("/fictional/provider");
    profile.configure(&mut command, Path::new("/fictional/provider"), "session", &f.0.join("scope.json"));
    let environment: BTreeMap<_, _> = command.get_envs().map(|(k,v)| (k.to_string_lossy().to_string(),v.map(|v|v.to_string_lossy().to_string()))).collect();
    assert!(environment["PATH"].clone().unwrap().starts_with(&format!("{}:", runtime.display())), "the hooks keep the runtime first");
    assert_eq!(agent_runs(&environment, &["python3", "git", "node"]), ["user", "user", "runtime"]);
    // The app's own tools keep the runtime's Python (the yt-dlp launcher reads this name).
    assert_eq!(environment["RICHOS_RUNTIME_PYTHON"].as_deref(), f.runtime().python.to_str());
}

/// **An agent's own commands have the user's Python packages, as in the terminal** (second review
/// rv-20261030T220254Z, P2): the lease removes `PYTHONPATH`, `PYTHONUSERBASE` and the like and
/// turns `pip --user` packages off for the app's own scripts, so the user's `python3`, found first,
/// still could not import what it imports in the terminal. Ahead of every Bash command the user's
/// values come back, and a name the user does not set stays unset. The hooks keep the isolation.
#[test]
fn an_agents_commands_have_the_users_python_packages_as_in_the_terminal() {
    let f = Scratch::new();
    let set = |login: &[(&str, &str)]| -> (BTreeMap<String, Option<String>>, Vec<String>) {
        let login: BTreeMap<String, String> = login.iter().map(|(k, v)| (k.to_string(), v.to_string())).collect();
        let profile = EngineProfile::prepare_for(&engine(), &f.0.join("data"), f.runtime(), richos_core::machine_settings::Settings::default(),
            None, Some(std::sync::Arc::new(login))).unwrap();
        let mut command = std::process::Command::new("/fictional/provider");
        profile.configure(&mut command, Path::new("/fictional/provider"), "session", &f.0.join("scope.json"));
        let environment: BTreeMap<_, _> = command.get_envs().map(|(k,v)| (k.to_string_lossy().to_string(),v.map(|v|v.to_string_lossy().to_string()))).collect();
        // An agent's Bash command: the lease's whole environment, then the commands file.
        let file = environment["CLAUDE_ENV_FILE"].clone().unwrap();
        let mut shell = std::process::Command::new("/bin/sh");
        shell.arg("-c").arg(format!(". '{file}'\nfor k in PYTHONPATH PYTHONUSERBASE PYTHONNOUSERSITE NODE_PATH; do eval \"echo $k=\\${{$k-unset}}\"; done"))
            .env_clear().envs(environment.iter().filter_map(|(k, v)| Some((k, v.as_ref()?))));
        let out = shell.output().unwrap();
        assert!(out.status.success(), "{}", String::from_utf8_lossy(&out.stderr));
        (environment, String::from_utf8_lossy(&out.stdout).lines().map(str::to_string).collect())
    };
    let (lease, agent) = set(&[("PATH", "/usr/bin:/bin"), ("PYTHONPATH", "/user/lib's"), ("PYTHONUSERBASE", "/user/base"), ("NODE_PATH", "/user/node")]);
    // The hooks and the app's own scripts: isolated, as before.
    assert_eq!(lease["PYTHONPATH"], None);
    assert_eq!(lease["PYTHONNOUSERSITE"].as_deref(), Some("1"));
    assert_eq!(agent, ["PYTHONPATH=/user/lib's", "PYTHONUSERBASE=/user/base", "PYTHONNOUSERSITE=unset", "NODE_PATH=/user/node"]);
    // Nothing set by the user: nothing set for the agent, and `pip --user` packages on.
    let (_, agent) = set(&[("PATH", "/usr/bin:/bin")]);
    assert_eq!(agent, ["PYTHONPATH=unset", "PYTHONUSERBASE=unset", "PYTHONNOUSERSITE=unset", "NODE_PATH=unset"]);
    // The user turned `pip --user` packages off in the terminal: off for the agent too.
    let (_, agent) = set(&[("PATH", "/usr/bin:/bin"), ("PYTHONNOUSERSITE", "1")]);
    assert_eq!(agent[2], "PYTHONNOUSERSITE=1");
}

/// **On a Mac without the developer tools nothing reaches Apple's stand-ins** (the CEO,
/// 2026-10-29: "Most regular users aren't expected to be developers"). A fake Mac: its `/usr/bin`
/// holds `python3` and `git` stand-ins that leave a mark when run, and its developer folders hold
/// nothing, so the runtime's copies run and no mark is left. With the developer tools installed
/// the same folder is the user's real Apple tools, and they run.
#[test]
fn an_agents_commands_never_reach_an_apple_stand_in() {
    use richos_core::user_git::StandIns;
    let f = Scratch::new();
    let marks = f.0.join("marks");
    std::fs::create_dir_all(&marks).unwrap();
    let runtime = f.0.join("runtime/bin");
    for name in ["python3", "node", "git"] { tool(&runtime, name, "runtime", &marks); }
    let apple = f.0.join("usr-bin");
    for name in ["python3", "git"] { tool(&apple, name, "stand-in", &marks); }
    let user = f.0.join("user/bin");
    tool(&user, "node", "user", &marks);
    let runs = |path: &str| -> Vec<String> {
        let out = std::process::Command::new("/bin/sh").arg("-c").arg("python3\ngit\nnode\n").env_clear()
            .env("PATH", path).output().unwrap();
        String::from_utf8_lossy(&out.stdout).lines().map(str::to_string).collect()
    };
    let login = format!("{}:{}:/bin", user.display(), apple.display());
    let no_tools = StandIns { folder: apple.clone(), developer: vec![f.0.join("CommandLineTools")] };
    let path = richos_core::runtime::commands_path(&runtime, &login, None, &no_tools);
    assert_eq!(runs(&path), ["runtime", "runtime", "user"], "{path}");
    assert!(std::fs::read_dir(&marks).unwrap().all(|m| !m.unwrap().file_name().to_string_lossy().starts_with("stand-in")),
        "a stand-in ran: the developer-tools dialog would be on the user's screen ({path})");
    // The stand-ins' folder not on the user's PATH at all: the system folders that add it come
    // after the runtime.
    let path = richos_core::runtime::commands_path(&runtime, &user.display().to_string(), None, &StandIns::installed());
    let at = |folder: &str| path.split(':').position(|entry| entry == folder).unwrap();
    assert!(at(&runtime.display().to_string()) < at("/usr/bin"), "{path}");
    // The developer tools installed: the folder holds the user's real tools, first, as in the terminal.
    let tools = f.0.join("CommandLineTools/usr/bin");
    for name in ["python3", "git"] { tool(&tools, name, "developer", &marks); }
    let path = richos_core::runtime::commands_path(&runtime, &login, None, &no_tools);
    assert_eq!(runs(&path), ["stand-in", "stand-in", "user"], "{path}");
}

/// The login shell is read as a login, interactive shell, between marks, and a shell that does
/// not answer in time gives up rather than holding the lease.
#[test]
fn the_login_environment_is_the_login_shells_and_a_slow_shell_times_out() {
    use richos_core::login_environment::read;
    let f = Scratch::new();
    // A real zsh with a fixture profile: what the user's terminal would have.
    let zdotdir = f.0.join("zdot");
    std::fs::create_dir_all(&zdotdir).unwrap();
    std::fs::write(zdotdir.join(".zprofile"), "export FIXTURE_LOGIN_ONLY=from-zprofile\nexport PATH=/fixture/login/bin:$PATH\n").unwrap();
    std::fs::write(zdotdir.join(".zshrc"), "echo interactive-noise\nexport FIXTURE_INTERACTIVE=from-zshrc\n").unwrap();
    let found = read(Path::new("/bin/zsh"), &[("ZDOTDIR", zdotdir.to_str().unwrap())], std::time::Duration::from_secs(20)).unwrap();
    assert_eq!(found.get("FIXTURE_LOGIN_ONLY").map(String::as_str), Some("from-zprofile"));
    assert_eq!(found.get("FIXTURE_INTERACTIVE").map(String::as_str), Some("from-zshrc"));
    assert!(found["PATH"].starts_with("/fixture/login/bin:"), "{}", found["PATH"]);
    assert!(!found.contains_key("SHLVL") && !found.contains_key("_"));

    let slow = f.0.join("slow-shell");
    std::fs::write(&slow, "#!/bin/sh\nexec sleep 30\n").unwrap();
    use std::os::unix::fs::PermissionsExt;
    std::fs::set_permissions(&slow, std::fs::Permissions::from_mode(0o755)).unwrap();
    let began = std::time::Instant::now();
    assert!(read(&slow, &[], std::time::Duration::from_secs(1)).is_err());
    assert!(began.elapsed() < std::time::Duration::from_secs(10), "the read waited {:?}", began.elapsed());
}

// =======================================================================================
// AUTO-MEMORY — build plan 2026-10-21, item 10
// =======================================================================================

/// Lease settings and agent definitions agree with the build's memory policy on each account.
#[test]
fn the_builds_memory_policy_applies_to_both_agents_and_accounts() {
    use richos_core::claude_accounts::Account;
    use richos_core::user_settings::{AUTO_MEMORY_ENABLED, MEMORY_SCOPE, RICH, STU};
    let f = Scratch::new();
    let folder = f.0.join("central");
    let mut profile = prepare_for_user(&f, &folder);
    let lease = |profile: &EngineProfile| {
        let mut command = std::process::Command::new("/fictional/provider");
        command.env("CLAUDE_CODE_DISABLE_AUTO_MEMORY", "1");
        profile.configure(&mut command, Path::new("/fictional/provider"), "session", &f.0.join("scope.json"));
        let args: Vec<_> = command.get_args().map(|a| a.to_string_lossy().to_string()).collect();
        let settings: serde_json::Value = serde_json::from_str(&args[args.iter().position(|a| a == "--settings").unwrap() + 1]).unwrap();
        let disabled = command.get_envs().find(|(k, _)| *k == "CLAUDE_CODE_DISABLE_AUTO_MEMORY").map(|(_, v)| v.map(|v| v.to_owned()));
        (settings, disabled)
    };
    for account in [Account { id: "1".into(), label: "Home".into(), folder: None },
                    Account { id: "2".into(), label: "Work".into(), folder: Some(f.0.join("claude-accounts/2")) }] {
        profile.claude_account = Some(account);
        let (settings, disabled) = lease(&profile);
        assert_eq!(settings["autoMemoryEnabled"], AUTO_MEMORY_ENABLED);
        let expected = if AUTO_MEMORY_ENABLED { None } else { Some("1".into()) };
        assert_eq!(disabled, Some(expected));
    }
    // Rich and Stu run as plugin agents, whose memory is their definition's scope: `project`,
    // under the lease's working folder (the coordination folder), the same on every account.
    let shipped = engine().join("app");
    for name in [RICH, STU] {
        let loaded = std::fs::read_to_string(profile.standing_plugin(&shipped).join("agents").join(name)).unwrap();
        let front = loaded.split("\n---").next().unwrap();
        assert_eq!(front.lines().any(|l| l == MEMORY_SCOPE), AUTO_MEMORY_ENABLED);
        assert!(!std::fs::read_to_string(folder.join(name)).unwrap().contains(MEMORY_SCOPE), "the user's own {name} was written");
    }
    // The generated plugin obeys the build policy and the source definition stays intact.
    let mine = std::fs::read_to_string(folder.join(RICH)).unwrap().replacen("---\n", "---\nmemory: user\n", 1);
    std::fs::write(folder.join(RICH), &mine).unwrap();
    let next = prepare_for_user(&f, &folder);
    let loaded = std::fs::read_to_string(next.standing_plugin(&shipped).join("agents").join(RICH)).unwrap();
    let expected = if AUTO_MEMORY_ENABLED { mine.clone() } else { mine.replacen("memory: user\n", "", 1) };
    assert!(loaded.starts_with(&expected));
    assert_eq!(std::fs::read_to_string(folder.join(RICH)).unwrap(), mine);
}

// =======================================================================================
// THE USER'S OWN GIT — build plan 2026-10-21, item 8
// =======================================================================================

/// A lease commits under the user's own name and email from ~/.gitconfig, and its Git asks the
/// helpers the user's settings name: the user's own Git's system file is included (where a Mac's
/// osxkeychain helper is set) and that Git's helper folder is on PATH, last.
#[test]
fn a_lease_commits_as_the_user_and_asks_the_users_credential_helpers() {
    let f = Scratch::new();
    let home = f.0.join("home");
    let bin = f.0.join("user git/bin");
    let helpers = f.0.join("user git/libexec/git-core");
    for dir in [&home, &bin, &helpers] { std::fs::create_dir_all(dir).unwrap(); }
    std::fs::write(home.join(".gitconfig"), "[user]\n\tname = Fixture Person\n\temail = fixture.person@example.invalid\n[credential]\n\thelper = fixture-user-helper\n").unwrap();
    let system = f.0.join("user git/etc/gitconfig");
    std::fs::create_dir_all(system.parent().unwrap()).unwrap();
    std::fs::write(&system, "[credential]\n\thelper = fixture-system-helper\n").unwrap();
    // A vendor file below the system one, as Apple's Git has (scope `unknown`).
    let vendor = f.0.join("user git/share/git-core/gitconfig");
    std::fs::create_dir_all(vendor.parent().unwrap()).unwrap();
    std::fs::write(&vendor, "[credential]\n\thelper = fixture-vendor-helper\n").unwrap();
    // The user's Git, as `git --exec-path` and `git config --list --show-origin --show-scope`
    // answer (its global line is the user's own file, read natively, never included).
    let git = bin.join("git");
    std::fs::write(&git, format!("#!/bin/sh\ncase \"$1\" in\n  --exec-path) echo '{}' ;;\n  config) printf 'unknown\\tfile:%s\\tcredential.helper=fixture-vendor-helper\\nsystem\\tfile:%s\\tcredential.helper=fixture-system-helper\\nglobal\\tfile:%s\\tuser.name=Fixture Person\\n' '{}' '{}' '{}' ;;\nesac\n",
        helpers.display(), vendor.display(), system.display(), home.join(".gitconfig").display())).unwrap();
    use std::os::unix::fs::PermissionsExt;
    std::fs::set_permissions(&git, std::fs::Permissions::from_mode(0o755)).unwrap();
    let login: BTreeMap<String, String> = [("PATH", format!("{}:/usr/bin:/bin", bin.display())), ("HOME", home.display().to_string())]
        .into_iter().map(|(k, v)| (k.to_string(), v)).collect();
    let profile = EngineProfile::prepare_for(&engine(), &f.0.join("data"), f.runtime(), richos_core::machine_settings::Settings::default(),
        None, Some(std::sync::Arc::new(login))).unwrap();
    assert_eq!(profile.user.git, richos_core::user_git::UserGit { system_configs: vec![vendor.clone(), system.clone()], exec_path: Some(helpers.clone()) });
    let mut configured = std::process::Command::new("/fictional/provider");
    profile.configure(&mut configured, Path::new("/fictional/provider"), "session", &f.0.join("scope.json"));
    let environment: BTreeMap<_, _> = configured.get_envs().map(|(k,v)| (k.to_string_lossy().to_string(),v.map(|v|v.to_string_lossy().to_string()))).collect();
    assert_eq!(environment["HOME"].as_deref(), home.to_str());
    assert!(environment["PATH"].as_deref().unwrap().ends_with(&format!(":{}", helpers.display())), "{:?}", environment["PATH"]);
    let ask = |args: &[&str]| {
        let mut git = std::process::Command::new("/usr/bin/git");
        for (key, value) in configured.get_envs() {
            if let Some(value) = value { git.env(key, value); } else { git.env_remove(key); }
        }
        let output = git.env_remove("XDG_CONFIG_HOME").current_dir(&profile.coordination).args(args).output().unwrap();
        String::from_utf8(output.stdout).unwrap().trim().to_string()
    };
    assert_eq!(ask(&["config", "--get", "user.name"]), "Fixture Person");
    assert_eq!(ask(&["config", "--get", "user.email"]), "fixture.person@example.invalid");
    // Ends with: Apple's own `git`, which this test runs, reads one more layer of its own first.
    let helpers = ask(&["config", "--get-all", "credential.helper"]);
    assert!(helpers.ends_with("fixture-vendor-helper\nfixture-system-helper\nfixture-user-helper"),
        "the user's Git's vendor and system helpers, then the user's own, as the user's terminal asks them: {helpers:?}");
}

/// **Every lease loads the engine's shipped skills, except the terminal's two** (CEO §138: everything
/// he uses in the terminal is a feature of the regular app; richos-hq
/// `docs/plans/2026-10-21-switching-to-the-app.md` §4.6 and row S). Until this, a lease loaded only
/// the standing plugin's four, and 19 of his 29 teammates name skills that never reached them, eight
/// of them `playwright-cli`. Read off the engine folder, never a list typed here, so a skill added to
/// the engine reaches every lease without a change in this crate.
#[test]
fn every_lease_loads_the_engine_s_shipped_skills_except_the_terminal_only_two() {
    let f = Scratch::new(); let profile = prepare_fixture(&engine(), &f.0, f.runtime()).unwrap();
    let mut shipped: Vec<String> = std::fs::read_dir(engine().join("skills")).unwrap()
        .map(|entry| entry.unwrap().path()).filter(|dir| dir.join("SKILL.md").is_file())
        .map(|dir| dir.file_name().unwrap().to_string_lossy().into_owned()).collect();
    shipped.sort();
    assert!(shipped.iter().any(|name| name == "playwright-cli"), "the engine ships no playwright-cli: {shipped:?}");
    let mut loaded = Vec::new();
    for name in &shipped {
        let linked = profile.plugin.join("skills").join(name);
        if ["rich-lander", "using-git-worktrees"].contains(&name.as_str()) {
            // The terminal lead's landing and worktree procedures: the app lands and makes
            // workspaces itself (Mega Lander), so a worker told to follow them would go around it.
            assert!(!linked.exists(), "{name} is a terminal-only skill and reached a lease");
        } else if richos_core::skills::SKILLS.contains(&name.as_str()) {
            // The standing plugin carries the app's own words for these; the engine's copies name
            // the terminal's install path, so a second copy would be the wrong one.
            assert!(!linked.exists(), "{name} is in the lease twice: the standing plugin's and the engine's");
        } else {
            assert_eq!(std::fs::canonicalize(linked.join("SKILL.md")).unwrap(),
                       std::fs::canonicalize(engine().join("skills").join(name).join("SKILL.md")).unwrap(),
                       "{name} is not the engine's own skill in this lease");
            loaded.push(name.clone());
        }
    }
    assert!(loaded.iter().any(|name| name == "richplace"), "RichPlace did not reach the lease");
    assert!(loaded.contains(&"playwright-cli".to_string()), "playwright-cli did not reach the lease: {loaded:?}");
    // Nothing else is in the lease's skills folder.
    let mut present: Vec<String> = std::fs::read_dir(profile.plugin.join("skills")).unwrap()
        .map(|entry| entry.unwrap().file_name().to_string_lossy().into_owned()).collect();
    present.sort();
    assert_eq!(present, loaded);
    // The plugin the child is given is this one (`configure`'s `--plugin-dir`).
    let mut command = std::process::Command::new("/fictional/provider");
    profile.configure(&mut command, Path::new("/fictional/provider"), "session", &f.0.join("scope.json"));
    let args: Vec<_> = command.get_args().map(|a| a.to_string_lossy().to_string()).collect();
    assert!(args.windows(2).any(|pair| pair[0] == "--plugin-dir" && Path::new(&pair[1]) == profile.plugin));
    // A retired lease's folders go, and the engine's skills stay exactly where they were.
    let before = std::fs::read(engine().join("skills/playwright-cli/SKILL.md")).unwrap();
    profile.remove_session_files();
    assert!(!profile.plugin.exists());
    assert_eq!(std::fs::read(engine().join("skills/playwright-cli/SKILL.md")).unwrap(), before);
}

/// **With Apple's real Git** (second review rv-20261021T092945Z-1f1d7133-1f6d, finding 1): the
/// files a lease includes are every file Apple's Git itself reads its credential helper from
/// for a user with no Git settings of their own, so its `osxkeychain` default is the lease's.
/// Skipped, and says so, on a Mac without Apple's developer tools.
#[test]
fn with_apples_git_the_lease_includes_the_file_its_osxkeychain_default_comes_from() {
    let f = Scratch::new();
    let home = f.0.join("home with no git settings");
    std::fs::create_dir_all(&home).unwrap();
    let mut apple = std::process::Command::new("/usr/bin/git");
    apple.args(["config", "--show-origin", "--get-all", "credential.helper"]).env_clear()
        .env("HOME", &home).env("PATH", "/usr/bin:/bin").current_dir("/");
    let developer = ["/Library/Developer/CommandLineTools".into()].into_iter()
        .chain(std::fs::read_link("/var/db/xcode_select_link").ok()).any(|d: PathBuf| d.join("usr/bin/git").is_file());
    let Some(answer) = developer.then(|| apple.output().ok()).flatten().filter(|o| o.status.success()) else {
        eprintln!("skipped: no Apple developer tools on this Mac, so no Apple Git to ask");
        return;
    };
    let origins: Vec<PathBuf> = String::from_utf8(answer.stdout).unwrap().lines()
        .filter_map(|line| line.strip_prefix("file:")?.split_once('\t').map(|(file, _)| PathBuf::from(file))).collect();
    assert!(!origins.is_empty(), "Apple's Git names no credential helper of its own here");
    let found = richos_core::user_git::discover("/usr/bin:/bin", Some(&home), &f.0.join("runtime"));
    for origin in &origins {
        assert!(found.system_configs.contains(origin), "{origin:?} is where Apple's Git reads its helper, and the lease does not include it: {found:?}");
    }
    let layer = richos_core::user_git::system_layer(&found, None);
    assert!(origins.iter().all(|o| layer.contains(&format!("path = \"{}\"", o.display()))), "{layer}");
}

/// **Gap E: the engine's checks at the write run in every lease, and the terminal's claim never
/// does.** Rich, Stu and every worker and reviewer they start run this one hooks file, so a
/// credential, private material in a public repository, a listed person's name and a
/// non-American word are stopped at the write as the terminal stops them. The registered
/// commands are run here, not only read, on the payload shape Claude Code sends.
#[test]
fn every_lease_runs_the_engines_checks_at_the_write_and_never_the_terminal_claim() {
    // The checks at the write the terminal runs and every user needs, named here on their own
    // so this states what the lease must carry rather than echoing what it does carry.
    const APP_BASH_RULES: [&str; 6] = ["guard-publication-commits.sh", "guard-named-persons-commands.sh",
        "guard-public-record-repo.sh", "guard-host-sleep.sh", "guard-headed-browser.sh", "guard-toolchain.sh"];
    const APP_WRITE_RULES: [&str; 3] = ["scan-secrets.sh", "guard-publication-writes.sh", "guard-named-persons-writes.sh"];
    let f = Scratch::new();
    let folder = f.0.join("central");
    std::fs::create_dir_all(&folder).unwrap();
    std::fs::write(folder.join("orchestration.config"), "DIALECT_TARGET=\"en-US\"\n").unwrap();
    let profile = prepare_for_user(&f, &folder);
    let text = std::fs::read_to_string(profile.plugin.join("hooks/hooks.json")).unwrap();
    let manifest: serde_json::Value = serde_json::from_str(&text).unwrap();
    let pre = manifest["hooks"]["PreToolUse"].as_array().unwrap();

    // Nothing that claims or checks the terminal operator's seat is registered, anywhere.
    for claim in ["operator-claim.sh", "guard-operator-claim.sh"] {
        assert!(!text.contains(claim), "{claim} is registered in a user's lease: {text}");
    }
    // Every rule the app names is one the engine's manifest lists on that chain, so a renamed
    // or retired rule fails here rather than going quiet in the app.
    let shipped = std::fs::read_to_string(engine().join("scripts/hooks/dispatch-pretooluse.manifest")).unwrap();
    for (chain, rules) in [("Bash", &APP_BASH_RULES[..]), ("Write", &APP_WRITE_RULES[..])] {
        for rule in rules {
            assert!(shipped.lines().any(|line| line == format!("{chain}|{rule}")), "{chain}|{rule} is not in the manifest");
            assert!(!rule.contains("operator"), "{rule}");
        }
    }
    let bash = pre.iter().find(|g| g["matcher"] == "Bash").unwrap()["hooks"].as_array().unwrap();
    assert!(bash.iter().any(|h| h["command"].as_str().unwrap()
        .ends_with(&format!("dispatch-pretooluse.sh' Bash {}", APP_BASH_RULES.join(" ")))), "{bash:?}");
    let write = pre.iter().find(|g| g["matcher"] == "Write|Edit|MultiEdit|NotebookEdit")
        .expect("no Write|Edit|MultiEdit|NotebookEdit chain in the lease")["hooks"].as_array().unwrap();
    let commands: Vec<&str> = write.iter().map(|h| h["command"].as_str().unwrap()).collect();
    assert!(commands[0].ends_with(&format!("dispatch-pretooluse.sh' Write {}", APP_WRITE_RULES.join(" "))), "{commands:?}");
    assert!(commands[1].ends_with("dialect-guard.sh'"), "{commands:?}");

    // Run them as the lease's hooks run: the lease's own environment, and a repository the
    // worker writes in that has adopted nothing.
    let repo = f.0.join("repo");
    std::fs::create_dir_all(&repo).unwrap();
    assert!(std::process::Command::new("/usr/bin/git").args(["init", "-q", "-b", "main"]).current_dir(&repo).status().unwrap().success());
    let run = |command: &str, content: &str| {
        use std::io::Write;
        let payload = serde_json::json!({"session_id": "e", "cwd": repo, "hook_event_name": "PreToolUse",
            "tool_name": "Write", "tool_input": {"file_path": repo.join("notes.md"), "content": content}});
        let mut child = std::process::Command::new("/bin/sh").arg("-c").arg(command)
            .env("RICHOS_ENGINE_ROOT", &profile.engine).env("RICHOS_ENTITY_ROOT", &profile.coordination)
            .env("CLAUDE_PROJECT_DIR", &profile.coordination).env("TMPDIR", &f.0)
            .env("RICHOS_NAMED_PERSONS_FILE", f.0.join("no-list"))
            .stdin(std::process::Stdio::piped()).stdout(std::process::Stdio::piped()).stderr(std::process::Stdio::piped())
            .spawn().unwrap();
        child.stdin.take().unwrap().write_all(payload.to_string().as_bytes()).unwrap();
        let out = child.wait_with_output().unwrap();
        (out.status.code(), String::from_utf8_lossy(&out.stdout).into_owned(), String::from_utf8_lossy(&out.stderr).into_owned())
    };
    // A key-shaped secret, assembled here so this file is not itself one.
    let key = format!("AKIA{}", "QWERTYUIOPASDFGH");
    let (code, _, err) = run(commands[0], &format!("aws_access_key_id = {key}\n"));
    assert_eq!(code, Some(2), "a credential was written: {err}");
    assert!(err.contains("scan-secrets.sh"), "{err}");
    let (code, out, err) = run(commands[0], "Plain notes.\n");
    assert_eq!(code, Some(0), "a plain note was refused: {out} {err}");
    // The user's DIALECT_TARGET reaches the write: the word is fixed in the write itself.
    let (code, out, err) = run(commands[1], &format!("The col{}r of the sky.\n", "ou"));
    assert_eq!(code, Some(0), "{err}");
    let fixed: serde_json::Value = serde_json::from_str(out.trim()).unwrap_or_else(|_| panic!("no fix: {out} {err}"));
    assert_eq!(fixed["hookSpecificOutput"]["updatedInput"]["content"], format!("The col{}r of the sky.\n", "o"));
}
