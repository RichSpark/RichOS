#!/usr/bin/env python3
"""richscribe-ui-walk.py — the RichScribe and SwearMeter screens a user touches, on the packaged app, in the guest.

Run by run-walk.py, which holds one guest slot for this run only, boots the guest and removes the clone:

  run-walk.py --bundle ZIP --home COMPANY_HOME --engine ENGINE --report REPORT -- \\
      richscribe-ui-walk.py --out DIR --expect-sha SHA --wav SPOKEN.wav --model SMALL.bin \\
          --post-key POST_KEY --key-probe KEY_PROBE [--steps a,b,c]

COMPANY_HOME is a `gui_boot_machine` home (one registered company, Northwind Traders), because the
vocabulary editor saves words only for a registered company.

WHY IT EXISTS. dictation-bar-walk.py, phase-a-walk.py, completion-native-walk.py and
writing-native-walk.py walk the dictation itself; none of them presses the recording bar's Finish,
reads the "Sent to ..." result, saves a word in the vocabulary editor, collects through RichDoctor's
own support adapter or turns SwearMeter on. Nightly 89's brief names each of those.

No sound is played anywhere (CEO §53): the sample is a file put through the capture path by
RICHOS_VOICE_INPUT_WAV. Never on the host's screen (CEO §65).

  identity, stage, relaunch, settle   (dictation-walk.py / dictation-bar-walk.py)
  bar-finish    F1, then the bar's own Finish button: the words land in TextEdit
  bar-cancel    F1, then the bar's Cancel button: nothing lands, the bar is gone, and the next
                dictation still works
  browser-sent  a dictation into a Chromium browser, whose text box cannot be read back: the
                result reads "Sent to Google Chrome" (frames, OCR)
  doctor        after a dictation, RichDoctor's own `--support-adapter` (the two read-only tools the
                signed-in Claude is given) is asked for the `richscribe` category: it answers with
                the dictation timing records and none of the spoken words
  swearmeter    off by default; on shows the count in settings and on the home screen at once; the
                retention (history removal) line stays fully inside the panel; off hides both
  vocabulary    Settings, RichScribe: choose the company, add a spelling, Save; it is listed and
                survives closing and reopening the sheet
  preview       Settings, RichScribe, More options: Live preview off by default, switched on, kept
  cleanup-switch     More options: Clean up automatically off by default, on and off by its switch;
                     Learn spelling corrections shown only while it is on
  writing-switch     More options: Allow writing assistance with Claude off by default; pressing it
                     shows the privacy notice Clean up and Rewrite show, Not now leaves it off,
                     Continue turns it on, and pressing it again turns it off (CEO, 2026-12-04)
  cleanup-dictation  with cleanup on, --cleanup-wav (a filler, a false start, "no, make that 25") lands
                     tidied with only the corrected value
  cleaned-lines      with cleanup on, --lines-wav (an ordinary spoken list, no correction) lands in
                     TextEdit and then in an Apple Mail draft (mail-account.sh: an account that reaches
                     nothing and sends nothing) cleaned, with its line breaks: TextEdit's text holds a
                     newline, the draft's body shows two or more lines (read from Mail's accessibility
                     tree and pictured), no filler word in either
  original      RichScribe's menu, Original before edits…, shows the unedited words; Option-F1 at the
                unchanged insertion puts them back
  learning      Learn spelling corrections on; --name-wav dictated three times into one document, the
                name corrected the same way after the first two: listed as Learned; Forget removes it
  personal      in a home with no company: a personal spelling (heard as the guest model's own decode
                of --personal-wav) saved and used in a dictation
Exit 0 when every step passes.
"""
import argparse
import importlib.util
import json
from pathlib import Path
import re
import shlex
import subprocess
import sys
import time

sys.dont_write_bytecode = True


# The spelling the learning step corrects the dictated name to (see learning()).
LEARNED = 'Catharine'


