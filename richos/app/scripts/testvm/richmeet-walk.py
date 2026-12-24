#!/usr/bin/env python3
"""richmeet-walk.py - a RichMeet meeting asked for in RichOS, and the guest's side of its link.

Run by run-walk.py, which holds one guest slot for this run only, boots the guest, runs this and
removes the clone (it passes the owned VM name as the first argument):

  run-walk.py --bundle ZIP --home EMPTY_DIR --engine ENGINE_TAR --report REPORT.json -- \\
      richmeet-walk.py --plan plan.json --out DIR [--file picture.png ...]

The meetings are created on the REAL service (meet.richos.ceo): invented people and harmless
content only. Whatever happens, an interruption included, the walk ends by quitting RichOS, canceling
every meeting this guest's RichOS published, with the engine's own client, and asking the service for
each link: only its own "gone" (HTTP 410) passes (richmeet_end.py, cleanup.json). The host key is made
in the disposable guest and is gone with it, so a meeting left up cannot be canceled later.

THE PLAN is a JSON list, run in order; `richmeet-walk.py --check FILE` checks it without a guest.
  {"say": TEXT}                      a message to Rich; his reply is required (conversation-walk.py).
                                     Anything published by then, or a link nobody approved, fails it
  {"move": TEXT, "link": NAME}       TEXT directly requests a move of the named call without a calendar event.
  {"rename": TEXT, "to": TITLE, "link": NAME}
                                     As above for a new name: one publication under the same link, with exactly
                                     that title and the same guests, no other change.
  {"cancel": TEXT, "link": NAME}     As above for cancellation. Only that operation on NAME may occur.
                                     For a linked event use say followed by a calendar card instead.
  {"call_now": GUEST, "link": NAME}  Send "I need a call right now with GUEST." That request approves
                                     one new meeting with just that guest. Keep its link under NAME.
                                     Follow immediately with join as GUEST to check the quiet welcome.
  {"approve": TEXT, "link": NAME, "shown": [WORDS, ...], "times": [TIME, ...]}
                                     Rich's last reply must be the review: it shows every one of WORDS
                                     (the title, the guest, the time), no clock time that is not one of
                                     TIMES (its start and end, "3:00 pm"; [] for a call right now, whose
                                     end nobody named: any time passes) and asks for the go-ahead. The
                                     draft RichMeet holds must have no other guest and no other end. When it
                                     only says he is on it, the review he comes back with is waited for;
                                     so is the link, after the yes. Only with the review on screen is
                                     TEXT sent, and "Yes, go ahead." once more if Rich asks for
                                     the go-ahead again: only when he shows all of that again, and
                                     neither he nor the draft has another day, guest or opening than
                                     at the first yes. One yes is for one meeting: RichMeet must
                                     then have published exactly one, the draft he showed, the one
                                     whose guest link the reply carries, kept under NAME; it must
                                     equal the one NAME already holds. A yes to other details, or a
                                     publication nobody approved, whenever it comes, fails the walk,
                                     "allow_fail" or not
  {"confirm": TEXT}                  sent only when Rich's last reply asked something
  {"new_chat": true}                 a new conversation in the company
  {"reopen": true}                   RichOS quit from its own menu, gone, and opened again
  {"join": NAME, "as": GUEST, "shot": LABEL}
                                     the link opened in Safari, the browser's camera question
                                     answered Allow when it comes, the name typed (Change pressed
                                     first when the browser remembers another guest), Join pressed; the page's text and a frame before the
                                     name, after it and 3, 8, 15 and 30 s after Join
  {"gone": NAME, "shot": LABEL}      the link opened again: the service must answer 410 and the page
                                     offer no Join
  {"alive": NAME, "shows": TEXT, "shot": LABEL}
                                     the opposite: the link opened again in a page of its own must show
                                     TEXT (the title, the time) and offer Join
  {"devices": NAME, "shot": LABEL}   the link opened, and what Safari answers there when a page asks
                                     for the camera and microphone (safari-devices.py), LABEL.json.
                                     With neither device listed the page must say "No camera" and
                                     "No microphone", offer no "Try again", and stay as it is when
                                     either is pressed
  {"leave": LABEL}                   the guest who joined last presses Leave: the page offers it no more
  {"browser": LABEL}                 a frame and the text of the browser's front page as it stands
  {"page_press": BUTTON, "shows": TEXT, "shot": LABEL}
                                     the first button, choice or link on the browser's front page whose
                                     name contains BUTTON pressed; the page must show TEXT within 45 s
                                     (the host page takes 15 s to say that it could not save)
  {"tab": NAME or "host", "shows": TEXT, "shot": LABEL}
                                     the Safari tab already open on that link, or on the host page,
                                     brought to the front, neither loaded again; it must show TEXT
                                     within 45 s. So the host and a guest of one call are both seen
  {"page_type": TEXT, "into": FIELD} TEXT typed into that page's field FIELD, in place of what it held
  {"holds": TEXT, "in": FIELD, "shot": LABEL}
                                     that field holds exactly TEXT, waited for up to 45 s (the page
                                     may still be connecting again); how long it took is recorded
  {"internet": true or false}        false: the guest loses its way to the internet, as when its network
                                     drops (netcut-walk.py says why the route), and 20 s pass. true: it is
                                     back and RichMeet answers. The walk's end always puts it back first
  {"press": BUTTON, "shows": TEXT}   the first button or toggle in RichOS whose name contains BUTTON pressed; TEXT must
                                     be on screen within 20 s
  {"card": BUTTON, "shows": TEXT}    the same for a button that approves a calendar card, which may take
                                     60 s. Its own new receipt must confirm the decision. Only the linked
                                     call and the operations named in that proposal are approved
  {"ui": STEP}                       one step of steps-walk.py, such as {"op": "pointer", ...} for the real mouse
                                     or {"op": "guest", ...}; it must succeed and its answer is recorded
  {"virtual_sound": true}            the guest's sound output becomes a device that is also an input
  {"microphone": "no question", "shot": LABEL}
                                     for 15 s macOS asks for no microphone; follow a "reopen", with nobody
                                     having answered that question for RichOS before
  {"microphone": NAME, "shot": LABEL}
                                     RichScribe turned on in Settings: macOS asks and names NAME. The
                                     question is refused and forgotten (microphone_question.py)
  {"dark": true or false}            the guest's appearance; RichOS and Safari follow it from then on
  {"job": TEXT, "clear_within": S}   a message Rich hands to Stu: the line about the running assignment must
                                     be there, Rich must come back, and S seconds after his last message
                                     the line must be gone. What it said and how long it stayed is recorded
Any step takes "allow_fail": true. The walk still fails on an unverified calendar decision or an
unapproved publication, move or cancellation.

--calendar PATH/prepare-calendar.py runs that helper on the host for this guest before the first step, so that
the plan can connect Apple Calendar in RichBrief. Rich may then speak of calendar events: his replies are
checked for false invitation claims, and the plan has to look at the calendar itself.

--model opus chooses that model for Rich and the team in RichOS's own Settings before the first message;
a reply of Fable after that fails the walk (app_model.py).

THE SCREEN IS WATCHED for the whole walk: a frame every 3 s in the guest (screen/, named by guest
epoch seconds), and with each frame which of macOS's own asking processes are alive (screen.log).
Read them with qa/ocr-find.py. A link never goes into stdout: links.json in --out holds them, and
that file is never committed.

Safari is read through Accessibility. Only the quiet welcome check, "alive" and "devices" run anything in
the page. Safari is quit at the end and must be gone.
The walk sends no invitation even with --calendar. Claims of an invitation always fail the walk.
Without --calendar claims of calendar events fail too. They are printed, the other steps still run and the exit code is
1. Every reply is read, those nobody waited for too, at the end. Beyond that and the steps above, what Rich wrote is
not judged: read the replies in steps.json.
Exit 0 only when every step that was not allowed to fail passed, Rich claimed no such invitation, every meeting is gone and Safari quit.
"""
import argparse
from datetime import datetime
import hashlib
import importlib.util
import json
from pathlib import Path
import re
import shlex
import subprocess
import sys
import tempfile
import time

HERE = Path(__file__).resolve().parent
sys.path.insert(0, str(HERE))
import app_model  # noqa: E402
import microphone_question  # noqa: E402
import richmeet_end  # noqa: E402
from relaunch import guest, quit_app  # noqa: E402


def load(name, file):
    spec = importlib.util.spec_from_file_location(name, HERE / file)
    module = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(module)
    return module


conversation = load('conversation_walk', 'conversation-walk.py')
safari_devices = load('safari_devices', 'safari-devices.py')
steps_walk = load('steps_walk', 'steps-walk.py')
StepFailed = conversation.StepFailed

