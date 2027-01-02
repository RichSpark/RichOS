#!/usr/bin/env python3
"""video-anywhere-walk.py — "Make a video", anywhere in the app (round 79), on the real app: a
recording started in a conversation, carried through other screens, stopped on the home screen,
saved through the Mac's own save window, and the saved file read back.

Run by run-walk.py, which holds one guest slot for this run only, boots the guest and removes the clone:

  run-walk.py --bundle ZIP --home EMPTY_DIR --engine ENGINE --report REPORT --wait 600 -- \\
      video-anywhere-walk.py --out DIR [--size 312] [--steps seed,button,record]

run-walk.py passes the owned VM name as the first argument.

THE ORDER (CEO, 2026-11-15): "Get someone on Fable to build round 79." His words for the feature:
"We let the user start a screen recording anywhere in the app. This will record whatever they
want to record/show within the app." And, the same day, on the round's mockup: "I would expect the
screen recording to record the text highlighting as well." The app's part is
`ui/video-anywhere.js`; the save window and the made-up microphone are `src-tauri/src/home_video.rs`.

IT PLAYS NO SOUND AND OPENS NO MICROPHONE, as home-video-walk.py (whose seed, save and read-back
this walk uses): the app is relaunched with RICHOS_VIDEO_INPUT_TONE=1, so the "Microphone" choice
records a tone made in the page that goes into the file only, and the sheet's player is muted for
it. The saved file is read on the host with ffprobe and ffmpeg, which decode it and play nothing.

WHAT IT DOES, in the guest, never on the host's screen (CEO ruling 65):
  seed    home-video-walk.py's: a company's repository of about --size documents, a team of three,
          the app relaunched until the home screen says that many memories
  button  Talk to Rich (the conversation), Settings, "Make a video" in its heading at its right
          end (frame 1-button); pressed, it opens two choices, Microphone and Mouse pointer, and
          no choice for when the recording stops (frame 2-choices); Escape closes them and
          Settings stays
  record  Microphone On, pointer Shown, Start recording: Settings closes, the count (frame
          3-count), the red Stop beside the settings button (frame 4-recording); the RichPass
          page (frame 5-another-page), where the real mouse is dragged over a line of text,
          which highlights it (frame 6-highlighted); Settings, whose heading holds the same red
          Stop (frame 7-in-settings); Escape, which closes Settings and does not stop the
          recording; the home screen, where Stop stands in place of the home screen's own button
          (frame 8-home); Stop; the sheet (frame 9-sheet); Save video, the Mac's save window
          (frame 10-anywhere-save-window), Save, "Saved to …" (frame 10-anywhere-saved). The file
          is pulled out of the guest and read back.
  still   (not run unless named) a recording of 32 s in a chat in which nothing is pressed, saved
          and read back: how long the file is against how long the recording was
          (home-video-walk.py's `whole`: failed for its length only with --expect-picture).
  richfiles (not run unless named) start a short recording, switch to the standalone RichFiles
          window, prove its frame reaches RichOS and an untrusted process cannot request one,
          then return to RichOS and save the recording.
  remember (not run unless named; after seed) both Make a video buttons start with the last video's
          microphone and pointer after a relaunch: in a chat, Microphone On and pointer Hidden, a few
          seconds recorded and stopped (the choices are kept only when the recording made a file),
          the app relaunched, then the home screen's button and the one in Settings each opened and
          read; each must read On and Hidden (frames r1-sheet, r2-home-choices, r3-settings-choices).
  navbar  (not run unless named; after seed) rounds 177 to 177.2 (CEO, 2027-01-01: "make sure the
          "Make a video" feature still works as expected despite all those navbar changes"): one
          recording with the real mouse, in the dark and then the light theme. In each: the
          navigation bar, a tool's label, the menu of the three dots, Customize sidebar, a tool
          while it is dragged, the changed bar and the pages of RichMeet, RichPlace, RichVision and
          RichExport, each held still while a frame is taken of the window. The saved file is kept,
          and the frame of it at each of those moments is put beside the window's (pairs/*.jpg),
          with how far the two are apart. Then the app is quit and opened again, and the bar must
          be as it was left. A guest has no H.264 encoder and records WebM, with its picture.
  windows (not run unless named; after seed) two short recordings as a person makes them: RichFiles,
          then RichCleaner, opened with the real mouse from the navigation bar while it records, its
          window in front for eight seconds, back to RichOS, Stop, saved. The file is kept. Its
          frame of the tool's window stands beside the guest's screen of that moment (windows-*.jpg).
  cleaner (not run unless named; after seed) one recording with RichCleaner's window in front, each look
          held still: as it opens, in the dark, zoomed and in full screen. The window in the
          file's frame must be the window's page as the guest's screen shows it, whole, not stretched
          and with nothing under it, and the pointer must stand on the spot where the mouse rests.
          Both stand side by side in cleaner-*.jpg, the screen at the left.
  meter   (not run unless named) round 95: in a chat, Microphone On, one frame of the choices in
          the light theme and one in the dark (meter-light, meter-dark); the colors beside
          Microphone are read from each frame's pixels and must be the unlit and the lit bar's.

READ BACK is home-video-walk.py's `read_back`: ffprobe's streams and length (AAC, and that sound
is not silence), everything in the file decoded with no error, the name saying when it was made,
and, where the file has a picture, its length against what the sheet said and against how long
the walk recorded, and frames taken out of it into --out for a person to look at.

A GUEST'S FILE HAS NO PICTURE AND ONLY PART OF THE SOUND, and this walk asks for more only with
--expect-picture. The guest has no hardware H.264 encoder (home-video-walk.py's note), and the
webview's recorder then writes the sound and no picture, and that sound ends before the
recording does, whatever is pressed, and both before and after the recorder was changed to ask
for its file while it records (home-video-walk.py's note has the measurements). The picture in the
file (every screen he went to, the pointer, the text he highlighted, every line of a text box) is
proved on the host by ui/tests/video-anywhere.js in Playwright's WebKit, and that a recording of
half a minute is whole by ui/tests/video-whole.js in the Mac's own webview. What the guest proves is
the real app: the button, the choices, the count, Stop on every screen, the sheet and the Mac's
save window, and a real file with the start of the recording's sound.

Evidence (frames, the file's facts, every step's result) is written to --out/report.json. Exit 0
when every step passes. It quits nothing itself: run-walk.py quits the app by its pid and deletes
the clone (CEO 54).
"""
import argparse
from collections import Counter
import importlib.util
import json
from pathlib import Path
import re
import shlex
import subprocess
import sys
import time

