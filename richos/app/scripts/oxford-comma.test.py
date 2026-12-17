#!/usr/bin/env python3
"""oxford-comma.test.py — the Oxford comma rule (CEO, 2026-10-19): ", and" -> " and", ", or" ->
" or", ", nor" -> " nor", never in code. Driven through the fixer's `--json`, the interface
autocheck.py calls at every commit, plus the display filter the app draws Claude's words with.
`autocheck.test.py` (class OxfordComma) proves git runs it at the commit.
"""
import json
from pathlib import Path
import shutil
import subprocess
import sys
import unittest

HERE = Path(__file__).resolve().parent
FIXER = HERE / "oxford-comma.js"
RULE = HERE.parent / "ui" / "oxford-comma.js"
NODE = shutil.which("node")


def fix(path, content, kind=None):
    """The fixed content, or None when the fixer leaves the file alone."""
    entry = {"path": path, "content": content, "kind": kind}
    done = subprocess.run([NODE, str(FIXER), "--json"], input=json.dumps({"files": [entry]}),
                          capture_output=True, text=True, timeout=60)
    if done.returncode:
        raise AssertionError(done.stderr)
    files = json.loads(done.stdout)["files"]
    return files[0]["content"] if files else None


class Docs(unittest.TestCase):
    def test_the_rule(self):
        self.assertEqual(fix("docs/a.md", "Red, green, and blue. Tea, or coffee, nor milk."),
                         "Red, green and blue. Tea or coffee nor milk.")
        self.assertIsNone(fix("docs/a.md", "Android, order, Oregon."))

    def test_code_is_never_touched(self):
        for code in ("```\ncode, and more\n```\n",
                     "1. ```text\n   apples, and pears\n   ```\n",
                     "<pre><code>print('red, green, and blue')</code></pre>\n",
                     "Run `a, or b` now.\n"):
            self.assertIsNone(fix("docs/a.md", code), code)
        doc = "1. ```text\n   apples, and pears\n   ```\n\nNormal prose, and more.\n"
        self.assertEqual(fix("docs/a.md", doc), doc.replace("prose, and", "prose and"))

    def test_a_large_changed_file_comes_back_whole(self):
        # 2026-10-20: the fixer wrote its JSON and then called process.exit(), which drops what a
        # pipe has not taken yet. Any changed file larger than the pipe's buffer came back cut
        # short and git refused the commit ("the Oxford comma fixer could not run"); app/README.md
        # alone is over 150 KB.
        doc = "Red, green, and blue.\n" + "Plain prose that the fixer leaves alone.\n" * 5000
        self.assertGreater(len(doc), 150_000)
        self.assertEqual(fix("docs/a.md", doc), doc.replace("green, and", "green and"))

    def test_fixtures_and_non_docs_are_left_alone(self):
        for path in ("richos/app/crates/richos-core/tests/fixtures/ledgers/README.md",
                     "docs/research/raw/call.md", "docs/notes.txt", "richos/app/scripts/thing.py"):
            self.assertIsNone(fix(path, "He said, and left."), path)


class UiText(unittest.TestCase):
    def test_strings_lose_it_and_comments_keep_it(self):
        src = 'const a = "Saved here, and I will keep trying."; // a comment, and fine\n'
        self.assertEqual(fix("richos/app/ui/main.js", src), src.replace("here, and", "here and"))
        rs = 'fn f() -> Result<(), String> {\n    Err("I could not open it, and nothing changed.".into())\n}\n'
        self.assertEqual(fix("richos/app/src-tauri/src/main.rs", rs), rs.replace("it, and", "it and"))
        self.assertIsNone(fix("richos/app/ui/tests/dialect.js", 'const a = "Saved, and kept.";\n'))

    def test_a_design_mockup_outside_richos_loses_it(self):
        # CEO, 2026-12-17: the rule is permanently on for every RichOS design. The design record's
        # commit hook sends its round files with a "kind"; code, comments and style keep commas.
        page = ('<p title="Red, or blue">Mail, notes, and files</p><!-- a, and b -->\n'
                '<style>a, or b {}</style><script>const s = "Calm, quiet, and fast"; // x, and y\n</script>\n')
        self.assertEqual(fix("design/mockups/rounds/round-1/index.html", page, "html"),
                         page.replace("Red, or", "Red or").replace("notes, and", "notes and")
                         .replace("quiet, and", "quiet and"))
        copy = 'export const COPY = ["Plan, build, and ship"]; // a, and b\n'
        self.assertEqual(fix("design/mockups/rounds/round-1/build/copy.js", copy, "js"),
                         copy.replace("build, and", "build and"))
        self.assertIsNone(fix("design/mockups/rounds/round-1/index.html", page))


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