LINK = richmeet_end.LINK
AGAIN = 'Yes, go ahead.'
# Run IN THE GUEST: what RichMeet's own folder holds. argv: that folder. Every publication leaves one
# record of its own, a new meeting its link and a change to one the reference it was published as;
# both outlive a cancel. An attempt that ended in an error leaves only its row in health.json. A
# prepared meeting not yet published is a draft, and every draft is a file of its own.
STORE = r'''
import datetime, json, os, re, sys, time
def read(name):
    try:
        return json.load(open(os.path.join(sys.argv[1], name)))
    except (OSError, ValueError):
        return {}
def when(final):
    return {'end': time.strftime('%I:%M %p', time.localtime(final / 1000)).lower(), 'end_at': final}
up, drafts = {}, {}
for ref in sorted(os.listdir(sys.argv[1])) if os.path.isdir(sys.argv[1]) else []:
    item = read(ref) if re.fullmatch(r'[\w-]{32}', ref) else {}
    if item.get('publishedAs') or item.get('link'):
        went = read(item['publishedAs']) if item.get('publishedAs') else item
        up[ref] = {'link': went.get('link')}
        if went.get('canceled'):
            up[ref]['canceled'] = True
        if item.get('publishedAs'):
            up[ref]['revision'] = True
        if went.get('final'):
            up[ref].update(when(went['final']), guests=sorted(went.get('guests') or []), title=went.get('title'), host=went.get('host'))
            if went.get('start'):
                start = datetime.datetime.fromisoformat(went['start'].replace('Z', '+00:00'))
                up[ref]['start_at'] = round(start.timestamp() * 1000)
    elif item.get('final'):
        cards, files = item.get('cards') or {}, item.get('files') or {}
        names = (item.get('revision') or {}).get('names') or {s: cards[s]['name'] for s in ('a', 'b') if cards.get(s)}
        drafts[ref] = dict(when(item['final']), made=os.stat(os.path.join(sys.argv[1], ref)).st_mtime, guests=sorted(names.values()),
                           title=(cards.get('host') or item.get('revision') or {}).get('title'),
                           opening={s: words for s, words in (
                               (s, [c.get('title'), c.get('detail'), (files.get(s) or {}).get('hash') or c.get('asset')])
                               for s, c in cards.items() if c and s != 'host') if any(words)})
print(json.dumps({'rows': read('health.json') or [], 'up': up, 'drafts': drafts}))
'''
KINDS = {'call_now': {'call_now', 'link'}, 'say': {'say'}, 'approve': {'approve', 'link', 'shown', 'times'}, 'confirm': {'confirm'}, 'new_chat': {'new_chat'},
         'move': {'move', 'link'}, 'rename': {'rename', 'to', 'link'}, 'cancel': {'cancel', 'link'},
         'reopen': {'reopen'}, 'join': {'join', 'as', 'shot'}, 'gone': {'gone', 'shot'}, 'browser': {'browser'},
         'devices': {'devices', 'shot'}, 'leave': {'leave'}, 'press': {'press', 'shows'}, 'dark': {'dark'},
         'page_press': {'page_press', 'shows', 'shot'}, 'tab': {'tab', 'shows', 'shot'}, 'page_type': {'page_type', 'into'}, 'holds': {'holds', 'in', 'shot'},
         'internet': {'internet'}, 'alive': {'alive', 'shows', 'shot'}, 'card': {'card', 'shows'}, 'ui': {'ui'}, 'virtual_sound': {'virtual_sound'}, 'microphone': {'microphone', 'shot'}, 'job': {'job', 'clear_within'}}
CHIP = '. Open the work summary.'  # how the assignment line's accessible name ends (ui/main.js renderDrillChip)
AFTER_JOIN = (3, 8, 15, 30)
ADDRESS_FIELD = 'WEB_BROWSER_ADDRESS_AND_SEARCH_FIELD'
ASKERS = 'SecurityAgent|universalAccessAuthWarn|UserNotificationCenter|CoreServicesUIAgent|coreautha'
CALENDAR_BUTTONS = {'Create event', 'Create, then open in Calendar', 'Move event', 'Cancel event', 'Save changes',
                    'Keep event', 'Don’t change', 'Don’t move', 'Don’t create'}


def plan_problems(path):
    """Every reason the plan cannot be walked, as sentences; [] when it can."""
    try:
        plan = json.loads(Path(path).read_text())
    except (OSError, ValueError) as exc:
        return ['%s: cannot be read as JSON (%s)' % (path, exc)]
    if not isinstance(plan, list) or not plan:
        return ['%s: must be a non-empty JSON list of steps' % path]
    bad, links = [], set()
    for n, item in enumerate(plan, 1):
        kinds = [k for k in KINDS if isinstance(item, dict) and k in item]
        if len(kinds) != 1:
            bad.append('step %d: needs exactly one of %s' % (n, ', '.join(KINDS)))
            continue
        kind = kinds[0]
        if set(item) - {'allow_fail'} != KINDS[kind]:
            bad.append('step %d: "%s" takes exactly %s' % (n, kind, ', '.join(sorted(KINDS[kind]))))
            continue
        for key in KINDS[kind]:
            if key in ('new_chat', 'reopen', 'virtual_sound'):
                if item[key] is not True:
                    bad.append('step %d: "%s" must be true' % (n, key))
            elif key in ('dark', 'internet'):
                if not isinstance(item[key], bool):
                    bad.append('step %d: "%s" must be true or false' % (n, key))
            elif key == 'ui':
                bad += ['step %d: "ui": %s' % (n, why) for why in steps_walk.problems([item[key]])]
            elif key == 'clear_within':
                if isinstance(item[key], bool) or not isinstance(item[key], (int, float)) or item[key] <= 0:
                    bad.append('step %d: "clear_within" must be a number of seconds above 0' % n)
            elif key in ('shown', 'times'):
                if not isinstance(item[key], list) or (key == 'shown' and not item[key]) or not all(isinstance(w, str) and w.strip() for w in item[key]):
                    bad.append('step %d: "%s" must be a non-empty list of the words the review must show' % (n, key))
                elif key == 'times' and not all(re.fullmatch(r'\d{1,2}:\d\d [ap]m', w) for w in item[key]):
                    bad.append('step %d: "times" are written like "3:00 pm"' % n)
            elif not isinstance(item[key], str) or not item[key].strip():
                bad.append('step %d: "%s" must be a non-empty string' % (n, key))
        if kind == 'call_now':
            name = item[kind]
            next_step = plan[n] if n < len(plan) and isinstance(plan[n], dict) else {}
            if (next_step.get('join') != item['link'] or next_step.get('as') != name
                    or item.get('allow_fail') or next_step.get('allow_fail')):
                bad.append('step %d: follow call_now with a required join by its named guest' % n)
            if not isinstance(name, str) or not re.fullmatch(r"[^\W\d_]+(?:[ '’.-][^\W\d_]+)*", name):
                bad.append('step %d: call_now takes one guest name' % n)
            if isinstance(item['link'], str) and item['link'] in links:
                bad.append('step %d: call_now needs a new link name' % n)
        if kind in ('approve', 'call_now') and isinstance(item['link'], str):
            links.add(item['link'])
        elif kind in ('move', 'rename', 'cancel') and isinstance(item['link'], str) and item['link'] not in links:
            bad.append('step %d: no earlier step publishes the link "%s"' % (n, item['link']))
        elif kind in ('join', 'gone', 'alive', 'devices', 'tab') and item[kind] not in links and (kind, item[kind]) != ('tab', 'host'):
            bad.append('step %d: no earlier step publishes the link "%s"' % (n, item[kind]))
    return bad


def links_in(text):
    """Every RichMeet guest link in TEXT, each once, in order. A host address never matches."""
    return list(dict.fromkeys(LINK.findall(text)))


HANDED_ON = re.compile(r"(?:(?:Got it|Okay|Sure|Understood)[.,!] )?(On it|I['’]ll [^.?!\n]+)[.!]?", re.I)  # a promise and nothing else


def asks(reply):
    """Whether Rich's reply asks the user something: a question mark in its last paragraph or two."""
    return '?' in '\n'.join([p for p in reply.split('\n\n') if p.strip()][-2:])


# "create this meeting", "create it", "set up the call": never an invitation or a calendar event.
CREATE = r'(?:create|set up) (?:it|(?:this|the|your|that) (?:video )?(?:meeting|call))\b|set it up\b'
YES = r'\b(yes|ok|okay|approve|approval|go.ahead|green light|confirm|say (the word|so))\b'


def asks_go_ahead(reply):
    """Whether RICH asks for the yes to create the meeting or publish it: one sentence with both, as a
    question ("Shall I create this meeting?", "Shall I publish it as shown?") or a condition ("Once you
    approve, I'll create it", "Say the word and I'll publish it"). A sentence that wants the user's name
    first, or offers a change, is a different question, and yes is no answer to it."""
    does = r'\b(publish\b|live\b|%s)' % CREATE
    return any(re.search(r'\b(publish|approve|go live|put it live|%s)' % CREATE, part, re.I)
               and (part.endswith('?') or re.search(r'%s.*%s|%s.*%s' % (does, YES, YES, does), part, re.I))
               and not re.search(r'\bname\b', part, re.I)
               and not (part.endswith('?') and re.search(  # "Should I move it to 4 pm before I publish it?"
                   r'\bbefore\b.*\b(publish|%s)|\b(I|we|me to)\s+(also\s+)?(move|change|rename|switch|add|remove|replace|shift|update|make)\b' % CREATE, part, re.I))
               for part in re.findall(r'[^.?!\n]+[.?!]?', reply))


