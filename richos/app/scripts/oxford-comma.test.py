#!/usr/bin/env python3
"""oxford-comma.test.py — the Oxford comma rule (CEO, 2026-10-19): no comma before " and", " or"
or " nor", never in code. Driven through the check's `--report`, the interface autocheck.py calls
at every commit, plus the display filter the app draws Claude's words with. The check reports and
never rewrites (CEO, 2026-12-19). `autocheck.test.py` (class OxfordComma) proves git runs it at the
commit.
"""
import json
from pathlib import Path
import shutil
import subprocess
import sys
import unittest

HERE = Path(__file__).resolve().parent
CHECK = HERE / "oxford-comma.js"
RULE = HERE.parent / "ui" / "oxford-comma.js"
NODE = shutil.which("node")


def found(path, content, kind=None, mode="--report"):
    """[(line, sentence)] for every comma the check reports."""
    entry = {"path": path, "content": content, "kind": kind}
    done = subprocess.run([NODE, str(CHECK), mode], input=json.dumps({"files": [entry]}),
                          capture_output=True, text=True, timeout=60)
    if done.returncode:
        raise AssertionError(done.stderr)
    answer = json.loads(done.stdout)
    for f in answer["found"]:
        assert f["path"] == path, f
    return [(f["line"], f["sentence"]) for f in answer["found"]]


class Docs(unittest.TestCase):
    def test_the_rule(self):
        self.assertEqual(found("docs/a.md", "Red, green, and blue. Tea, or coffee, nor milk."),
                         [(1, "Red, green, and blue."), (1, "Tea, or coffee, nor milk."),
                          (1, "Tea, or coffee, nor milk.")])
        self.assertEqual(found("docs/a.md", "Android, order, Oregon."), [])

    def test_a_side_note_is_reported_with_its_line_and_sentence(self):
        # CEO, 2026-12-19: the fixer deleted this comma and the sentence said something else.
        doc = ("# API credits\n\nFirst line. Carry on with them when your plan is used up, instead of "
               "pausing, and go back to the plan when it renews. Then more.\n")
        self.assertEqual(found("docs/a.md", doc),
                         [(3, "Carry on with them when your plan is used up, instead of pausing, and go "
                              "back to the plan when it renews.")])

    def test_only_the_lines_given_are_reported(self):
        entry = {"path": "docs/a.md", "content": "Old, and kept.\nNew, or not.\nAlso new.\n", "lines": [2, 3]}
        done = subprocess.run([NODE, str(CHECK), "--report"], input=json.dumps({"files": [entry]}),
                              capture_output=True, text=True, timeout=60)
        self.assertEqual([(f["line"], f["sentence"]) for f in json.loads(done.stdout)["found"]], [(2, "New, or not.")])

    def test_code_is_never_reported(self):
        for code in ("```\ncode, and more\n```\n",
                     "1. ```text\n   apples, and pears\n   ```\n",
                     "<pre><code>print('red, green, and blue')</code></pre>\n",
                     "Run `a, or b` now.\n"):
            self.assertEqual(found("docs/a.md", code), [], code)
        doc = "1. ```text\n   apples, and pears\n   ```\n\nNormal prose, and more.\n"
        self.assertEqual(found("docs/a.md", doc), [(5, "Normal prose, and more.")])

    def test_a_large_file_is_answered_whole(self):
        # 2026-10-20: the fixer wrote its JSON and then called process.exit(), which drops what a
        # pipe has not taken yet; app/README.md alone is over 150 KB.
        doc = "Plain prose that the check leaves alone.\n" * 5000 + "Red, green, and blue.\n"
        self.assertGreater(len(doc), 150_000)
        self.assertEqual(found("docs/a.md", doc), [(5001, "Red, green, and blue.")])

    def test_fixtures_and_non_docs_are_not_read(self):
        for path in ("richos/app/crates/richos-core/tests/fixtures/ledgers/README.md",
                     "docs/research/raw/call.md", "docs/notes.txt", "richos/app/scripts/thing.py"):
            self.assertEqual(found(path, "He said, and left."), [], path)

    def test_the_former_fixer_interface_refuses_and_never_rewrites(self):
        # A richos-hq main older than its report-mode commit hook still calls --json.
        done = subprocess.run([NODE, str(CHECK), "--json"], capture_output=True, text=True, timeout=60,
                              input=json.dumps({"files": [{"path": "docs/a.md", "content": "a\nRed, and blue.\n"}]}))
        self.assertEqual(done.returncode, 1)
        self.assertEqual(done.stdout, "")
        self.assertIn("docs/a.md:2: Red, and blue.", done.stderr)
        self.assertIn("rephrase the sentence", done.stderr)
        clean = subprocess.run([NODE, str(CHECK), "--json"], capture_output=True, text=True, timeout=60,
                               input=json.dumps({"files": [{"path": "docs/a.md", "content": "Red and blue.\n"}]}))
        self.assertEqual((clean.returncode, json.loads(clean.stdout)), (0, {"files": []}))


class UiText(unittest.TestCase):
    def test_strings_are_reported_and_comments_are_not(self):
        src = 'const a = 1;\nconst b = "Saved here, and I will keep trying."; // a comment, and fine\n'
        self.assertEqual(found("richos/app/ui/main.js", src), [(2, "Saved here, and I will keep trying.")])
        rs = 'fn f() -> Result<(), String> {\n    Err("I could not open it, and nothing changed.".into())\n}\n'
        self.assertEqual(found("richos/app/src-tauri/src/main.rs", rs), [(2, "I could not open it, and nothing changed.")])
        self.assertEqual(found("richos/app/ui/tests/dialect.js", 'const a = "Saved, and kept.";\n'), [])

    def test_a_design_mockup_outside_richos_is_checked(self):
        # CEO, 2026-12-17: the rule is permanently on for every RichOS design. The design record's
        # commit hook sends its round files with a "kind"; code, comments and style are not read.
        page = ('<p title="Red, or blue">Mail, notes, and files</p><!-- a, and b -->\n'
                '<style>a, or b {}</style><script>const s = "Calm, quiet, and fast"; // x, and y\n</script>\n')
        self.assertEqual(found("design/mockups/rounds/round-1/index.html", page, "html"),
                         [(1, "Red, or blue"), (1, "Mail, notes, and files"), (2, "Calm, quiet, and fast")])
        copy = 'export const COPY = ["Plan, build, and ship"]; // a, and b\n'
        self.assertEqual(found("design/mockups/rounds/round-1/build/copy.js", copy, "js"),
                         [(1, "Plan, build, and ship")])
        self.assertEqual(found("design/mockups/rounds/round-1/index.html", page), [])


class Display(unittest.TestCase):
    def test_a_reply_loses_it_and_its_code_keeps_it(self):
        reply = "Red, green, and blue.\n\n```js\nf(a, or b)\n```\n<pre><code>x, and y</code></pre>\n"
        done = subprocess.run([NODE, "-e", "process.stdout.write(require(process.argv[1]).display(process.argv[2]))",
                               str(RULE), reply], capture_output=True, text=True, timeout=60)
        self.assertEqual(done.returncode, 0, done.stderr)
        self.assertEqual(done.stdout, reply.replace("green, and", "green and"))


if __name__ == "__main__":
    result = unittest.main(exit=False, verbosity=2).result
    sys.exit(0 if result.wasSuccessful() else 1)
