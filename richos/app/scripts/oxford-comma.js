#!/usr/bin/env node
// oxford-comma.js: the commit-time check (CEO, 2026-10-19): "in the UI as well as any of our docs
// etc, the Oxford comma must be always off". autocheck.py runs it on the lines a commit adds or
// changes; the design record's commit hook does the same for its round files; nightly.py runs it
// on a changelog draft. It REPORTS and never rewrites (CEO, 2026-12-19):
// a comma before " and" is an Oxford comma only in a list, and deleting it from a side note or
// between two clauses changes what the sentence says, so the writer rephrases. The rule is
// `ui/oxford-comma.js` (code is skipped).
//
//   node oxford-comma.js --report   stdin {"files":[{"path","content","kind"?,"lines"?}]}, stdout
//                                   {"found":[{"path","line","sentence"}],"advice":"..."}
//                                   ("kind": "html" or "js" on a file outside richos, as the
//                                   design record's commit hook sends its mockups, checks its UI text;
//                                   "lines": the line numbers a commit adds or changes, the only
//                                   ones reported, so a doc's older sentences never hold it up)
//   node oxford-comma.js --json     the former fixer's interface, kept for a richos-hq main whose
//                                   commit hook still calls it: the same check, refusing (exit 1,
//                                   the report on stderr) instead of rewriting
//
// A doc is a `.md` file outside fixtures and captured or third-party material; UI text is the
// text the m-dash check in `ui/tests/dialect.js` reads (string literals, text nodes and readable
// attributes of the shipped UI, and the user-facing Rust literals), never code or comments.

"use strict";

const fs = require("fs");
const path = require("path");

const APP = path.resolve(__dirname, "..");
const REPO = path.resolve(APP, "..", "..");
const UI_DIR = path.join(APP, "ui");
const OXFORD = require(path.join(UI_DIR, "oxford-comma.js"));
const NOT_DOCS = /(^|\/)(fixtures?|testdata|__fixtures__|__snapshots__|third[_-]party|vendor|node_modules|raw|cold-open|transcripts)\//;
const ADVICE = "Nothing was changed. Drop the comma if it is a list; otherwise rephrase the sentence so "
  + "it needs no comma before and/or/nor (CEO, 2026-12-19).";

const strings = () => require(path.join(UI_DIR, "tests", "lib", "state-strings.js"));

function isDoc(rel) {
  return /\.md$/i.test(rel) && !NOT_DOCS.test(rel);
}

/// "html", "js" or "rs" for a file holding UI text, else null.
function uiKind(abs) {
  const rel = path.relative(UI_DIR, abs).split(path.sep).join("/");
  if (!rel.startsWith("..")) {
    if (strings().uiSources().indexOf(rel) < 0) return null;
    return rel.endsWith(".html") ? "html" : "js";
  }
  return abs.endsWith(".rs") && strings().rustSourceFiles().indexOf(abs) >= 0 ? "rs" : null;
}

/// Every UI text file, for the check.
function uiFiles() {
  return strings().uiSources().map((n) => path.join(UI_DIR, n)).concat(strings().rustSourceFiles());
}

/// The indexes in `text` of every comma the rule forbids.
function commasIn(text) {
  const kept = OXFORD.strip(text);
  const out = [];
  for (let i = 0, j = 0; i < text.length; i++) {
    if (text[i] === kept[j]) j++;
    else out.push(i);
  }
  return out;
}

/// The readable texts of a UI file: each with `at(i)`, the offset in `src` of its character i.
function uiTexts(kind, abs, src) {
  const S = strings();
  if (kind === "html") {
    const texts = S.htmlVisibleStrings(src).map((s) => ({ text: s.raw, at: (i) => s.start + i }));
    // The strings of a page's own inline <script> (a design mockup writes its copy there).
    for (const m of src.matchAll(/(<script\b(?![^>]*\bsrc=)[^>]*>)([\s\S]*?)<\/script>/gi)) {
      const base = m.index + m[1].length;
      for (const l of S.jsStringLiterals(m[2], { offsets: true })) texts.push({ text: l.text, at: (i) => base + l.offsets[i] });
    }
    return texts;
  }
  const lits = kind === "js" ? S.jsStringLiterals(src, { offsets: true })
    : S.rustCeoLiterals(abs, src, true).concat(S.rustSentenceLiterals(src, true));
  return lits.map((l) => ({ text: l.text, at: (i) => l.offsets[i] }));
}

