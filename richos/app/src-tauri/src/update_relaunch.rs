//! RELAUNCH INTO A DOWNLOADED UPDATE WHEN NOTHING IS RUNNING (CEO feedback 2026-10-06, item 1).
//!
//! His words: *"there was no work going on at the time. So, there was nothing that could be
//! interrupted. In this case, the app should automatically re-launch immediately after
//! downloading the new version. Avoiding/preventing a re-launch is only meant for when there
//! are workers running and an immediate relaunch would destroy their work."*
//!
//! WHAT "RUNNING" MEANS is not decided here. It is `updates::work_verdict`, the same gate that
//! already hides the download control: the active turn, the spine, this session's workers,
//! background work on every work lease, and commands Rich started. One gate, so the relaunch
//! and the download can never disagree about it.
//!
//! WHY A HELPER PROCESS AND NOT `AppHandle::restart`. Activation of a prepared update needs
//! the EXCLUSIVE side of the session lease at startup (`update_startup::prepare`), and every
//! running RichOS holds the shared side until its process ends. Tauri's restart SPAWNS the
//! replacement first and exits second (`tauri-2.11.5/src/process.rs:74-88`), so the
//! replacement would meet this process's shared lease, skip activation, and come back on the
//! old version. So the app quits through its own quit path (which settles every lease and
//! writes the clean-exit marker), and a small helper, this same executable started with
//! [`HELPER_ARG`], waits for that process to be gone and for the lease to be free, then
//! publishes the prepared update, then starts the app again. Publication has finished and
//! released both locks by the time the replacement starts.
//!
//! WHERE HE LANDS. The window's position and size are recorded as it moves
//! (`remember_window_geometry`), the open conversation is the backend's `active_thread`, and
//! drafts and scroll positions are parked in the webview's storage (`main.js`). The relaunch
//! uses all three exactly as any launch does, and `updates.js` parks the view state the
//! moment the notice appears.

use std::ffi::OsString;
use std::time::{Duration, Instant};

/// The argument that makes this executable the relaunch helper instead of the app.
pub const HELPER_ARG: &str = "--richos-internal-update-relaunch";

/// How long the helper waits for the app to quit. The quit path is bounded at 2 s
/// (`main.rs`, `quit_bound`); a quit that has not happened after this was declined (he was
/// asked about registered work and kept it), so the helper starts nothing.
const QUIT_BOUND: Duration = Duration::from_secs(60);

/// How long the helper waits for the session lease once the app is gone. MCP helpers of the
/// old process can hold it briefly while they wind down. Past this the app is started
/// anyway: it opens on the version that is running now and the update stays prepared for
/// the next launch, which is better than not coming back at all.
const LEASE_BOUND: Duration = Duration::from_secs(30);

/// The helper's arguments: the app's pid, then `--`, then the app's own arguments.
pub fn helper_args(app_pid: u32, app_args: &[OsString]) -> Vec<OsString> {
    let mut args = vec![OsString::from(HELPER_ARG), OsString::from(app_pid.to_string()), OsString::from("--")];
    args.extend(app_args.iter().cloned());
    args
}

/// Read [`helper_args`] back: `Some((pid, app_args))` when `args` (without the program name)
/// is a helper invocation.
pub fn parse_helper_args(args: &[OsString]) -> Option<(u32, Vec<OsString>)> {
    if args.first()?.to_str()? != HELPER_ARG {
        return None;
    }
    let pid = args.get(1)?.to_str()?.parse::<u32>().ok().filter(|p| *p > 1)?;
    if args.get(2)?.to_str()? != "--" {
        return None;
    }
    Some((pid, args[3..].to_vec()))
}

/// Start the helper from the running app. It inherits this process's environment (the
/// test VM passes HOME and the engine directory that way), plus the one activation answer
/// this launch already had, so the relaunch comes back the way this one came up.
pub fn spawn_helper(regular: bool) -> std::io::Result<()> {
    let exe = std::env::current_exe()?;
    let app_args: Vec<OsString> = std::env::args_os().skip(1).collect();
    std::process::Command::new(exe)
        .args(helper_args(std::process::id(), &app_args))
        .env(
            crate::activation::OVERRIDE_ENV,
            if regular { crate::activation::OVERRIDE_REGULAR } else { "accessory" },
        )
        .stdin(std::process::Stdio::null())
        .spawn()
        .map(|_| ())
}

