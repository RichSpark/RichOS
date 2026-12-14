#!/usr/bin/env python3
"""richbrief-year.py — load a fictional year of meeting history into a guest's RichOS, so the app
holds it as finished history and does no work on it.

  richbrief-year.py CORPUS [--json]     what would be loaded, read from CORPUS alone (no guest)

A walk imports it and calls load_into() while the app is quit (richbrief-history-walk.py's `seed`).

THE YEAR is private input, given at runtime and never kept in this repository: a corpus folder holding
`companies/<id>/company.yaml` (`id:` and `name:` lines) and `companies/<id>/evidence/meetings/<folder>/`
with meeting.json, transcript.md and brief.md in the shape the app writes. Every company and every
recording count is read from that folder; nothing here names one.

FINISHED, as the app reads it (meeting_notes.rs `BriefState::finished`): a `brief-state.json` beside the
transcript saying the notes were delivered or their failure was said, in the app's own camelCase field
names (`failureSaid`; `failure_said` is ignored and the folder stays unfinished). A folder without one is
a call "a previous launch left unfinished" and the app takes it up at launch: it writes notes through
the AI provider and opens a conversation for each (meetings.rs `resume_unfinished`). So every recording
folder that has no state file gets one in the copy sent to the guest: delivered when it has notes,
failure said when it has none. A state file already in the corpus is kept as it is. The CORPUS folder
itself is never written.

LOADED, in the guest: the companies/ folder extracted into ~/RichOS/corpus, each company added to the
app's company list (entities.json) with an empty root folder and a one-line company.md naming it, and a
marker file touched after the extraction. untouched() later lists every file under the corpus written
after that marker: a notes file among them means the app did work on the year.

Exit 0 with a summary; 1 with a sentence when CORPUS is not a year this loader can load.
"""
import argparse
import io
import json
import shlex
import sys
import tarfile
import tempfile
from pathlib import Path

STATE_FILE = 'brief-state.json'
NOTES_FILES = ('brief.md', STATE_FILE, 'transcript.md', 'meeting.json')
MARKER = 'year-loaded.marker'


class NotAYear(ValueError):
    """CORPUS is not a year this loader can load (the sentence says why)."""


def companies_of(corpus):
    """[(id, name)] from companies/*/company.yaml, sorted by id. Refuses a corpus with none, a file
    without its `id:` and `name:` lines, or an id that is not its folder's name."""
    root = Path(corpus) / 'companies'
    out = []
    for yaml in sorted(root.glob('*/company.yaml')):
        fields = {}
        for line in yaml.read_text().splitlines():
            key, sep, value = line.partition(':')
            if sep:
                fields[key.strip()] = value.strip().strip('"\'')
        cid, name = fields.get('id'), fields.get('name')
        if not cid or not name:
            raise NotAYear(f'{yaml} has no id: or name: line')
        if cid != yaml.parent.name:
            raise NotAYear(f'{yaml} says id {cid}, but its folder is {yaml.parent.name}')
        out.append((cid, name))
    if not out:
        raise NotAYear(f'{root} holds no <company>/company.yaml')
    return out


def recordings_of(corpus, cid):
    """The recording folders of company CID (each holds a meeting.json), oldest first by name."""
    return [m.parent for m in sorted((Path(corpus) / 'companies' / cid / 'evidence' / 'meetings').glob('*/meeting.json'))]


def state_for(folder):
    """The BriefState a recording folder is given, or None when it already has one."""
    if (folder / STATE_FILE).exists():
        return None
    said = (folder / 'brief.md').is_file() and (folder / 'brief.md').stat().st_size > 0
    return {'attempts': 1, 'delivered': said, 'failureSaid': not said}


def add_finished_states(tar, corpus):
    """Add a brief-state.json to TAR (paths relative to CORPUS) for every recording folder without one.
    Returns the counts: already present, added as delivered, added as failure said."""
    corpus = Path(corpus)
    counts = {'present': 0, 'delivered': 0, 'failure_said': 0}
    for cid, _ in companies_of(corpus):
        for folder in recordings_of(corpus, cid):
            state = state_for(folder)
            if state is None:
                counts['present'] += 1
                continue
            counts['delivered' if state['delivered'] else 'failure_said'] += 1
            data = json.dumps(state).encode()
            info = tarfile.TarInfo(str(folder.relative_to(corpus) / STATE_FILE))
            info.size, info.mtime, info.mode = len(data), int((folder / 'meeting.json').stat().st_mtime), 0o644
            tar.addfile(info, io.BytesIO(data))
    return counts


