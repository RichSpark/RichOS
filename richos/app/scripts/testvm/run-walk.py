#!/usr/bin/env python3
"""Hold one test VM guest slot through guest boot, a scenario command and guest cleanup.

The command after -- receives the owned VM name as its first argument. Example:
run-walk.py --bundle BUNDLE --home FIXTURE --engine ENGINE --tailnet -- delta-walk.py --out OUT ...
With --no-app instead of --bundle the guest is booted ready and nothing is launched, for a
command that launches what it tests itself (run-suite.sh runs gui-boot.test.sh that way).

CEO ruling §77: a walk is a test run, admitted by the CPU rule; it does not take
the nightly release.lock. The guest is a shared resource with TWO slots (slots.py):
this walk holds one of them for exactly its own run, boot to cleanup, and releases it
the instant the run ends (the CEO, 2026-09-27: no slot is ever held between runs,
across a job, a build or a debugging session). Hand-driven steps are a script run
here as the command, not a guest kept up while somebody thinks.

--wait SECONDS waits for a free slot and retries the CPU and memory admission for at most
SECONDS in total (slots.py). The default, 0, refuses at once, as before. Wrapping this in
`reserve.py --wait` does not help on a busy Mac: this script samples again as soon as the
outer one admits, and that second single sample decides the run (2026-09-24: outer
admitted, inner refused at 86.3%, exit 75).
"""
import argparse
import importlib.util
import json
import os
from pathlib import Path
import signal
import shlex
import shutil
import time
import subprocess
import sys
import uuid
from slots import guest_ram_mb, guest_slot
from relaunch import guest
import richmeet_end

sys.dont_write_bytecode = True
sys.path.insert(0, str(Path(__file__).resolve().parents[3] / 'engine/scripts/lib'))
import proc_tree

HERE=Path(__file__).resolve().parent

# Commands that are refused here, before a slot or a boot, with the way forward.
RETIRED={'hold-walk.py':'hold-walk.py is retired (the CEO, 2026-09-27): a guest is never held for hand-driven '
         'steps, thinking or debugging. Put the steps in a script that takes the VM name as its first '
         'argument (ax.sh, shot.sh, guest.sh against "$1") and pass that script here as the command: the '
         'guest exists for exactly that run, and the slot is free again the moment it ends.'}


# Scenarios whose proof IS the phone path: only these get the tailnet join.
PHONE_WALKS={'delta-walk.py'}
# NO GUEST'S SOUND REACHES THIS MAC UNLESS ITS CALLER ASKS BY NAME, --audio (the CEO, 2026-11-15:
# "I've heard the start sound well over 40 times now"). Without it the guest has only tart's null
# speaker, which plays nothing (run.sh). These walks start voice in the guest (they press the talk
# control, #talk-toggle), and voice needs an output device to start (richos-voice playout.rs,
# VoiceStartError::Playout(NoOutputDevice)): each is refused without --audio, and run.sh mutes
# the passthrough it then gets before anything launches.
VOICE_WALKS={'voice-walk.py','garbage-walk.py','setup-walk.py'}
# The call walks install their own virtual devices in a guest with only the null speaker
# (BlackHole, the Mac call lab): never the host passthrough, so --audio is refused to them.
CALL_WALKS={'silent-input-walk.py','richmeet-mute-walk.py','meeting-walk.py','richbrief-walk.py','meeting-panel-looks-walk.py','richbrief-finish-walk.py'}


def boot_argv(vm,bundle,home,engine,tailnet,new_user=False,audio=False):
    """run.sh's command line. The tailnet join is the phone path's and nothing else's: a
    walk that never touches the phone must not fail because a network join failed (run.sh
    exits 1 on a failed join), so --no-tailnet is the default and --tailnet opts in.
    No bundle (None) boots the guest with nothing launched: run.sh --no-app."""
    app=['--bundle',bundle] if bundle else ['--no-app']
    argv=[str(HERE/'run.sh'),'--vm',vm,*app,'--home',home,'--engine',engine]
    if not tailnet:argv.append('--no-tailnet')
    # No host passthrough unless asked for (run.sh's default: tart's null speaker only); the
    # passthrough reaches this Mac's speakers and microphone. Asked for, run.sh mutes it first.
    if audio:argv.append('--audio')
    # A first run as a new user has it: HOME only, no harness login, claude path or engine (run.sh).
    if new_user:argv.append('--new-user')
    return argv