// The running helper moves with the displaced bundle during publication. A direct
// child inherits that bundle as its responsible path for macOS privacy prompts.
// LaunchServices starts the installed app with its own identity and inherits our
// environment. Preserve file-backed output too, including the update walk's log.
fn relaunch_command(exe: &std::path::Path, app_args: &[OsString]) -> std::process::Command {
    #[cfg(target_os = "macos")]
    if let Some(bundle) = crate::activation::bundle_root(exe) {
        let mut open = std::process::Command::new("/usr/bin/open");
        open.args(["-n", "-a"]).arg(bundle);
        for (flag, fd) in [("--stdout", libc::STDOUT_FILENO), ("--stderr", libc::STDERR_FILENO)] {
            if let Some(path) = regular_output_path(fd) {
                open.arg(flag).arg(path);
            }
        }
        if !app_args.is_empty() {
            open.arg("--args").args(app_args);
        }
        return open;
    }
    let mut command = std::process::Command::new(exe);
    command.args(app_args);
    command
}

#[cfg(target_os = "macos")]
fn regular_output_path(fd: libc::c_int) -> Option<std::path::PathBuf> {
    use std::os::unix::ffi::OsStrExt;
    let mut bytes = [0u8; libc::PATH_MAX as usize];
    // SAFETY: F_GETPATH writes at most PATH_MAX bytes into this buffer.
    if unsafe { libc::fcntl(fd, libc::F_GETPATH, bytes.as_mut_ptr()) } != 0 {
        return None;
    }
    let path = std::ffi::CStr::from_bytes_until_nul(&bytes).ok()?;
    let path = std::path::Path::new(std::ffi::OsStr::from_bytes(path.to_bytes()));
    path.is_file().then(|| path.to_owned())
}

fn relaunch(
    exe: &std::path::Path,
    app_args: &[OsString],
    mut start: impl FnMut(std::process::Command) -> std::io::Result<()>,
) -> std::io::Result<()> {
    let command = relaunch_command(exe, app_args);
    let direct = command.get_program() == exe;
    match start(command) {
        Err(error) if !direct => {
            // The old app has already quit. Prefer a direct launch with the old
            // privacy attribution to leaving the user without a running app.
            eprintln!("[richos] update relaunch: LaunchServices failed ({error}), starting RichOS directly");
            let mut fallback = std::process::Command::new(exe);
            fallback.args(app_args);
            start(fallback)
        }
        result => result,
    }
}

/// The helper itself. Runs first in `main`, before any lease, alert or runtime exists.
/// Returns `None` when this process is not the helper.
pub fn helper_main(compiled_version: &str) -> Option<i32> {
    let args: Vec<OsString> = std::env::args_os().skip(1).collect();
    let (app_pid, app_args) = parse_helper_args(&args)?;
    // 1. THE APP QUITS. The helper is the app's child, so the app being gone is a positive
    //    signal: the kernel reparents the helper the moment its parent exits.
    let started = Instant::now();
    while parent_pid() == app_pid {
        if started.elapsed() >= QUIT_BOUND {
            eprintln!("[richos] update relaunch: RichOS did not quit, so nothing was started");
            return Some(0);
        }
        std::thread::sleep(Duration::from_millis(50));
    }
    let code = match std::env::current_exe().and_then(|exe| {
        #[cfg(target_os = "macos")]
        let exe = std::env::var_os("HOME").map(std::path::PathBuf::from)
            .and_then(|home| {
                let bundle = crate::activation::bundle_root(&exe)
                    .filter(|bundle| quit_work_at(&home, bundle))?;
                publish_after_quit(&home, &bundle, compiled_version, started, Some(&exe))
            })
            .unwrap_or(exe);
        #[cfg(not(target_os = "macos"))]
        let _ = compiled_version;
        // The publisher returns after releasing its locks. On a deferred publication
        // the normal startup path remains the recovery path.
        relaunch(&exe, &app_args, |mut command| {
            command.stdin(std::process::Stdio::null());
            #[cfg(target_os = "macos")]
            if command.get_program() == "/usr/bin/open" {
                // Wait for the launch request only. Without -W, open returns as soon as
                // LaunchServices accepts or rejects it.
                let status = command.status()?;
                return if status.success() { Ok(()) } else {
                    Err(std::io::Error::other(format!("open failed with {status}")))
                };
            }
            command.spawn().map(|_| ())
        })
    }) {
        Ok(_) => 0,
        Err(error) => {
            eprintln!("[richos] update relaunch: could not start RichOS again: {error}");
            1
        }
    };
    Some(code)
}