sys.dont_write_bytecode = True
HERE = Path(__file__).resolve().parent
sys.path.insert(0, str(HERE))
sys.path.insert(0, str(HERE.parent / 'qa' / 'lib'))
from relaunch import guest  # noqa: E402
import qaimg  # noqa: E402


def load(name, file):
    spec = importlib.util.spec_from_file_location(name, HERE / file)
    module = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(module)
    return module


home_video = load('home_video_walk', 'home-video-walk.py')
standard = home_video.standard
StepFailed = home_video.StepFailed

STEPS = ['seed', 'button', 'record', 'still', 'meter', 'richfiles', 'remember', 'navbar', 'windows', 'cleaner']
ARROW = ((0, 0), (0, 17.2), (4.4, 13.3), (7.3, 19.9), (10, 18.7), (7.1, 12.2), (12.6, 12.2))  # ui/home-video.js, paintPointer
NAME = r'RichOS-\d{4}-\d\d-\d\d-at-\d\d\.\d\d\.\d\d\.mp4'


class Walk(home_video.Walk):
    def says(self, element_id):
        node = self.node('--id', element_id)
        return str(node.get('title') or node.get('desc') or '') if node else None

    def recording(self):
        return self.says('video-anywhere-stop') == 'Stop recording'

    def settings_open(self):
        # closed, the panel is still in the Mac's tree, as an empty group 10 high under the button
        menu = self.node('--id', 'set-menu')
        return bool(menu and (menu.get('h') or 0) > 100)

    def open_settings(self):
        if not self.settings_open():
            self.press('--id', 'set-btn')
        self.until(self.settings_open, 15, 'Settings did not open')
        time.sleep(1)  # it has risen into place

    def escape(self):
        self.key(53)
        time.sleep(1.5)

    def under_the_dots(self, name):
        """A tool the three dots hold, or Customize sidebar: the dots, then its line in their menu."""
        self.press('--id', 'nr-more')
        self.until(lambda: self.node('--title', name, '--role', 'AXMenuItem'), 10, name + ' is not in the menu of the three dots')
        self.press('--title', name, '--role', 'AXMenuItem')

    def bar(self):
        """The tools on the navigation bar, top to bottom."""
        edge = self.node('--id', 'nr-chats')['x']
        named = [(n['y'], str(n.get('title') or n.get('desc') or '')) for n in self.ax('find', '--role', 'AXButton') if abs((n.get('x') or 0) - edge) <= 3]
        return [name.split(',')[0] for _, name in sorted(named) if name.startswith('Rich')]

    def middle(self, node):
        return '%d,%d' % (node['x'] + node['w'] / 2, node['y'] + node['h'] / 2)

    def real_click(self, node):
        at = self.middle(node)
        self.pointer(at, at)

    # ---- the steps ------------------------------------------------------------------------
    def to_the_conversation(self):
        """Talk to Rich, from the home screen, and the conversation's own first questions declined."""
        self.to_home()
        self.press('--id', 'home-enter')
        self.until(lambda: not self.node('--id', 'home-enter') or None, 20, 'Talk to Rich did not open the conversation')
        time.sleep(2)
        # a new user's conversation asks its own questions, one after the other ("Where should I keep
        # what you tell me?", "Which company is this copy of Rich for?"), and each covers the app
        for _ in range(5):
            self.decline_sheets()
            time.sleep(4)
            if not self.button('Not now'):
                return
        raise StepFailed('a sheet still covers the conversation after five rounds of Not now')

    def button_step(self):
        self.to_the_conversation()
        result = {'nothing_of_the_recorder_before_settings': not self.node('--id', 'video-anywhere') and not self.node('--id', 'video-anywhere-stop')}
        self.open_settings()
        make = self.until(lambda: self.node('--id', 'video-anywhere'), 15, 'Make a video is not in Settings')
        menu = self.node('--id', 'set-menu')
        result.update({'make_a_video': self.rect(make), 'reads': self.says('video-anywhere'), 'settings': self.rect(menu), 'frame': self.shot('1-button')})
        result['frame_reads_make_a_video'] = self.reads(result['frame'], 'Make a video', self.rect(make))
        # in the heading (the top 60px of the panel), at its right end
        at_the_right = 0 <= (menu['x'] + menu['w']) - (make['x'] + make['w']) <= 40
        in_the_heading = menu['y'] <= make['y'] and make['y'] + make['h'] <= menu['y'] + 60
        if not (result['nothing_of_the_recorder_before_settings'] and result['reads'] == 'Make a video' and at_the_right and in_the_heading):
            raise StepFailed('Make a video is not in the heading of Settings at its right end: ' + json.dumps(result))
        self.press('--id', 'video-anywhere')
        self.until(lambda: self.button('Start recording'), 15, 'the choices did not open')
        time.sleep(1)
        result['choices_frame'] = self.shot('2-choices')
        result['rows'] = [bool(self.text(row)) for row in ('Microphone', 'Mouse pointer')]
        chosen = {c: self.choice(c) for c in ('Off', 'On', 'Shown', 'Hidden')}
        result['choices'] = [bool(n) for n in chosen.values()]
        result['as_first_opened'] = [c for c, n in chosen.items() if n and str(n.get('value')) == '1']
        # "there won't be an option for when recording stops"
        result['a_choice_for_when_it_stops'] = [t for t in ('Recording stops', 'By itself', 'When I stop it') if self.text(t) or self.choice(t)]
        if not all(result['rows'] + result['choices']) or result['as_first_opened'] != ['Off', 'Shown'] or result['a_choice_for_when_it_stops']:
            raise StepFailed('the two rows and their four choices are not as first opened: ' + json.dumps(result))
        self.escape()
        result['escape_closed_the_choices'] = not self.button('Start recording')
        result['settings_stayed'] = self.settings_open()
        if not (result['escape_closed_the_choices'] and result['settings_stayed']):
            raise StepFailed('Escape did not close the choices alone: ' + json.dumps(result))
        return result

    def choose(self, *titles):
        self.open_settings()
        if not self.button('Start recording'):
            self.press('--id', 'video-anywhere')
        self.until(lambda: self.button('Start recording'), 15, 'the choices did not open')
        for title in titles:
            self.press('--title', title, '--role', 'AXCheckBox')
            time.sleep(0.8)
        pressed = [t for t in titles if str((self.choice(t) or {}).get('value')) == '1']
        if pressed != list(titles):
            raise StepFailed('chose %s and the choices read %s' % (', '.join(titles), ', '.join(pressed) or 'none of them'))

    def still(self):
        """A recording of 32 s in a chat in which nothing is pressed and nothing moves, saved and
        read back: how long the file is against how long the recording was."""
        self.to_the_conversation()
        self.choose('On', 'Shown')
        time.sleep(2)
        self.press('--title', 'Start recording', '--role', 'AXButton')
        self.until(self.recording, 20, 'the button beside the settings button never became Stop')
        began = time.monotonic()
        time.sleep(32)
        self.press('--id', 'video-anywhere-stop')
        result = {'pressed_stop_after_s': round(time.monotonic() - began, 1)}
        if not self.to_the_sheet(30):
            raise StepFailed('the sheet has no video to save: ' + str(self.words('could not record')))
        result['sheet_says'] = self.words(' · with your voice · ')
        result.update(self.save('11-still'))
        self.whole(result, 'a chat')
        self.press('--title', 'Done', '--role', 'AXButton')
        time.sleep(1.5)
        return result

    def set_theme(self, label):
        """Settings -> Light theme or Dark theme (asked-again-walk.py's way: the options are
        pressed-or-not buttons, matched by label alone). Settings stays open."""
        self.open_settings()
        self.ax('click', '--title', label, '--first')
        time.sleep(1.5)

    def bar_colors(self, frame):
        """The colors in the frame's pixels where the bars stand beside Microphone in the choices:
        right of the row's word, as high as the 18px meter. Counted exactly, every color but the
        plate's; nothing is assumed about which color a bar is."""
        panel = self.node('--id', 'video-anywhere-choices')
        words = [n for n in self.ax('find', '--value', 'Microphone') + self.ax('find', '--title', 'Microphone') if panel and
                 panel['x'] <= n['x'] <= panel['x'] + panel['w'] and panel['y'] <= n['y'] <= panel['y'] + panel['h']]
        if not words:
            raise StepFailed('no Microphone row in the choices to measure the bars beside')
        w = words[0]
        img = qaimg.load(str(self.out / frame))
        x0, x1 = int(w['x'] + w['w']), int(w['x'] + w['w'] + 44)
        y0, y1 = int(w['y'] + w['h'] / 2 - 14), int(w['y'] + w['h'] / 2 + 14)
        seen = Counter(qaimg.hexs(img.at(x, y)) for x in range(x0, x1) for y in range(y0, y1))
        plate = seen.most_common(1)[0][0]
        return {'box': [x0, y0, x1 - x0, y1 - y0], 'plate': plate,
                'colors': [[c, n] for c, n in seen.most_common(8) if c != plate]}

    def meter(self):
        """Round 95 (CEO 2026-11-19, "Implement round-95"): the bars beside Microphone, the
        microphone on (the made-up tone), one frame in each theme. In light the unlit bars are
        #a9aeb9 and the lit ones #715715; in dark, unchanged, #6b7ea8 and #c2a35c."""
        self.to_the_conversation()
        result = {}
        for theme, label, unlit, lit in (('light', 'Light theme', '#a9aeb9', '#715715'), ('dark', 'Dark theme', '#6b7ea8', '#c2a35c')):
            self.set_theme(label)
            self.choose('On')
            time.sleep(3)  # the tone has moved the bars
            frame = self.shot('meter-' + theme)
            got = self.bar_colors(frame)
            got['frame'] = frame
            # beside the word, the plate aside, the most frequent color is the unlit bars' (the tone
            # lights one to three of the five) and the lit bars' color is there too; the others are
            # the bars' rounded, blended edges
            seen = [c.lower() for c, _ in got['colors']]
            got['unlit_and_lit'] = bool(seen) and seen[0] == unlit and lit in seen
            result[theme] = got
            self.escape()
        if not (result['light']['unlit_and_lit'] and result['dark']['unlit_and_lit']):
            raise StepFailed('the bars are not the colors of round 95: ' + json.dumps(result))
        return result

    def richfiles(self):
        self.launch_with_tone('for the RichFiles recording')
        self.to_the_conversation()
        app = self.payload + '/RichOS.app'
        richfiles = app + '/Contents/Applications/RichFiles.app'
        folder = self.payload + '/RichFiles Recording Proof'
        guest(self.vm, 'mkdir -p ' + shlex.quote(folder) + ' && touch ' +
              shlex.quote(folder + '/StandaloneCaptureProof.txt'))
        self.choose('On', 'Shown')
        self.press('--title', 'Start recording', '--role', 'AXButton')
        self.until(self.recording, 20, 'Make a video never started')
        guest(self.vm, 'open -a ' + shlex.quote(richfiles) + ' ' + shlex.quote(folder))
        receipt = '[richos] video: received a picture of the active RichFiles window'
        logs = shlex.quote(self.payload) + '/*.log'
        try:
            self.until(lambda: guest(self.vm, 'grep -F -h ' + shlex.quote(receipt)
                       + ' ' + logs + ' 2>/dev/null || true').strip(), 20,
                       'no picture arrived from the active RichFiles window')
            shown = self.shot('richfiles-window-during-recording')
            code, detail = standard.run([HERE / 'ax.sh', self.vm, 'click', '--app', 'RichFiles',
                                         '--title', 'StandaloneCaptureProof.txt', '--first'], 30)
            if code:
                raise StepFailed('could not select the file during recording: ' + detail)
            # Even with the browser in front, a different local process
            # cannot request a frame over the native socket.
            probe = (
                'import os,socket,sys\n'
                's=socket.socket(socket.AF_UNIX); s.settimeout(1)\n'
                's.connect(os.path.join(sys.argv[1], "richfiles-video."+sys.argv[2]))\n'
                'sys.exit(1 if s.recv(1) else 0)\n'
            )
            command = ('python3 -c ' + shlex.quote(probe)
                       + ' "$(getconf DARWIN_USER_TEMP_DIR)" "$(pgrep -x RichFiles)"')
            guest(self.vm, command)
            time.sleep(2)
        finally:
            guest(self.vm, 'open -a ' + shlex.quote(app))
        self.until(self.recording, 15, 'the recording stopped while RichFiles was in front')
        self.press('--id', 'video-anywhere-stop')
        if not self.to_the_sheet(30):
            raise StepFailed('the recording sheet had no video to save')
        result = self.save('richfiles-recording')
        result.update({'native_frame_received': receipt, 'unauthorized_peer_received_bytes': False,
                       'window_while_recording': shown})
        self.press('--title', 'Done', '--role', 'AXButton')
        guest(self.vm, 'osascript -e ' + shlex.quote('tell application id "app.richos.richfiles" to quit'))
        guest(self.vm, '! pgrep -x RichFiles')
        if self.expect_picture and not result['read_back']['video']:
            raise StepFailed("the guest's MP4 has no video stream")
        return result

    def read_choices(self):
        return [c for c in ('Off', 'On', 'Shown', 'Hidden') if str((self.choice(c) or {}).get('value')) == '1']

    def settled_choices(self):
        """The choices once the microphone has finished starting: while it starts the row says
        Asking and its choice can still change, so two equal reads with no Asking are the answer."""
        last, end = None, time.monotonic() + 10
        while time.monotonic() < end:
            now = None if self.text('Asking') else self.read_choices()
            if now is not None and now == last and len(now) == 2:
                return now
            last = now
            time.sleep(0.75)
        return last or self.read_choices()

    def remember(self):
        """Both Make a video buttons start with the last video's microphone and pointer after a
        relaunch (nightly 118's brief). The app keeps the choices only when the recording made a
        file (`video-anywhere.js` openSheet), so a recording with no file fails here, not later."""
        self.to_the_conversation()
        self.choose('On', 'Hidden')
        time.sleep(2)
        self.press('--title', 'Start recording', '--role', 'AXButton')
        self.until(self.recording, 20, 'the button beside the settings button never became Stop')
        time.sleep(5)
        self.press('--id', 'video-anywhere-stop')
        has_file = self.to_the_sheet(30)
        result = {'sheet_says': self.words(' · '), 'sheet_frame': self.shot('r1-sheet'), 'made_a_file': has_file}
        if not has_file:
            raise StepFailed('the recording made no file, so there is nothing for the app to remember: ' + json.dumps(result))
        self.press('--title', 'Discard', '--role', 'AXButton')
        time.sleep(1.5)
        result['relaunched'] = self.launch_with_tone('after the video')
        self.until(lambda: self.node('--id', 'home-video'), 30, 'Make a video is not on the home screen after the relaunch')
        self.press('--id', 'home-video')
        self.until(lambda: self.button('Start recording'), 15, "the home screen's choices did not open")
        result['home_button'] = self.settled_choices()
        result['home_frame'] = self.shot('r2-home-choices')
        self.escape()
        self.to_the_conversation()
        self.open_settings()
        self.press('--id', 'video-anywhere')
        self.until(lambda: self.button('Start recording'), 15, "the choices in Settings did not open")
        result['settings_button'] = self.settled_choices()
        result['settings_frame'] = self.shot('r3-settings-choices')
        self.escape()
        if result['home_button'] != ['On', 'Hidden'] or result['settings_button'] != ['On', 'Hidden']:
            raise StepFailed('after a relaunch the buttons did not start with On and Hidden: ' + json.dumps(result))
        return result

    def navbar(self):
        self.to_the_conversation()
        self.set_theme('Dark theme')
        self.choose('Off', 'Shown')
        self.press('--title', 'Start recording', '--role', 'AXButton')
        self.until(self.recording, 20, 'the button beside the settings button never became Stop')
        began = time.monotonic()
        web = self.node('--role', 'AXWebArea')
        moments = []

        def moment(name):
            """What is on the screen held still for about four seconds, the window's picture in the middle."""
            time.sleep(1.8)
            at = time.monotonic() - began
            frame = self.shot('nav-' + name)
            moments.append({'name': name, 'at': round((at + time.monotonic() - began) / 2, 2), 'frame': frame})
            time.sleep(1.8)

        def page(k, name):
            # a busy guest can give no answer once: the bar is asked three times before the menu is opened
            node = next(filter(None, (self.node('--id', 'nr-' + k) or time.sleep(1) for _ in range(3))), None)
            if node:
                self.real_click(node)
            else:
                self.real_click(self.node('--id', 'nr-more'))
                self.real_click(self.until(lambda: self.node('--title', name, '--role', 'AXMenuItem'), 10, name + ' is not in the menu'))
            self.pointer('%d,%d' % (web['x'] + web['w'] - 120, web['y'] + web['h'] - 30), hover=True)

        result = {'bars': {}}
        for theme, held, over, off, on in (('dark', 'RichCleaner', 'RichMeet', 'RichMeet', 'RichPlace'),
                                           ('light', 'RichPlace', 'RichCleaner', 'RichCleaner', 'RichVision')):
            if theme == 'light':
                self.set_theme('Light theme')
                self.escape()
                self.real_click(self.node('--id', 'nr-chats'))
            elsewhere = '%d,%d' % (web['x'] + web['w'] / 2, web['y'] + web['h'] / 2)
            self.pointer(elsewhere, hover=True)
            moment(theme + '-1-bar')
            self.pointer(self.middle(self.node('--id', 'nr-chats')), self.middle(self.node('--id', 'nr-' + ('meet' if theme == 'dark' else 'cleaner'))), hover=True)
            moment(theme + '-2-tooltip')
            self.real_click(self.node('--id', 'nr-more'))
            moment(theme + '-3-menu')
            self.real_click(self.until(lambda: self.node('--title', 'Customize sidebar', '--role', 'AXMenuItem'), 10, 'no Customize sidebar in the menu'))
            self.until(lambda: self.node('--title', 'Done', '--role', 'AXButton'), 10, 'Customize sidebar did not open')
            moment(theme + '-4-customize')

            def row(name):
                return self.node('--title', name, '--role', 'AXCheckBox')

            start, end = self.middle(row(held)), self.middle(row(over))
            x, y = end.split(',')
            # the button stays down while the row rests over its new place, five seconds at a point
            hand = subprocess.Popen([str(HERE / 'pointer-drag.sh'), self.vm, start, end, '%d,%s' % (int(x) + 1, y), end, '--rest', '5'],
                                    stdout=subprocess.PIPE, stderr=subprocess.STDOUT, text=True)
            # asking the app where things are takes longer here than the hand can hold, so the picture is
            # taken while it rests, and it shows whether the bar has changed
            time.sleep(5)
            at = time.monotonic() - began
            frame = self.shot('nav-' + theme + '-5-dragging')
            still_down = hand.poll() is None
            moments.append({'name': theme + '-5-dragging', 'at': round((at + time.monotonic() - began) / 2, 2), 'frame': frame})
            said = hand.communicate(timeout=60)[0]
            if hand.returncode or not still_down:
                raise StepFailed('the row was not held for its picture: ' + said[-300:])
            time.sleep(1)
            for name in (off, on):
                self.real_click(row(name))
                time.sleep(0.8)
            self.real_click(self.node('--title', 'Done', '--role', 'AXButton'))
            self.pointer(elsewhere, hover=True)
            moment(theme + '-6-changed-bar')
            result['bars'][theme] = self.bar()
            for n, (k, name) in enumerate((('meet', 'RichMeet'), ('place', 'RichPlace'), ('vision', 'RichVision'), ('export', 'RichExport GPT Exporter')), 7):
                page(k, name)
                moment('%s-%d-%s' % (theme, n, name.split()[0]))
        self.press('--id', 'video-anywhere-stop')
        result['recorded_s'] = round(time.monotonic() - began, 1)
        if not self.to_the_sheet(60):
            raise StepFailed('the sheet has no video to save: ' + str(self.words('could not record')))
        result.update(self.save('navbar', keep=True))
        if not result['read_back']['video']:
            raise StepFailed('no picture in the file: ' + json.dumps(result['read_back']))
        result['pairs'] = self.pairs(self.out / result['video'], moments, web)
        self.press('--title', 'Done', '--role', 'AXButton')
        time.sleep(1)
        left = self.bar()
        self.launch_with_tone('after the bar was changed')
        self.to_the_conversation()
        result['bars']['after the app was opened again'] = self.bar()
        self.shot('nav-after-restart')
        if result['bars']['after the app was opened again'] != left:
            raise StepFailed('the bar is not as it was left: ' + json.dumps(result['bars']))
        return result

    def windows(self):
        self.launch_with_tone('for the recordings of the two windows')
        self.to_the_conversation()
        from PIL import Image
        result = {}
        for name, k in (('RichFiles', 'richfiles'), ('RichCleaner', 'cleaner')):
            self.choose('Off', 'Shown')
            self.press('--title', 'Start recording', '--role', 'AXButton')
            self.until(self.recording, 20, 'the button beside the settings button never became Stop')
            began = time.monotonic()
            button = next(filter(None, (self.node('--id', 'nr-' + k) or time.sleep(1) for _ in range(3))), None)
            self.real_click(button) if button else self.under_the_dots(name)
            time.sleep(3)
            page = self.button('Open ' + name)
            if page:
                self.real_click(page)
            time.sleep(4)
            at = time.monotonic() - began
            screen = self.shot('windows-' + name)
            at = (at + time.monotonic() - began) / 2
            time.sleep(4)
            guest(self.vm, 'open -a ' + shlex.quote(self.payload + '/RichOS.app'))
            time.sleep(3)
            if not self.recording():
                raise StepFailed('the recording stopped while %s was in front' % name)
            self.press('--id', 'video-anywhere-stop')
            recorded = round(time.monotonic() - began, 1)
            if not self.to_the_sheet(60):
                raise StepFailed('the sheet has no video to save: ' + str(self.words('could not record')))
            row = result[name] = {'page_first': bool(page), 'recorded_s': recorded, 'window_at_s': round(at, 1), **self.save('windows-' + name, keep=True)}
            self.press('--title', 'Done', '--role', 'AXButton')
            time.sleep(1.5)
            self.escape()
            if not row['read_back']['video']:
                raise StepFailed('no picture in the file: ' + json.dumps(row['read_back']))
            frame = self.out / ('windows-%s-file.png' % name)
            code, _, err = home_video.host(['ffmpeg', '-v', 'error', '-y', '-ss', '%.2f' % at, '-i', self.out / row['video'], '-frames:v', '1', frame])
            if code or not frame.exists():
                raise StepFailed('no frame of %s: %s' % (name, err[-300:]))
            a, b = Image.open(self.out / screen).convert('RGB'), Image.open(frame).convert('RGB')
            a = a.resize((round(a.width * b.height / a.height), b.height))
            both = Image.new('RGB', (a.width + b.width + 12, b.height), (255, 0, 255))
            both.paste(a, (0, 0))
            both.paste(b, (a.width + 12, 0))
            both.save(self.out / ('windows-%s.jpg' % name), quality=90)
            frame.unlink()
        self.launch_with_tone('after the recordings of the two windows')  # RichCleaner's window is gone for the next step
        return result

    def cleaner(self):
        self.appearance(False)
        self.launch_with_tone("for the recording of RichCleaner's window")
        self.to_the_conversation()
        behind = self.node('--role', 'AXWebArea')
        self.choose('Off', 'Shown')
        self.press('--title', 'Start recording', '--role', 'AXButton')
        self.until(self.recording, 20, 'the button beside the settings button never became Stop')
        began = time.monotonic()
        button = self.node('--id', 'nr-cleaner')
        self.real_click(button) if button else self.under_the_dots('RichCleaner')
        # With its window in front the app pictures it ten times a second and a busy guest's app may
        # not say in time where anything is, so from here the window server and the mouse are used.
        opened = self.until(lambda: (w := self.front_window()) and w['w'] < behind['w'] and w, 30, "RichCleaner's window did not open")

        def full_screen():  # and out of it again
            guest(self.vm, 'osascript -e ' + shlex.quote('tell application "System Events" to keystroke "f" using {control down, command down}'))

        looks = []
        for name, change in (('light', None), ('dark', lambda: self.appearance(True)),
                             ('zoomed', lambda: self.pointer('%d,%d' % (opened['x'] + 300, opened['y'] + 14), '--double', '--as-is')),
                             ('full-screen', full_screen)):
            if change:
                change()
            time.sleep(4)
            window = self.front_window()
            bar = 0 if name == 'full-screen' else 28
            page = {'x': window['x'], 'y': window['y'] + bar, 'w': window['w'], 'h': window['h'] - bar}
            at = [page['x'] + page['w'] - 35, page['y'] + 26]  # the middle of its settings button
            self.pointer('%d,%d' % tuple(at), '--as-is', hover=True)
            time.sleep(2)
            moment = time.monotonic() - began
            frame = self.shot('cleaner-' + name)
            looks.append({'look': name, 'at': (moment + time.monotonic() - began) / 2, 'frame': frame, 'page': page, 'pointer': at})
            time.sleep(2)
        sizes = [(look['page']['w'], look['page']['h']) for look in looks]
        if len(set(sizes)) != 3:
            raise StepFailed('the window did not take three sizes: ' + str(sizes))
        full_screen()
        time.sleep(4)
        guest(self.vm, 'open -a ' + shlex.quote(self.payload + '/RichOS.app'))
        self.until(lambda: self.node('--id', 'video-anywhere-stop'), 60, 'RichOS did not come back to the front')
        time.sleep(1)
        self.press('--id', 'video-anywhere-stop')
        self.until(lambda: self.button('Save video'), 90, 'the sheet has no video to save')
        result = self.save('cleaner', keep=True)
        self.press('--title', 'Done', '--role', 'AXButton')
        self.appearance(False)
        if not result['read_back']['video']:
            raise StepFailed('no picture in the file: ' + json.dumps(result['read_back']))
        result['looks'] = [self.window_in_the_film(self.out / result['video'], look, behind) for look in looks]
        wrong = [look for look in result['looks'] if look['apart'] > 6 or abs(look['moved']) > 2 or look['pointer_off'] is None or max(map(abs, look['pointer_off'])) > 4]
        if wrong:
            raise StepFailed('the window in the video is not the window on the screen: ' + json.dumps(wrong))
        return result

    def front_window(self):
        """Where the window in front is, from the window server: the app itself is not asked."""
        said = guest(self.vm, 'osascript -l JavaScript -e ' + shlex.quote(
            "ObjC.import('CoreGraphics'); JSON.stringify(ObjC.deepUnwrap(ObjC.castRefToObject($.CGWindowListCopyWindowInfo(17, 0)))"
            ".filter(w => w.kCGWindowLayer === 0 && w.kCGWindowAlpha > 0).map(w => w.kCGWindowBounds))"))
        windows = json.loads(said)
        return {k: round(windows[0][v]) for k, v in (('x', 'X'), ('y', 'Y'), ('w', 'Width'), ('h', 'Height'))} if windows else None

    def window_in_the_film(self, video, look, behind):
        """The window in the video's frame of that moment against its page on the guest's screen: where
        `paintWindowPicture` (ui/video-anywhere.js) puts a picture of that page, how far the two are
        apart there (as in `pairs`), how far up or down it stands, and how far the drawn pointer is from where the mouse rested."""
        from PIL import Image, ImageChops, ImageDraw, ImageStat
        page = look['page']
        still = self.out / ('cleaner-%s-file.png' % look['look'])
        code, _, err = home_video.host(['ffmpeg', '-v', 'error', '-y', '-ss', '%.2f' % look['at'], '-i', video, '-frames:v', '1', still])
        if code or not still.exists():
            raise StepFailed('no frame of %s: %s' % (look['look'], err[-300:]))
        film = Image.open(still).convert('RGB')
        still.unlink()
        k = film.width / behind['w']
        wide = min(960, behind['w'] * 0.9, behind['h'] * 0.9 * page['w'] / page['h'])
        high = wide * page['h'] / page['w']
        left, top = (behind['w'] - wide) / 2, (behind['h'] - high) / 2
        drawn = film.crop([round(v * k) for v in (left, top, left + wide, top + high)])
        # a frame taken with the guest's own screen at one pixel a point (run-walk.py's display)
        shown = Image.open(self.out / look['frame']).convert('RGB').crop((page['x'], page['y'], page['x'] + page['w'], page['y'] + page['h'])).resize(drawn.size)
        apart = ImageChops.difference(shown, drawn)
        # The app centers the picture, so a strip at one end of it moves the window the other way.
        whole = (0, 20, drawn.width, drawn.height - 20)
        moved = min((sum(ImageStat.Stat(ImageChops.difference(shown.crop(whole), drawn.crop((0, 20 + dy, drawn.width, drawn.height - 20 + dy)))).sum), abs(dy), dy)
                    for dy in range(-20, 21))[2]
        # The screen's picture has no pointer. The app's arrow is drawn into it at every place around
        # the mouse's, and where it then is most like the film is where the film has it.
        scale = drawn.width / page['w']
        x, y = (look['pointer'][0] - page['x']) * scale, (look['pointer'][1] - page['y']) * scale
        around = [round(v) for v in (x - 45, y - 45, x + 45, y + 45)]
        plain, filmed = shown.crop(around), drawn.crop(around)
        def unlike(at=None):
            guess = plain.copy()
            if at:
                ImageDraw.Draw(guess).polygon([(at[0] + px * 1.2 * k, at[1] + py * 1.2 * k) for px, py in ARROW], fill='#0b0b0c', outline='#ffffff')
            return sum(ImageStat.Stat(ImageChops.difference(guess, filmed)).sum)
        best, off = min((unlike((x - around[0] + dx, y - around[1] + dy)), (dx, dy)) for dx in range(-32, 33) for dy in range(-32, 33))
        both = Image.new('RGB', (shown.width * 2 + 12, shown.height + 60), (255, 0, 255))
        both.paste(shown, (0, 0))
        # with the film's own ground around the window, so a strip under it would be seen
        both.paste(film.crop([round(left * k), round(top * k), round((left + wide) * k), round((top + high) * k) + 60]), (shown.width + 12, 0))
        both.save(self.out / ('cleaner-%s.jpg' % look['look']), quality=90)
        return {**look, 'at': round(look['at'], 2), 'apart': round(sum(ImageStat.Stat(apart).mean) / 3, 2), 'moved': moved, 'pair': 'cleaner-%s.jpg' % look['look'],
                'pointer_off': off if best < unlike() * 0.8 else None}

    def pairs(self, video, moments, web):
        """The window's picture at each moment and the file's frame of that moment, side by side, and
        how far the two are apart (the mean difference of a channel, 0 to 255)."""
        from PIL import Image, ImageChops, ImageStat
        folder = self.out / 'pairs'
        folder.mkdir(exist_ok=True)
        width = int(guest(self.vm, 'osascript -l JavaScript -e ' + shlex.quote("ObjC.import('AppKit'); $.NSScreen.mainScreen.frame.size.width")).strip())
        rows = []
        for m in moments:
            frame = folder / (m['name'] + '-file.png')
            code, _, err = home_video.host(['ffmpeg', '-v', 'error', '-y', '-ss', '%.2f' % m['at'], '-i', video, '-frames:v', '1', frame])
            if code or not frame.exists():
                raise StepFailed('no frame of %s at %.2f s: %s' % (m['name'], m['at'], err[-300:]))
            shot = Image.open(self.out / m['frame']).convert('RGB')
            scale = shot.width / width
            window = shot.crop([round(v * scale) for v in (web['x'], web['y'], web['x'] + web['w'], web['y'] + web['h'])])
            film = Image.open(frame).convert('RGB')
            window = window.resize(film.size)
            apart = sum(ImageStat.Stat(ImageChops.difference(window, film)).mean) / 3
            both = Image.new('RGB', (film.width * 2 + 12, film.height), (255, 0, 255))
            both.paste(window, (0, 0))
            both.paste(film, (film.width + 12, 0))
            both.save(folder / (m['name'] + '.jpg'), quality=90)
            frame.unlink()
            rows.append({'moment': m['name'], 'at_s': m['at'], 'apart': round(apart, 2), 'pair': 'pairs/' + m['name'] + '.jpg'})
        return rows

    def record(self):
        self.choose('On', 'Shown')
        time.sleep(2)
        self.press('--title', 'Start recording', '--role', 'AXButton')
        result = {'count_frame': self.shot('3-count'), 'settings_closed_for_the_count': not self.settings_open()}
        self.until(self.recording, 20, 'the button beside the settings button never became Stop')
        began = time.monotonic()
        stop, settings = self.node('--id', 'video-anywhere-stop'), self.node('--id', 'set-btn')
        result.update({'stop': self.rect(stop), 'settings_button': self.rect(settings)})
        if not (abs((stop['y'] + stop['h'] / 2) - (settings['y'] + settings['h'] / 2)) <= 3 and 0 < settings['x'] - (stop['x'] + stop['w']) <= 20):
            raise StepFailed('Stop is not beside the settings button: ' + json.dumps(result))
        result['recording_frame'] = self.shot('4-recording')
        # every screen he goes to: a tool's page, Settings, the home screen
        self.under_the_dots('RichPass')
        time.sleep(3)
        result['another_page'] = {'still_recording': self.recording(), 'frame': self.shot('5-another-page')}
        # a line of that page highlighted with the real mouse, the way a hand selects text (a new
        # user's conversation has no line in it yet)
        line = self.text('Safer Than Any Password Manager') or self.text('unbreakable passwords')
        if not line or line.get('w', 0) < 80:
            raise StepFailed('the RichPass page has no line of text to highlight: ' + json.dumps(line))
        y = int(line['y'] + line['h'] / 2)
        self.pointer('%d,%d' % (line['x'] + 4, y), '%d,%d' % (line['x'] + min(int(line['w']) - 6, 420), y))
        time.sleep(1.5)
        result['highlighted'] = {'line': self.rect(line), 'still_recording': self.recording(), 'frame': self.shot('6-highlighted')}
        self.open_settings()
        result['in_settings'] = {'the_heading_button_reads': self.says('video-anywhere'), 'frame': self.shot('7-in-settings')}
        self.escape()
        result['escape'] = {'closed_settings': not self.settings_open(), 'still_recording': self.recording()}
        self.press('--id', 'nr-home')
        self.until(lambda: self.node('--id', 'home-enter'), 20, 'the home screen did not come up during the recording')
        time.sleep(3)
        result['home'] = {'still_recording': self.recording(), 'the_home_screens_own_button_gave_its_place': not self.node('--id', 'home-video'), 'frame': self.shot('8-home')}
        problems = []
        if not result['settings_closed_for_the_count']:
            problems.append('Settings stayed open for the count')
        if not result['another_page']['still_recording']:
            problems.append('the RichPass page ended the recording')
        if not result['highlighted']['still_recording']:
            problems.append('highlighting a line ended the recording')
        if result['in_settings']['the_heading_button_reads'] != 'Stop recording':
            problems.append('in Settings the button reads %s' % result['in_settings']['the_heading_button_reads'])
        if not (result['escape']['closed_settings'] and result['escape']['still_recording']):
            problems.append('Escape did not close Settings alone')
        if not (result['home']['still_recording'] and result['home']['the_home_screens_own_button_gave_its_place']):
            problems.append('on the home screen the recording ended or two buttons stand there')
        if problems:
            raise StepFailed('; '.join(problems) + ' ' + json.dumps(result))
        self.press('--id', 'video-anywhere-stop')
        result['pressed_stop_after_s'] = round(time.monotonic() - began, 1)
        if not self.to_the_sheet(30):
            raise StepFailed('the sheet has no video to save: ' + str(self.words('could not record')))
        result['sheet_frame'] = self.shot('9-sheet')
        result['still_on_the_home_screen'] = bool(self.node('--id', 'home-enter'))
        result['sheet_says'] = self.words(' · with your voice · ')
        if not result['sheet_says'] or 'with the mouse pointer' not in result['sheet_says']:
            raise StepFailed('the sheet does not say the video has his voice and the pointer: ' + str(result['sheet_says']))
        result.update(self.save('10-anywhere'))
        facts = result['read_back']
        said = re.match(r'(\d+):(\d\d)', result['sheet_says'])
        said_s = int(said.group(1)) * 60 + int(said.group(2))
        result['sheet_seconds'] = said_s
        result['picture_in_the_file'] = bool(facts['video'])
        if facts['video'] and facts['video']['codec'] != 'h264':
            problems.append('the picture is ' + facts['video']['codec'])
        if self.expect_picture and not facts['video']:
            problems.append('no picture in the file')
        if not facts['audio'] or facts['audio']['codec'] != 'aac':
            problems.append('no AAC sound in a video made with the microphone')
        elif facts['audio']['mean_volume_db'] is None or facts['audio']['mean_volume_db'] < -60:
            problems.append('its sound is silence (%s dB)' % facts['audio']['mean_volume_db'])
        # the whole way through the app is in it: as long as the sheet said and as the walk recorded,
        # give or take the presses. Asked of a file with a picture only: a guest's recorder, which
        # has no picture to write, ends its sound early (10.03 to 28.91 s measured; see the head of
        # this file), and never under 9.5 s.
        result['whole'] = abs(facts['seconds'] - said_s) <= 1.5 and abs(facts['seconds'] - result['pressed_stop_after_s']) <= 6
        if facts['video'] and not result['whole']:
            problems.append('it is %.1f s long, the sheet said %d s and the walk recorded for %.1f s' % (facts['seconds'], said_s, result['pressed_stop_after_s']))
        if not facts['video'] and facts['seconds'] < min(9.5, said_s - 1.5):
            problems.append('it is %.1f s long, under the 9.5 s every guest has kept' % facts['seconds'])
        if not re.fullmatch(NAME, result['name']):
            problems.append('its name is ' + result['name'])
        if not result['still_on_the_home_screen']:
            problems.append('the home screen went away under the sheet')
        if problems:
            raise StepFailed('; '.join(problems) + ' ' + json.dumps(facts))
        self.press('--title', 'Done', '--role', 'AXButton')
        time.sleep(1.5)
        result['done_closed_the_sheet'] = not self.button('Record again')
        result['stop_is_gone'] = not self.node('--id', 'video-anywhere-stop')
        result['the_home_screens_own_button_is_back'] = bool(self.node('--id', 'home-video'))
        if not (result['done_closed_the_sheet'] and result['stop_is_gone'] and result['the_home_screens_own_button_is_back']):
            raise StepFailed('Done did not put everything back: ' + json.dumps(result))
        return result


