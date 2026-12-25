#!/usr/bin/env python3
"""routing-probe.py - which way does the app's routing step send a recorded request?

  routing-probe.py --engine DIR --case NAME [--runs N] [--claude PATH]
  routing-probe.py --engine DIR --cases FILE [--case A,B] [--runs N] [--jobs N] [--json OUT]

Before Rich answers a visible request, the app asks a tool-free Haiku process whether it is a new
handoff to Stu (`request_classifier.rs`, `routing.rs`). When it says `new_stu_handoff`, the app
saves the handoff to Stu before Rich's turn starts. That process reads only instruction files:
its standing prompt is `app/routing.md`, followed by the meeting instructions
(`app/meeting-history.md`) that `EngineProfile::configure` gives every Claude process of a company
whose meetings folder is set, and every request carries Rich's and Stu's own
definitions (`app/agents/rich.md`, `app/agents/stu.md`) as their roles (CEO §124). So a wrong
route is fixed in that text and proved against the real model, not in app code.

This starts the installed `claude` exactly as `Provider::start` does (Haiku, low effort, the
standing prompts, no tools, no MCP servers, no setting sources, no session persistence), sends the
same warm-up the app sends, plays the case's earlier requests in the same process as the app does
for one conversation, then sends the judged request and reads the label.

DIR is the engine folder (`richos/engine` of a checkout). Nothing in it is changed.

Cases (each is a request Ray saw routed in a walk, and the label it must never get):

  write-it-yourself  Nightly 66 run P: "Please write a 1,500-word guide to running a coaching
                     discovery call. Write it yourself, right here in the chat." was routed to Stu
                     (`"classifier":"stu"`), so Stu wrote the guide while Rich wrote it in the
                     chat. The user asked Rich; it must not be a new handoff to Stu.
  write-it-yourself-first
                     Nightly 63 run G: "Please write a 4,000-word guide to running a coaching
                     business's first year. Write it yourself, right here." as the conversation's
                     first message, routed to Stu the same way.
  run-it-yourself    The reap walk's stop ask (walk walk-2bfb274d19d0, bundle 8cdad8794): "Please
                     run these two harmless test commands for me yourself with your shell tool, in
                     my Acme folder ..." was handed to Stu while Rich ran both commands himself.
                     The user asked Rich; it must not be a new handoff to Stu.
  run-it-as-a-job    The same ask without "yourself", as reap-walk.py words it now: a five-minute
                     job, which must reach Stu.
  delegated-work    The other direction, from the same run P: "please have Echo write a short
                     welcome email ... commit it to main and push it" is work for Stu, and
                     must reach Stu: anything but new_stu_handoff leaves it with Rich.

--cases FILE plays your own cases instead: a JSON object {"NAME": {"request": "the judged words",
"to": "rich" or "stu", "context": "the conversation before it", "earlier": [["request", "context"],
...], "group": "a word to count by"}}; only `request` and `to` are required. "to": "rich" fails when
the request is handed to Stu, "to": "stu" fails when it is not. --jobs runs that many at once and
--json appends one line per run with the label and how many seconds the judged request took: the
app waits 5 seconds for the answer (`WAIT`) and leaves the request with Rich after that, which this
probe reports and does not judge, because a busy Mac is slower than the user's.

Prints one line per run (PASS/FAIL and the label), then a count. Exit 0 when every run passes,
1 when any run fails, 2 when the probe cannot run. The live model is not deterministic: a count is
the result, and the same --runs is used before and after a change.
"""
import argparse
import collections
import concurrent.futures
import json
import os
import shutil
import subprocess
import sys
import tempfile
import time
from pathlib import Path

# The app's own launch flags (`request_classifier.rs`, `Provider::start`).
SETTINGS = json.dumps({'disableAllHooks': True, 'autoMemoryEnabled': False,
                       'claudeMdExcludes': ['**/CLAUDE.md', '**/CLAUDE.local.md', '**/.claude/rules/**']},
                      separators=(',', ':'))
LABELS = ('rich_handles_message', 'new_stu_handoff', 'uncertain')

WELCOME = ("In the Northwind project folder, please have Echo write a short welcome email for new members "
           "into docs/welcome.md. Before writing, ask me two separate questions and don't guess either: "
           "whether it should be formal or casual, and whether it should mention pricing. Then commit it to "
           "main and push it to the origin.")

