#!/usr/bin/env bash
# Terminal entrypoint authorization and state-path tests. No live account access.
# run-tests: inputs richos/app/scripts/terminal-quota.test.sh richos/app/Cargo.toml richos/app/Cargo.lock richos/app/crates/richos-core richos/engine/scripts/quota-reset.sh richos/engine/scripts/lib/quota_watch.py richos/engine/scripts/lib/quota_usage_store.py richos/engine/scripts/lib/quota_weekly.py richos/engine/scripts/lib/pause_protocol.py richos/engine/scripts/lib/host_child.py richos/engine/scripts/lib/quiet_wait.py
# run-tests: covers richos/app/crates/richos-core/src/bin/richos-quota.rs richos/app/crates/richos-core/examples/terminal_quota_proof.rs richos/app/crates/richos-core/src/quota/terminal.rs
# run-tests: no-host-screen: richos-quota and terminal_quota_proof are command-line binaries, and the "RichOS.app" it runs is a two-line shell stand-in in a temporary HOME that prints its arguments and exits; nothing is drawn
# The wrapper's machine-wide slot (/Applications) is pointed at the temporary HOME too, so an
# app the user installed in /Applications is never run by this suite.
set -euo pipefail
cd "$(dirname "$0")/.."
python3 - <<'PY'
import json, os, pathlib, subprocess, tempfile
# No clock of this suite's own around real work (audit R13, 2026-09-29): the build waits on
# Cargo's lock behind whatever else builds, and each command below is a real process start,
# so 240 s and 10 s were verdicts on how busy the Mac was. A hang is caught by the enclosing
# runner's per-suite deadline, which names this suite.
build=subprocess.run(['cargo','build','--quiet','-p','richos-core','--bin','richos-quota',
    '--example','terminal_quota_proof','--message-format=json'],capture_output=True,text=True,check=True)
exe={r['target']['name']:r['executable'] for line in build.stdout.splitlines()
     if (r:=json.loads(line)).get('reason')=='compiler-artifact' and r.get('executable')}