/// Every forbidden comma of a UI file as {at, text, i}: its offset in `src`, the readable text it
/// sits in and its index there. One comma read by two scrapes is reported once.
function uiHits(kind, abs, src) {
  const seen = new Map();
  for (const t of uiTexts(kind, abs, src)) {
    for (const i of commasIn(t.text)) {
      const at = t.at(i);
      if (src[at] === "," && !seen.has(at)) seen.set(at, { at, text: t.text, i });
    }
  }
  return Array.from(seen.values()).sort((a, b) => a.at - b.at);
}

/// The offsets in `src` of every forbidden comma in its UI text (the UI-wide check in dialect.js).
function uiCommas(kind, abs, src) {
  return uiHits(kind, abs, src).map((h) => h.at);
}

/// The sentence around index `i` of `text`, on one line, at most about 200 characters.
function sentence(text, i) {
  const before = text.slice(0, i);
  let start = before.lastIndexOf("\n") + 1;
  for (const m of before.matchAll(/[.!?]["')\]*]*\s+/g)) start = Math.max(start, m.index + m[0].length);
  const end = text.slice(i).search(/[.!?](?=["')\]*]*(\s|$))|\n/);
  const stop = end < 0 ? text.length : i + end + (text[i + end] === "\n" ? 0 : 1);
  let s = text.slice(start, stop);
  let at = i - start;
  if (s.length > 200) {
    const from = Math.max(0, at - 100);
    s = (from ? "…" : "") + s.slice(from, at + 100) + (at + 100 < s.length ? "…" : "");
  }
  return s.replace(/\s+/g, " ").trim();
}

/// Every forbidden comma in `content`, as {line, sentence}; none for a file that holds no doc or UI text.
function found(rel, content, given) {
  rel = rel.split(path.sep).join("/");
  let hits = [];
  if (isDoc(rel)) {
    hits = commasIn(content).map((i) => ({ at: i, text: content, i }));
  } else {
    const abs = path.join(REPO, rel);
    const kind = given === "html" || given === "js" ? given : rel.startsWith("richos/app/") ? uiKind(abs) : null;
    if (kind) hits = uiHits(kind, abs, content);
  }
  return hits.map((h) => ({ line: content.slice(0, h.at).split("\n").length, sentence: sentence(h.text, h.i) }));
}

function report(files) {
  const out = [];
  for (const f of files || []) {
    const only = Array.isArray(f.lines) ? new Set(f.lines) : null;
    for (const hit of found(f.path, f.content, f.kind)) {
      if (!only || only.has(hit.line)) out.push({ path: f.path, ...hit });
    }
  }
  return out;
}

function main(argv) {
  if (argv[0] !== "--report" && argv[0] !== "--json") {
    console.error("usage: oxford-comma.js --report < {\"files\":[{\"path\",\"content\",\"kind\"?}]}");
    return 2;
  }
  const hits = report(JSON.parse(fs.readFileSync(0, "utf8") || "{}").files);
  if (argv[0] === "--report") {
    process.stdout.write(JSON.stringify({ found: hits, advice: ADVICE }) + "\n");
    return 0;
  }
  if (hits.length) {
    console.error("a comma before and/or/nor in the text this commit changes:\n"
      + hits.map((h) => `${h.path}:${h.line}: ${h.sentence}`).join("\n") + "\n" + ADVICE);
    return 1;
  }
  process.stdout.write(JSON.stringify({ files: [] }) + "\n");
  return 0;
}

module.exports = { isDoc, uiKind, uiFiles, uiCommas, found, sentence, ADVICE };

// exitCode, never process.exit(): exit() drops whatever a pipe has not taken yet, and the answer
// for a large file (app/README.md is over 150 KB) came back cut short (2026-10-20).
if (require.main === module) process.exitCode = main(process.argv.slice(2));