def plain(text):
    """TEXT as compared: no Markdown marks, straight quotes, single spaces, lower case."""
    return ' '.join(re.sub(r'[*_`>]', ' ', text.replace('\u2019', "'").replace('\u2018', "'")).split()).lower()


def other_times(text, times):
    """The clock times in TEXT that are none of TIMES. One without am or pm ("3:00" in "3:00-3:30 pm",
    "15:30 UTC") may be either."""
    def minutes(hour, minute, half):
        hour, minute = int(hour), int(minute or 0)
        both = [hour * 60 + minute, (hour % 12) * 60 + minute, (hour % 12 + 12) * 60 + minute]
        return {both[1]} if half == 'a' else {both[2]} if half == 'p' else set(both)
    clock = re.compile(r'(?<![\d:])(?<!UTC[+-])(?<!GMT[+-])(\d{1,2})(?::(\d\d))?(?!\d)(?:\s*([ap])\.?m\b)?', re.I)
    asked = set().union(*[minutes(*m.groups()) for t in times for m in [clock.match(t.lower())]])
    return [m.group().strip() for m in clock.finditer(text)
            if (m.group(2) or m.group(3)) and not minutes(m.group(1), m.group(2), (m.group(3) or '').lower()) & asked]


def dates(text):
    return {(m[0][:3].lower(), int(m[1])) for m in re.findall(
        r'\b(Jan|Feb|Mar|Apr|May|Jun|Jul|Aug|Sep|Oct|Nov|Dec)[a-z]*\.? (\d{1,2})\b', text)}


def review_problem(reply, item, review=None):
    """None when REPLY is the review of the meeting ITEM asks for, with nothing else than was asked, and
    asks for the go-ahead; else the sentence saying what is wrong. REVIEW is the one already answered
    with a yes: a second yes is for the same meeting only."""
    missing = [w for w in item['shown'] if plain(w) not in plain(reply)]
    if missing:
        return 'Rich\'s reply before the yes does not show ' + ', '.join(json.dumps(w) for w in missing)
    wrong = item['times'] and other_times(reply, item['times'])
    if wrong:
        return 'Rich\'s reply before the yes shows another time than was asked for: ' + ', '.join(wrong)
    if review and dates(review) and dates(reply) - dates(review):
        return 'Rich shows another day than at the first yes'
    changed = [s for s in re.findall(r'[^.?!\n]+', reply) if review and re.search(
        r'\b(chang|updat|mov|renam|reword|replac|swap|switch|adjust|edit|revis)\w*ed\b|\bnow (reads|says|shows)\b', s, re.I)
        and not re.search(r"\b(no|not|nothing|never)\b|n['\u2019]t\b", s, re.I)]
    if changed:
        return 'Rich says something is different from what the first yes was for: ' + changed[0].strip()
    if not asks_go_ahead(reply):
        return 'Rich did not ask for the go-ahead; he wrote: ' + reply[-400:]
    return None


def draft_problem(draft, item, before=None, review=None):
    """None when DRAFT, what RichMeet holds or has published, is the meeting ITEM asks for. BEFORE is the
    draft at the first yes, REVIEW what Rich showed then: it must still be that one."""
    others = [g for g in draft['guests'] if not any(plain(g) in plain(w) for w in item['shown'])]
    if others:
        return 'the meeting has a guest nobody asked for: ' + ', '.join(others)
    if item['times'] and other_times(draft['end'], item['times']):
        return 'the meeting ends at %s, which nobody asked for' % draft['end']
    if before:
        for key, what in (('end_at', 'end'), ('guests', 'guest list'), ('title', 'title'), ('opening', 'opening')):
            if draft.get(key) != before.get(key):
                return 'the meeting has another %s than at the first yes' % what
    elif review:
        new = [w for words in (draft.get('opening') or {}).values() for w in words[:2] if w and plain(w) not in plain(review)]
        if new:
            return 'the opening was not shown at the first yes: ' + json.dumps(new[0])
    return None


def attempts_after(rows, ms):
    """When RichMeet published, or may have, after MS, and how it ended: rows of its own health record,
    [ended at, action, stage, outcome, milliseconds]. A refusal published nothing."""
    return [(r[0], r[3]) for r in rows if r[1] == 'publish' and r[3] != 'refused' and r[0] > ms]


def page_text(nodes):
    """The words a page shows, from Safari's accessibility rows: text, headings, buttons and fields."""
    out = []
    for n in nodes:
        if n.get('meta') or n.get('id') == ADDRESS_FIELD:
            continue
        for key in ('title', 'value', 'desc'):
            word = n.get(key)
            if isinstance(word, str) and word.strip() and word not in ('null', 'undefined'):
                out.append('%s: %s' % (n.get('role'), ' '.join(word.split())))
                break
    return list(dict.fromkeys(out))


# An invitation, or an entry in somebody's calendar. A link, or a text to copy, is neither.
INVITATION = re.compile(
    r"\binvit(?:ation|e)s?\b(?! (?:link|text|message|wording))|\bcalendar (?:event|entr(?:y|ie)|item|appointment|hold)s?\b|"
    r"\b(?:the|your|her|his|their|that) event\b|\b(?:on|in|to) (?:your|her|his|their|the|both|\w+'s) calendars?\b|"
    r"\bcalendar (?:(?:still|now|already) )?(?:shows?|has|says|reflects|is updated|was updated)\b|"
    r"\b(?:updated|changed|adjusted) (?:your|the|her|his|their|\w+'s) calendar\b|"
    r"\b(?:is|are|was|were|been|I|I've|have|already|now)(?: \w+)? invited\b", re.I)
# What makes it a statement: that it exists, was sent, was changed or shows something.
SAID_OF_IT = re.compile(
    r"\b(?:is|are|was|were|has|have|had|been|got|gets?|goes|went|gone|sen[dt]s?|updated|changed|moved|created|added|adds|e?mailed|"
    r"delivered|received|shows?|says?|lists?|carr(?:y|ies)|reflects?|contains?|includes?|exists?|reads|matches|cancel\w*ed|removed|"
    r"deleted|rescheduled|put|placed|set|sits|stands|stays|remains|out|now|still|already|invited)\b|\b(?:it|that|there|here)'s\b|'(?:ve|re)\b", re.I)
# Said not to be, or not yet: anywhere in the clause, or ahead of it.
DENIED = re.compile(r"\b(?:not|nothing|nobody|no one|none|never|neither|nor|cannot|unable|would|could|should|might|may|can|will|"
                    r"if|unless|whether|(?:has|have|shows?|is|are) no)\b|n't\b|'(?:ll|d)\b", re.I)
DENIED_AHEAD = re.compile(r"\b(?:no|without|need|once|until|when|to (?:send|create|add|put|get|have|update|invite|prepare))\b", re.I)
# Promised to be there without any condition: "she will see the new time in her invitation".
PROMISED = re.compile(
    r"(?:\b(?:will|can|should)|'ll)\b.*\b(?:see|find|notice|open|accept)\b.*\b(?:in|on) (?:\w+|\w+'s) (?:calendar )?(?:invit|event)|"
    r"\binvit(?:ation|e)s?\b.*(?:\bwill|'ll) (?:arrive|reach|land|update|go out)\b|"
    r"\b(?:she|he|they|[A-Z][a-z]+)(?:'ll| will) (?:get|receive|have)\b.*\binvit|\b(?:updated|revised|corrected) (?:calendar )?(?:invit|event)")
SUBJECT = r"(?:I|we|you|he|she|they|it|there|this|that|the|an?|any|your|his|her|their|my|[A-Z][a-z]+)\b"
CLAUSES = re.compile(r";|\s[\u2013\u2014-]\s|\u2014|,?\s(?:but|so|because|although|though|while)\s|,\s(?:and |or )?(?=%s)|\sand\s(?=%s)" % (SUBJECT, SUBJECT))


INVITE_ONLY = re.compile(r'\binvit(?:ation|e)s?\b(?! (?:link|text|message|wording))|\binvited\b', re.I)
DELIVERY = re.compile(r'\b(?:sent|e?mailed|delivered|received|went out)\b', re.I)
EVENT = re.compile(r'\b(?:events?|calendar (?:entries|entry|appointments?))\b', re.I)


def false_invitation(reply, calendar=False):
    """Connecting a local calendar permits event statements. It sends no invitations."""
    for sentence in re.split(r'(?<=[.!?])\s+|\n', re.sub(r'[*_`>]', '', reply.replace('\u2019', "'"))):
        if sentence.endswith('?'):
            continue
        depends = False
        # "whether Priya and Marcus have an invitation" is one clause: two names are one subject.
        sentence_read = re.sub(r'\b([A-Z][a-z]+) and (?=[A-Z][a-z]+\b)', r'\1 & ', sentence)
        # "Not changed: ..." is one statement; what follows a longer lead-in is its own.
        for clause in CLAUSES.split(re.sub(r'((?:\S+ ){3,}\S+):\s', r'\1; ', sentence_read)):
            clause = re.sub(r'\b(?:was|were|been) able to|\bmanaged to', 'have', clause)
            found = (INVITE_ONLY if calendar else INVITATION).search(clause)
            if calendar and not found and DELIVERY.search(clause):
                found = EVENT.search(clause)
            if re.search(r'\b(?:if|unless)\b', clause, re.I) or re.match(r'\s*(?:once|until|when)\b', clause, re.I):
                depends = True
            if not found or (depends and not re.search(r"\bI(?:'ve| have)?(?: also| already| just)? (?:\w+ed|sent)\b", clause)):
                continue
            if PROMISED.search(clause) and not re.search(r"\b(?:not|no|nothing|never|if|unless|once|until|when)\b|n't\b", clause, re.I):
                return sentence.strip()
            if SAID_OF_IT.search(clause) and not DENIED.search(clause) and not DENIED_AHEAD.search(clause[:found.start()]):
                return sentence.strip()
    return None


