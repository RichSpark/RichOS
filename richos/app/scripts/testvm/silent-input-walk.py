#!/usr/bin/env python3
"""silent-input-walk.py: the Mac listens to an input without sound while a microphone is connected.

Run by run-walk.py, which holds one guest slot for this run only, boots the guest and removes the clone:

  run-walk.py --bundle ZIP --home EMPTY_DIR --engine ENGINE_TAR --report REPORT -- \\
      silent-input-walk.py --out DIR --expect-sha SHA --wav SPOKEN-48K.wav --model GGML.bin [--model-id ID]

THE QUESTION (a live test of 2026-12-29). A Mac's input was a video capture device without sound
beside a real microphone. RichOS said it could not hear anything, named no input and offered nothing
else, so nobody could tell why. In the guest BlackHole 16ch stands in for the silent device (it is the
Mac's default input and nothing plays into it) and BlackHole 2ch for the microphone. SPOKEN-48K.wav is
played into that one: a question from qa/speech-wav.py with --room-noise and a last pause of 20 s, as
a microphone in a room sounds. Nothing is audible anywhere: the guest has only tart's null speaker,
and run-walk.py refuses this walk --audio (CEO sections 53 and 65).

  identity, runtime, first-run, relaunch, ready   voice-walk.py's
  devices      both BlackHole inputs installed, 16ch made the default input, the grants written
  silent       Talk to Rich pressed: the line names "BlackHole 16ch" and has a button for "BlackHole 2ch"
  switch       that button pressed: RichOS opens the microphone again, the Mac's own default input is
               still BlackHole 16ch, and the spoken sentence becomes a turn
  failed-step  a typed message whose first command fails and whose answer is right: the row over the
               answer counts the commands and nowhere says "failed"
  plugged-in   while that line is up a third input appears ("USB microphone", guest-input.swift): it is
               offered on the line too, and no longer once it is gone
  recorder     (a bundle built with --companion) the RichBrief recorder without a pick names the silent
               input in its warning; with the pick it records the microphone; and when the Mac's input
               changes from the microphone to the silent one in the middle of the call, it names that one
  newest       those changes in the Mac's own sound setting are newer than the pick made in RichOS, so
               with the Mac back on BlackHole 16ch Talk to Rich listens to it and says so again
  panel        a recording started from Settings on that silent input: RichBrief's recording panel says
               which microphone gives no sound while the recording still runs. It stays unfolded
"""
import argparse
import importlib.util
import json
from pathlib import Path
import shlex
import sys
import time

HERE = Path(__file__).resolve().parent
sys.path.insert(0, str(HERE))
from relaunch import guest, relaunch  # noqa: E402


def module(name):
    spec = importlib.util.spec_from_file_location(name.replace('-', '_'), HERE / (name + '.py'))
    loaded = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(loaded)
    return loaded


voice_walk = module('voice-walk')
StepFailed, command = voice_walk.StepFailed, voice_walk.command
LAB = module('meeting-walk').LAB
LABDIR = '/Users/admin/lab'
SILENT, MICROPHONE = 'BlackHole 16ch', 'BlackHole 2ch'
STEPS = ['identity', 'runtime', 'first-run', 'devices', 'relaunch', 'ready', 'silent', 'plugged-in',
         'switch', 'failed-step', 'recorder', 'newest', 'panel']
QUESTION = ('Run these three shell commands one after another, each as its own command, even when one fails: '
            '`cat no-such-list.txt`, then `echo 6 times 7`, then `expr 6 \\* 7`. '
            'Then answer in one sentence: what is 6 times 7?')