def main():
    p = argparse.ArgumentParser(description=__doc__)
    p.add_argument('vm')
    p.add_argument('--out', type=Path, required=True)
    p.add_argument('--expect-sha', required=True)
    p.add_argument('--wav', type=Path, required=True)
    p.add_argument('--model', type=Path, required=True)
    p.add_argument('--post-key', type=Path, required=True)
    p.add_argument('--key-probe', type=Path, required=True)
    p.add_argument('--steps', default='identity,stage,relaunch,settle,bar-finish,bar-cancel,browser-sent,doctor,swearmeter,vocabulary,preview')
    p.add_argument('--cleanup-wav', type=Path, help='for cleanup-dictation: a spoken sample with a filler, a false start and a spoken correction')
    p.add_argument('--name-wav', type=Path, help='for learning: a spoken sample naming a person after a cue word ("Please email Catherine ...")')
    p.add_argument('--personal-wav', type=Path, help='for personal: a spoken sample with a name the model mishears, ending "to NAME today"')
    p.add_argument('--lines-wav', type=Path, help='for cleaned-lines: an ordinary spoken list (no spoken correction) that cleanup lays out on separate lines')
    a = p.parse_args()
    a.model_id, a.idle = 'small.en', 0
    a.long_wav = a.silent_wav = a.wav
    a.accurate_model = None
    here = Path(__file__).resolve().parent
    sys.path.insert(0, str(here))
    spec = importlib.util.spec_from_file_location('native_bar', here / 'dictation-bar-walk.py')
    base = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(base)
    guest, StepFailed = base.guest, base.StepFailed
    command = base.command
    adopt = base.dictation_walk.adopt_walk
    import axwait

    class Walk(base.BarWalk):
        # ---- helpers -------------------------------------------------------------------------
        def stage(self):
            result = super().stage()
            command([here / 'guest.sh', self.vm, '--push', here / 'ax.py', self.payload + '/ui-ax.py'], 120)
            result['extra_samples'] = self.stage_samples()
            return result

        def tool_ax(self, mode, title=None, role=None):
            tools = self.tool_pids()
            if len(tools) != 1:
                raise StepFailed('Expected one owned tool, got ' + repr(tools))
            params = {'mode': mode, 'pid': tools[0]['pid'], 'app': '', 'depth': 30, 'max': 1500, 'first': True, 'contains': False}
            if title is not None:
                params['text'] = title
            if role is not None:
                params['role'] = role
            if title == 'Cancel' and role == 'AXButton':
                params['contains'] = True  # the control carries its visible esc hint
            code = 'import runpy; runpy.run_path(' + repr(self.payload + '/ui-ax.py') + ',run_name="__main__",init_globals={"AX_PARAMS_JSON":' + repr(json.dumps(params)) + '})'
            output = guest(self.vm, 'python3 -c ' + shlex.quote(code), 30)
            nodes = [json.loads(line) for line in output.splitlines() if line.startswith('{')]
            errors = [n for n in nodes if n.get('error')]
            absent = mode == 'find' and any(n.get('exhaustive') is True and n.get('matches') == 0 for n in nodes) and all(
                n['error'] == 'notfound' or n['error'] == 'blocked' and 'nothing matched' in n.get('detail', '') for n in errors)
            # A bar that is gone leaves the tool with no window at all: that answer is "absent".
            gone = mode == 'find' and bool(errors) and all(n['error'] == 'nowindow' for n in errors)
            if errors and not absent and not gone:
                raise StepFailed('tool AX read/action failed: ' + repr(nodes))
            return nodes

        def wait_tool_button(self, title, seconds=30):
            end = time.monotonic() + seconds
            while time.monotonic() < end:
                if any(n.get('role') == 'AXButton' for n in self.tool_ax('find', title, 'AXButton')):
                    return True
                time.sleep(.3)
            raise StepFailed('the bar showed no ' + title + ' button within ' + str(seconds) + ' s')

        def tool_button_gone(self, title, seconds=15):
            end = time.monotonic() + seconds
            while time.monotonic() < end:
                if not any(n.get('role') == 'AXButton' for n in self.tool_ax('find', title, 'AXButton')):
                    return True
                time.sleep(.5)
            raise StepFailed('the bar still showed ' + title + ' after ' + str(seconds) + ' s')

        def by_id(self, dom_id):
            try:
                nodes = self.ax('find', '--id', dom_id, '--first')
            except StepFailed as exc:
                if axwait.not_yet(exc, 'find') or 'nowindow' in str(exc):
                    return None
                raise
            nodes = [n for n in nodes if not n.get('meta')]
            return nodes[0] if nodes else None

        def until(self, check, seconds, what):
            end = time.monotonic() + seconds
            while time.monotonic() < end:
                got = check()
                if got:
                    return got
                time.sleep(.7)
            raise StepFailed(what + ' within ' + str(seconds) + ' s')

        def press_title(self, title, role='AXButton'):
            return adopt.Walk.press(self, title, role, None)

        def decline_sheets(self, seconds=30):
            end = time.monotonic() + seconds
            n = 0
            while time.monotonic() < end and n < 3:
                if self.present('Not now'):
                    self.press_title('Not now')
                    n += 1
                    time.sleep(3)
                else:
                    time.sleep(1)
            return n

        def open_settings(self):
            for attempt in range(3):
                try:
                    self.ax('click', '--id', 'set-btn', '--first')
                    self.until(lambda: self.by_id('set-swearmeter') or self.by_id('set-dictation-open'), 20, 'the Settings panel did not open')
                    return
                except StepFailed:
                    if attempt == 2:
                        raise
                    self.decline_sheets(10)

        def close_settings(self):
            try:
                self.osa('tell application "System Events" to key code 53')
            except Exception:
                pass
            time.sleep(1)

        def dictate_into_textedit(self, label, finish):
            """F1, the sample, then `finish`: 'button' presses the bar's Finish, 'key' taps F1 again."""
            self.use_sample(self.spoken)
            self.open_textedit(self.home + '/ui-' + label + '.txt')
            since, before = len(self.dlog_lines()), self.samples_delivered()
            self.press('122')
            self.wait_dlog('listening (', since, 20)
            self.wait_delivered(before)
            if finish == 'button':
                self.wait_tool_button('Finish')
                self.shot(label + '-bar.png')
                self.tool_ax('click', 'Finish', 'AXButton')
            else:
                self.press('122')
            result = self.wait_dlog('dictation: model ', since, 120)
            return since, result

        # ---- steps ---------------------------------------------------------------------------
        def bar_finish(self):
            since, result = self.dictate_into_textedit('finish', 'button')
            if 'pasted' not in result or 'delivery=added' not in result:
                raise StepFailed('Finish did not add the words: ' + result)
            model = re.search(r'dictation: model (\S+),', result).group(1)
            self.expect_words(self.textedit_text(), self.expected(model), 'the bar\'s Finish button')
            self.shot('finish-added.png')
            return dict(result=result)

        def bar_cancel(self):
            self.use_sample(self.spoken)
            self.open_textedit(self.home + '/ui-cancel.txt')
            since, before = len(self.dlog_lines()), self.samples_delivered()
            self.press('122')
            self.wait_dlog('listening (', since, 20)
            self.wait_delivered(before)
            self.wait_tool_button('Cancel')
            self.shot('cancel-bar.png')
            self.tool_ax('click', 'Cancel', 'AXButton')
            self.tool_button_gone('Finish')
            time.sleep(3)
            if self.textedit_text().strip():
                raise StepFailed('Cancel left words in TextEdit: ' + repr(self.textedit_text()))
            late = [l for l in self.dlog_lines()[since:] if 'dictation: model ' in l]
            if late:
                raise StepFailed('Cancel still produced a dictation: ' + late[-1])
            self.shot('cancel-gone.png')
            again = self.dictate('122', base.TEXTEDIT, 'after-cancel')
            self.expect_words(self.textedit_text(), again['expected'], 'the dictation after Cancel')
            return dict(cancelled_nothing_added=True, next_dictation=again['log'])

        def browser_sent(self):
            """A destination whose text the app cannot read back (a Chromium browser with no
            accessibility switched on): the result should say "Sent to ...", the words having been
            pasted but not seen. Frames (OCR) are read until one carries "Sent to" or "Check"."""
            found = self.apps()
            app = self.facts['chromium_app']
            guest(self.vm, 'open -na ' + shlex.quote('/Applications/' + app) + ' --args ' + ' '.join(base.dictation_walk.CHROME_FLAGS) +
                  ' --user-data-dir=' + shlex.quote(self.payload + '/chrome-sent') + ' ' + shlex.quote('file://' + self.page))
            time.sleep(10)
            self.use_sample(self.spoken)
            bundle = guest(self.vm, 'defaults read /Applications/' + shlex.quote(app) + '/Contents/Info CFBundleIdentifier')
            if self.front_bundle() != bundle:
                raise StepFailed('the browser is not in front: ' + self.front_bundle())
            since, before = len(self.dlog_lines()), self.samples_delivered()
            self.press('122')
            self.wait_dlog('listening (', since, 20)
            self.wait_delivered(before)
            self.press('122')
            seen, n, end = None, 0, time.monotonic() + 150
            while time.monotonic() < end and seen is None:
                name = self.grab('browser-%d' % n)
                text = self.read(name)
                for words in ('Sent to', 'Check Google', 'Added'):
                    if base.read_contains(text, words):
                        seen = (words, name)
                        break
                n += 1
            line = next((l for l in self.dlog_lines()[since:] if 'dictation: model ' in l), '')
            if seen is None:
                raise StepFailed('no frame read a result; log line: ' + line)
            (self.out / 'browser-result-frame.txt').write_text(seen[0] + ' ' + seen[1] + '\n')
            if seen[0] != 'Sent to':
                raise StepFailed('the result frame read ' + seen[0] + ' (' + seen[1] + '.png), not "Sent to"; log line: ' + line)
            return dict(result_words=seen[0], frame=seen[1] + '.png', log=line, apps=found)

        def doctor(self):
            # a dictation first, so the log has this run's timing records
            self.use_sample(self.spoken)
            ev = self.dictate_into_textedit('doctor', 'key')[1]
            apps = guest(self.vm, 'find ' + shlex.quote(self.home) + ' -maxdepth 7 -name RichDoctor -path "*MacOS*" 2>/dev/null | head -3')
            binary = apps.splitlines()[0] if apps.strip() else ''
            if not binary:
                raise StepFailed('no RichDoctor executable under the guest home')
            data = self.data
            home = data.split('/Library/Application Support/')[0]
            draft = self.payload + '/rd-draft'
            now = int(time.time() * 1000)
            scope = json.dumps({'home': home, 'window': {'start': now - 86400000, 'end': now + 60000, 'known': False}, 'claude_bin': None, 'diagnostics': True})
            guest(self.vm, 'rm -rf ' + shlex.quote(draft) + ' && mkdir -m 700 ' + shlex.quote(draft) + ' && printf %s ' + shlex.quote(scope) + ' > ' + shlex.quote(draft + '/scope.json') + ' && chmod 600 ' + shlex.quote(draft + '/scope.json'))
            msgs = [{'jsonrpc': '2.0', 'id': 1, 'method': 'initialize', 'params': {'protocolVersion': '2025-11-25'}},
                    {'jsonrpc': '2.0', 'id': 2, 'method': 'tools/call', 'params': {'name': 'collect_diagnostics', 'arguments': {'category': 'richscribe'}}}]
            feed = '\n'.join(json.dumps(m) for m in msgs) + '\n'
            out = guest(self.vm, 'printf %s ' + shlex.quote(feed) + ' | ' + shlex.quote(binary) + ' --support-adapter ' + shlex.quote(draft), 60)
            replies = [json.loads(l) for l in out.splitlines() if l.startswith('{')]
            call = next((r for r in replies if r.get('id') == 2), None)
            if not call or call['result'].get('isError'):
                raise StepFailed('the adapter did not answer the richscribe collection: ' + out[:600])
            listing = json.loads(call['result']['content'][0]['text'])
            items = listing['items']
            if not items:
                raise StepFailed('the richscribe collection returned no item')
            ident = items[0].get('id') or items[0].get('evidence_id')
            read = guest(self.vm, 'printf %s ' + shlex.quote(json.dumps({'jsonrpc': '2.0', 'id': 3, 'method': 'tools/call', 'params': {'name': 'read_evidence', 'arguments': {'id': ident}}}) + '\n') + ' | ' + shlex.quote(binary) + ' --support-adapter ' + shlex.quote(draft), 60)
            got = next(json.loads(l) for l in read.splitlines() if l.startswith('{'))
            text = got['result']['content'][0]['text']
            (self.out / 'doctor-evidence.txt').write_text(text)
            if 'dictation timing' not in text:
                raise StepFailed('the collection holds no dictation timing record')
            spoken = [w for w in ('quarterly', 'report', 'Friday', 'afternoon', 'team') if w.lower() in text.lower()]
            if spoken:
                raise StepFailed('the collection holds spoken words: ' + repr(spoken))
            return dict(items=len(items), summary=items[0].get('summary'), timing_records=text.count('dictation timing'), spoken_words_found=spoken)

        def text_of(self, node):
            return (node or {}).get('value') or (node or {}).get('title') or (node or {}).get('description') or ''

        def rect(self, dom_id):
            n = self.by_id(dom_id)
            return None if n is None else {k: n.get(k) for k in ('x', 'y', 'w', 'h')}

        def scroll_into_view(self, dom_id, footer_top=770):
            """The Settings panel scrolls under a fixed footer (Your name, Splash screen): a row whose
            bottom edge is below `footer_top` is under it. Page Down in the panel, as a hand scrolls,
            until the row is clear of the footer (the Show SwearMeter row comes up half
            under the footer at the guest's 1680x1050)."""
            for _ in range(8):
                r = self.rect(dom_id)
                if r and r['y'] + r['h'] < footer_top:
                    return r
                pt = '%d,%d' % (520, 182)  # the panel's own title: a click there takes focus, presses nothing
                command([here / 'pointer-drag.sh', self.vm, pt, pt], 60)
                self.osa('tell application "System Events" to key code 121')
                time.sleep(1)
            return self.rect(dom_id)

        def mouse_click(self, node_rect):
            # The row spans the panel column; the switch is at its right end (the label's click area is
            # only its words), so the press lands 20 px in from the right edge, on the row's middle.
            x, y = node_rect['x'] + node_rect['w'] - 20, node_rect['y'] + node_rect['h'] / 2
            point = '%d,%d' % (x, y)
            command([here / 'pointer-drag.sh', self.vm, point, point], 60)

        def mouse_click_center(self, r):
            point = '%d,%d' % (r['x'] + r['w'] / 2, r['y'] + r['h'] / 2)
            command([here / 'pointer-drag.sh', self.vm, point, point], 60)

        def reads_in(self, frame, box, text, tag):
            """Whether the frame's pixels around `box` read `text` (OCR on a 3x crop): what a person sees there,
            not what the accessibility tree says is in the page."""
            qa = here.parent / 'qa'
            crop = self.out / (tag + '.png')
            x, y, w, h = [int(v) for v in (box['x'] - 8, box['y'] - 8, box['w'] + 16, box['h'] + 16)]
            subprocess.run([str(qa / 'frame.py'), 'crop', str(self.out / frame), str(crop), str(x), str(y), str(w), str(h), '--scale', '3'], check=True, capture_output=True, text=True, timeout=60)
            r = subprocess.run([str(qa / 'ocr-find.sh'), text, str(crop), '--quiet'], capture_output=True, text=True, timeout=120)
            if r.returncode not in (0, 1):
                raise StepFailed('ocr-find could not read the crop: ' + r.stderr)
            return r.returncode == 0

        def swearmeter(self):
            self.decline_sheets(15)
            # The count is drawn on the home screen: a home with no company opens on a conversation, so
            # go Home first by the rail's own Home button, as a person does.
            home = self.rect('nr-home')
            if home and not self.rect('home-swearmeter-host'):
                self.mouse_click_center(home)
                time.sleep(3)
            self.open_settings()
            box = self.until(lambda: self.rect('set-swearmeter'), 15, 'no Show SwearMeter control')
            self.shot('swear-0-before-scroll.png')
            box = self.scroll_into_view('set-swearmeter') or box
            node = self.by_id('set-swearmeter')
            self.shot('swear-0-default.png')
            if str(node.get('value')) not in ('0', 'False', 'false', ''):
                raise StepFailed('Show SwearMeter is not off by default: ' + repr(node))
            if self.by_id('home-swearmeter'):
                raise StepFailed('the home screen shows SwearMeter while it is off')
            began = time.monotonic()
            self.mouse_click(box)                       # the real mouse, as a hand clicks the switch
            self.until(lambda: self.rect('home-swearmeter'), 8, 'the home screen shows no SwearMeter after switching on (clicked the center of %r)' % (box,))
            on_home = time.monotonic() - began
            self.shot('swear-1-on.png')
            geometry = {name: self.rect(name) for name in ('set-swearmeter', 'set-swearmeter-result', 'retention-hint', 'home-swearmeter')}
            result = geometry['set-swearmeter-result']
            if not result or not result.get('w'):
                raise StepFailed('settings has no count line after switching on: ' + repr(geometry))
            seen_settings = self.reads_in('swear-1-on.png', result, 'SwearMeter', 'swear-1-result-crop')
            seen_home = self.reads_in('swear-1-on.png', geometry['home-swearmeter'], 'swear', 'swear-1-home-crop')  # round 73: "N swear words", "in the last 30 days"
            retention_seen = bool(geometry['retention-hint']) and self.reads_in('swear-1-on.png', geometry['retention-hint'], 'Using', 'swear-1-retention-crop')
            problems = []
            if not seen_home:
                problems.append('the home screen draws no SwearMeter count')
            if not seen_settings:
                problems.append('the count line in settings is not visible in the frame (covered or off the panel)')
            if not retention_seen:
                problems.append('the history retention line is not fully visible with SwearMeter on')
            self.mouse_click(self.scroll_into_view('set-swearmeter') or self.rect('set-swearmeter'))
            end = time.monotonic() + 10
            while self.rect('home-swearmeter') and time.monotonic() < end:
                time.sleep(.5)
            if self.rect('home-swearmeter'):
                problems.append('the home screen still shows SwearMeter after switching off')
            self.shot('swear-2-off.png')
            if problems:
                raise StepFailed('; '.join(problems) + ': ' + json.dumps(dict(geometry=geometry, seconds_to_home=round(on_home, 2), count_visible_in_settings=seen_settings, count_visible_on_home=seen_home, retention_line_visible=retention_seen)))
            return dict(seconds_to_home=round(on_home, 2), geometry=geometry, count_visible_in_settings=seen_settings, count_visible_on_home=seen_home, retention_line_visible=retention_seen)

        def open_sheet(self):
            for attempt in range(3):
                try:
                    self.open_settings()
                    self.ax('click', '--id', 'set-dictation-open', '--first')
                    self.until(lambda: self.by_id('dict-switch'), 30, 'the RichScribe sheet did not open')
                    return
                except StepFailed:
                    if attempt == 2:
                        raise
                    self.decline_sheets(10)

        def vocabulary(self):
            self.open_sheet()
            self.shot('vocab-0-sheet.png')
            self.until(lambda: self.by_id('voc-company'), 20, 'no company chooser (is a company registered?)')
            self.ax('click', '--id', 'voc-company', '--first')
            time.sleep(1)
            opt = [n for n in self.ax('find', '--title', 'Northwind Traders', '--contains') if not n.get('meta') and n.get('w')]
            (self.out / 'vocab-option-nodes.json').write_text(json.dumps(opt, indent=1))
            if not opt:
                raise StepFailed('the company list shows no Northwind Traders')
            self.mouse_click_center(opt[-1])
            time.sleep(2)
            self.press_title('Add spelling')
            spell = self.until(lambda: self.by_id('voc-spell'), 10, 'no spelling form')
            self.type_into('Zephyrion', '--id', 'voc-spell')
            self.type_into('zephyrian', '--id', 'voc-heard')
            self.shot('vocab-1-form.png')
            self.ax('click', '--id', 'voc-save', '--first')
            self.until(lambda: self.shows_text('Zephyrion'), 15, 'the saved spelling is not listed')
            self.shot('vocab-2-saved.png')
            saved = guest(self.vm, 'cat ' + shlex.quote(self.data + '/dictation-vocabulary.json') + ' 2>/dev/null || ls ' + shlex.quote(self.data))
            self.close_settings()
            self.open_sheet()
            self.until(lambda: self.shows_text('Zephyrion'), 15, 'the spelling is not there after reopening the sheet')
            self.shot('vocab-3-reopened.png')
            return dict(saved_file=saved[:400])

        def shows_text(self, text):
            for flag in ('--value', '--title'):
                try:
                    if self.ax('find', flag, text, '--contains', '--first'):
                        return True
                except StepFailed as exc:
                    if not axwait.not_yet(exc, 'find'):
                        raise
            return False

        def preview(self):
            self.open_sheet()
            if not self.present('More options'):
                raise StepFailed('no More options in the sheet')
            self.press_title('More options')
            time.sleep(1)
            self.shot('preview-0-off.png')
            if not self.shows_text('Live preview off'):
                raise StepFailed('Live preview is not off by default')
            nodes = [n for n in self.ax('find', '--title', 'Live preview', '--first') if not n.get('meta')]
            (self.out / 'preview-nodes.json').write_text(json.dumps(nodes, indent=1))
            sw = [n for n in nodes if n.get('w') and n.get('role') in ('AXCheckBox', 'AXSwitch', 'AXButton', 'AXRadioButton', 'AXToggle')] or [n for n in nodes if n.get('w')]
            # The switch sits below the sheet's visible part, where a mouse press would land on the desktop:
            # the accessibility press (which scrolls to it) is the way in here.
            self.ax('click', '--title', 'Live preview', '--role', 'AXCheckBox', '--first')
            self.until(lambda: self.shows_text('Live preview on'), 10, 'Live preview did not switch on')
            self.shot('preview-1-on.png')
            saved = json.loads(guest(self.vm, 'cat ' + shlex.quote(self.data + '/dictation.json')))
            return dict(saved=saved)

        # ---- automatic cleanup, the original, spelling learning, personal spellings ----------------
        def stage_samples(self):
            """The extra samples (--cleanup-wav, --name-wav, --personal-wav, --lines-wav) copied into the guest home."""
            pushed = {}
            for name in ('cleanup_wav', 'name_wav', 'personal_wav', 'lines_wav'):
                local = getattr(a, name)
                if local:
                    remote = self.home + '/dictation-' + name.split('_')[0] + '.wav'
                    command([here / 'guest.sh', self.vm, '--push', local, remote], 120)
                    pushed[name] = remote
            self.samples = pushed
            return pushed

        def decode(self, remote):
            """The guest's own decode of a sample with the model the tool writes with."""
            whisper = self.engine + '/runtime/bin/whisper-cli'
            models = f'{self.home}/.config/richos/models'
            present = guest(self.vm, 'ls ' + shlex.quote(models)).split()
            # The model the tool writes with: More accurate (the default) uses large-v3-turbo when it is there.
            model = models + ('/ggml-large-v3-turbo-q5_0.bin' if 'ggml-large-v3-turbo-q5_0.bin' in present else '/ggml-small.en.bin')
            raw = guest(self.vm, ' '.join([shlex.quote(whisper), '-m', shlex.quote(model), '-f', shlex.quote(remote),
                                           *base.dictation_walk.DECODE_ARGS, '2>/dev/null']), 300)
            return base.dictation_walk.strip_annotations(' '.join(line.strip() for line in raw.splitlines()))

        def switch(self, title):
            try:
                found = self.ax('find', '--title', title, '--first')
            except StepFailed as exc:
                if axwait.not_yet(exc, 'find'):
                    return None
                raise
            nodes = [n for n in found if not n.get('meta') and n.get('role') in ('AXCheckBox', 'AXSwitch', 'AXButton')]
            return nodes[0] if nodes else None

        def switch_on(self, title):
            node = self.switch(title)
            return None if node is None else str(node.get('value')) in ('1', 'True', 'true')

        def more_options(self):
            self.open_sheet()
            # The Vocabulary section, with More options under it, draws once its read answers; on a
            # fresh guest that comes after the sheet (walk-334600e4431e pressed it too early).
            # walk-43d4b156777d (2026-12-04) still had none after 30 s; opening the sheet again reads it again.
            try:
                self.until(lambda: self.present('More options'), 30, 'the sheet showed no More options')
            except StepFailed:
                self.shot('more-options-missing.png')
                self.close_settings()
                self.open_sheet()
                self.until(lambda: self.present('More options'), 30, 'the sheet showed no More options, opened twice')
            if not self.shows_text('Clean up automatically'):
                self.press_title('More options')
                time.sleep(1)
            self.until(lambda: self.switch('Clean up automatically'), 15, 'no Clean up automatically switch under More options')

        def toggle(self, title, want, seconds=15):
            self.ax('click', '--title', title, '--role', 'AXCheckBox', '--first')
            return self.until(lambda: self.switch_on(title) is want or None, seconds, f'{title} did not turn {"on" if want else "off"}')

        def dictate_here(self, sample, label, seconds=300):
            """F1, the sample, F1 into the app in front, without opening anything; the finished log line."""
            self.use_sample(sample)
            since, before = len(self.dlog_lines()), self.samples_delivered()
            self.press('122')
            self.wait_dlog('listening (', since, 20)
            self.wait_delivered(before)
            self.press('122')
            line = self.wait_dlog('dictation: model ', since, seconds)
            time.sleep(4)
            self.shot(label + '.png')
            return since, line

        def cleanup_switch(self):
            """More options: Clean up automatically off by default, Learn spelling corrections shown only while it is on."""
            self.more_options()
            self.shot('clean-0-default.png')
            seen = {'default_on': self.switch_on('Clean up automatically'), 'learn_shown_default': bool(self.switch('Learn spelling corrections'))}
            self.toggle('Clean up automatically', True, 30)
            time.sleep(1)
            self.shot('clean-1-on.png')
            seen['learn_shown_on'] = bool(self.switch('Learn spelling corrections'))
            self.toggle('Clean up automatically', False)
            time.sleep(1)
            self.shot('clean-2-off.png')
            seen['learn_shown_off'] = bool(self.switch('Learn spelling corrections'))
            self.toggle('Clean up automatically', True, 30)
            time.sleep(1)
            self.shot('clean-3-on-again.png')
            seen['saved'] = guest(self.vm, 'cat ' + shlex.quote(self.data + '/dictation.json'))[:1200]
            self.close_settings()
            problems = [k for k, bad in (('on by default', seen['default_on']), ('Learn shown while cleanup is off', seen['learn_shown_default'] or seen['learn_shown_off']),
                                         ('Learn missing while cleanup is on', not seen['learn_shown_on'])) if bad]
            if problems:
                raise StepFailed('; '.join(problems) + ': ' + json.dumps(seen))
            return seen

        def writing_switch(self):
            """More options: Allow writing assistance with Claude off by default; pressing it shows the
            privacy notice (the menu's writing panel, over the sheet), Escape and Not now each close it and
            leave it off with Settings open, Continue turns it on, and pressing it again turns it off."""
            title = 'Allow writing assistance with Claude'
            notice = lambda: self.by_id('dict-writing-panel')

            def panel_press(label):
                # The panel's own button, pressed with the mouse: the main window carries other
                # "Not now" buttons (the first-run sheets), and on 2026-12-04 a press by title
                # alone did not reach the notice's (it stayed open).
                box = self.rect('dict-writing-panel')
                nodes = [n for n in self.ax('find', '--title', label, '--role', 'AXButton') if not n.get('meta') and n.get('w')]
                inside = [n for n in nodes if box and box['x'] <= n['x'] + n['w'] / 2 <= box['x'] + box['w']
                          and box['y'] <= n['y'] + n['h'] / 2 <= box['y'] + box['h']]
                if not inside:
                    raise StepFailed('no ' + label + ' button inside the notice: ' + json.dumps(dict(panel=box, buttons=nodes))[:800])
                self.mouse_click_center(inside[0])
            self.more_options()
            seen = {'default_on': self.switch_on(title)}
            self.shot('writing-0-default.png')
            # Pressed with the mouse where it shows, as a hand does (an accessibility press scrolls
            # by itself). Just under More options the switch sits low in the sheet: the notice must
            # land wholly inside the sheet's visible part, below its header and above its bottom
            # edge at the guest's 1680x1050 (writing-0-default.png: header bottom 234, sheet bottom 924).
            sheet_top, sheet_bottom = 234, 924
            sw = self.switch(title)
            seen['switch'] = {k: sw.get(k) for k in ('x', 'y', 'w', 'h')}
            self.mouse_click_center(sw)
            self.until(notice, 10, 'pressing the switch showed no privacy notice')
            time.sleep(1)
            r = self.rect('dict-writing-panel')
            seen['notice'] = r
            seen['notice_in_view'] = bool(r) and r['y'] >= sheet_top and r['y'] + r['h'] <= sheet_bottom
            seen['notice_words'] = self.shows_text('Your text and editing instruction are sent to Claude')
            self.shot('writing-1-notice.png')
            # Escape answers the notice alone: it closes, the switch stays off and Settings stays open.
            self.osa('tell application "System Events" to key code 53')
            self.until(lambda: notice() is None, 10, 'Escape did not close the notice')
            seen['sheet_after_escape'] = bool(self.by_id('dict-switch'))
            seen['on_after_escape'] = self.switch_on(title)
            self.shot('writing-1b-escape.png')
            self.mouse_click_center(self.switch(title))
            self.until(notice, 10, 'pressing the switch again showed no privacy notice')
            panel_press('Not now')
            self.until(lambda: notice() is None, 10, 'Not now did not close the notice')
            seen['on_after_not_now'] = self.switch_on(title)
            self.mouse_click_center(self.switch(title))
            self.until(notice, 10, 'the next press showed no privacy notice')
            panel_press('Continue')
            self.until(lambda: self.switch_on(title) is True or None, 15, 'Continue did not turn the switch on')
            seen['notice_after_continue'] = bool(notice())
            self.shot('writing-2-on.png')
            seen['saved_on'] = guest(self.vm, 'cat ' + shlex.quote(self.data + '/dictation.json'))[:1200]
            self.toggle(title, False)
            seen['notice_after_off'] = bool(notice())
            self.shot('writing-3-off.png')
            seen['saved_off'] = guest(self.vm, 'cat ' + shlex.quote(self.data + '/dictation.json'))[:1200]
            self.close_settings()
            problems = [k for k, bad in (('on by default', seen['default_on']), ('the notice lacks its words', not seen['notice_words']),
                                         ('the notice opened out of view', not seen['notice_in_view']),
                                         ('Escape closed Settings', not seen['sheet_after_escape']), ('on after Escape', seen['on_after_escape']),
                                         ('on after Not now', seen['on_after_not_now']), ('notice left open after Continue', seen['notice_after_continue']),
                                         ('notice shown when turning off', seen['notice_after_off'])) if bad]
            if problems:
                raise StepFailed('; '.join(problems) + ': ' + json.dumps(seen))
            return seen

        def cleanup_dictation(self):
            """With cleanup on: "Um, the budget is, uh, the budget is twenty dollars, no, make that twenty five dollars." lands tidied."""
            raw = self.decode(self.samples['cleanup_wav'])
            self.open_textedit(self.home + '/ui-cleanup.txt')
            since, line = self.dictate_here(self.samples['cleanup_wav'], 'clean-4-dictated')
            text = self.textedit_text()
            tail = '\n'.join(l for l in self.dlog_lines()[since:] if 'dictation' in l)[-1500:]
            low = text.lower()
            problems = []
            if re.search(r'\b(um|uh|ah)\b', low):
                problems.append('a filler word is still there')
            if low.count('budget') > 1:
                problems.append('the false start is still there')
            if re.search(r'\b(20|twenty)\b(?!-)', low) and not re.search(r'twenty[- ]five', low):
                problems.append('the corrected-away value 20 is still there')
            if 'make that' in low or re.search(r'\bno,', low):
                problems.append('the spoken correction words are still there')
            if not re.search(r'\b25\b|twenty[- ]five', low):
                problems.append('the corrected value 25 is missing')
            self.facts['cleanup_text'] = text
            self.save()
            out = dict(spoken_decode=raw, landed=text, log=line, log_tail=tail)
            if problems:
                raise StepFailed('; '.join(problems) + ': ' + json.dumps(out))
            return out

        def cleaned_lines(self):
            """With cleanup on, an ordinary spoken list lands cleaned with its line breaks in TextEdit and in
            an Apple Mail draft (Nightly 142's brief: the range fix must leave ordinary dictation as it was)."""
            sample = self.samples['lines_wav']
            fillers = re.compile(r'\b(um|uh|ah)\b')
            self.open_textedit(self.home + '/ui-lines.txt')
            since, line = self.dictate_here(sample, 'lines-1-textedit')
            text = self.textedit_text()
            out = dict(textedit=dict(log=line, landed=text))
            problems = []
            if 'pasted' not in line:
                problems.append('TextEdit: the dictation was not pasted')
            if '\n' not in text.strip():
                problems.append('TextEdit: the text has no line break')
            if fillers.search(text.lower()):
                problems.append('TextEdit: a filler word is still there')
            # Mail opens no compose window without an account: mail-account.sh gives it one that
            # reaches nothing and sends nothing, then opens an empty draft.
            ready = command([here / 'mail-account.sh', self.vm, '--compose', 'RichScribe walk'], 300)
            if 'compose: open' not in ready:
                raise StepFailed('mail-account.sh did not open a draft: ' + ready[-400:] + ' ' + json.dumps(out))
            time.sleep(3)
            areas = [n for n in self.ax('find', '--role', 'AXWebArea', app='Mail') if not n.get('meta') and n.get('w')]
            if not areas:
                self.shot('lines-2-no-body.png')
                raise StepFailed('the draft shows no message body: ' + json.dumps(out))
            body = max(areas, key=lambda n: n['w'] * n['h'])
            self.osa('tell application "Mail" to activate')
            time.sleep(1)
            # The real pointer into the body, as a hand puts the caret there (the draft opens in To).
            self.click(body['x'] + body['w'] / 2, body['y'] + 20)
            time.sleep(1)
            since, mail_line = self.dictate_here(sample, 'lines-3-mail')
            # Only the draft's own window: Mail's main window sits behind it and holds static texts too
            # (its sidebar and "No Message Selected"); the draft's title is its subject.
            texts = [n for n in self.ax('find', '--role', 'AXStaticText', '--in', 'window', 'RichScribe walk', app='Mail')
                     if not n.get('meta') and n.get('w')]
            inside = sorted((n for n in texts if body['x'] <= n['x'] < body['x'] + body['w']
                             and body['y'] <= n['y'] < body['y'] + body['h']), key=lambda n: (n['y'], n['x']))
            rows = {}
            for n in inside:
                rows.setdefault(round(n['y']), []).append(n.get('value') or n.get('title') or '')
            lines = [' '.join(v).strip() for _, v in sorted(rows.items()) if ' '.join(v).strip()]
            (self.out / 'lines-mail-tree.txt').write_text(command([here / 'ax.sh', self.vm, 'tree', '--app', 'Mail'], 120))
            out['mail'] = dict(log=mail_line, body_lines=lines, body=body)
            if 'pasted' not in mail_line:
                problems.append('Mail: the dictation was not pasted')
            if len(lines) < 2:
                problems.append('Mail: the draft body does not show two or more lines')
            if fillers.search(' '.join(lines).lower()):
                problems.append('Mail: a filler word is still there')
            if problems:
                raise StepFailed('; '.join(problems) + ': ' + json.dumps(out))
            return out

        def original(self):
            """RichScribe's menu: Original before edits… shows the unedited words; Option-F1 at the unchanged insertion puts them back."""
            before = self.textedit_text()
            since = len(self.dlog_lines())
            opened = self.open_menu_from_item(since)
            time.sleep(0.8)
            self.grab('orig-0-menu')
            menu_text = self.read('orig-0-menu')
            rows = self.tool_ax('find', 'Original before edits…')
            rows = [n for n in rows if n.get('w')]
            if not rows:
                self.key(53)
                raise StepFailed('the RichScribe menu has no Original before edits… row: ' + menu_text[:400])
            self.tool_ax('click', rows[0].get('title') or 'Original before edits…', rows[0].get('role'))
            time.sleep(1.5)
            self.grab('orig-1-panel')
            panel = self.read('orig-1-panel')
            texts = [n.get('value') or n.get('title') or '' for n in self.tool_ax('find', 'Draft text') if n.get('w')]
            self.key(53)
            time.sleep(1)
            self.osa('tell application "TextEdit" to activate')
            time.sleep(1)
            guest(self.vm, 'osascript -e ' + shlex.quote('tell application "System Events" to key code 122 using {option down}'))
            time.sleep(4)
            after = self.textedit_text()
            self.shot('orig-2-after-option-f1.png')
            out = dict(menu=opened, before=before, panel_read=panel[:800], panel_text=texts, after_option_f1=after)
            if base.read_contains(panel, 'Original before edits') is False:
                raise StepFailed('the panel is not the Original before edits panel: ' + json.dumps(out))
            restored = after != before and (bool(re.search(r'\b(um|uh|ah)\b', after.lower())) or after.lower().count('budget') > 1)
            if not restored:
                raise StepFailed('Option-F1 did not put back the unedited text: ' + json.dumps(out))
            return out

        def edit_last(self, wrong, right):
            """The last `wrong` word in the TextEdit document retyped as `right` from the keyboard, as a
            person corrects it: the caret to the end, Option-Left back to the word, Option-Shift-Right
            over it, the new spelling typed, the caret to the end again. (Setting TextEdit's word by
            AppleScript asks the guest for Automation consent and waits on that dialog.)"""
            text = self.textedit_text()
            words = re.findall(r"[A-Za-z0-9']+", text)
            hits = [i for i, w in enumerate(words) if w == wrong]
            if not hits:
                raise StepFailed(f'no {wrong!r} to correct in {text!r}')
            back = len(words) - hits[-1]
            self.osa('tell application "TextEdit" to activate')
            time.sleep(0.5)
            keys = (['key code 125 using {command down}'] + ['key code 123 using {option down}'] * back
                    + ['key code 124 using {option down, shift down}', f'keystroke "{right}"', 'key code 125 using {command down}'])
            for k in keys:
                guest(self.vm, 'osascript -e ' + shlex.quote(f'tell application "System Events" to {k}'))
                time.sleep(0.15)
            time.sleep(0.5)
            return self.textedit_text()

        def learning(self):
            """Learn spelling corrections: a name corrected twice the same way after dictating is listed as Learned; Forget removes it.

            RichScribe learns only a correction that keeps the first letter and changes at most two
            letters (learning.rs plausible()): Catherine to Catharine is one, Catherine to Kathryn is not."""
            self.more_options()
            self.toggle('Learn spelling corrections', True)
            time.sleep(1)
            self.shot('learn-0-on.png')
            self.close_settings()
            sample = self.samples['name_wav']
            self.open_textedit(self.home + '/ui-learn.txt')
            steps, observations = [], []
            for n in range(1, 4):
                since, line = self.dictate_here(sample, f'learn-{n}-dictated')
                obs = [l for l in self.dlog_lines()[since:] if 'spelling_observation' in l]
                observations += obs
                text = self.textedit_text()
                steps.append(dict(dictation=n, landed=text, log=line, observations=obs))
                if n < 3:
                    wrong = next((w for w in ('Catherine', 'Katherine', 'Cathrine') if w in text), None)
                    if wrong is None:
                        raise StepFailed('the dictated name is not one to correct: ' + json.dumps(steps))
                    steps[-1]['corrected_to'] = self.edit_last(wrong, LEARNED)
            time.sleep(3)
            self.more_options()
            self.shot('learn-4-list.png')
            listed = self.shows_text(LEARNED)
            learned = self.shows_text('Learned')
            forget = [self.switch(f'Forget {LEARNED}')] if self.switch(f'Forget {LEARNED}') else []
            saved = guest(self.vm, 'cat ' + shlex.quote(self.data + '/dictation.json'))[:1500]
            gone = None
            if forget:
                self.ax('click', '--title', f'Forget {LEARNED}', '--first')
                time.sleep(2)
                self.shot('learn-5-forgotten.png')
                gone = not self.shows_text(f'Forget {LEARNED}')
            self.close_settings()
            out = dict(steps=steps, observations=observations, listed=listed, learned=learned, forget_button=bool(forget), gone_after_forget=gone, saved=saved)
            if not (listed and learned and forget and gone):
                raise StepFailed('the learned name was not listed as Learned and removed by Forget: ' + json.dumps(out)[:3000])
            return out

        def personal(self):
            """Vocabulary with no company: a personal spelling saved and used in a dictation."""
            sample = self.samples['personal_wav']
            heard = self.decode(sample)
            m = re.search(r'\bto (.+?) today', heard, re.I)
            heard_as = (m.group(1) if m else '').strip(' ,.')
            self.open_sheet()
            self.shot('personal-0-sheet.png')
            company_picker = bool(self.by_id('voc-company'))
            self.press_title('Add spelling')
            self.until(lambda: self.by_id('voc-spell'), 10, 'no spelling form without a company')
            self.type_into('Siobhan', '--id', 'voc-spell')
            self.type_into(heard_as.lower() or 'shiv on', '--id', 'voc-heard')
            self.shot('personal-1-form.png')
            self.ax('click', '--id', 'voc-save', '--first')
            self.until(lambda: self.shows_text('Siobhan'), 15, 'the personal spelling is not listed')
            self.shot('personal-2-saved.png')
            vocab = guest(self.vm, 'cat ' + shlex.quote(self.data + '/dictation-vocabulary.json') + ' 2>/dev/null || ls ' + shlex.quote(self.data))
            self.close_settings()
            self.open_textedit(self.home + '/ui-personal.txt')
            since, line = self.dictate_here(sample, 'personal-3-dictated')
            text = self.textedit_text()
            out = dict(guest_decode=heard, heard_as=heard_as, company_picker_shown=company_picker, saved=vocab[:600], landed=text, log=line)
            if 'Siobhan' not in text:
                raise StepFailed('the personal spelling was not used: ' + json.dumps(out))
            return out

    walk = Walk(a)
    steps = a.steps.split(',')
    report = dict(vm=a.vm, commit=a.expect_sha, steps=[], limitations=['Synthetic file injection, no audible playback or physical microphone'])
    a.out.mkdir(parents=True, exist_ok=True)
    ok = True
    try:
        for step in steps:
            began = time.monotonic()
            row = dict(step=step)
            try:
                row.update(outcome='PASS', evidence=getattr(walk, step.replace('-', '_'))())
            except (StepFailed, RuntimeError, ValueError, KeyError, IndexError, StopIteration, subprocess.TimeoutExpired) as e:
                row.update(outcome='FAIL', detail=str(e))
                ok = False
            row['seconds'] = round(time.monotonic() - began, 3)
            report['steps'].append(row)
            (a.out / 'report.json').write_text(json.dumps(report, indent=2) + '\n')
            print(step + ': ' + row['outcome'] + (' ' + row.get('detail', '') if row['outcome'] == 'FAIL' else ''), flush=True)
            if row['outcome'] == 'FAIL':
                walk.shot(step + '-failed.png')
                # The setup steps decide whether any later step can run; the checks after them are
                # independent of each other, so one failing check does not hide the rest.
                if step in ('identity', 'stage', 'relaunch', 'settle'):
                    break
    finally:
        (a.out / 'dictation.log').write_text(guest(a.vm, 'cat ' + shlex.quote(walk.dlog) + ' 2>/dev/null || true', 30))
    return 0 if ok else 1


if __name__ == '__main__':
    raise SystemExit(main())