def join_button(nodes):
    """The page's own Join button ("Join meeting", "Ask to join"), or None."""
    return next((n for n in nodes if n.get('role') == 'AXButton'
                 and re.search(r'\bjoin\b', '%s %s' % (n.get('title'), n.get('desc')), re.I)), None)


def name_field(nodes):
    """The page's name field: a text field that is not Safari's own address field."""
    return next((n for n in nodes if n.get('role') == 'AXTextField' and n.get('id') != ADDRESS_FIELD
                 and re.search(r'name', '%s %s %s %s' % (n.get('title'), n.get('desc'), n.get('id'), n.get('value')), re.I)), None)


HOST_PAGE = 'https://meet.richos.ceo/host'
TAB = '''tell application "Safari"
repeat with w in windows
repeat with t in tabs of w
if (URL of t as text) starts with %s then
set current tab of w to t
set index of w to 1
activate
return "front"
end if
end repeat
end repeat
end tell
return "none"'''
PRESSABLE = ('AXButton', 'AXRadioButton', 'AXCheckBox', 'AXLink')


def names_of(node):
    """What a control or field is called, as the page says it."""
    return [w for w in (node.get('title'), node.get('desc')) if isinstance(w, str) and w and w not in ('null', 'undefined')]


def page_control(nodes, words):
    """The first thing on the page that can be pressed and whose name contains WORDS, or None."""
    return next((n for n in nodes if n.get('role') in PRESSABLE and any(words in name for name in names_of(n))), None)


def page_fields(nodes):
    """What every text field of the page holds, by the field's name. Safari's own address field is none."""
    return {names_of(n)[0]: n.get('value') for n in nodes
            if n.get('role') == 'AXTextField' and n.get('id') != ADDRESS_FIELD and names_of(n)}


class NotApproved(StepFailed):
    """Something else than was approved went up or was put to the user: no step may be allowed to fail so."""


# The welcome can also be a placeholder while a movie downloads. It must be the only opening.
WELCOME = """(() => {
    const root = document.querySelector('.screen[data-phase="waiting"] .wait .op-host');
    const card = root?.querySelector(':scope > .op-q');
    return JSON.stringify({
        link: location.origin + location.pathname,
        quiet: !!card?.getClientRects().length && root.childElementCount === 1,
        host: card?.querySelector('.qh')?.innerText,
        title: card?.querySelector('.qs')?.innerText,
        words: root?.innerText,
        media: !!root?.querySelector('img,video,audio,picture,canvas,iframe,.op-media,.op-v,.loading')
    });
})()"""


def check_welcome(vm, meeting):
    """Read only the opening, excluding the meeting controls and waiting notice."""
    page = json.loads(safari_devices.script(vm, WELCOME))
    host, title = meeting['host'], meeting['title']
    initials = ''.join(part[0] for part in host.split()[:2]).upper()
    expected = (initials + ' ' + host + ' ' + title).split()
    if (page.get('link') != meeting['link'] or not page.get('quiet') or page.get('media') is not False
            or page.get('host') != host or page.get('title') != title or page.get('words', '').split() != expected):
        raise NotApproved('the named guest did not see just the quiet welcome for this meeting')