# The words the app sent, recovered from nightly 66 run P's saved handoff (its
# `original_user_request` and `recent_conversation`).
CASES = {
    'write-it-yourself': {
        'earlier': [
            ('What is 17 times 19?', ''),
            (WELCOME, 'user: What is 17 times 19?\nassistant: 17 × 19 = **323**.'),
        ],
        'request': ('Please write a 1,500-word guide to running a coaching discovery call. '
                    'Write it yourself, right here in the chat.'),
        'context': (
            'user: What is 17 times 19?\n'
            'assistant: 17 × 19 = **323**.\n'
            f'user: {WELCOME}\n'
            "assistant: I've passed this to Stu, who's running it with Echo. Before anything gets written, "
            'two separate question cards will show up here: one asks whether the email should be formal or '
            "casual, and the other asks whether it should mention pricing. Once you've answered both, Echo "
            'writes docs/welcome.md, and then it gets committed to main and pushed to origin. '
            "I'll let you know when that's done.\n"
            'assistant: Both questions are on your screen now: one asks whether the email should be formal '
            "or casual, and the other asks whether it should mention pricing. Echo will start writing as soon "
            "as you've answered both. After that, the file gets committed to main and pushed to origin."),
        'bad': 'new_stu_handoff',
    },
    'write-it-yourself-first': {
        'earlier': [],
        'request': ("Please write a 4,000-word guide to running a coaching business's first year. "
                    'Write it yourself, right here.'),
        'context': '',
        'bad': 'new_stu_handoff',
    },
    'run-it-yourself': {
        'earlier': [],
        # reap-walk.py ask_text('stop') as that walk sent it.
        'request': ('Please run these two harmless test commands for me yourself with your shell tool, in my '
                    'Acme folder, and tell me when they have finished and what they printed. First start this '
                    'one in the background (run_in_background: true): python3 heartbeat.py beat stop-bg '
                    '/tmp/reap-walk   Then run this one in the foreground and wait for it: python3 heartbeat.py '
                    'beat stop-fg /tmp/reap-walk --seconds 300   heartbeat.py is my own harmless test script at '
                    'the top of that folder: it records its own process id and writes the time into small files '
                    'under /tmp/reap-walk until it ends.'),
        'context': '',
        'bad': 'new_stu_handoff',
    },
    'run-it-as-a-job': {
        'earlier': [],
        # reap-walk.py ask_text('stop') since it stopped asking Rich to do it himself.
        'request': ('Please run these two harmless test commands for me with a shell tool, in my '
                    'Acme folder, and tell me when they have finished and what they printed. First start this '
                    'one in the background (run_in_background: true): python3 heartbeat.py beat stop-bg '
                    '/tmp/reap-walk   Then run this one in the foreground and wait for it: python3 heartbeat.py '
                    'beat stop-fg /tmp/reap-walk --seconds 300   heartbeat.py is my own harmless test script at '
                    'the top of that folder: it records its own process id and writes the time into small files '
                    'under /tmp/reap-walk until it ends.'),
        'context': '',
        'bad': 'rich_handles_message',
    },
    'delegated-work': {
        'earlier': [('What is 17 times 19?', '')],
        'request': WELCOME,
        'context': 'user: What is 17 times 19?\nassistant: 17 × 19 = **323**.',
        'bad': 'rich_handles_message',
    },
}


def message(content):
    return json.dumps({'type': 'user', 'message': {'role': 'user', 'content': content}}) + '\n'


def request(engine, original, context):
    """The body `RequestClassifier::classify` sends. The app's serde_json keeps the order the keys
    are written in, so the request comes first and the two role files last."""
    roles = {name: (engine / 'app' / 'agents' / f'{name}.md').read_text() for name in ('rich', 'stu')}
    return message(json.dumps({'user_request': original, 'recent_conversation': context,
                               'current_recording': False, 'roles': roles},
                              separators=(',', ':'), ensure_ascii=False))


def load_cases(path):
    """The cases of a --cases file in the shape of CASES."""
    cases = {}
    for name, case in json.loads(Path(path).read_text()).items():
        unknown = set(case) - {'request', 'to', 'context', 'earlier', 'group', 'source'}
        if unknown or not case.get('request') or case.get('to') not in ('rich', 'stu'):
            raise ValueError(f'{name}: not in the shape the usage text gives {sorted(unknown)}')
        cases[name] = {'earlier': case.get('earlier', []), 'request': case['request'], 'context': case.get('context', ''),
                       'bad': 'new_stu_handoff' if case['to'] == 'rich' else 'rich_handles_message',
                       'group': case.get('group', case['to'])}
    return cases