// =========================================================================================
// AN UPDATE IS PUT IN PLACE WHEN THE APP CLOSES (Sage's plan 2026-11-14, rule 4)
// =========================================================================================
//
// A downloaded update used to wait for the next launch, which started the old program, swapped the
// folders, cleared out old copies and started the new program, all before any window: the first
// click after every update paid for it. So when the app quits with an update prepared it leaves
// this same executable behind, started with [`AT_QUIT_ARG`]: it waits for the app to end and for
// every RichOS session to close, puts the update in place and clears out old copies
// (`richos_user_update::activate_at_quit`), and exits without starting anything. The next click
// starts the new copy directly. An interrupted helper loses nothing: putting an update in place at
// launch stays exactly as it was, as the recovery path.

/// The helper's argument: `--richos-internal-update-at-quit <app pid>`.
pub const AT_QUIT_ARG: &str = "--richos-internal-update-at-quit";

/// The pid an at-quit helper waits for, from its arguments; `None` for anything else.
pub fn parse_at_quit_args(args: &[OsString]) -> Option<u32> {
    if args.len() != 2 || args.first()?.to_str()? != AT_QUIT_ARG {
        return None;
    }
    args.get(1)?.to_str()?.parse::<u32>().ok().filter(|p| *p > 1)
}

/// Leave the helper behind; called by the quitting app when an update is prepared.
pub fn spawn_at_quit_helper() -> std::io::Result<()> {
    std::process::Command::new(std::env::current_exe()?)
        .args([OsString::from(AT_QUIT_ARG), OsString::from(std::process::id().to_string())])
        .stdin(std::process::Stdio::null())
        .spawn()
        .map(|_| ())
}

#[cfg(target_os = "macos")]
pub fn has_quit_work(home: &std::path::Path) -> bool {
    richos_user_update::has_deferred_reclamation(home)
        || std::env::current_exe().ok()
            .and_then(|exe| crate::activation::bundle_root(&exe))
            .is_some_and(|bundle| quit_work_at(home, &bundle))
}

#[cfg(target_os = "macos")]
fn quit_work_at(home: &std::path::Path, bundle: &std::path::Path) -> bool {
    richos_user_update::has_prepared(home) || richos_user_update::needs_install_migration(home, bundle)
}

/// The helper itself. `Some(exit code)` when this process is one; `None` to carry on as the app.
/// `compiled_version` is this executable's, which is the version of the app that just quit.
pub fn at_quit_main(compiled_version: &str) -> Option<i32> {
    let args: Vec<OsString> = std::env::args_os().skip(1).collect();
    let app_pid = parse_at_quit_args(&args)?;
    let started = Instant::now();
    while parent_pid() == app_pid {
        if started.elapsed() >= QUIT_BOUND {
            eprintln!("[richos] update at quit: RichOS did not end; the next launch puts the update in place");
            return Some(0);
        }
        std::thread::sleep(Duration::from_millis(50));
    }
    #[cfg(target_os = "macos")]
    {
        let Some(home) = std::env::var_os("HOME").map(std::path::PathBuf::from) else { return Some(0) };
        if let Some(bundle) = std::env::current_exe().ok().and_then(|exe| crate::activation::bundle_root(&exe)) {
            publish_after_quit(&home, &bundle, compiled_version, started, None);
        }
    }
    #[cfg(not(target_os = "macos"))]
    let _ = compiled_version;
    Some(0)
}

#[cfg(target_os = "macos")]
fn publish_after_quit(
    home: &std::path::Path,
    bundle: &std::path::Path,
    compiled_version: &str,
    started: Instant,
    relaunch: Option<&std::path::Path>,
) -> Option<std::path::PathBuf> {
    let attempt = richos_core::util::now_millis();
    let record = |outcome| {
        richdoctor_core::update_timing::record(
            &crate::activation::installed_data_dir(home, "com.richos.app"),
            richos_core::util::now_millis(),
            attempt,
            "publication",
            outcome,
            started.elapsed().as_millis() as u64,
            compiled_version,
        );
    };
    match richos_user_update::wait_for_sessions_to_end(home, LEASE_BOUND) {
        Ok(true) => {}
        Ok(false) => {
            record("deferred");
            eprintln!("[richos] update at quit: a RichOS session is still open; the next launch puts the update in place");
            return None;
        }
        Err(error) => {
            record("deferred");
            eprintln!("[richos] update at quit: could not read the update lease ({error}); the next launch puts the update in place");
            return None;
        }
    }
    let repairing = richos_user_update::needs_install_migration(home, bundle);
    let result = match relaunch {
        Some(exe) => richos_user_update::activate_for_relaunch(home, compiled_version, bundle, exe)
            .map(|(activation, target)| (activation, Some(target))),
        None => richos_user_update::activate_at_quit(home, compiled_version, bundle)
            .map(|activation| (activation, None)),
    };
    match result {
        Ok((Some(done), executable)) => {
            record("published");
            eprintln!(
                "[richos] update at quit: {} put in place: {} -> {}",
                if done.rollback { "rollback" } else { "update" },
                done.left.as_deref().unwrap_or("(nothing installed)"),
                done.entered.version
            );
            if relaunch.is_none() {
                if done.rollback {
                    crate::richfiles_integration::refresh_gestures_after_publication(home);
                } else {
                    start_companion_handoff(home, &done.entered.archive_sha256, &done.entered.executable_name);
                }
            }
            executable
        }
        Ok((None, executable)) => {
            if repairing && !richos_user_update::needs_install_migration(home, bundle) {
                record("migrated");
            } else {
                record("idle");
            }
            eprintln!("[richos] update at quit: nothing to put in place now; the next launch checks again");
            executable
        }
        Err(error) => {
            record(if error.kind() == std::io::ErrorKind::PermissionDenied { "permission" } else { "deferred" });
            eprintln!("[richos] update at quit: deferred to the next launch: {error}");
            None
        }
    }
}