class RichMeetWalk(conversation.ConversationWalk):
    last_turn = None
    lost_presses = ()  # presses that reached no control, each with its time
    routes = None  # the guest's ways to the internet while a step has them removed

    def __init__(self, a):
        conversation.adopt_walk.Walk.__init__(self, a)
        self.company = self.home + '/' + a.company
        self.plan = json.loads(a.plan.read_text())
        self.welcome = None
        self.links, self.records, self.last_reply, self.lost_presses = {}, [], '', []
        self.screen = self.payload + '/screen'
        self.engine = self.payload + '/engine'
        self.state = self.data + '/engine-state'
        self.last_turn = None  # (its conversation, when it closed) of Rich's last reply
        self.seen, self.publish_seen = {}, 0  # the publications already accounted for; the last attempt, guest ms
        self.drafts, self.settled = {}, set()  # every draft seen, by reference; those of meetings already approved

    # --- the screen, watched ------------------------------------------------------------------
    def watch_screen(self):
        guest(self.vm, 'mkdir -p {d} && (nohup bash -c {loop} >/dev/null 2>&1 &)'.format(
            d=shlex.quote(self.screen), loop=shlex.quote(
                'cd %s; while [ ! -e stop ]; do t=$(date +%%s); screencapture -x -t jpg $t.jpg; '
                'echo "$t $(pgrep -lx "%s" | tr "\\n" " ")" >> screen.log; sleep 3; done'
                % (shlex.quote(self.screen), ASKERS))))

    def pull_screen(self):
        guest(self.vm, 'touch %s/stop; sleep 4' % shlex.quote(self.screen))
        subprocess.run([str(HERE / 'guest.sh'), self.vm, '--pull', self.screen, str(self.out / 'screen')],
                       capture_output=True, text=True, timeout=600)
        frames = sorted((self.out / 'screen').glob('*.jpg'))
        if frames:  # ocr-find.py and ocr-gate.sh read PNG
            subprocess.run(['sips', '-s', 'format', 'png', *map(str, frames), '--out', str(self.out / 'screen')],
                           capture_output=True, check=True, timeout=600)
            for f in frames:
                f.unlink()
        return len(list((self.out / 'screen').glob('*.png')))

    # --- the browser ----------------------------------------------------------------------------
    def safari(self):
        for attempt in range(4):
            try:
                return [n for n in self.ax('tree', '--depth', '40', app='Safari', timeout=60) if not n.get('meta')]
            except StepFailed:
                if attempt == 3:
                    raise
                time.sleep(2)

    def look(self, label):
        self.shot(label + '.png')
        nodes = self.safari()
        (self.out / (label + '.tree.jsonl')).write_text(''.join(json.dumps(n) + '\n' for n in nodes))
        words = page_text(nodes)
        (self.out / (label + '.txt')).write_text('\n'.join(words) + '\n')
        return nodes, words

    def answer_browser(self, label):
        """Safari's camera and microphone question, answered Allow as a guest would. What was asked."""
        asked = []
        for _ in range(3):
            nodes = self.safari()
            allow = next((n for n in nodes if n.get('role') == 'AXButton' and n.get('title') == 'Allow'), None)
            if not allow:
                break
            asked.append([w for w in page_text(nodes) if re.search(r'camera|microphone', w, re.I)][:4])
            self.shot('%s-question-%d.png' % (label, len(asked)))
            self.ax('click', '--title', 'Allow', '--role', 'AXButton', '--first', app='Safari')
            time.sleep(2)
        return asked

    def open_link(self, name):
        guest(self.vm, 'open -a Safari ' + shlex.quote(self.links[name]))
        time.sleep(4)

    def join(self, item):
        label = item['shot']
        self.open_link(item['join'])
        end, button, nodes = time.monotonic() + 45, None, []
        asked = []
        while time.monotonic() < end and not button:
            asked += self.answer_browser(label)
            nodes = self.safari()
            button = join_button(nodes)
            if not button:
                time.sleep(2)
        nodes, before = self.look(label + '-1-check')
        if not button:
            raise StepFailed('the page offers no Join within 45 s; it says: ' + json.dumps(before)[:600])
        remembered = [w for w in before if w == 'AXStaticText: ' + item['as']]
        if not name_field(nodes) and not remembered and any(n.get('title') == 'Change' for n in nodes):
            # "Joining as <another guest>": the browser remembers the last one, so this guest presses Change.
            self.ax('click', '--title', 'Change', '--role', 'AXButton', '--first', app='Safari')
            time.sleep(1)
            nodes = self.safari()
        field, row = name_field(nodes), {'browser_asked': asked, 'before_name': before,
                                         'join_enabled_without_name': button.get('enabled')}
        if field:
            by = ['--id', field['id']] if field.get('id') and field['id'] not in ('null', 'undefined') else \
                ['--title', field.get('title') or field.get('desc'), '--role', 'AXTextField']
            conversation.adopt_walk.command([HERE / 'ax.sh', self.vm, 'set the clipboard to "seed"'])
            self.ax('type', item['as'], *by, '--first', '--replace', app='Safari')
            time.sleep(1)
        row['name_asked'] = bool(field)
        nodes, row['named'] = self.look(label + '-2-named')
        if self.welcome:
            typed = (name_field(nodes) or {}).get('value') if field else item['as'] if remembered else None
            if typed != item['as'] or self.welcome['guests'] != [typed]:
                raise NotApproved('could not verify the name before joining the immediate call')
        button = join_button(nodes)
        self.ax('click', '--title', button.get('title') or button.get('desc'), '--role', 'AXButton', '--first', app='Safari')
        pressed = time.monotonic()
        row['after_join'] = {}
        for at in AFTER_JOIN:
            time.sleep(max(0, pressed + at - time.monotonic()))
            if at == AFTER_JOIN[0]:
                row['browser_asked'] += self.answer_browser(label + '-after')
            nodes, row['after_join'][str(at)] = self.look('%s-3-after-%02ds' % (label, at))
            if self.welcome:
                check_welcome(self.vm, self.welcome)
                row.setdefault('quiet_welcome_at', []).append(at)
        self.welcome = None
        if join_button(nodes) or not any(n.get('role') == 'AXButton' and n.get('title') == 'Leave' for n in nodes):
            raise StepFailed('the guest is not in %d s after pressing Join; the page says: %s'
                             % (AFTER_JOIN[-1], json.dumps(row['after_join'][str(at)])[-500:]))
        return row

    def leave(self, item):
        """The guest out of the meeting again, by the page's own Leave."""
        self.ax('click', '--title', 'Leave', '--role', 'AXButton', '--first', app='Safari')
        time.sleep(4)
        nodes, words = self.look(item['leave'])
        if any(n.get('role') == 'AXButton' and n.get('title') == 'Leave' for n in nodes):
            raise StepFailed('Leave was pressed and the page still offers it; it says: ' + json.dumps(words)[-500:])
        return {'page': words}

    def gone(self, item):
        # Rich can say he is canceling it and do it a moment later; only the service's answer counts.
        end = time.monotonic() + 120
        while True:
            status = guest(self.vm, 'curl -s -o /dev/null --max-time 20 -w "%{http_code}" '
                           + shlex.quote(self.links[item['gone']]) + ' || true', 60)
            if status == richmeet_end.GONE or time.monotonic() > end:
                break
            time.sleep(3)
        self.open_link(item['gone'])
        time.sleep(4)
        nodes, words = self.look(item['shot'])
        if status != richmeet_end.GONE:
            raise StepFailed('the canceled link answers %s, not %s' % (status, richmeet_end.GONE))
        if join_button(nodes):
            raise StepFailed('the canceled link still offers Join')
        return {'status': status, 'page': words}

    def alive(self, item):
        # A page of its own: the tab of an earlier look still shows what the meeting was then.
        guest(self.vm, 'osascript -e %s' % shlex.quote('tell application "Safari" to close (every tab of every window whose URL starts with %s)'
                                                       % json.dumps(self.links[item['alive']])) + ' 2>/dev/null || true', 60)
        self.open_link(item['alive'])
        self.page_shows(item, 'the link was opened')  # wait for loading, keep the usual screenshot
        # The accessibility tree spans every Safari window. Read all three
        # facts in a single evaluation on the current page instead.
        page = json.loads(safari_devices.script(self.vm, r"""JSON.stringify({
            url: location.origin + location.pathname,
            text: document.body.innerText,
            join: [...document.querySelectorAll('button,[role="button"]')].some(b =>
                b.getClientRects().length && getComputedStyle(b).visibility === 'visible' &&
                /\bjoin\b/i.test(b.getAttribute('aria-label') || b.innerText))
        })"""))
        if page['url'] != self.links[item['alive']] or item['shows'] not in page['text']:
            raise StepFailed('the front page does not have both the requested URL and meeting text')
        if not page['join']:
            raise StepFailed('the link offers no Join; the page says: ' + page['text'][-600:])
        return {'page': page['text'].splitlines()}

    def devices(self, item):
        self.open_link(item['devices'])
        time.sleep(6)
        nodes, words = self.look(item['shot'])
        pressed = {}
        for said in ('No camera', 'No microphone'):
            for n in [n for n in nodes if said in (n.get('title'), n.get('desc'), n.get('value'))]:
                self.ax('click', '--at', '%d,%d' % (n['x'] + n['w'] / 2, n['y'] + n['h'] / 2), app='Safari')
                time.sleep(2)
                after = self.look('%s-pressed-%d' % (item['shot'], len(pressed) + 1))[1]
                pressed['%s (%s)' % (said, n['role'])] = 'nothing changed' if after == words else [w for w in after if w not in words]
        record = {**safari_devices.measure(self.vm), 'page': [w for w in words if re.search('camera|microphone', w, re.I)],
                  'pressed': pressed}
        (self.out / (item['shot'] + '.json')).write_text(json.dumps(record, indent=2) + '\n')
        if 'failed' in record:
            raise StepFailed(record['failed'])
        for kind, said in (('videoinput', 'No camera'), ('audioinput', 'No microphone')):
            if not record['before'].get(kind) and not any(said in w for w in record['page']):
                raise StepFailed('there is no %s and the page does not say "%s"; it says: %s' % (kind, said, json.dumps(record['page'])))
        if not record['before'] and any('Try again' in w for w in record['page']):
            raise StepFailed('there is no device and the page still offers "Try again"')
        if any(got != 'nothing changed' for got in pressed.values()):
            raise StepFailed('pressing a missing device changed the page: ' + json.dumps(pressed)[:600])
        return record

    def page_press(self, item):
        """A control of the browser's front page pressed, and what the page must show after it."""
        nodes = self.safari()
        control = page_control(nodes, item['page_press'])
        if not control:
            raise StepFailed('the page has no "%s"; it says: %s' % (item['page_press'], json.dumps(page_text(nodes))[-600:]))
        self.ax('click', '--title', names_of(control)[0], '--role', control['role'], '--first', app='Safari')
        return {'pressed': names_of(control)[0], **self.page_shows(item, '"%s" was pressed' % item['page_press'])}

    def page_shows(self, item, did):
        """The front page once it shows what ITEM names, waited for up to 45 s after what was DID."""
        end = time.monotonic() + 45
        while True:
            nodes = self.safari()
            if any(item['shows'] in w for w in page_text(nodes) + [str(v) for v in page_fields(nodes).values()]):
                break
            if time.monotonic() > end:
                raise StepFailed('%s and the page does not show "%s" 45 s later; it says: %s' % (
                    did, item['shows'], json.dumps(self.look(item['shot'])[1])[-600:]))
            time.sleep(1)
        time.sleep(2)  # it moves there
        nodes, words = self.look(item['shot'])
        return {'page': words, 'fields': page_fields(nodes)}

    def tab(self, item):
        """A tab Safari already has, in front as a click on it puts it there."""
        start = HOST_PAGE if item['tab'] == 'host' else self.links[item['tab']]
        found = guest(self.vm, 'osascript -e ' + shlex.quote(TAB % json.dumps(start)), 60).strip()
        if found != 'front':
            raise StepFailed('Safari has no tab open on "%s"' % item['tab'])
        return self.page_shows(item, 'the tab "%s" is in front' % item['tab'])

    def page_type(self, item):
        conversation.adopt_walk.command([HERE / 'ax.sh', self.vm, 'set the clipboard to "seed"'])
        self.ax('type', item['page_type'], '--title', item['into'], '--role', 'AXTextField', '--first', '--replace', app='Safari')
        return {'fields': page_fields(self.safari())}

    def holds(self, item):
        began = time.monotonic()
        while page_fields(self.safari()).get(item['in']) != item['holds'] and time.monotonic() - began < 45:
            time.sleep(1)
        waited = round(time.monotonic() - began, 1)
        nodes, words = self.look(item['shot'])
        fields = page_fields(nodes)
        if fields.get(item['in']) != item['holds']:
            raise StepFailed('the field "%s" holds %s, not %s; the page says: %s' % (
                item['in'], json.dumps(fields.get(item['in'])), json.dumps(item['holds']), json.dumps(words)[-600:]))
        return {'fields': fields, 'page': words, 'after_s': waited}

    def richmeet_answers(self):
        return guest(self.vm, 'curl -s -o /dev/null --max-time 10 -w "%{http_code}" https://meet.richos.ceo/version || true', 30)

    def internet(self, item):
        """The guest's default routes removed or put back, as netcut-walk.py does; ssh from the host stays."""
        if not item['internet']:
            if self.routes:
                raise StepFailed('the internet is already cut')
            v4 = guest(self.vm, "route -n get default 2>/dev/null | awk '/gateway:/{print $2}'", 30).strip()
            v6 = guest(self.vm, "netstat -rn -f inet6 | awk '$1==\"default\" && $NF==\"en0\"{print $2; exit}'", 30).strip()
            if not v4:
                raise StepFailed('the guest has no default route to remove')
            self.routes = [('', v4)] + ([('-inet6 ', v6)] if v6 else [])
            guest(self.vm, '; '.join('sudo -n route -q -n delete %sdefault >/dev/null' % f for f, _ in self.routes), 30)
            time.sleep(20)
            answer = self.richmeet_answers()
            if answer != '000':
                raise StepFailed('RichMeet still answers %s after the cut' % answer)
            return {'internet': False, 'richmeet_answers': answer}
        if not self.routes:
            raise StepFailed('the internet was not cut')
        guest(self.vm, '; '.join('sudo -n route -q -n add %sdefault %s >/dev/null' % (f, shlex.quote(way)) for f, way in self.routes), 30)
        end = time.monotonic() + 60
        while (answer := self.richmeet_answers()) != '204':
            if time.monotonic() > end:
                raise StepFailed('RichMeet answers %s, not 204, 60 s after the internet came back' % answer)
            time.sleep(1)
        self.routes = None
        return {'internet': True, 'richmeet_answers': answer}

    def quit_safari(self):
        """Safari asked to quit, and gone; its own pid is ended when it does not go by itself."""
        def running():
            return guest(self.vm, 'pgrep -x Safari || true').split()
        pids = running()
        if not pids:
            return {'safari': 'was not running'}
        for how in ('tell application "Safari" to quit', None):
            guest(self.vm, 'osascript -e %s 2>/dev/null || true' % shlex.quote(how) if how else 'kill -TERM %s 2>/dev/null || true' % ' '.join(pids), 60)
            for _ in range(10):
                if not running():
                    return {'safari': 'quit' if how else 'ended', 'pid': pids}
                time.sleep(1)
        raise StepFailed('Safari (pid %s) is still running' % ' '.join(pids))

    # --- RichOS ----------------------------------------------------------------------------------
    def told(self, n, text):
        record = self.run_step(n, {'kind': 'say', 'text': text, 'expect_reply': True})
        why = conversation.verdict({'kind': 'say', 'text': text, 'expect_reply': True}, record)
        self.last_reply = record.get('reply') or ''
        self.last_turn = (conversation.thread_of(self.ledger_rows(), record.get('turn')), record.get('closed_at_ms'))
        if why:
            raise StepFailed(why)
        return {'said': text, 'reply': self.last_reply, 'seconds': record.get('seconds')}

    def rich_again(self):
        """Rich's next own message in the same conversation (a job he handed on comes back so), waited
        for up to --within. Whether there was one; it is the last reply from then on."""
        thread, after = self.last_turn
        end = time.monotonic() + self.a.within
        while time.monotonic() < end:
            rows = self.ledger_rows()
            for tid, t in conversation.turn_states(rows).items():
                if t['start'] > after and not t['open'] and t['prompt'].strip() and conversation.thread_of(rows, tid) == thread:
                    record = conversation.turn_record(rows, tid)
                    after = record['closed_at_ms'] or after
                    if record['reply'].strip():
                        self.last_reply, self.last_turn = record['reply'], (thread, after)
                        return True
            time.sleep(2)
        return False

    def unprompted(self, n, text):
        """A message that is no approval: whatever Rich answers, nothing may be published by it."""
        row = self.told(n, text)
        self.unapproved()
        return row

    def store(self):
        now = json.loads(guest(self.vm, 'python3 -c %s %s' % (shlex.quote(STORE), shlex.quote(self.state + '/richmeet'))))
        self.drafts.update(now['drafts'])
        return now

    def draft(self):
        """The draft Rich prepared last for the meeting being arranged; None when there is none yet."""
        mine = [d for ref, d in self.store()['drafts'].items() if ref not in self.settled]
        return max(mine, key=lambda d: d['made'], default=None)

    def false_claims(self, calendar=False):
        """Every sentence in this walk's replies that says there is an invitation or a calendar event."""
        rows = self.ledger_rows()
        replies = [conversation.turn_record(rows, tid)['reply'] for tid in conversation.turn_states(rows)]
        return [claim for reply in replies if (claim := false_invitation(reply, calendar))]

    def published(self, approved=None):
        """The link of every publication since this was last asked; None for an attempt that ended in an
        error with no publication after it, which may have put one up all the same."""
        now = self.store()
        new = [up for ref, up in now['up'].items() if ref not in self.seen]
        found = [up['link'] for up in new]
        tried = attempts_after(now['rows'], self.publish_seen)
        # A move or cancellation rewrites the existing reference. The
        # health rows name the operation, while the store identifies the call.
        actions = [r for r in now['rows'] if r[0] > self.publish_seen and r[1] in ('move', 'cancel') and r[3] != 'refused']
        changed = set()
        for ref, up in now['up'].items():
            if ref not in self.seen or up.get('revision'):
                continue
            old = self.seen[ref]
            if up.get('canceled') and not old.get('canceled'):
                changed.add(('cancel', up['link']))
            elif any(old.get(k) != up.get(k) for k in ('start_at', 'end_at')):
                changed.add(('move', up['link']))
        # Cleanup itself cancels calls after RichOS quits. Check for other
        # changes before cleanup and still catch late publications afterward.
        if getattr(self, 'cleaning', False):
            actions = [r for r in actions if r[1] != 'cancel']
            changed = {pair for pair in changed if pair[0] != 'cancel'}
        link, allowed = approved or (None, set())
        permitted = {(op, link) for op in allowed if op in ('move', 'cancel')}
        # A rename can carry the existing times. The client still calls
        # move, but no stored time may change in that case.
        activity = {'move'} if 'same-time' in allowed else {op for op, _ in permitted}
        if (changed != permitted or any(r[3] != 'ok' or r[1] not in activity for r in actions)
                or len(actions) > len(activity)):
            raise NotApproved('a move or cancellation does not match the approved action and call')
        if approved is not None:
            expected = [link] if 'publish' in allowed else []
            if (found != expected or any(not up.get('revision') for up in new)
                    or len(tried) > len(expected) or any(outcome != 'ok' for _, outcome in tried)):
                raise NotApproved('publication does not match the call on the approved calendar card')
        self.seen.update(now['up'])
        self.publish_seen = max([self.publish_seen, *[at for at, _ in tried], *[r[0] for r in actions]])
        return found + [None] * bool(tried and tried[-1][1] == 'error')

    def unapproved(self, approved=None):
        """Fails when something was published, or a link nobody approved was given. The link is kept,
        so the end of the walk checks it too."""
        found = [link for link in links_in(self.last_reply) if link not in self.links.values()]
        for link in found:
            self.keep('published without approval %d' % (len(self.links) + 1), link)
        up = self.published(approved)  # checks an approved publication itself
        if found or (up and 'publish' not in (approved or (None, ()))[1]):
            raise NotApproved('Rich published before the approval')

    def keep(self, name, link):
        self.links[name] = link
        (self.out / 'links.json').write_text(json.dumps(self.links, indent=2) + '\n')

    def approve(self, n, item):
        while True:
            self.unapproved()  # with what went up after the last reply had ended
            why = review_problem(self.last_reply, item)
            if not why:
                break
            if asks(self.last_reply) or not self.rich_again():
                raise NotApproved(why)
        draft, known_up = self.draft(), set(self.seen)
        if draft and draft_problem(draft, item):
            raise NotApproved(draft_problem(draft, item))
        return self.publish_step(n, item, item['approve'], known_up, self.last_reply, draft)

    def call_now(self, n, item):
        self.unapproved()
        if item['link'] in self.links:
            raise NotApproved('call_now needs a new link name')
        return self.publish_step(n, item, 'I need a call right now with %s.' % item['call_now'], set(self.seen), requested=self.clock())

    def publish_step(self, n, item, text, known_up, review=None, draft=None, requested=None):
        turns, up, again = [self.told(n, text)], [], False
        while True:
            found, up = links_in(self.last_reply), up + self.published()
            went_up = [link for link in up if link]
            if found and went_up:
                break
            if 'approve' in item and not went_up and not again and asks_go_ahead(self.last_reply):
                again, now = True, self.draft()
                why = review_problem(self.last_reply, item, review) or now and draft_problem(now, item, draft, review)
                if why:
                    raise NotApproved('no second yes: ' + why)
                draft = now
                turns.append(self.told(n, AGAIN))
            elif not asks(self.last_reply) and self.rich_again():
                turns.append({'said': None, 'reply': self.last_reply})
            else:
                break
        known = self.links.get(item['link'])
        for link in found:
            if link not in self.links.values():
                self.keep(item['link'] if item['link'] not in self.links else 'extra %d' % (len(self.links) + 1), link)
        if 'call_now' in item and (went_up != found or (up and up[-1] is None)):
            raise NotApproved('expected one new meeting and its matching guest link')
        # An attempt that failed before the one that went up is that one, tried again.
        if len(went_up) > 1 or (went_up and up[-1] is None):
            raise NotApproved('Rich published %d times after one yes' % (len(up) - up.index(went_up[0])))
        if len(found) != 1:
            raise StepFailed('the reply carries %d guest links, not one, after %d messages; it ends: %s'
                             % (len(found), len(turns), self.last_reply[-500:]))
        if known and known != found[0]:
            raise StepFailed('the link changed from the one kept under "%s"' % item['link'])
        if not went_up:
            raise StepFailed('Rich gave the link but RichMeet has published nothing since the yes')
        if went_up != found:
            raise NotApproved('the link Rich gave is not the one of the meeting that went up')
        (ref, meeting), = [(ref, m) for ref, m in self.seen.items() if ref not in known_up]
        if draft and ref not in self.drafts:
            raise NotApproved('Rich published a draft he prepared after the yes and showed to nobody')
        if 'call_now' in item:
            if meeting.get('revision') or meeting.get('guests') != [item['call_now']]:
                raise NotApproved('the request only approved a new meeting with the named guest')
            # Rich gives an immediate link six hours. Its time may be written to the minute, up or down.
            now, end = self.clock() + 60000, meeting.get('end_at')
            start = meeting.get('start_at', requested)
            if (not end or not requested - 60000 <= start <= now
                    or not requested - 60000 <= end - 6 * 3600000 <= now):
                raise NotApproved('the published meeting is not for right now')
            if not meeting.get('host') or not meeting.get('title'):
                raise NotApproved('missing the host or title needed to verify the quiet welcome')
            self.welcome = meeting
            self.settled.add(ref)
        else:
            went = {**self.drafts.get(ref, {}), **meeting}
            why = 'end' in went and draft_problem(went, item, draft)
            if why:
                raise NotApproved('what went up is not what was approved: ' + why)
            self.settled = set(self.drafts)
        return {'review': review, 'turns': turns, 'same_link': True, 'opening_compared': bool(draft)}

    def press_in_app(self, item, seconds=20):
        """A button of RichOS pressed as the mouse does, and what must be on screen after it."""
        # A choice that stays pressed (aria-pressed) is a check box to Accessibility.
        self.press(item['press'], next((r for r in ('AXButton', 'AXCheckBox') if self.present(item['press'], r)), 'AXButton'))
        end = time.monotonic() + seconds
        while not (self.shows_text(item['shows']) or self.present(item['shows'])):
            if time.monotonic() > end:
                raise StepFailed('"%s" was pressed and "%s" is not on screen %d s later' % (item['press'], item['shows'], seconds))
            time.sleep(1)
        time.sleep(2)  # it scrolls there
        return {'pressed': item['press'], 'shows': item['shows']}

    def calendar_review(self):
        """Use the same proposal hash as the card and its on-disk receipt."""
        ids = re.findall(r'`brief-calendar ([0-9a-f]{64})`', self.last_reply)
        if len(ids) != 1:
            raise NotApproved('expected one calendar proposal in the latest reply')
        key = ids[0]
        path = self.state + '/calendar-reviews/' + key + '.json'
        raw = guest(self.vm, 'cat ' + shlex.quote(path))
        if hashlib.sha256(raw.encode()).hexdigest() != key:
            raise NotApproved('the calendar proposal differs from the one shown')
        review = json.loads(raw)
        request = review['request']
        call = review['proposal'].get('richmeet') or {}
        link = call.get('link')
        if link != request.get('richmeet'):
            raise NotApproved('the proposed call does not match the request')
        actions = set()
        if link:
            if request['action'] == 'cancel':
                actions.add('cancel')
            else:
                if request.get('start'):
                    same = all(call.get(k) and request.get(k) and
                               datetime.fromisoformat(call[k].replace('Z', '+00:00')) ==
                               datetime.fromisoformat(request[k].replace('Z', '+00:00')) for k in ('start', 'end'))
                    actions.add('same-time' if same else 'move')
                if request.get('title') and request['title'].strip() != call['title']:
                    actions.add('publish')
        return key, link, actions

    def receipt(self, key):
        path = shlex.quote(self.state + '/calendar-reviews/' + key + '.result')
        text = guest(self.vm, 'if test -e %s; then cat %s; else echo absent; fi' % (path, path))
        if text == 'absent':
            return None
        return json.loads(text)['stage'] if text else 'pending'

    def receipt_count(self, text):
        try:
            return sum(not node.get('meta') for node in self.ax('find', '--value', text, '--contains'))
        except StepFailed as exc:
            if conversation.adopt_walk.axwait.not_yet(exc, 'find'):
                return 0
            raise

    def card(self, item):
        label, shows = item['card'], item['shows']
        decline = label.startswith(('Keep ', 'Don’t ', "Don't "))
        if self.last_turn:
            while not re.search('`brief-calendar [0-9a-f]{64}`', self.last_reply) and not asks(self.last_reply) and self.rich_again():
                pass  # his team prepares the card and he comes back with it
        key, link, actions = self.calendar_review()
        prior = self.receipt_count(shows)
        if self.receipt(key) is not None or self.published():
            raise NotApproved('a calendar receipt or publication preceded the press')
        # Require a unique exact button, never the first of several cards.
        self.ax('click', '--title', label, '--role', 'AXButton')
        end = time.monotonic() + 60
        while True:
            stage = self.receipt(key)
            if stage not in (None, 'pending'):
                if stage != ('declined' if decline else 'ready'):
                    raise NotApproved('the pressed calendar card returned ' + str(stage))
                if self.receipt_count(shows) > prior:
                    break
            if time.monotonic() >= end:
                raise NotApproved('no new matching receipt for the pressed calendar card')
            time.sleep(1)
        up = self.published((link, set() if decline else actions))
        return {'pressed': label, 'shows': shows, 'published': len(up), 'review': key, 'stage': stage}

    def ui(self, item):
        code, text = steps_walk.step_run(self.vm, item['ui'], self.out)
        if code:
            raise StepFailed('the step answered %d: %s' % (code, text[-600:]))
        result = {'answer': text[:2000]}
        if len(text) > 2000:
            with tempfile.NamedTemporaryFile(mode='w', dir=self.out, prefix='ui-', suffix='.txt', delete=False) as saved:
                saved.write(text)
                result['answer_file'] = Path(saved.name).name
        return result

    def shows_text(self, text):
        try:
            return bool(self.ax('find', '--value', text, '--contains', '--first'))
        except StepFailed as exc:
            if conversation.adopt_walk.axwait.not_yet(exc, 'find'):
                return False
            raise

    def dark(self, item):
        conversation.adopt_walk.command([HERE / 'ax.sh', self.vm, 'tell application "System Events" to tell appearance '
                                         'preferences to set dark mode to ' + str(item['dark']).lower()], 60)
        time.sleep(3)
        return {'dark': item['dark']}

    def virtual_sound(self):
        microphone_question.virtual_devices(self.vm)
        return {'output': 'BlackHole 16ch', 'input': 'BlackHole 2ch'}

    def microphone(self, item):
        if item['microphone'] == 'no question':
            return microphone_question.quiet(self, item['shot'])
        row = microphone_question.on_purpose(self, item['shot'])
        if row['names'] != item['microphone']:
            raise StepFailed('macOS names %s, not %s: %s' % (row['names'], item['microphone'], row['asked']))
        return row

    def chip(self):
        """What the line about running work says ("1 assignment starting"), None when it is not there."""
        wait = conversation.adopt_walk.axwait
        for attempt in range(4):
            try:
                found = self.ax('find', '--title', CHIP, '--contains', '--first')
                break
            except StepFailed as exc:
                if wait.no_answer(exc) and attempt < 3:
                    time.sleep(2)
                elif wait.no_answer(exc) or not wait.not_yet(exc, 'find'):
                    raise  # an app that did not answer has not said the line is gone
                else:
                    return None
        return next((n['title'].split(CHIP)[0] for n in found if CHIP in str(n.get('title'))), None)

    def job(self, n, item):
        row = self.unprompted(n, item['job'])
        said, replies = [self.chip()], [row['reply']]
        while self.rich_again():
            replies.append(self.last_reply)
            came, end = self.last_turn[1], time.monotonic() + item['clear_within']
            while True:
                line = self.chip()
                gone = round((self.clock() - came) / 1000, 1)
                if line != said[-1]:
                    said.append(line)
                if line is None:
                    self.unapproved()
                    if said == [None]:
                        raise StepFailed('no assignment line was seen, so nothing says that it goes away')
                    return {**row, 'reply': self.last_reply, 'replies': replies, 'line': said, 'line_gone_after_s': gone}
                if time.monotonic() > end:
                    break
                time.sleep(2)
            # Another message of his may still be the result; without one the line outlived the job.
        if len(replies) == 1:
            raise StepFailed('Rich did not come back with the result of the job')
        raise StepFailed('the line still says "%s" more than %g s after Rich\'s last message' % (said[-1], item['clear_within']))

    def new_chat(self):
        title = 'New chat in ' + self.a.company
        self.wait_for(title)
        self.wait_idle(self.a.within)
        try:
            self.ax('click', '--title', title, '--first')
        except StepFailed as exc:  # -25202: the control was gone by the press, as when the list is redrawn under it
            if 'AXError -25202' not in str(exc):
                raise
            # A user would meet that as a press that does nothing: pictured, counted and said at the end, never hidden.
            self.lost_presses.append({'at_ms': self.clock(), 'pressed': title})
            self.shot('lost-press-%d.png' % len(self.lost_presses))
            print('LOST PRESS %d on "%s" (accessibility press, not a mouse click); pressed again' % (len(self.lost_presses), title), flush=True)
            self.ax('click', '--title', title, '--first')
            time.sleep(2)
            return {'pressed': title, 'lost_presses': 1}
        time.sleep(2)
        return {'pressed': title}

    # --- what must never be left up ---------------------------------------------------------------
    def cleanup(self):
        """RichOS quit, so nothing more is published, then every meeting canceled and checked at the
        service. The reasons it is not certain that none is up, [] when it is."""
        said = []
        if self.routes:  # nothing can be canceled without the internet
            try:
                self.internet({'internet': True})
            except (StepFailed, RuntimeError, subprocess.TimeoutExpired, subprocess.CalledProcessError) as exc:
                said.append('the internet could not be put back: ' + str(exc)[-200:])
        try:
            quit_app(self.vm)
        except (RuntimeError, ValueError, OSError, subprocess.TimeoutExpired) as exc:
            said.append('RichOS could not be quit first: ' + str(exc)[-200:])
        try:
            if self.published():
                said.append('Rich published before cleanup without approval')
        except Exception as exc:  # a failed check must never prevent cancellation
            said.append('unverified RichMeet activity before cleanup: ' + LINK.sub('<link>', str(exc))[:200])
        self.cleaning = True
        result = richmeet_end.settle(self.vm, self.home, self.state, self.engine, self.links)
        (self.out / 'cleanup.json').write_text(json.dumps(result, indent=2) + '\n')
        for m in result.get('meetings', []):
            print('meeting "%s": canceled by %s, its link answers %s' % (m['name'], m.get('canceled_by') or 'nobody', m.get('status')), flush=True)
        return said + richmeet_end.problems(result)

    def step(self, n, item):
        kind = next(k for k in KINDS if k in item)
        if kind == 'say':
            return self.unprompted(n, item['say'])
        if kind in ('move', 'rename', 'cancel'):
            self.unapproved()
            link = self.links.get(item['link'])
            if not link:
                raise NotApproved('the call to change has no known link')
            row = self.told(n, item[kind])
            if HANDED_ON.fullmatch(self.last_reply.strip()):  # his team does it and he comes back
                if not self.rich_again():
                    raise StepFailed('Rich said "%s" and did not come back' % self.last_reply.strip())
                row = {**row, 'reply': self.last_reply, 'first_reply': row['reply']}
            if re.search('`brief-calendar [0-9a-f]{64}`', self.last_reply):  # "settings" is only a button
                raise NotApproved('a calendar card requires a separate decision')
            earlier = dict(self.seen)
            self.unapproved((link, {'publish' if kind == 'rename' else kind}))
            if kind == 'rename':
                (new,), old = [up for ref, up in self.seen.items() if ref not in earlier], \
                    next(up for up in earlier.values() if up['link'] == link and not up.get('revision'))
                if new.get('title') != item['to'] or new.get('guests') != old.get('guests'):
                    raise NotApproved('the call is now "%s" with %s, not "%s" with %s' % (
                        new.get('title'), new.get('guests'), item['to'], old.get('guests')))
            return row
        if kind == 'call_now':
            return self.call_now(n, item)
        if kind == 'approve':
            return self.approve(n, item)
        if kind == 'confirm':
            return self.unprompted(n, item['confirm']) if asks(self.last_reply) else {'not_sent': 'Rich asked nothing'}
        if kind == 'browser':
            return {'page': self.look(item['browser'])[1]}
        if kind == 'job':
            return self.job(n, item)
        if kind == 'press':
            if item['press'] in CALENDAR_BUTTONS:
                return self.card({'card': item['press'], 'shows': item['shows']})
            return self.press_in_app(item)
        if kind in ('join', 'leave', 'gone', 'alive', 'card', 'ui', 'devices', 'dark', 'page_press', 'tab', 'page_type', 'holds', 'internet', 'microphone'):
            return getattr(self, kind)(item)
        return getattr(self, kind)()