def main():
    p = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    p.add_argument('vm')
    p.add_argument('--out', type=Path, required=True)
    p.add_argument('--size', type=int, default=312, help='about how many memories his picture has')
    p.add_argument('--steps', default='seed,button,record')
    p.add_argument('--expect-picture', action='store_true', help='fail when the saved file has no picture (a machine with a hardware H.264 encoder; a guest has none)')
    a = p.parse_args()
    steps = [s for s in a.steps.split(',') if s]
    if not steps:
        p.error('--steps must select at least one step')
    unknown = [s for s in steps if s not in STEPS]
    if unknown:
        p.error('unknown step(s): ' + ', '.join(unknown))
    a.out.mkdir(parents=True, exist_ok=True)
    walk = Walk(a.vm, a.out, a.size, a.expect_picture)
    report = {'vm': a.vm, 'steps': {}}
    failed = False
    for step in steps:
        began = time.monotonic()
        try:
            report['steps'][step] = {'pass': True, 'result': getattr(walk, 'button_step' if step == 'button' else step)()}
        except (StepFailed, subprocess.TimeoutExpired, RuntimeError, KeyError, ValueError, TypeError) as exc:
            report['steps'][step] = {'pass': False, 'why': str(exc)[-1500:]}
            failed = True
            try:
                walk.shot('failed-' + step)
                code, tree = standard.run([HERE / 'ax.sh', a.vm, 'tree'], 60)
                (a.out / ('failed-' + step + '.tree')).write_text(tree + '\n')
                log = guest(a.vm, 'tail -n 60 ' + shlex.quote(walk.payload + '/app.log') + ' 2>/dev/null || true')
                (a.out / ('failed-' + step + '.log')).write_text(log + '\n')
            except Exception:
                pass
        report['steps'][step]['seconds'] = round(time.monotonic() - began, 1)
        print(step, 'PASS' if report['steps'][step]['pass'] else 'FAIL: ' + report['steps'][step]['why'][:400], flush=True)
        (a.out / 'report.json').write_text(json.dumps(report, indent=2) + '\n')
        if failed:
            break  # a later step needs the one before it
    return 1 if failed else 0


if __name__ == '__main__':
    sys.exit(main())