class Walk(voice_walk.VoiceWalk):
    def devices(self):
        guest(self.vm, 'mkdir -p ' + LABDIR)
        packages = ('BlackHole2ch-0.6.1.pkg', 'BlackHole16ch-0.6.1.pkg')
        for item in (*(LAB / p for p in packages), LAB / 'bin/mac-audio-lab', self.a.wav):
            command([HERE / 'guest.sh', self.vm, '--push', item, LABDIR + '/'], 180)
        for package in packages:
            guest(self.vm, f'sudo -n installer -pkg {LABDIR}/{package} -target /', 180)
        guest(self.vm, 'sudo -n killall coreaudiod; sleep 4; true')
        guest(self.vm, f'chmod +x {LABDIR}/mac-audio-lab && {LABDIR}/mac-audio-lab default-input "{SILENT}"')
        models = self.home + '/.config/richos/models'
        guest(self.vm, 'mkdir -p ' + shlex.quote(models))
        command([HERE / 'guest.sh', self.vm, '--push', self.a.model, f'{models}/ggml-{self.a.model_id}.bin'], 900)
        # Decoded once here: the guest's first run compiles the decoder's Metal shaders (over 30 s on a
        # busy host, 2026-12-29), and the app gives its own first load 30 s.
        guest(self.vm, f'afconvert -f WAVE -d LEI16@16000 -c 1 {LABDIR}/{self.a.wav.name} {LABDIR}/16k.wav && '
                       f'{shlex.quote(self.engine)}/runtime/bin/whisper-cli -m {shlex.quote(models)}/ggml-{self.a.model_id}.bin '
                       f'-f {LABDIR}/16k.wav >/dev/null 2>&1', 300)
        user = '"$HOME/Library/Application Support/com.apple.TCC/TCC.db"'
        system = '"/Library/Application Support/com.apple.TCC/TCC.db"'
        for database, service, client, kind in (
                (user, 'kTCCServiceAudioCapture', 'com.richos.app', 0),
                (system, 'kTCCServiceAudioCapture', 'com.richos.app', 0),
                (user, 'kTCCServiceMicrophone', '/usr/libexec/sshd-keygen-wrapper', 1),
                (user, 'kTCCServiceAudioCapture', '/usr/libexec/sshd-keygen-wrapper', 1),
                (system, 'kTCCServiceAudioCapture', '/usr/libexec/sshd-keygen-wrapper', 1)):
            guest(self.vm, f'sudo -n sqlite3 {database} ' + shlex.quote(
                'INSERT OR REPLACE INTO access (service, client, client_type, auth_value, auth_reason, auth_version, '
                'indirect_object_identifier_type, indirect_object_identifier, flags, last_modified) VALUES '
                f"('{service}', '{client}', {kind}, 2, 2, 1, 0, 'UNUSED', 0, strftime('%s','now'));"))
        return {'microphone_grant': self.grant_microphone(), 'default_input': self.default_input()}

    def default_input(self):
        """The Mac's own default input, by name."""
        listed = json.loads(guest(self.vm, 'system_profiler -json SPAudioDataType', 60))['SPAudioDataType']
        names = [d['_name'] for group in listed for d in group.get('_items', [])
                 if d.get('coreaudio_default_audio_input_device')]
        if names != [SILENT]:
            raise StepFailed(f'the default input is {names}, not {SILENT}')
        return names[0]

    def relaunch(self):
        launched = relaunch(self.vm, environment={'RICHOS_VOICE_WHISPER_MODEL_ID': self.a.model_id})
        self.log = launched['log']
        self.window_up(seconds=90)
        return launched

    def play(self):
        guest(self.vm, f'nohup {LABDIR}/mac-audio-lab play {LABDIR}/{self.a.wav.name} --device "{MICROPHONE}" '
                       f'>{LABDIR}/play.log 2>&1 </dev/null &')

    def silent(self):
        # Talk waits for the speech decoder's first load, which a busy host stretches past talk()'s 30 s.
        end = time.monotonic() + 120
        while 'speech decoder initialized' not in guest(self.vm, 'cat ' + shlex.quote(self.log)):
            if time.monotonic() > end:
                raise StepFailed('the speech decoder did not load within 120 s')
            time.sleep(1)
        talk = self.talk()
        self.wait_for('use ' + MICROPHONE, seconds=30)
        self.shot('the-silent-input-is-named.png')
        tree = command([HERE / 'ax.sh', self.vm, 'tree'], 60)
        line = f"I can't hear anything from {SILENT}. Check it isn't muted, then try again."
        if line not in tree:
            (self.out / 'silent.tree').write_text(tree)
            raise StepFailed('the line does not name the input: ' + line)
        return {'talk': talk, 'line': line}

    def plugged_in(self):
        command([HERE / 'guest.sh', self.vm, '--push', HERE / 'guest-input.swift', LABDIR + '/'], 60)
        guest(self.vm, f'cd {LABDIR} && swiftc -O guest-input.swift -o guest-input', 300)
        guest(self.vm, f'nohup {LABDIR}/guest-input "USB microphone" BlackHole2ch_UID >{LABDIR}/usb.log 2>&1 </dev/null & echo $! >{LABDIR}/usb.pid')
        self.wait_for('use USB microphone', seconds=30)
        self.shot('a-microphone-plugged-in-later-is-offered.png')
        guest(self.vm, f'kill -TERM $(cat {LABDIR}/usb.pid)')
        end = time.monotonic() + 30
        while self.present('use USB microphone'):
            if time.monotonic() > end:
                raise StepFailed('the unplugged microphone is still offered')
            time.sleep(1)
        return {'still_offered': self.present('use ' + MICROPHONE)}

    def switch(self):
        self.press('use ' + MICROPHONE)
        end = time.monotonic() + 30
        while guest(self.vm, 'grep -c "voice session OPEN" ' + shlex.quote(self.log) + ' || true') != '2':
            if time.monotonic() > end:
                raise StepFailed('RichOS did not open the microphone again within 30 s')
            time.sleep(0.5)
        self.play()
        self.shot('listening-to-the-other-input.png')
        end = time.monotonic() + self.a.within
        while not self.spoken_rows():
            if time.monotonic() > end:
                self.shot('switch-failed.png')
                raise StepFailed('the sentence played into the other input never became a turn')
            time.sleep(2)
        self.shot('the-next-try-hears.png')
        return {'transcript': self.spoken_rows()[0]['text'], 'the_macs_default_input': self.default_input(),
                'pick': guest(self.vm, 'cat ' + shlex.quote(self.data + '/microphone.json'))}

    def ledger(self):
        text = guest(self.vm, 'cat ' + shlex.quote(self.data + '/conversation-ledger.jsonl'), 60)
        return [json.loads(row) for row in text.splitlines() if row.strip()]

    def failed_step(self):
        ended = ('TurnCompleted', 'TurnInterrupted', 'TurnStopped')
        spoken = self.spoken_rows()[0]['turn_id']
        end = time.monotonic() + self.a.within
        while not any(r['event'] in ended and r.get('turn_id') == spoken for r in self.ledger()):
            if time.monotonic() > end:
                raise StepFailed('the spoken turn never ended')
            time.sleep(2)
        self.press_by_id('talk-toggle')
        self.type_into(QUESTION, '--role', 'AXTextArea', '--title', 'Message to Rich')
        self.press('Send')
        done, turn, rows = None, None, []
        end = time.monotonic() + self.a.within
        while not done:
            if time.monotonic() > end:
                self.shot('no-answer.png')
                raise StepFailed('the typed message got no finished turn')
            time.sleep(2)
            rows = self.ledger()
            turn = next((r['turn_id'] for r in rows
                         if r['event'] == 'PromptReceived' and 'no-such-list' in (r.get('text') or '')), None)
            done = next((r for r in rows if turn and r.get('turn_id') == turn and r['event'] in ended), None)
        answer = ''.join(r.get('text') or '' for r in rows if r['event'] == 'AssistantDelta' and r.get('turn_id') == turn)
        machinery = guest(self.vm, 'cat ' + shlex.quote(self.data) + '/machinery/*/*.jsonl | grep -F ' + shlex.quote(turn), 60)
        (self.out / 'machinery.jsonl').write_text(machinery)
        failures = sum('"status":"failed"' in line.replace(' ', '') for line in machinery.splitlines())
        if not failures:
            raise StepFailed('the premise is missing: no command of this turn failed')
        time.sleep(1)
        self.shot('answer.png')
        if self.present('Show what Rich did'):
            self.press('Show what Rich did')
            time.sleep(1)
        self.shot('no-failed-over-a-right-answer.png')
        tree = command([HERE / 'ax.sh', self.vm, 'tree'], 60)
        (self.out / 'failed-step.tree').write_text(tree)
        if 'commands' not in tree or '42' not in answer:
            raise StepFailed(f'no row of commands or no right answer on screen: {answer!r}')
        # The row's own word. The answer may well say that the first command failed.
        if "value='failed'" in tree:
            raise StepFailed('the row says failed over a right answer')
        return {'ended': done['event'], 'answer': answer, 'failed_steps_recorded': failures}

    def recorder(self):
        pick = json.loads(guest(self.vm, 'cat ' + shlex.quote(self.data + '/microphone.json')))
        self.facts['pick_before'] = pick
        companion = shlex.quote(guest(self.vm, 'ls ' + shlex.quote(self.payload) + '/*.app/Contents/MacOS/richos-companion'))
        found = {}

        def health(zone):
            rows = guest(self.vm, f'cat {zone}/*/health.ndjson')
            return max((json.loads(line).get('micRms') or 0 for line in rows.splitlines() if line.strip()), default=0)

        picked = f' --microphone {shlex.quote(pick["input"])} --instead-of {shlex.quote(pick["insteadOf"])}'
        for name, extra in (('default', ''), ('picked', picked)):
            zone = f'{LABDIR}/{name}'
            guest(self.vm, f'mkdir -p {zone}; nohup {companion} capture --json --zone {zone}{extra} '
                           f'>{zone}.out 2>{zone}.err </dev/null & echo $! >{zone}.pid')
            time.sleep(3)
            self.play()
            time.sleep(12)
            guest(self.vm, f'kill -INT $(cat {zone}.pid); sleep 3; true')
            said = guest(self.vm, f'cat {zone}.out {zone}.err')
            found[name] = {'said': said.splitlines(), 'loudest_microphone_second': health(zone)}
        zone = f'{LABDIR}/changed'
        guest(self.vm, f'{LABDIR}/mac-audio-lab default-input "{MICROPHONE}"')
        guest(self.vm, f'mkdir -p {zone}; nohup {companion} capture --json --zone {zone} '
                       f'>{zone}.out 2>{zone}.err </dev/null & echo $! >{zone}.pid')
        time.sleep(2)
        self.play()
        time.sleep(5)
        guest(self.vm, f'{LABDIR}/mac-audio-lab default-input "{SILENT}"')
        time.sleep(15)
        guest(self.vm, f'kill -INT $(cat {zone}.pid); sleep 3; true')
        found['changed'] = {'said': guest(self.vm, f'cat {zone}.out {zone}.err').splitlines(),
                            'loudest_microphone_second': health(zone)}
        (self.out / 'recorder.json').write_text(json.dumps(found, indent=2) + '\n')
        if not any(f'The microphone ({SILENT}) is giving RichOS only silence' in line for line in found['default']['said']):
            raise StepFailed('the recorder does not name the silent input')
        if found['picked']['loudest_microphone_second'] <= 0.01:
            raise StepFailed('the recorder did not record the picked input')
        if found['changed']['loudest_microphone_second'] <= 0.01 or not any(
                f'The microphone ({SILENT}) is giving RichOS only silence' in line for line in found['changed']['said']):
            raise StepFailed('the recorder does not name the silent input it changed to')
        return found

    def newest(self):
        left = guest(self.vm, 'cat ' + shlex.quote(self.data + '/microphone.json') + ' 2>/dev/null || true')
        if left:
            raise StepFailed('the older pick is kept: ' + left)
        self.talk()
        self.wait_for('use ' + MICROPHONE, seconds=30)
        self.shot('the-macs-newer-choice-wins.png')
        return {'the_macs_default_input': self.default_input()}

    def says(self, words):
        try:
            return bool(self.ax('find', '--value', words, '--contains', '--first'))
        except StepFailed as exc:
            if not voice_walk.axwait.not_yet(exc, 'find'):
                raise
            return False

    def panel(self):
        self.press_by_id('talk-toggle')
        self.press_by_id('set-btn')
        end = time.monotonic() + 30
        while not self.by_id('mn-start'):
            if time.monotonic() > end:
                raise StepFailed('Settings has no Start meeting notes row')
            time.sleep(1)
        self.press_by_id('mn-start')
        end = time.monotonic() + 60
        while not self.says(f'The microphone ({SILENT}) is giving RichOS only silence'):
            if time.monotonic() > end:
                self.shot('panel-says-nothing.png')
                raise StepFailed('the recording panel does not name the silent microphone: ' + guest(
                    self.vm, 'grep "meeting notes" ' + shlex.quote(self.log) + ' | tail -20 || true'))
            time.sleep(1)
        self.press('OK')  # the first recording's own line, which keeps the panel open as well
        time.sleep(8)  # it folds after five seconds when nothing is wrong
        self.shot('the-recording-panel-names-the-silent-microphone.png')
        return {'log': guest(self.vm, 'grep "meeting notes: capture" ' + shlex.quote(self.log) + ' | tail -5').splitlines()}