#[cfg(target_os = "macos")]
fn start_companion_handoff(home: &std::path::Path, digest: &str, executable: &str) {
    let target = richos_user_update::with_preferred_at(home, |publication, bundle| {
        Ok((publication.archive_sha256 == digest).then(|| bundle.join("Contents/MacOS").join(executable)))
    }).ok().flatten().flatten();
    let Some(binary) = target else { return };
    if let Err(error) = std::process::Command::new(binary)
        .arg("--richos-internal-suite-after-quit")
        .stdin(std::process::Stdio::null())
        .spawn()
    {
        eprintln!("[richos] update at quit: companion handoff could not start ({error})");
    }
}

/// Register a verified update notice sender without reopening the RichOS window.
#[cfg(target_os = "macos")]
pub fn suite_after_quit(compiled_version: &str) -> i32 {
    use objc2::runtime::{AnyClass, AnyObject};
    use objc2::msg_send;
    use std::path::PathBuf;

    let verified = || -> Option<()> {
        let home = PathBuf::from(std::env::var_os("HOME")?);
        let exe = std::env::current_exe().ok()?;
        let source = crate::activation::bundle_root(&exe)?.canonicalize().ok()?;
        let activation = richos_user_update::last_activation(&home).ok()??;
        if activation.rollback || activation.entered.version != compiled_version {
            return None;
        }
        richos_user_update::with_preferred_at(&home, |publication, installed| {
            Ok((installed == source && publication.archive_sha256 == activation.entered.archive_sha256).then_some(()))
        }).ok().flatten().flatten()
    };
    if verified().is_none() { return 1; }
    let Some(app_class) = AnyClass::get(c"NSApplication") else { return 1 };
    let Some(loop_class) = AnyClass::get(c"NSRunLoop") else { return 1 };
    let Some(date_class) = AnyClass::get(c"NSDate") else { return 1 };
    // SAFETY: called from main before Tauri exists. These are documented
    // AppKit/Foundation class and instance methods. The shared objects live
    // for the lifetime of this short-lived process.
    unsafe {
        let application: *mut AnyObject = msg_send![app_class, sharedApplication];
        if application.is_null() { return 1; }
        let _: objc2::runtime::Bool = msg_send![application, setActivationPolicy: 2isize];
        let _: () = msg_send![application, finishLaunching];
        let main_loop: *mut AnyObject = msg_send![loop_class, currentRunLoop];
        let version = compiled_version.to_owned();
        let worker = std::thread::spawn(move || {
            crate::richfiles_integration::post_suite_update(&version);
            // Keep the sender registered while existing companions receive the notice.
            std::thread::sleep(std::time::Duration::from_secs(1));
            crate::richdoctor_install::refresh_after_publication();
        });
        while !worker.is_finished() {
            objc2::rc::autoreleasepool(|_| {
                let until: *mut AnyObject = msg_send![date_class, dateWithTimeIntervalSinceNow: 0.1f64];
                let _: () = msg_send![main_loop, runUntilDate: until];
            });
        }
        if worker.join().is_ok() { 0 } else { 1 }
    }
}

#[cfg(unix)]
fn parent_pid() -> u32 {
    std::os::unix::process::parent_id()
}

#[cfg(not(unix))]
fn parent_pid() -> u32 {
    1
}