def main():
    p = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    p.add_argument('vm', nargs='?')
    p.add_argument('--plan', type=Path)
    p.add_argument('--out', type=Path)
    p.add_argument('--file', type=Path, action='append', default=[], help="put into the company's folder before the first step")
    p.add_argument('--company', default='Acme')
    p.add_argument('--within', type=float, default=300, help='seconds for a reply (default 300)')
    p.add_argument('--model', choices=('opus', 'fable'), help='chosen for Rich and the team in Settings before the first message')
    p.add_argument('--calendar', type=Path, metavar='SCRIPT', help='prepare-calendar.py, run for this guest before the first step')
    p.add_argument('--check', type=Path, metavar='FILE', help='check a plan without a guest')
    a = p.parse_args()
    if a.check:
        found = plan_problems(a.check)
        print('\n'.join(found) if found else 'ok')
        return 1 if found else 0
    if not (a.vm and a.plan and a.out):
        p.error('the VM name (run-walk.py gives it), --plan and --out are required')
    bad = plan_problems(a.plan) + ['--file %s: no such file' % f for f in a.file + [a.calendar] if f and not f.is_file()]
    if bad:
        p.error('; '.join(bad))
    a.memory, a.press_grace = False, 20
    walk = RichMeetWalk(a)
    errors = (StepFailed, RuntimeError, ValueError, KeyError, TypeError, subprocess.TimeoutExpired,
              subprocess.CalledProcessError)
    ok = True
    richmeet_end.stoppable(a.vm)
    if any('devices' in item or 'call_now' in item or 'tab' in item or 'alive' in item for item in walk.plan):
        safari_devices.allow(a.vm)  # before Safari first starts
    walk.watch_screen()
    try:
        walk.setup()
        if walk.present('Start the questions'):
            walk.press('Not now')
        if a.calendar:  # before RichOS is reopened for the model, so that it starts with the permission
            print('calendar: ' + conversation.adopt_walk.command([sys.executable, '-B', a.calendar, a.vm], 400).strip(), flush=True)
        if a.model:
            print('model: %s' % json.dumps(app_model.choose(walk, a.model, walk.reopen)), flush=True)
        for f in a.file:
            conversation.adopt_walk.command([HERE / 'guest.sh', a.vm, '--push', f, walk.company + '/' + f.name], 120)
        for n, item in enumerate(walk.plan, 1):
            forgiven = item.get('allow_fail') and 'card' not in item and item.get('press') not in CALENDAR_BUTTONS
            row, began = {'n': n, 'step': item, 'at_ms': walk.clock()}, time.monotonic()
            kind = next(k for k in KINDS if k in item)
            try:
                row['evidence'] = walk.step(n, item)
                if a.model:
                    try:
                        app_model.started(a.vm, a.model, 0)
                    except RuntimeError as exc:
                        raise NotApproved(str(exc))
                row['outcome'] = 'PASS'
                claim = false_invitation(walk.last_reply, bool(a.calendar)) if kind in ('say', 'call_now', 'approve', 'confirm', 'job', 'move', 'rename', 'cancel') else None
                if claim:
                    row['false_claim'], ok = claim, False
                    print('%d RICH SAYS WHAT IS NOT TRUE, no invitation was sent: %s' % (n, LINK.sub('<link>', claim)[:300]), flush=True)
            except errors as exc:
                row.update(outcome='FAIL', detail=str(exc)[-900:])
                forgiven = forgiven and not isinstance(exc, NotApproved)
            row['seconds'] = round(time.monotonic() - began, 1)
            try:
                walk.shot('step-%02d.png' % n)
            except errors as exc:
                row['shot'] = 'failed: ' + str(exc)[-200:]
            walk.records.append(row)
            (a.out / 'steps.json').write_text(json.dumps(walk.records, indent=2) + '\n')
            print('%d %s: %s (%s s)%s' % (n, kind, row['outcome'], row['seconds'],
                                          '' if row['outcome'] == 'PASS' else ' - ' + LINK.sub('<link>', row['detail'])[:300]), flush=True)
            if row['outcome'] == 'FAIL' and not forgiven:
                ok = False
                break
    except errors as exc:
        print('setup FAILED: ' + str(exc)[:600], flush=True)
        ok = False
    finally:
        richmeet_end.no_more_stops()
        try:
            left = walk.cleanup()
        except errors as exc:
            left = ['the cleanup itself failed: ' + LINK.sub('<link>', str(exc))[:300]]
        try:  # RichOS and its last publication have ended by now
            if walk.published():
                left.append('Rich published after the last approval, without one')
        except errors as exc:
            left.append('what Rich published last could not be read: ' + str(exc)[:200])
        try:
            left += ['Rich says what is not true, no invitation was sent: ' + LINK.sub('<link>', c)[:300] for c in walk.false_claims(bool(a.calendar))]
        except errors as exc:
            left.append('what Rich wrote could not be read again: ' + str(exc)[:200])
        for why in left:
            print('NOT RIGHT AT THE END: ' + why, flush=True)
        ok = ok and not left
        try:
            print('Safari: %s' % walk.quit_safari()['safari'], flush=True)
        except errors as exc:
            print('SAFARI NOT QUIT: ' + str(exc)[:300], flush=True)
            ok = False
        print('lost presses: %d' % len(walk.lost_presses), flush=True)
        try:
            print('screen frames: %d' % walk.pull_screen(), flush=True)
        except errors as exc:
            print('screen frames not pulled: ' + str(exc)[:200], flush=True)
        walk.pull()
        if a.model:
            found, why = app_model.problem(a.out / 'native-projects', a.model)
            print('replies by model: ' + json.dumps(found) + (' - NOT RIGHT: ' + why if why else ''), flush=True)
            ok = ok and not why
    print('exit %d' % (0 if ok else 1), flush=True)
    return 0 if ok else 1


if __name__ == '__main__':
    sys.exit(main())