def meeting_left(vm,key_file):
    """The sentence that says a RichMeet meeting of this run may still be up and where its key is. Without a
    saved key the stopped VM holds the only one, so it is renamed out of the clones reap.sh deletes."""
    if key_file:where='the key that cancels it is in '+key_file+' (the owner alone can read it)'
    else:
        kept='meeting-key-'+vm
        done=subprocess.run(['bash','-c','. "$1/lib.sh" && "$TART_BIN" rename "$2" "$3"','-',str(HERE),vm,kept],capture_output=True,text=True,timeout=60)
        where='its key could not be saved, so the stopped VM is kept as '+(kept if done.returncode==0 else vm+' (not renamed: reap.sh --apply would delete it)')
    return 'a RichMeet meeting of this run may still be up; '+where+'. Cancel it, then remove what was kept.'


def main():
    p=argparse.ArgumentParser(description=__doc__)
    p.add_argument('--bundle');p.add_argument('--home',required=True);p.add_argument('--engine',required=True)
    p.add_argument('--no-app',action='store_true',
                   help='boot the guest ready with no app launched (run.sh --no-app), for a command that '
                        'launches what it tests itself (run-suite.sh); give this or --bundle')
    p.add_argument('--previous-bundle',type=Path,help='published previous zip or app to stage for rollback')
    p.add_argument('--report',type=Path,required=True,help='whole-run boot/scenario/cleanup timing report outside scratch')
    p.add_argument('--state-dir',type=Path,default=Path.home()/'.richos-nightly',
                   help='accepted so older command lines parse; a walk no longer takes release.lock (CEO ruling §77)')
    p.add_argument('--wait',type=float,default=0,metavar='SECONDS',
                   help='wait for a free guest slot and CPU/memory admission for at most SECONDS (default 0: refuse at once)')
    p.add_argument('--tailnet',action='store_true',
                   help='join the phone network in the guest (only a walk that pairs a phone needs it; default: no join)')
    p.add_argument('--audio',action='store_true',
                   help="pass the guest's sound through to this Mac (run.sh --audio), for a walk that starts voice; "
                        'run.sh mutes its output before anything launches. Without it the guest has only tart\'s null '
                        "speaker: nothing reaches this Mac's microphone or speakers")
    p.add_argument('--no-audio',action='store_true',
                   help='accepted so older command lines parse: no host passthrough is the default')
    p.add_argument('--no-login',action='store_true',
                   help='skip host login checks and both account copies for a disposable --no-app stand-in walk')
    p.add_argument('--api-only',metavar='SOURCE',help='skip both plan logins. Use probe for a deliberately invalid key, pipe for a single credential over stdin at the ready signal or an absolute path to an approved key supplier (stdout pipe only)')
    p.add_argument('--new-user',action='store_true',
                   help='launch the app as a new user does: HOME only, no harness claude path, login or engine '
                        '(run.sh --new-user; new-user-walk.py)')
    p.add_argument('command',nargs=argparse.REMAINDER)
    a=p.parse_args();command=a.command[1:] if a.command[:1]==['--'] else a.command
    if a.no_login and (not a.no_app or a.api_only is not None or a.tailnet or a.new_user):
        p.error('--no-login is only for a --no-app stand-in walk without provisioning')
    if not command:p.error('a scenario command is required after --')
    if bool(a.bundle)==a.no_app:p.error('give --bundle <app> or --no-app: exactly one of them')
    retired=RETIRED.get(Path(command[0]).name)
    if retired:p.error(retired)
    if Path(command[0]).name in PHONE_WALKS and not a.tailnet:p.error(Path(command[0]).name+' pairs a phone: pass --tailnet')
    if a.audio and a.no_audio:p.error('--audio and --no-audio contradict each other: say which one')
    if Path(command[0]).name in VOICE_WALKS and not a.audio:
        p.error(Path(command[0]).name+' starts voice, which needs an output device in the guest: pass --audio '
                '(run.sh mutes it before anything launches)')
    update_call=(Path(command[0]).name=='nightly-update-walk.py' and
                 any(arg.split('=',1)[0]=='--richmeet-call' for arg in command[1:]))
    if (Path(command[0]).name in CALL_WALKS or update_call) and a.audio:
        p.error(Path(command[0]).name+' runs a call on its own virtual devices: never --audio, which passes the '
                "guest's sound through to this Mac")
    # Before a slot is taken and a guest is booted: a command that cannot start would
    # spend a boot and a slot to find that out.
    if shutil.which(command[0]) is None:p.error('the scenario command is not an executable file: '+command[0])
    # A step list is checked with steps-walk.py's own validator before a slot or a boot too: an empty
    # or malformed plan would otherwise cost a whole guest to end in a successful nothing (R37).
    if Path(command[0]).name=='steps-walk.py':
        plan=next((command[i+1] for i,w in enumerate(command[:-1]) if w=='--steps'),None) or next((w.split('=',1)[1] for w in command if w.startswith('--steps=')),None)
        if plan is None:p.error('steps-walk.py needs --steps FILE')
        spec=importlib.util.spec_from_file_location('steps_walk_validator',HERE/'steps-walk.py')
        validator=importlib.util.module_from_spec(spec);spec.loader.exec_module(validator)
        bad=validator.plan_problems(plan)
        if bad:p.error('the step list is refused before any guest is booted: '+'; '.join(bad))
    # The same for conversation-walk.py's conversation file: a bad one would cost a boot and a first setup.
    if Path(command[0]).name=='conversation-walk.py':
        plan=next((command[i+1] for i,w in enumerate(command[:-1]) if w=='--conversation'),None) or next((w.split('=',1)[1] for w in command if w.startswith('--conversation=')),None)
        if plan is None:p.error('conversation-walk.py needs --conversation FILE')
        spec=importlib.util.spec_from_file_location('conversation_walk_validator',HERE/'conversation-walk.py')
        validator=importlib.util.module_from_spec(spec);spec.loader.exec_module(validator)
        bad=validator.plan_problems(plan)
        if bad:p.error('the conversation is refused before any guest is booted: '+'; '.join(bad))
    vm='walk-'+uuid.uuid4().hex[:12]
    root=Path(os.environ.get('TESTVM_ROOT',str(Path.home()/'.richos-testvm')))
    state=root/'run'/vm
    def interrupted(signum,frame):raise KeyboardInterrupt('interrupted by signal '+str(signum))
    for sig in (signal.SIGTERM,signal.SIGHUP):signal.signal(sig,interrupted)
    with guest_slot(root=root,wait_seconds=a.wait,purpose='run-walk '+vm+' '+Path(command[0]).name) as slot:
        if state.exists():raise RuntimeError('owned VM name already exists')
        child=None;began=time.monotonic();result={'vm':vm,'load':os.getloadavg()[0],'outcome':'harness failure','reservation':str(slot.resolve()),'resources':{'TESTVM_CPU':os.environ.get('TESTVM_CPU','4'),'TESTVM_RAM_MB':str(guest_ram_mb()),'TESTVM_DISPLAY':os.environ.get('TESTVM_DISPLAY','1680x1050')}}
        scope=uuid.uuid4().hex
        env=dict(os.environ)
        env[proc_tree.SCOPE_ENV]=env.get(proc_tree.SCOPE_ENV,'')+':'+scope
        tracker=proc_tree.TrackedTree(os.getpid(),scope)
        try:
            # Give each subprocess a group so interruption cannot strand the SSH
            # command. stop.sh subsequently reaps the captured VM process.
            boot=boot_argv(vm,a.bundle,a.home,a.engine,a.tailnet,a.new_user,a.audio)
            if a.no_login:boot.append('--no-login')
            if a.api_only is not None:boot.extend(['--api-only',a.api_only])
            active_scope=uuid.uuid4().hex
            child=subprocess.Popen(boot,start_new_session=True,
                                   env={**env,proc_tree.SCOPE_ENV:env[proc_tree.SCOPE_ENV]+':'+active_scope})
            tracker.refresh(tags=True)
            # Leave the full boot allowance in place around a human-approved supplier.
            rc=child.wait(timeout=480 + (600 if a.api_only not in (None,'probe') else 0))
            result['boot_seconds']=time.monotonic()-began
            if rc:return rc
            if a.previous_bundle:
                payload=(state/'payload').read_text().strip();target=payload+'/previous'
                guest(vm,'mkdir -p '+shlex.quote(target))
                subprocess.run([str(HERE/'guest.sh'),vm,'--push',str(a.previous_bundle),target+'/'],check=True,timeout=120)
                if a.previous_bundle.suffix=='.zip':
                    guest(vm,'ditto -x -k '+shlex.quote(target+'/'+a.previous_bundle.name)+' '+shlex.quote(target),120)
                apps=guest(vm,'find '+shlex.quote(target)+' -maxdepth 2 -name "*.app" -type d -print').splitlines()
                if len(apps)!=1:raise RuntimeError('previous bundle must contain exactly one app')
                command += ['--previous-app',apps[0]]
            scenario_start=time.monotonic()
            active_scope=uuid.uuid4().hex
            # The scenario's --out can be disposable. Keep diagnostic ledgers
            # alongside this run's durable report, outside the guest payload.
            if Path(command[0]).name in ('conversation-walk.py', 'nightly-update-walk.py'):
                env['RICHOS_WALK_REPORT'] = str(a.report.absolute())
            child=subprocess.Popen([command[0],vm,*command[1:]],start_new_session=True,
                                   env={**env,proc_tree.SCOPE_ENV:env[proc_tree.SCOPE_ENV]+':'+active_scope})
            tracker.refresh(tags=True)
            rc=child.wait();result['scenario_seconds']=time.monotonic()-scenario_start
            result.pop('outcome',None)
            result.update(execution='completed',scenario_exit=rc)
            return rc
        finally:
            cleanup_start=time.monotonic();owed=None
            # Block repeated interruptions while the owned clone is being removed.
            for sig in (signal.SIGINT,signal.SIGTERM,signal.SIGHUP):signal.signal(sig,signal.SIG_IGN)
            try:
                try:
                    # An interrupted command must stop before it can race guest deletion.
                    # Its separate scope leaves a completed boot's VM available for graceful stop.
                    if child and child.poll() is None:
                        try:
                            active_tree=proc_tree.TrackedTree(child.pid,active_scope)
                        except RuntimeError:
                            if child.poll() is None:raise
                        else:
                            # 600 s and not the default 8: a RichMeet walk cancels its meetings on
                            # SIGTERM and saves the key when it cannot (richmeet_end.settle).
                            # A command that ends at once, as most do, is not waited for.
                            left=proc_tree.finish_scope(child,active_tree,grace=600)
                            if left:raise RuntimeError('active walk command remains: '+str(left))
                    if state.exists():
                        owed=richmeet_end.owed(vm)
                        # restore_signals=False: stop.sh inherits this process's ignored SIGPIPE (and the
                        # interruptions ignored above), so a caller that died and took this script's
                        # stderr pipe with it cannot kill the cleanup halfway (2026-09-27: two clones
                        # were left stopped but undeleted exactly that way).
                        subprocess.run([str(HERE/'stop.sh'),vm,*(['--keep-vm'] if owed=='' else [])],check=True,timeout=120,restore_signals=False)
                        if state.exists():raise RuntimeError('VM state remains after cleanup: '+str(state))
                finally:
                    # Preserve graceful guest shutdown before ending boot-owned helpers.
                    # The host tree is still ended if stop.sh fails; the slot stays held.
                    left=proc_tree.finish_scope(child,tracker) if child else []
                    if left:raise RuntimeError('walk cleanup left owned processes: '+str(left))
                if owed is not None:raise RuntimeError(meeting_left(vm,owed))
                result['cleanup_complete']=True
            except Exception as exc:
                result.update(cleanup_complete=False,cleanup_error=str(exc))
                raise
            finally:
                result.update(cleanup_seconds=time.monotonic()-cleanup_start,elapsed_seconds=time.monotonic()-began)
                a.report.parent.mkdir(parents=True,exist_ok=True)
                a.report.write_text(json.dumps(result,indent=2)+'\n')



if __name__=='__main__':
    try:sys.exit(main())
    except BlockingIOError as exc:print(str(exc),file=sys.stderr);sys.exit(75)
    except (Exception,KeyboardInterrupt) as exc:print(str(exc),file=sys.stderr);sys.exit(2)