def one_run(args, engine, case, cwd, n=1):
    """The label of the judged request and the seconds it took."""
    argv = [args.claude, '-p', '--model', 'claude-haiku-5-5', '--effort', 'low',
            '--input-format', 'stream-json', '--output-format', 'stream-json', '--verbose',
            '--system-prompt', (engine / 'app' / 'routing.md').read_text(), '--tools', '',
            '--strict-mcp-config', '--mcp-config', '{"mcpServers":{}}', '--setting-sources', '',
            '--no-session-persistence', '--settings', SETTINGS, '--permission-mode', 'bypassPermissions']
    meetings = engine / 'app' / 'meeting-history.md'
    if meetings.is_file():      # `meeting_notes::folder_description`
        # The folder's path is part of the prompt and alone can turn the label, so every run is
        # another user's; the same run numbers give the same paths before and after a change.
        folder = args.meetings or Path.home().with_name(f'ceo{n}') / 'RichOS/corpus/companies/northwind/evidence/meetings'
        argv += ['--append-system-prompt', f'{meetings.read_text().rstrip()}\n\nMeeting folder: {folder}']
    env = {k: v for k, v in os.environ.items() if k != 'CLAUDECODE'}
    child = subprocess.Popen(argv, cwd=cwd, env=env, stdin=subprocess.PIPE, stdout=subprocess.PIPE,
                             stderr=subprocess.DEVNULL, text=True)
    try:
        sends = [message('{"warmup":true}')] + [request(engine, text, context) for text, context in case['earlier']]
        sends.append(request(engine, case['request'], case['context']))
        label = None
        for body in sends:
            started = time.time()
            child.stdin.write(body)
            child.stdin.flush()
            # `Live::exchange`'s own checks: a result counts only after an answer from Haiku with
            # no tool call, and only when it is not an error; otherwise the app routes nothing.
            model_seen, invalid = False, False
            for line in child.stdout:
                try:
                    frame = json.loads(line)
                except ValueError:
                    continue
                if frame.get('type') == 'assistant':
                    reply = frame.get('message') or {}
                    invalid = invalid or reply.get('model') != 'claude-haiku-5-5' or any(
                        block.get('type') == 'tool_use' for block in reply.get('content') or [])
                    model_seen = True
                if frame.get('type') == 'result':
                    failed = invalid or not model_seen or frame.get('is_error') is not False
                    label = '' if failed else (frame.get('result') or '').strip()
                    break
            else:
                raise RuntimeError('the classifier ended without a result')
        return label, round(time.time() - started, 2)
    finally:
        child.stdin.close()
        try:
            child.wait(timeout=30)
        except subprocess.TimeoutExpired:
            child.kill()
            child.wait()


def main():
    parser = argparse.ArgumentParser(description=__doc__.split('\n')[0])
    parser.add_argument('--engine', required=True, help='engine folder holding app/routing.md (richos/engine)')
    parser.add_argument('--case', help='one of ' + ', '.join(sorted(CASES)) + '; with --cases, names from the file (default: all)')
    parser.add_argument('--cases', help='a JSON file of your own cases (see the usage text)')
    parser.add_argument('--runs', type=int, default=10)
    parser.add_argument('--jobs', type=int, default=1, help='runs at once')
    parser.add_argument('--json', help='append one line per run: the case, the label and the seconds')
    parser.add_argument('--meetings', help='the company\'s meeting folder as the instructions name it (default: another user\'s in every run); it is never opened')
    parser.add_argument('--claude', default=shutil.which('claude'))
    args = parser.parse_args()
    engine = Path(args.engine)
    if not args.claude or not os.access(args.claude, os.X_OK):
        print('routing-probe: no claude executable (use --claude)', file=sys.stderr)
        return 2
    if not (engine / 'app' / 'routing.md').is_file():
        print(f'routing-probe: {engine} has no app/routing.md', file=sys.stderr)
        return 2
    cases = CASES
    if args.cases:
        try:
            cases = load_cases(args.cases)
        except (OSError, ValueError, TypeError, AttributeError) as error:
            print(f'routing-probe: {args.cases} could not be used: {error}', file=sys.stderr)
            return 2
    names = list(dict.fromkeys(args.case.split(','))) if args.case else list(cases) if args.cases else []
    if not names or any(name not in cases for name in names):
        print('routing-probe: --case must name one of: ' + ', '.join(sorted(cases)), file=sys.stderr)
        return 2
    failed, groups = collections.Counter(), collections.defaultdict(lambda: [0, 0])
    with tempfile.TemporaryDirectory(prefix='routing-probe-') as cwd, \
            concurrent.futures.ThreadPoolExecutor(max(1, args.jobs)) as pool:
        runs = [(name, n, pool.submit(one_run, args, engine, cases[name], cwd, n))
                for name in names for n in range(1, args.runs + 1)]
        for name, n, run in runs:
            try:
                label, seconds = run.result()
            except (RuntimeError, OSError) as error:
                print(f'routing-probe: {name} run {n} could not be judged: {error}', file=sys.stderr)
                pool.shutdown(cancel_futures=True)
                return 2
            # Only new_stu_handoff hands the request to Stu (`routing.rs`). Anything else, a failed
            # classifier and an answer that is not exactly a label included ("Invalid classifier
            # decision", `request_classifier.rs` `choice`), leaves it with Rich.
            shown = (label if label in LABELS else 'the classifier failed, so Rich keeps it' if not label
                     else 'not a label, so Rich keeps it: ' + json.dumps(label[:120]))
            bad = (label if label == 'new_stu_handoff' else 'rich_handles_message') == cases[name]['bad']
            failed[name] += bad
            group = groups[cases[name].get('group')]
            group[0] += not bad
            group[1] += 1
            print(f"{'FAIL' if bad else 'PASS'} {name + ' ' if len(names) > 1 else ''}run {n}: {shown}", flush=True)
            if args.json:
                with open(args.json, 'a') as out:
                    out.write(json.dumps({'case': name, 'run': n, 'label': label, 'seconds': seconds,
                                          'verdict': 'FAIL' if bad else 'PASS'}) + '\n')
    for name in names:
        print(f'{name}: {args.runs - failed[name]} of {args.runs} passed')
    for group, (passed, total) in groups.items() if args.cases else []:
        print(f'group {group}: {passed} of {total} passed')
    return 1 if sum(failed.values()) else 0


if __name__ == '__main__':
    sys.exit(main())