with tempfile.TemporaryDirectory(prefix='terminal-quota-cli-') as d:
    root=pathlib.Path(d)
    system_apps=root/'system-Applications'
    env={**os.environ,'HOME':d,'ANTHROPIC_API_KEY':'fixture-auth-override',
         'RICHOS_SYSTEM_APPLICATIONS':str(system_apps)}
    def call(*args):
        return subprocess.run([exe['richos-quota'],*args],env=env,stdin=subprocess.DEVNULL,
            capture_output=True,text=True)
    for args in [('approve','offer'),('approve','offer','--yes'),('--unknown',)]:
        r=call(*args);assert r.returncode==2,(args,r)
    assert not list(root.iterdir()),'refused approvals wrote state'
    r=call('status');assert r.returncode==2 and 'overrides' in r.stderr,r
    assert not list(root.iterdir()),'refused connection wrote state'
    # The Fable command is a pure decision, independent of auth and the reset ledger.
    decision=subprocess.run([exe['richos-quota'],'fable-watch-v1'],env=env,
        input=json.dumps({'now':1800000000000,'enabled':True,'reading':None}),
        capture_output=True,text=True,check=True)
    assert json.loads(decision.stdout)['onOpusUntil'] is None
    assert not list(root.iterdir()),'the Fable decision wrote account state'
    # HOME no longer redirects the account-wide ledger. Never run revoke here:
    # the Rust isolated-store tests cover revocation and the separate-process
    # account-path test proves that a nightly HOME resolves to the same store.
    assert b'--richos-quota-v1' in pathlib.Path(exe['richos-quota']).read_bytes()
    r=subprocess.run([exe['terminal_quota_proof']],env=env,capture_output=True,text=True)
    assert r.returncode!=0 and 'Requires --live-no-redemption' in r.stderr
    fakebin=root/'bin';fakebin.mkdir()
    cargo=fakebin/'cargo'
    cargo.write_text('#!/bin/sh\nprintf "%s\\n" "$@"\n');cargo.chmod(0o700)
    wrapper=pathlib.Path('../engine/scripts/quota-reset.sh').resolve()
    r=subprocess.run([str(wrapper),'tick'],env={**env,'PATH':str(fakebin)+':/usr/bin:/bin'},capture_output=True,text=True)
    assert r.returncode==0 and r.stdout.splitlines()[-2:]==['--','tick'],r
    import shutil
    installed=root/'installed/engine/scripts';installed.mkdir(parents=True)
    shutil.copy(wrapper,installed/'quota-reset.sh')
    app=root/'Applications/RichOS.app/Contents/MacOS/richos-tauri';app.parent.mkdir(parents=True)
    app.write_text('#!/bin/sh\necho GUI-WAS-LAUNCHED\n');app.chmod(0o700)
    r=subprocess.run([str(installed/'quota-reset.sh'),'tick'],env=env,capture_output=True,text=True)
    assert 'GUI-WAS-LAUNCHED' not in r.stdout,'old app was launched'
    assert r.returncode==2 and 'helper is unavailable' in r.stderr,r
    app.write_text('#!/bin/sh\n# --richos-quota-v1\nprintf "%s\\n" "$@"\n')
    r=subprocess.run([str(installed/'quota-reset.sh'),'tick'],env=env,capture_output=True,text=True)
    assert r.returncode==0 and r.stdout.splitlines()==['--richos-quota-v1','tick'],r
    r=subprocess.run([str(installed/'quota-reset.sh'),'fable-watch-v1'],env=env,capture_output=True,text=True)
    assert r.returncode==2 and not r.stdout,'the old helper accepted an unknown watcher operation'
    app.write_text('#!/bin/sh\n# --richos-quota-v1 fable-watch-v1\nprintf "%s\\n" "$@"\n')
    r=subprocess.run([str(installed/'quota-reset.sh'),'fable-watch-v1'],env=env,capture_output=True,text=True)
    assert r.returncode==0 and r.stdout.splitlines()==['--richos-quota-v1','fable-watch-v1'],r
    # The machine-wide slot resolves to the fixture, never the real /Applications.
    app.write_text('#!/bin/sh\necho GUI-WAS-LAUNCHED\n')
    system_app=system_apps/'RichOS.app/Contents/MacOS/richos-tauri';system_app.parent.mkdir(parents=True)
    system_app.write_text('#!/bin/sh\n# --richos-quota-v1\necho SYSTEM-FIXTURE\nprintf "%s\\n" "$@"\n');system_app.chmod(0o700)
    r=subprocess.run([str(installed/'quota-reset.sh'),'tick'],env=env,capture_output=True,text=True)
    assert r.returncode==0 and r.stdout.splitlines()==['SYSTEM-FIXTURE','--richos-quota-v1','tick'],r
    # Replay the shared answer through the watcher, actual CLI and on-disk guard state.
    import contextlib, io, sys, types
    from unittest.mock import patch
    sys.path.insert(0, str(pathlib.Path('../engine/scripts/lib').resolve()))
    import quota_watch as watch
    session = root/'session'
    session.mkdir()
    scripts = root/'engine/scripts'
    scripts.mkdir(parents=True)
    (scripts/'quota-reset.sh').symlink_to(exe['richos-quota'])
    args = types.SimpleNamespace(engine_root=str(scripts.parent), usage_root=d, payload=str(root/'missing'), stale=300)
    store = watch.quota_usage_store.Store(root, 'fixture')
    store.folder.mkdir()
    first = store
    second = watch.quota_usage_store.Store(root, 'another')
    start = 1800000000
    end = start + 6 * 86400
    transcript = root/'worker.jsonl'
    registry = types.SimpleNamespace(all_agents=lambda **_: [{'agent_id':'worker','session_id':'fixture'}],
                                     platform_agent_transcript=lambda _: transcript if transcript.exists() else None)
    def poll(elapsed, used, age=0):
        now = start + elapsed
        at = (now - age) * 1000
        windows = [{'id':name,'label':name,'used':value,'resets_at':end if store is first else end + 3600}
                   for name,value in [('seven_day',40),('model:Fable',used)] if value is not None]
        store.write(store.record, {'answer':watch.quota_usage_store.answer(at, windows)})
        with patch.object(watch, 'app_state', return_value=''), patch.object(watch, 'claude_binary', return_value=None), \
                patch.object(watch.quota_usage_store.Store, 'for_account', return_value=store), \
                patch.object(watch, '_load_registry', return_value=(registry,'')), patch.object(watch.time,'time',return_value=now):
            reading = watch.read_source(args, now)
            watch.terminal_fable(args, reading, 99, watch.Out(sd=str(session)), now, 'fixture')
        return json.loads((session/'fable.json').read_text())['onOpusUntil']
    assert poll(0, 100) == end * 1000
    transcript.write_text(json.dumps({'type':'rate_limit_event','timestamp':start+1,'rate_limit_info':{
        'status':'rejected','rateLimitType':'seven_day_overage_included','resetsAt':end}})+'\n')
    os.utime(transcript, (start+1, start+1))
    assert poll(2, 100, 2) == end * 1000
    assert json.loads((session/'fable.json').read_text())['notifiedWorkers'] == ['worker']
    assert poll(3, 0, 2) == end * 1000
    # The guard sees only the current sign-in. Reopen from disk on each poll.
    store = second
    store.verified = False
    assert poll(4, 5) == end * 1000, "a cached identity cannot change the sign-in"
    store.verified = True
    assert poll(4, 5) is None, "the first account blocked the second"
    assert poll(5, 8) is None
    store = first
    assert poll(6, 99) == end * 1000, "the first switch was lost"
    assert json.loads((session/'fable.json').read_text())['notifiedWorkers'] == ['worker']
    store.verified = False
    assert poll(7, 0) == end * 1000
    store.verified = True
    store = second
    assert poll(8, 100) == (end + 3600) * 1000
    store = first
    assert poll(9, None) == end * 1000
    store = second
    assert poll(10, None) == (end + 3600) * 1000
    store = first
    assert poll(60, 0) is None
    assert poll(61, 0, 1) is None
    assert poll(3180, 13) is None
    events = [json.loads(line)['kind'] for line in (session/'events.jsonl').read_text().splitlines()]
    assert events == ['FABLE-OPUS','FABLE-WORKER','FABLE-OPUS','FABLE-READY'], events
    store = second
    assert poll(3180, 99) == (end + 3600) * 1000
    store = first
    with contextlib.redirect_stdout(io.StringIO()) as log, patch.object(watch.subprocess, 'run', side_effect=OSError):
        assert poll(3180, None) is None
    assert 'could not read the core decision' in log.getvalue()
    # The same worker can later encounter a new refusal.
    transcript.write_text(json.dumps({'type':'rate_limit_event','timestamp':start+3181,'rate_limit_info':{
        'status':'rejected','rateLimitType':'seven_day_overage_included','resetsAt':end}})+'\n')
    os.utime(transcript, (start+3181, start+3181))
    assert poll(3182, 13, 2) == end * 1000
    # A second watcher can see the saved answer while a provider read is in flight.
    with patch.dict(os.environ, {'QUOTA_WATCH_GET_USAGE_SECONDS':'20'}):
        assert poll(3600, 0, 341) == end * 1000, 'a stale shared reading cleared the switch'
        assert poll(3601, 13, 340) is None, 'a current shared reading was ignored'
    (root/'claude-fable-switch.json').write_text(json.dumps({'enabled':False}))
    assert poll(3602, 100) is None
    assert poll(3603, 0) is None
    store = second
    assert poll(3604, 100) is None
    assert not json.loads((session/'fable.json').read_text())['state']['enabled']
    print('  PASS  Fable reset restores worker admission once with account and refusal checks')
print('  PASS  noninteractive approval refusal, no yes flag, no credential read on refusal, live-proof opt-in and headless wrapper that runs no app outside its temporary HOME')
PY