#[cfg(test)]
mod tests {
    use super::*;

    #[cfg(target_os = "macos")]
    #[test]
    fn relaunch_gives_the_installed_app_its_own_launch_services_identity() {
        use std::path::Path;
        let bundle = Path::new("/Some Folder/RichOS.app");
        let args = [OsString::from("--flag"), OsString::from("two words")];
        let cmd = relaunch_command(&bundle.join("Contents/MacOS/richos-tauri"), &args);
        assert_eq!(cmd.get_program(), "/usr/bin/open");
        let sent: Vec<_> = cmd.get_args().collect();
        assert_eq!(&sent[..3], &["-n", "-a", "/Some Folder/RichOS.app"]);
        assert_eq!(&sent[sent.len() - 3..], &["--args", "--flag", "two words"]);
        let plain = relaunch_command(Path::new("target/debug/richos-tauri"), &args);
        assert_eq!(plain.get_program(), "target/debug/richos-tauri");
        assert!(plain.get_args().eq(args.iter()));
    }

    #[cfg(target_os = "macos")]
    #[test]
    fn refused_launch_retries_the_installed_executable_once_with_original_arguments() {
        let exe = std::path::Path::new("/Some Folder/RichOS.app/Contents/MacOS/richos-tauri");
        let args = [OsString::from("--flag"), OsString::from("two words")];
        let mut attempts = Vec::new();
        relaunch(exe, &args, |command| {
            attempts.push(command.get_program().to_owned());
            if command.get_program() == "/usr/bin/open" {
                return Err(std::io::Error::other("request refused"));
            }
            assert!(command.get_args().eq(args.iter()));
            Ok(())
        }).unwrap();
        assert_eq!(attempts, [OsString::from("/usr/bin/open"), exe.as_os_str().to_owned()]);

        let mut accepted = 0;
        relaunch(exe, &args, |_| { accepted += 1; Ok(()) }).unwrap();
        assert_eq!(accepted, 1);

        let mut direct = 0;
        let failure = relaunch(std::path::Path::new("target/debug/richos-tauri"), &args, |_| {
            direct += 1;
            Err(std::io::Error::other("cannot execute"))
        });
        assert!(failure.is_err());
        assert_eq!(direct, 1);
    }

    #[test]
    fn helper_arguments_round_trip_and_carry_the_apps_own_arguments() {
        let app_args = vec![OsString::from("--flag"), OsString::from("--")];
        let args = helper_args(4242, &app_args);
        assert_eq!(parse_helper_args(&args), Some((4242, app_args)));
        assert_eq!(parse_helper_args(&helper_args(77, &[])), Some((77, vec![])));
    }

    #[test]
    fn anything_else_is_not_the_helper() {
        let os = |v: &[&str]| v.iter().map(OsString::from).collect::<Vec<_>>();
        assert_eq!(parse_helper_args(&[]), None);
        assert_eq!(parse_helper_args(&os(&["--questions-mcp", "x"])), None);
        assert_eq!(parse_helper_args(&os(&[HELPER_ARG])), None);
        assert_eq!(parse_helper_args(&os(&[HELPER_ARG, "abc", "--"])), None);
        // launchd's pid is never the app, so waiting on it would never end.
        assert_eq!(parse_helper_args(&os(&[HELPER_ARG, "1", "--"])), None);
        assert_eq!(parse_helper_args(&os(&[HELPER_ARG, "42", "x"])), None);
    }

    /// The helper an app leaves behind at quit (Sage's plan 2026-11-14, rule 4) is told only the
    /// pid it waits for, and is never mistaken for the relaunch helper or the app.
    #[test]
    fn the_at_quit_helper_is_told_only_the_pid_it_waits_for() {
        let os = |v: &[&str]| v.iter().map(OsString::from).collect::<Vec<_>>();
        assert_eq!(parse_at_quit_args(&os(&[AT_QUIT_ARG, "4242"])), Some(4242));
        assert_eq!(parse_at_quit_args(&os(&[AT_QUIT_ARG, "1"])), None, "launchd is never the app");
        assert_eq!(parse_at_quit_args(&os(&[AT_QUIT_ARG])), None);
        assert_eq!(parse_at_quit_args(&os(&[AT_QUIT_ARG, "42", "--"])), None);
        assert_eq!(parse_at_quit_args(&os(&[HELPER_ARG, "42"])), None);
        assert_eq!(parse_helper_args(&os(&[AT_QUIT_ARG, "42", "--"])), None);
        assert_eq!(parse_at_quit_args(&[]), None);
    }
}
