#!/usr/bin/env python3
"""palette-rows.py — the RichFinder palette's document rows, in order, read from an `ax.sh tree`.

  palette-rows.py <tree-file> [--top N] [--json]
  palette-rows.py --help

<tree-file> is the text `testvm/ax.sh <vm> tree` prints, as `steps-walk.py`'s `tree` step saves it
(`<out>/<name>.tree`), taken with the palette open on a search. The answer is the palette's
readout ("119 results · 138 ms") and every document row in the order the palette lists them,
each as rank, title, date and the row's label ("newer revision", "meaning · words", ...).
`--top N` prints the first N rows (default: all). `--json` prints one JSON object instead.

Exit 0 with at least one row, 1 when the tree holds no palette document row (the palette was
closed, still searching or found nothing), 2 when the file cannot be read or the arguments are
wrong.

WHY IT EXISTS. A document row is one accessibility element whose title is the row's whole text,
"<title>, <date>, <label>, <passage>", quoted by ax.sh with whichever quote the text does not
contain. The nightly 140 walk's first reading of its trees used one grep that skipped every
title holding an apostrophe ("the CEO's copy"), and so reported the wrong first result for two
of four searches whose screenshots showed the right one. The title is read here as the literal
ax.sh printed, so either quote and an escaped one inside it are read whole.
"""
import ast
import json
import re
import sys

ROW = re.compile(r"\s*AXStaticText title=(\"(?:[^\"\\]|\\.)*\"|'(?:[^'\\]|\\.)*')")
# "<title>, Mon D, YYYY, <label>, <passage>": the date is the first "Mon D, YYYY" followed by a label.
FIELDS = re.compile(r"(.*?), ([A-Z][a-z]{2} \d{1,2}, \d{4}), ([a-z][a-z ·]*?|exact [^,]*)(?:, |$)")
COUNT = re.compile(r"value='((?:\d[\d,]* results? · )?\d+ ms)'")


def die(message, code=2):
    print('palette-rows.py: ' + message, file=sys.stderr)
    sys.exit(code)


def main(argv):
    if not argv or argv[0] in ('-h', '--help'):
        print(__doc__.strip())
        return 0
    path, top, as_json, rest = None, None, False, list(argv)
    while rest:
        arg = rest.pop(0)
        if arg == '--json':
            as_json = True
        elif arg == '--top':
            if not rest or not rest[0].isdigit() or int(rest[0]) < 1:
                die('--top needs a whole number of rows, 1 or more')
            top = int(rest.pop(0))
        elif arg.startswith('-'):
            die(f'unknown option {arg}; see --help')
        elif path is None:
            path = arg
        else:
            die('give one tree file; see --help')
    if path is None:
        die('give the tree file ax.sh wrote; see --help')
    try:
        text = open(path, encoding='utf-8').read()
    except OSError as error:
        die(f'cannot read {path}: {error.strerror}')
    count = COUNT.search(text)
    rows = []
    for line in text.splitlines():
        found = ROW.match(line)
        if not found:
            continue
        try:
            title = ast.literal_eval(found.group(1))
        except (ValueError, SyntaxError):
            continue
        fields = FIELDS.match(title)
        if fields:
            rows.append({'rank': len(rows) + 1, 'title': fields.group(1), 'date': fields.group(2), 'label': fields.group(3)})
    if not rows:
        die(f'{path} holds no palette document row: the palette was closed, still searching or found nothing', 1)
    shown = rows[:top] if top else rows
    readout = count.group(1) if count else None
    if as_json:
        print(json.dumps({'readout': readout, 'rows': len(rows), 'top': shown}, ensure_ascii=False))
        return 0
    print(f'readout: {readout or "(none drawn)"}   rows: {len(rows)}')
    for row in shown:
        print(f"{row['rank']:>3}. {row['title']}   [{row['label']}]   {row['date']}")
    return 0


if __name__ == '__main__':
    sys.exit(main(sys.argv[1:]))