def main():
    p = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    p.add_argument('vm')
    p.add_argument('--out', type=Path, required=True)
    p.add_argument('--expect-sha', required=True, help='the commit the bundle under test was built from')
    p.add_argument('--wav', type=Path, required=True, help='a short spoken sample, 48 kHz (qa/speech-wav.py --room-noise -55)')
    p.add_argument('--model', type=Path, required=True, help='the GGML weights to copy in, matching --model-id')
    p.add_argument('--model-id', default='small.en')
    p.add_argument('--within', type=float, default=180, help='seconds for one turn')
    p.add_argument('--steps', default=','.join(STEPS))
    a = p.parse_args()
    steps = a.steps.split(',')
    if set(steps) - set(STEPS):
        p.error('unknown step(s): ' + ', '.join(sorted(set(steps) - set(STEPS))))
    walk, report = Walk(a), []
    for step in steps:
        row = {'step': step, 'outcome': 'PASS'}
        try:
            row['evidence'] = getattr(walk, step.replace('-', '_'))()
        except Exception as exc:  # whatever it is, it is this step's failure and the walk ends
            row.update(outcome='FAIL', detail=f'{type(exc).__name__}: {exc}')
            (a.out / 'app.log').write_text(guest(a.vm, 'cat ' + shlex.quote(walk.log)))
        report.append(row)
        (a.out / 'report.json').write_text(json.dumps(report, indent=2) + '\n')
        print(f"{step}: {row['outcome']}" + (f": {row['detail']}" if 'detail' in row else ''), flush=True)
        if row['outcome'] == 'FAIL':
            return 1
    return 0


if __name__ == '__main__':
    sys.exit(main())