def summary(corpus):
    """What load_into() would load from CORPUS: each company's name and recording count, and the
    finished states present and to be added. Raises NotAYear."""
    corpus = Path(corpus)
    companies = companies_of(corpus)
    counts = {cid: len(recordings_of(corpus, cid)) for cid, _ in companies}
    empty = [cid for cid, n in counts.items() if not n]
    if empty:
        raise NotAYear('these companies have no recording folder (evidence/meetings/*/meeting.json): ' + ', '.join(empty))
    states = {'present': 0, 'delivered': 0, 'failure_said': 0}
    for cid, _ in companies:
        for folder in recordings_of(corpus, cid):
            s = state_for(folder)
            states['present' if s is None else 'delivered' if s['delivered'] else 'failure_said'] += 1
    return {'companies': [{'id': cid, 'name': name, 'recordings': counts[cid]} for cid, name in companies],
            'states': states}


def pack(corpus, archive):
    """Write ARCHIVE (.tgz): CORPUS's companies/ plus the finished states it lacks. Returns summary()."""
    facts = summary(corpus)
    with tarfile.open(archive, 'w:gz') as tar:
        tar.add(Path(corpus) / 'companies', arcname='companies')
        added = add_finished_states(tar, corpus)
    if added != facts['states']:
        raise NotAYear('the corpus changed while it was packed: ' + json.dumps(added))
    return facts


def load_into(g, push, corpus, home, data, labdir):
    """Load CORPUS into the guest whose app is QUIT: G(command, timeout) runs a guest shell command and
    answers its output; PUSH(local, remote) copies a file in. HOME is the app's home in the guest, DATA
    its data folder (entities.json), LABDIR a scratch folder of the walk's. Answers the facts: what was
    packed, what arrived in each company's meetings folder, the company list and the marker's path."""
    target = home + '/RichOS/corpus'
    with tempfile.TemporaryDirectory() as tmp:
        archive = Path(tmp) / 'year.tgz'
        facts = pack(corpus, archive)
        g('mkdir -p ' + shlex.quote(labdir), 60)
        push(archive, labdir + '/year.tgz')
    marker = labdir + '/' + MARKER
    g(f'mkdir -p {shlex.quote(target)} && tar -xzf {shlex.quote(labdir + "/year.tgz")} -C {shlex.quote(target)} '
      f'&& rm -f {shlex.quote(labdir + "/year.tgz")} && sleep 1 && touch {shlex.quote(marker)}', 900)
    entities = json.loads(g('cat ' + shlex.quote(data + '/entities.json'), 60))
    known = {e['id'] for e in entities['entities']}
    arrived = {}
    for row in facts['companies']:
        cid, name = row['id'], row['name']
        root = home + '/' + cid + '-fixture'
        g('mkdir -p ' + shlex.quote(root), 60)
        if cid not in known:
            entities['entities'].append({'id': cid, 'display_name': name, 'status': 'active', 'roots': [root]})
        about = f'# {name}\n\n{name} is a company in the fictional test year.\n'
        g('mkdir -p ' + shlex.quote(f'{home}/myrichos/companies/{cid}') + ' && printf %s ' + shlex.quote(about)
          + ' > ' + shlex.quote(f'{home}/myrichos/companies/{cid}/company.md'), 60)
        listing = g('ls ' + shlex.quote(f'{target}/companies/{cid}/evidence/meetings') + ' | wc -l', 120)
        arrived[cid] = int(listing.strip() or 0)
    g('printf %s ' + shlex.quote(json.dumps(entities, indent=1)) + ' > ' + shlex.quote(data + '/entities.json'), 60)
    whole = all(arrived.get(r['id']) == r['recordings'] for r in facts['companies'])
    return dict(facts, arrived=arrived, whole=whole, entities=[e['id'] for e in entities['entities']], marker=marker)


def untouched(g, home, marker, limit=50):
    """Every file under the guest's ~/RichOS/corpus written after MARKER: {'count', 'notes_files' (the
    ones named like a recording's notes files), 'files' (the first LIMIT paths, relative)}."""
    target = home + '/RichOS/corpus'
    out = g(f'cd {shlex.quote(target)} && find . -type f -newer {shlex.quote(marker)} -print | sort', 300)
    files = [line[2:] if line.startswith('./') else line for line in out.splitlines() if line.strip()]
    notes = [f for f in files if f.rsplit('/', 1)[-1] in NOTES_FILES]
    return {'count': len(files), 'notes_files': notes[:limit], 'notes_count': len(notes), 'files': files[:limit]}


def main():
    p = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    p.add_argument('corpus', type=Path, help='the year: a folder holding companies/')
    p.add_argument('--json', action='store_true', help='the summary as JSON')
    a = p.parse_args()
    try:
        facts = summary(a.corpus)
    except (NotAYear, OSError) as exc:
        print(f'richbrief-year.py: {a.corpus} cannot be loaded: {exc}', file=sys.stderr)
        return 1
    if a.json:
        print(json.dumps(facts, indent=1))
        return 0
    for row in facts['companies']:
        print(f"{row['id']} ({row['name']}): {row['recordings']} recordings")
    s = facts['states']
    print(f"finished states: {s['present']} present, {s['delivered']} to add as delivered, "
          f"{s['failure_said']} to add as failure said")
    return 0


if __name__ == '__main__':
    sys.exit(main())
