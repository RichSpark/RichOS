#!/usr/bin/env node
// mockup-shot.js — pictures of elements of a design round's page, opened from disk in headless
// WebKit (the app's engine), at a stated scale, for beside.py.
//
//   mockup-shot.js <page.html> <out-dir> <name>=<selector> [more...] [--query '?s=call'] [--scale N]
//                  [--pad N] [--width W] [--height H] [--settle MS] [--click <selector>]...
//
// Each <name>=<selector> writes <out-dir>/<name>.png: the FIRST element the selector matches, its
// border box grown by --pad CSS pixels (default 0) on every side, at --scale device pixels per CSS
// pixel (default 1; give the scale of the app capture it will sit beside). The viewport is --width x
// --height (default 1440 x 900, the size design rounds are drawn at), --settle MS waits after load
// (default 1200, for entrance animations). Headless and muted: no window, no sound. Each --click
// dispatches a click on the first element its selector matches, in order, after the settle and before
// the pictures (a round's own state bar, even one its ?shot=1 hides; added for round 157.1's Replace
// key, 2026-12-19); each waits --settle again.
//
// Prints one line per picture: name, selector, CSS box and pixel size. Exits 2 with a sentence when
// the page cannot be read or a selector matches nothing (no picture of nothing is ever written), and
// when Playwright cannot be found.
//
// Playwright is resolved as the UI suites resolve it (ui/tests/lib/harness.js): RICHOS_PLAYWRIGHT,
// then this checkout's ui/tests/node_modules, then the main checkout's. Added with the round 124
// build, 2026-12-03, for the round's popup states beside the app's in the test VM.
"use strict";
const fs = require("fs");
const path = require("path");
const { execFileSync } = require("child_process");

function usage(code) {
  const text = fs.readFileSync(__filename, "utf8").split("\n").slice(1, 23).map((l) => l.replace(/^\/\/ ?/, "")).join("\n");
  (code ? process.stderr : process.stdout).write(text + "\n");
  process.exit(code);
}
function refuse(sentence) {
  process.stderr.write("mockup-shot.js: " + sentence + "\n");
  process.exit(2);
}

function playwright() {
  const tests = path.resolve(__dirname, "..", "..", "ui", "tests");
  const candidates = [];
  if (process.env.RICHOS_PLAYWRIGHT) candidates.push(process.env.RICHOS_PLAYWRIGHT);
  candidates.push(path.join(tests, "node_modules", "playwright"));
  try {
    const git = (args) => execFileSync("git", args, { cwd: tests, encoding: "utf8", stdio: ["ignore", "pipe", "ignore"] }).trim();
    const common = git(["rev-parse", "--path-format=absolute", "--git-common-dir"]);
    const root = git(["rev-parse", "--path-format=absolute", "--show-toplevel"]);
    candidates.push(path.join(path.dirname(common), path.relative(root, tests), "node_modules", "playwright"));
  } catch (_e) { /* not a checkout: the first two only */ }
  for (const c of candidates) {
    try { return require(c); } catch (_e) { /* keep looking */ }
  }
  refuse("Playwright not found (looked in RICHOS_PLAYWRIGHT, " + candidates.slice(-2).join(", ") + ")");
  return null;
}

async function main() {
  const argv = process.argv.slice(2);
  if (argv.includes("--help") || argv.includes("-h")) usage(0);
  const opt = { query: "", scale: 1, pad: 0, width: 1440, height: 900, settle: 1200 };
  const pos = [], clicks = [];
  for (let i = 0; i < argv.length; i++) {
    const a = argv[i];
    if (a === "--click") {
      if (argv[i + 1] === undefined) refuse("--click needs a selector");
      clicks.push(argv[++i]);
    } else if (a.startsWith("--")) {
      const k = a.slice(2), v = argv[++i];
      if (!(k in opt) || v === undefined) refuse("unknown option or missing value: " + a);
      opt[k] = k === "query" ? v : Number(v);
      if (k !== "query" && !(opt[k] >= 0)) refuse(a + " needs a number");
    } else pos.push(a);
  }
  if (pos.length < 3) usage(2);
  const [page, outDir, ...pairs] = pos;
  if (!fs.existsSync(page) || !fs.statSync(page).isFile()) refuse("cannot read the page " + page);
  const shots = pairs.map((p) => {
    const at = p.indexOf("=");
    if (at < 1) refuse("expected <name>=<selector>, got " + p);
    return { name: p.slice(0, at), selector: p.slice(at + 1) };
  });
  const pw = playwright();
  fs.mkdirSync(outDir, { recursive: true });
  const browser = await pw.webkit.launch({ headless: true });
  try {
    const ctx = await browser.newContext({ viewport: { width: opt.width, height: opt.height }, deviceScaleFactor: opt.scale });
    const tab = await ctx.newPage();
    await tab.goto("file://" + path.resolve(page) + opt.query);
    await tab.waitForTimeout(opt.settle);
    for (const c of clicks) {
      const el = tab.locator(c).first();
      if (!(await el.count())) refuse(`--click "${c}" matches nothing on the page; no picture written`);
      await el.dispatchEvent("click");
      await tab.waitForTimeout(opt.settle);
    }
    for (const s of shots) {
      const el = tab.locator(s.selector).first();
      if (!(await el.count())) refuse(`"${s.selector}" matches nothing on the page; no ${s.name}.png written`);
      await el.scrollIntoViewIfNeeded();
      const b = await el.boundingBox();
      if (!b || !b.width || !b.height) refuse(`"${s.selector}" has no box on the page; no ${s.name}.png written`);
      const clip = { x: b.x - opt.pad, y: b.y - opt.pad, width: b.width + 2 * opt.pad, height: b.height + 2 * opt.pad };
      const out = path.join(outDir, s.name + ".png");
      await tab.screenshot({ path: out, clip, animations: "disabled" });
      console.log(`${s.name}  ${s.selector}  css ${Math.round(clip.width)}x${Math.round(clip.height)}  px ${Math.round(clip.width * opt.scale)}x${Math.round(clip.height * opt.scale)}`);
    }
  } finally {
    await browser.close();
  }
}

main().catch((e) => refuse(String(e && e.message || e).split("\n")[0]));
