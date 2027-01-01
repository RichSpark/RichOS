// MY RICHOS (CEO, 2026-11-26; design round 109): "I need a way to track or see at a glance 1)
// whether or not tokens are being consumed now 2) the velocity with which they've been being
// consumed in the last say 1 minute and last 5 minutes and last 15 minutes 3) see more detail on
// those stats if desired 4) also see how much memory/RAM is being used now by each app of the
// RichOS suite individuall and all combined and what was the average RAM usage in the last 1-2
// minutes or so". "This whole feature would be off by default". On the build: "I really hope
// that those graphs can be drawn without using much CPU/RAM resources."
//
// Runs the real renderer and settings shell in headless WebKit. The figures are a fixture's in
// `my_richos.rs`'s shape (`richos_monitor`); what is counted and when it is Idle is proven by
// that module's own tests. This suite holds what the window does with them: off runs nothing,
// on asks once a second, the rail, the card, the details, light and dark contrast.
"use strict";
const path = require("path");
const { loadPlaywright, createRun, assert, assertEqual, UI_DIR, leaveHome, pressTool, bootSettled, flushFrames } = require("./lib/harness");
const contrast = require("./lib/contrast");
const APP = "file://" + path.join(UI_DIR, "index.html");

/// The fixture: a burst (tokens being used now, about 1.26 million in the last minute), idle
/// (nothing for 22 minutes) or fresh (idle, My RichOS turned on 30 seconds ago, every graph's
/// bars on the clock edges `my_richos.rs` gives them), and memory for every app `suite_memory`
/// measures, in its order.
function installFixture({ scene, failSave, holdFirst }) {
  window.calls = [];
  // `since`: when the fresh scene's My RichOS was turned on, set by a check (30 seconds ago
  // when unset)
  window.fixture = { scene, failSave, since: null };
  // `holdFirst`: the first `richos_monitor` answer waits until `window.releaseFirst()`, as the
  // app's first read waits for the memory sampler's first reading right after a start.
  let release = null;
  const first = holdFirst ? new Promise((resolve) => { release = resolve; }) : null;
  window.releaseFirst = () => release && release();
  window.firstHeld = false;
  const MB = 1048576;
  const line = (mb, sway) => {
    const hist = Array.from({ length: 60 }, (_, i) => Math.round((mb + sway * Math.sin(i / 7)) * MB));
    return { now: hist[59], avg: Math.round(hist.reduce((a, b) => a + b, 0) / 60), peak: Math.max.apply(null, hist), hist };
  };
  // In round 109's order, as `suite_memory::apps()` gives them; RichFinder and RichPass are pages
  // in RichOS's window (`within`), RichCleaner is not open.
  const APPS = [
    ["richos", "RichOS", 2, 1320, 30], ["richscribe", "RichScribe", 1, 604, 10], ["richbrief", "RichBrief", 1, 142, 3],
    ["richfiles", "RichFiles", 1, 118, 4], ["richglance", "RichGlance", 1, 93, 2], ["richfinder", "RichFinder", 0, 0, 0, "richos"],
    ["richpass", "RichPass", 0, 0, 0, "browser"], ["richcleaner", "RichCleaner", 0, 0, 0], ["richglance-capture", "RichGlance Capture", 0, 0, 0],
    ["window-gestures", "Window Gestures", 1, 21, 0], ["richdoctor", "RichDoctor", 1, 46, 1], ["claude-code", "Claude Code", 6, 1480, 60],
    ["codex", "Codex", 0, 0, 0],
  ];
  window.__RICHOS_MOCK_MONITOR__ = (args) => {
    window.calls.push(["richos_monitor", args]);
    const now = Date.now();
    const burst = window.fixture.scene === "burst";
    const bars = (n, v) => Array.from({ length: n }, (_, i) => (burst ? Math.round(v * (0.6 + 0.4 * Math.abs(Math.sin(i)))) : 0));
    const fresh = window.fixture.scene === "fresh";
    const edge = (ms) => (Math.floor(now / ms) + 1) * ms;
    const detail = args.detail
      ? {
          span_s: args.detail.token_span_s,
          series: { bars: bars(args.detail.token_bars, 300000), bar_ms: (args.detail.token_span_s * 1000) / args.detail.token_bars, ends_at_ms: fresh ? edge((args.detail.token_span_s * 1000) / args.detail.token_bars) : now + 1000 },
          sources: burst
            ? [
                { entity: "harbor", thread: "ecs", team: true, working: 6, model: "Fable", tokens: 2144000, per_min: 517000 },
                { entity: "northwind", thread: "memory", team: true, working: 4, model: "Fable", tokens: 1569000, per_min: 378000 },
                { entity: "harbor", thread: "general", team: false, working: 1, model: "Opus", tokens: 418000, per_min: 0 },
              ]
            : [],
          models: burst ? [{ name: "Fable", tokens: 3713000 }, { name: "Opus", tokens: 418000 }] : [],
          kinds: [
            { name: "Read from cache", tokens: burst ? 3553000 : 0 }, { name: "Saved to cache", tokens: burst ? 248000 : 0 },
            { name: "New input", tokens: burst ? 248000 : 0 }, { name: "Written output", tokens: burst ? 82000 : 0 },
          ],
        }
      : null;
    // RichGlance Capture closed a moment ago: its last two minutes are still its own.
    const closed = (id) => id === "richglance-capture"
      ? { now: 0, avg: 100 * MB, peak: 200 * MB, hist: [200 * MB, 100 * MB, 0] }
      : { now: 0, avg: 0, peak: 0, hist: [] };
    const apps = APPS.map(([id, name, processes, mb, sway, within]) => Object.assign({ id, name, processes, within: within || null }, processes ? line(mb, sway) : within ? { now: null, avg: null, peak: null, hist: [] } : closed(id)));
    const all = line(APPS.reduce((a, x) => a + x[3], 0), 80);
    return {
      on: true,
      now_ms: now,
      tokens: {
        since_ms: fresh ? window.fixture.since || now - 30000 : now - 2 * 3600 * 1000,
        last_ms: burst ? now - 2000 : now - 22 * 60 * 1000,
        active: burst,
        m1: burst ? 1262000 : 0, m5: burst ? 4131000 : 0, m15: burst ? 5230000 : 0,
        tile: bars(10, 140000), scale: burst ? 150000 : 0,
        card: args.card ? { bars: bars(60, 320000), bar_ms: 15000, ends_at_ms: fresh ? edge(15000) : now + 1000 } : null,
        detail,
      },
      // with every answer, as `my_richos::view` gives it, also while the card is closed; a check
      // can change it (`window.fixture.memory`: what the app answers now, given the request)
      memory: (window.fixture.memory || ((m) => m))({ status: "available", detail: "", at_ms: now, mac_total_bytes: 36 * 1024 * MB, apps, all,
        series: args.detail ? { span_s: args.detail.memory_span_s, list: Array.from({ length: args.detail.memory_points }, (_, i) => (fresh && i < args.detail.memory_points - 1 ? null : all.hist[i % 60])) } : null }, args),
    };
  };
  Object.defineProperty(window, "RichBridge", {
    configurable: true,
    set(bridge) {
      const invoke = bridge.invoke.bind(bridge);
      bridge.invoke = async (name, args) => {
        if (name === "set_richos_monitor") {
          window.calls.push([name, args]);
          if (window.fixture.failSave) throw Error("fixture disk refused write");
        }
        if (name === "richos_monitor" && first && !window.firstHeld) {
          window.firstHeld = true;
          await first;
        }
        return invoke(name, args);
      };
      Object.defineProperty(window, "RichBridge", { value: bridge, writable: true, configurable: true });
    },
  });
}

async function openApp(context, opts = {}) {
  const page = await context.newPage();
  page.errors = [];
  page.on("pageerror", (error) => page.errors.push(String(error)));
  await page.addInitScript(installFixture, { scene: opts.scene || "burst", failSave: !!opts.failSave, holdFirst: !!opts.holdFirst });
  await page.goto(APP);
  await leaveHome(page);
  await bootSettled(page);
  await flushFrames(page);
  return page;
}

const state = (page) => page.evaluate(() => window.RichosMonitor.state());
const reads = (page) => page.evaluate(() => window.__richosMonitorReads || 0);
async function openSettings(page) {
  if ((await page.getAttribute("#set-btn", "aria-expanded")) !== "true") await page.click("#set-btn");
  await page.waitForSelector("#set-richosmon");
}
async function closeSettings(page) {
  if ((await page.getAttribute("#set-btn", "aria-expanded")) === "true") await page.keyboard.press("Escape");
  await flushFrames(page);
}
async function switchTo(page, on) {
  await openSettings(page);
  if ((await page.locator("#set-richosmon").isChecked()) !== on) await page.click("#set-richosmon");
  await closeSettings(page);
  await page.waitForFunction((on) => window.RichosMonitor.state().on === on, on);
  await flushFrames(page);
}

/// The contrast of `selector`'s text against what is painted behind it: every ancestor's ground
/// composited in order.
async function contrastOf(page, selector) {
  await page.addScriptTag({ content: contrast.pageScript() });
  return page.evaluate((selector) => {
    const C = window.__contrastMath;
    const parse = (s) => C.parseCssColor(s) || ((m) => m && { r: +m[1] * 255, g: +m[2] * 255, b: +m[3] * 255, a: m[4] === undefined ? 1 : +m[4] })(
      /^color\(srgb ([\d.e-]+) ([\d.e-]+) ([\d.e-]+)(?: \/ ([\d.e-]+))?\)$/.exec(String(s).trim()));
    const el = document.querySelector(selector);
    if (!el) throw new Error("no " + selector);
    let ground = parse(getComputedStyle(document.documentElement).backgroundColor) || { r: 0, g: 0, b: 0, a: 0 };
    if (ground.a === 0) ground = parse(getComputedStyle(document.body).backgroundColor);
    const chain = [];
    for (let p = el; p && p !== document.documentElement; p = p.parentElement) chain.unshift(p);
    for (const p of chain) {
      const c = parse(getComputedStyle(p).backgroundColor);
      if (c) ground = C.compositeOver(c, ground);
    }
    let paint = parse(getComputedStyle(el).color);
    let opacity = 1;
    for (let p = el; p; p = p.parentElement) opacity *= +getComputedStyle(p).opacity;
    paint = Object.assign({}, paint, { a: paint.a * opacity });
    return C.contrastRatio(C.compositeOver(paint, ground), ground);
  }, selector);
}
/// A CSS custom property's color against another's, both read from the theme in force.
async function tokenContrast(page, fg, bg) {
  await page.addScriptTag({ content: contrast.pageScript() });
  return page.evaluate(({ fg, bg }) => {
    const C = window.__contrastMath;
    const probe = document.createElement("i");
    document.body.appendChild(probe);
    probe.style.color = "var(" + fg + ")";
    probe.style.backgroundColor = "var(" + bg + ")";
    const f = C.parseCssColor(getComputedStyle(probe).color), b = C.parseCssColor(getComputedStyle(probe).backgroundColor);
    probe.remove();
    return C.contrastRatio(C.compositeOver(f, b), b);
  }, { fg, bg });
}

/// What of `scope`'s text and drawings reaches past the left or right edge of the box it is
/// meant to stay inside (`edge`: its content box, inside the padding). A name an ancestor
/// shortens with an ellipsis is held to that ancestor's box, not to its full text.
async function cutOff(page, scope, edge) {
  return page.evaluate(({ scope, edge }) => {
    const box = document.querySelector(edge);
    const b = box.getBoundingClientRect();
    const cs = getComputedStyle(box);
    const left = b.left + box.clientLeft + parseFloat(cs.paddingLeft) - 1;
    const right = b.left + box.clientLeft + box.clientWidth - parseFloat(cs.paddingRight) + 1;
    const root = document.querySelector(scope);
    const cut = [];
    const walker = document.createTreeWalker(root, NodeFilter.SHOW_TEXT);
    for (let t; (t = walker.nextNode()); ) {
      if (!t.textContent.trim()) continue;
      let r = null;
      for (let e = t.parentElement; e && e !== root; e = e.parentElement) {
        if (getComputedStyle(e).textOverflow === "ellipsis") { r = e.getBoundingClientRect(); break; }
      }
      // word by word, so the space a wrapped line ends with (which hangs past the line) is not
      // taken for text past the edge
      const boxes = [];
      if (r) boxes.push(r);
      else {
        for (const m of t.textContent.matchAll(/\S+/g)) {
          const range = document.createRange();
          range.setStart(t, m.index);
          range.setEnd(t, m.index + m[0].length);
          boxes.push(range.getBoundingClientRect());
        }
      }
      const out = boxes.filter((b) => b.width && (b.left < left || b.right > right));
      if (out.length) cut.push(t.textContent.trim() + " (" + Math.round(Math.min(...out.map((b) => b.left))) + ".." + Math.round(Math.max(...out.map((b) => b.right))) + ")");
    }
    for (const c of root.querySelectorAll("canvas, .rom-bar")) {
      const r = c.getBoundingClientRect();
      if (r.width && (r.left < left || r.right > right)) cut.push(c.tagName.toLowerCase() + " (" + Math.round(r.left) + ".." + Math.round(r.right) + ")");
    }
    return { left: Math.round(left + 1), right: Math.round(right - 1), cut, sideways: box.scrollWidth - box.clientWidth };
  }, { scope, edge });
}

async function main() {
  const run = createRun("My RichOS");
  const { webkit } = loadPlaywright();
  const browser = await webkit.launch();
  const context = await browser.newContext({ viewport: { width: 1440, height: 900 }, colorScheme: "dark", reducedMotion: "reduce" });
  let page = await openApp(context);

  await run.check("off by default: nothing on the rail, nothing in the document, no timer and no read", async () => {
    const before = await reads(page);
    // load-bound: a stretch with nothing happening; a slow host can only make it read fewer, never a false "read"
    await page.waitForTimeout(2500);
    const s = await state(page);
    assertEqual([s.on, s.built, s.timer], [false, false, false], "the monitor runs before it is switched on");
    assertEqual(await reads(page), before, "the app was asked for My RichOS while it was off");
    assertEqual(before, 0, "My RichOS was read at all while off");
    assertEqual(await page.evaluate(() => [!!document.getElementById("rom-square"), !!document.getElementById("rom-card"), !!document.getElementById("rom-sheet"), document.getElementById("nr-richos").hidden]),
      [false, false, false, true], "what is in the document while off");
    await openSettings(page);
    assertEqual(await page.locator("#set-richosmon").isChecked(), false, "the switch is on by default");
    const place = await page.evaluate(() => {
      const col = document.querySelector('#set-menu .sm-col[aria-labelledby="set-group-look"]');
      const block = document.getElementById("set-richosmon-block");
      return { last: col.lastElementChild === block, label: block.querySelector(".set-name").textContent, hint: block.querySelector(".popover-hint").textContent };
    });
    assert(place.last, "Show My RichOS is not the last setting of How it looks");
    assertEqual(place.label, "Show My RichOS", "the switch's name");
    assertEqual(place.hint, "Puts a live monitor on the navigation rail, under My Mac: whether tokens are being used right now and how fast and how much memory the RichOS apps are using.", "the switch's one line");
    await closeSettings(page);
  });

  await run.check("switched on: the square sits under My Mac and above the name circle, and the choice is saved once", async () => {
    await page.evaluate(() => { window.calls.length = 0; });
    await switchTo(page, true);
    const saved = await page.evaluate(() => window.calls.filter((c) => c[0] === "set_richos_monitor"));
    assertEqual(saved, [["set_richos_monitor", { show: true }]], "the choice was saved once");
    const place = await page.evaluate(() => {
      const mac = document.getElementById("res-square").getBoundingClientRect();
      const rom = document.getElementById("rom-square").getBoundingClientRect();
      const me = document.getElementById("nr-me").getBoundingClientRect();
      return { below: rom.top >= mac.bottom - 1, above: rom.bottom <= me.top + 1, shown: rom.width > 0 };
    });
    assert(place.below && place.above && place.shown, "the square is not between My Mac and the name circle: " + JSON.stringify(place));
  });

  await run.check("on the rail without hovering: tokens being used now and the speed over the last minute, no unit", async () => {
    await page.waitForFunction(() => window.RichosMonitor.state().rail.state === "using");
    const s = await state(page);
    assertEqual(s.rail.speed, "1.3M", "the speed on the rail");
    assertEqual(s.rail.label, "My RichOS: using tokens, 1.3 million in the last minute", "what the square says");
    assertEqual(s.timer, true, "no timer while on");
  });

  await run.check("on, its timer keeps asking the app, for the rail only while the card is closed", async () => {
    await page.evaluate(() => { window.calls.length = 0; });
    const before = await reads(page);
    await page.waitForFunction((before) => (window.__richosMonitorReads || 0) >= before + 2, before);
    const asks = await page.evaluate(() => window.calls.filter((c) => c[0] === "richos_monitor").map((c) => c[1]));
    assert(asks.length >= 2 && asks.every((a) => a.card === false && a.detail === null), "the rail asked for more than it shows: " + JSON.stringify(asks));
  });

  await run.check("the card on hover: speeds over 1, 5 and 15 minutes, memory for every app and its 2-minute average", async () => {
    await page.hover("#rom-square");
    await page.waitForSelector("#rom-card.is-open");
    await page.waitForFunction(() => document.querySelector('#rom-card [data-k="mem-now"]').textContent !== "");
    const card = await page.evaluate(() => ({
      title: document.querySelector("#rom-card .res-card-title").textContent,
      chip: document.querySelector('#rom-card [data-k="chip"]').textContent,
      hero: document.querySelector('#rom-card [data-k="hero"]').textContent + " " + document.querySelector('#rom-card [data-k="hero-unit"]').textContent,
      wins: Array.from(document.querySelectorAll('#rom-card [data-k="wins"] > *'), (n) => n.textContent),
      memNow: document.querySelector('#rom-card [data-k="mem-now"]').textContent,
      memAvg: document.querySelector('#rom-card [data-k="mem-avg"]').textContent,
      apps: Array.from(document.querySelectorAll('#rom-card [data-k="apps"] > *'), (n) => n.textContent).filter(Boolean),
    }));
    assertEqual(card.title, "My RichOS", "the card's title");
    assertEqual(card.chip, "Using tokens", "the chip");
    assertEqual(card.hero, "1.26M tokens a minute", "the speed");
    assertEqual(card.wins, ["", "Speed", "Used", "Last minute", "1.26M/min", "1.26M", "Last 5 minutes", "826k/min", "4.13M", "Last 15 minutes", "349k/min", "5.23M"], "the three windows");
    assertEqual(card.memNow, "3.8 GB", "all RichOS apps now");
    assert(/GB$/.test(card.memAvg), "the 2-minute average: " + card.memAvg);
    assertEqual(card.apps.slice(0, 4), ["RichOS", "1.3 GB", "RichScribe", "612 MB"], "the first apps");
    assert(card.apps.includes("RichGlance Capture") && card.apps.includes("Not open"), "an app that is not open: " + card.apps.join(" | "));
    assert(card.apps.includes("RichFinder") && card.apps.includes("In RichOS"), "a page in RichOS's window: " + card.apps.join(" | "));
    assert(card.apps.includes("RichPass") && card.apps.includes("In your browser"), "RichPass, a document in his browser: " + card.apps.join(" | "));
    const names = await page.evaluate(() => Array.from(document.querySelectorAll("#rom-card .rom-sec"), (b) => b.getAttribute("aria-label")));
    assertEqual(names[0], "Tokens: 1.26M tokens a minute. Last minute 1.26M used, last 5 minutes 4.13M, last 15 minutes 5.23M. Open the details", "what VoiceOver reads of the token half");
    assert(names[1].startsWith("Memory, all RichOS apps: 3.8 GB now, 2-minute average") && names[1].includes("RichOS 1.3 GB") && names[1].endsWith("Open the details"), "what VoiceOver reads of the memory half: " + names[1]);
    const asked = await page.evaluate(() => window.calls.filter((c) => c[0] === "richos_monitor").pop()[1]);
    assertEqual(asked.card, true, "the open card did not ask for its graph and the memory");
  });

  await run.check("the details: Tokens names the chats as the sidebar does, the model and kinds; Memory lists each app", async () => {
    await page.click('#rom-card [data-go="tokens"]');
    await page.waitForSelector("#rom-sheet:not([hidden])");
    await page.waitForFunction(() => document.querySelector('#rom-sheet [data-s="t-where"] .rom-where-row'));
    const t = await page.evaluate(() => ({
      tab: window.RichosMonitor.state().sheet,
      where: Array.from(document.querySelectorAll("#rom-sheet .rom-where-row"), (r) => r.textContent.replace(/\s+/g, " ").trim()),
      models: document.querySelector('#rom-sheet [data-s="t-models"]').textContent,
      kinds: document.querySelector('#rom-sheet [data-s="t-kinds"]').textContent,
      title: document.querySelector('#rom-sheet [data-s="t-where-title"]').textContent,
    }));
    assertEqual(t.tab, "tokens", "the tab the token half opened");
    assertEqual(t.title, "Where they went, the last 15 minutes", "the list's title");
    assertEqual(t.where[0], "ECS architectureHarbor Analytics · Team, 6 workingFable517k/min2.14M", "the busiest chat");
    assertEqual(t.where[2], "RunningHarbor Analytics · RichOpusIdle418k", "a chat that is idle now");
    assert(t.models.startsWith("Fable") && t.kinds.startsWith("Read from cache"), "the splits: " + t.models + " / " + t.kinds);
    const asked = await page.evaluate(() => window.calls.filter((c) => c[0] === "richos_monitor").pop()[1]);
    assertEqual(asked.detail, { token_span_s: 900, token_bars: 60, memory_span_s: 120, memory_points: 60 }, "what the details asked for");
    // 24 hours
    await page.click('#rom-sheet [data-seg="tok"] [data-v="d1"]');
    await page.waitForFunction(() => window.calls.filter((c) => c[0] === "richos_monitor").pop()[1].detail.token_span_s === 86400);
    // Memory
    await page.click('#rom-sheet [data-tab="memory"]');
    await page.waitForFunction(() => document.querySelectorAll("#rom-sheet .rom-app-row").length > 0);
    const m = await page.evaluate(() => ({
      big: document.querySelector('#rom-sheet [data-s="m-big"]').textContent,
      line: document.querySelector('#rom-sheet [data-s="m-line"]').textContent,
      rows: Array.from(document.querySelectorAll("#rom-sheet .rom-app-name"), (n) => n.textContent),
      share: document.querySelector('#rom-sheet [data-s="m-ledger"]').textContent,
    }));
    assertEqual(m.big, "3.8 GB", "all apps now");
    assertEqual(m.line, "All RichOS apps together. 9 of 13 are open.", "the line under it");
    assertEqual(m.rows, ["RichOS", "RichScribe", "RichBrief", "RichFiles", "RichGlance", "RichFinder", "RichPass", "RichCleaner", "RichGlance Capture", "Window Gestures", "RichDoctor", "Claude Code", "Codex", "All together"], "each app");
    assert(/Share of this Mac11% of 36 GB/.test(m.share), "the share of the Mac: " + m.share);
    const capture = await page.evaluate(() => Array.from(document.querySelectorAll('#rom-sheet [data-app="richglance-capture"] [data-c]'), (n) => n.textContent));
    assertEqual(capture, ["Not open", "100 MB", "200 MB"], "an app closed within the two minutes keeps its figures");
    assertEqual(await page.evaluate(() => document.getElementById("rom-sheet").getAttribute("aria-modal")), null, "the details claim aria-modal, which leaves Settings out of the accessibility tree");
    // Settings over the details: Escape closes Settings, and the details stay
    await page.click("#set-btn");
    await page.waitForSelector("#set-richosmon");
    await page.keyboard.press("Escape");
    await page.waitForFunction(() => document.getElementById("set-btn").getAttribute("aria-expanded") !== "true");
    assertEqual(await page.evaluate(() => window.RichosMonitor.state().sheet), "memory", "Escape on Settings closed the details under it");
    assertEqual(await page.evaluate(() => document.querySelectorAll("#rom-sheet .rom-ico-r use").length + "/" + document.querySelectorAll("#rom-sheet .rom-ico-r path").length), "0/2", "the RichOS mark is drawn from <use>, which a recording does not draw");
    await page.keyboard.press("Escape");
    await page.waitForFunction(() => window.RichosMonitor.state().sheet === null);
    assertEqual(await page.evaluate(() => document.activeElement && document.activeElement.id), "rom-square", "closing the details from Memory left focus nowhere");
    assertEqual(await page.evaluate(() => window.RichosMonitor.state().card), false, "the card reopened on the returned focus");
    // a press on a rail item goes where it goes: the details step aside for RichFinder
    await page.evaluate(() => window.RichosMonitor.openSheet("tokens"));
    await page.waitForFunction(() => window.RichosMonitor.state().sheet === "tokens");
    await pressTool(page, "finder");
    await page.waitForFunction(() => window.RichosMonitor.state().sheet === null);
    await page.keyboard.press("Escape");
    // ... for My Mac, and for Command-K
    await page.evaluate(() => window.RichosMonitor.openSheet("memory"));
    await page.waitForFunction(() => window.RichosMonitor.state().sheet === "memory");
    await page.click("#res-square");
    await page.waitForFunction(() => window.RichosMonitor.state().sheet === null);
    await page.keyboard.press("Escape");
    await page.evaluate(() => window.RichosMonitor.openSheet("tokens"));
    await page.waitForFunction(() => window.RichosMonitor.state().sheet === "tokens");
    await page.keyboard.press("Meta+K");
    await page.waitForFunction(() => window.RichosMonitor.state().sheet === null);
    await page.keyboard.press("Escape");
    // Bust a bug reports the screen as it is: the details are still there when the report starts
    await page.evaluate(() => window.RichosMonitor.openSheet("tokens"));
    await page.waitForFunction(() => window.RichosMonitor.state().sheet === "tokens");
    const seen = await page.evaluate(() => {
      const real = window.RichSettings.bustABug;
      let at = "not started";
      window.RichSettings.bustABug = () => { at = String(window.RichosMonitor.state().sheet); };
      document.getElementById("nr-bug").click();
      window.RichSettings.bustABug = real;
      return at;
    });
    assertEqual(seen, "tokens", "Bust a bug started after the details were closed, so its picture loses them");
    await page.keyboard.press("Escape");
    await page.waitForFunction(() => window.RichosMonitor.state().sheet === null);
  });

  // The handover review at cbb69f6ab: with My RichOS on for 30 seconds and 24 hours picked,
  // pointing 12 hours back read "12:00 AM to 12:15 AM 0 used, 0 a minute". Time before it was
  // turned on (also after a relaunch) was never counted: it is drawn as nothing, not as the floor
  // mark of a measured zero, and pointing at it says it was not recorded.
  await run.check("time before My RichOS was turned on is drawn and named as not recorded, never as zero use", async () => {
    const fresh = await openApp(context, { scene: "fresh" });
    try {
      await switchTo(fresh, true);
      await fresh.waitForFunction(() => window.RichosMonitor.state().rail);
      // a canvas's floor row at bar `i`, at its left and its right end: the floor mark of a
      // measured zero, or nothing
      const floorAt = (sel, h, n, i) => fresh.evaluate(({ sel, h, n, i }) => {
        const c = document.querySelector(sel);
        const dpr = c.width / c.clientWidth;
        const step = (c.clientWidth - 8) / n;
        const bw = Math.max(1, Math.floor(step) - 1);
        const x = Math.round(4 + i * step);
        const at = (px, py) => Array.from(c.getContext("2d").getImageData(Math.round(px * dpr), Math.round(py * dpr), 1, 1).data.slice(0, 3)).join();
        return { left: at(x + 1, h - 5), floor: at(x + bw - 1, h - 5), ground: at(x + bw - 1, h - 8) };
      }, { sel, h, n, i });
      // turned on in the middle of the 15 minutes before the current ones: the 24-hour graph's
      // bar before the newest is half before the switch, half after it
      await fresh.evaluate(() => { window.fixture.since = Math.floor(Date.now() / 900000) * 900000 - 450000; });
      // the details over 24 hours
      await fresh.evaluate(() => window.RichosMonitor.openSheet("tokens"));
      await fresh.waitForSelector("#rom-sheet:not([hidden])");
      await fresh.click('#rom-sheet [data-seg="tok"] [data-v="d1"]');
      await fresh.waitForFunction(() => /Counted since/.test(document.querySelector('#rom-sheet [data-s="t-read"]').textContent));
      const n = 96; // TOK_RANGES' 24 hours
      const summary = await fresh.textContent('#rom-sheet [data-s="t-read"]');
      const old = await floorAt('#rom-sheet [data-s="t-graph"]', 128, n, 48);
      const recent = await floorAt('#rom-sheet [data-s="t-graph"]', 128, n, n - 1);
      assertEqual(old.floor, old.ground, "12 hours back, before the switch, is drawn as a measured zero");
      assert(recent.floor !== recent.ground, "the counted, idle last stretch lost its floor mark: " + JSON.stringify(recent));
      // pointing 12 hours back
      const box = await fresh.locator('#rom-sheet [data-s="t-graph"]').boundingBox();
      await fresh.mouse.move(box.x + 4 + ((48.5 / n) * (box.width - 8)), box.y + box.height / 2);
      await fresh.waitForFunction(() => !/Counted since/.test(document.querySelector('#rom-sheet [data-s="t-read"]').textContent));
      const pointed = await fresh.textContent('#rom-sheet [data-s="t-read"]');
      assert(/Not recorded: My RichOS was off then\.$/.test(pointed), "pointing 12 hours back: " + pointed);
      assert(!/0 used/.test(pointed), "pointing 12 hours back reads as zero use: " + pointed);
      // and the newest stretch, all after the switch, reads as counted
      await fresh.mouse.move(box.x + box.width - 5, box.y + box.height / 2);
      await fresh.waitForFunction(() => / used, /.test(document.querySelector('#rom-sheet [data-s="t-read"]').textContent));
      const newest = await fresh.textContent('#rom-sheet [data-s="t-read"]');
      assert(!/Not recorded/.test(newest), "the counted stretch says not recorded: " + newest);
      // The second review at e285e8258: the bar the switch went on inside carried a zero mark
      // across all of it and read "0 used, 0 a minute" where it was never counted. Its part from
      // before the switch is drawn as nothing and named as not recorded; its part after reads
      // as counted, from the switch on.
      const geo = await fresh.evaluate(() => {
        const b = 900000, edge = (Math.floor(Date.now() / b) + 1) * b, since = window.fixture.since;
        return { k: 96 - Math.ceil((edge - since) / b), at: new Date(since).toLocaleTimeString("en-US", { hour: "numeric", minute: "2-digit" }) };
      });
      const half = await floorAt('#rom-sheet [data-s="t-graph"]', 128, n, geo.k);
      assertEqual(half.left, half.ground, "the part of the switch-on bar from before the switch is drawn as a measured zero");
      assert(half.floor !== half.ground, "the switch-on bar's counted part lost its floor mark: " + JSON.stringify(half));
      const into = (f) => box.x + 4 + (((geo.k + f) / n) * (box.width - 8));
      await fresh.mouse.move(into(0.25), box.y + box.height / 2);
      await fresh.waitForFunction(() => /Not recorded/.test(document.querySelector('#rom-sheet [data-s="t-read"]').textContent));
      const before = await fresh.textContent('#rom-sheet [data-s="t-read"]');
      assert(before.includes(" to " + geo.at + " Not recorded: My RichOS was off then."), "pointing at the switch-on bar before the switch: " + before);
      await fresh.mouse.move(into(0.75), box.y + box.height / 2);
      await fresh.waitForFunction(() => / used, /.test(document.querySelector('#rom-sheet [data-s="t-read"]').textContent));
      const after = await fresh.textContent('#rom-sheet [data-s="t-read"]');
      assert(after.startsWith(geo.at + " to ") && !/Not recorded/.test(after), "pointing at the switch-on bar after the switch: " + after);
      // the memory graph over an hour: a point from before the switch says so too
      await fresh.click('#rom-sheet [data-tab="memory"]');
      await fresh.click('#rom-sheet [data-seg="mem"] [data-v="h1"]');
      await fresh.waitForFunction(() => /Counted since/.test(document.querySelector('#rom-sheet [data-s="m-read"]').textContent));
      const mbox = await fresh.locator('#rom-sheet [data-s="m-graph"]').boundingBox();
      await fresh.mouse.move(mbox.x + mbox.width / 2, mbox.y + mbox.height / 2);
      await fresh.waitForFunction(() => !/Counted since/.test(document.querySelector('#rom-sheet [data-s="m-read"]').textContent));
      const memPointed = await fresh.textContent('#rom-sheet [data-s="m-read"]');
      assert(/Not recorded: My RichOS was off then\.$/.test(memPointed), "pointing half an hour back in memory: " + memPointed);
      await fresh.mouse.move(mbox.x + mbox.width / 2, mbox.y - 80);
      await fresh.keyboard.press("Escape");
      await fresh.waitForFunction(() => window.RichosMonitor.state().sheet === null);
      // the card's 15 minutes, turned on 30 seconds ago: the bars from before the switch carry no
      // floor mark, the newest does
      await fresh.evaluate(() => { window.fixture.since = Date.now() - 30000; });
      await fresh.hover("#rom-square");
      await fresh.waitForSelector("#rom-card.is-open");
      await fresh.evaluate(() => window.RichosMonitor.repaint());
      await fresh.waitForSelector("#rom-card.is-open");
      await fresh.waitForFunction(() => document.querySelector('#rom-card [data-k="mem-now"]').textContent !== "");
      const cardOld = await floorAt('#rom-card [data-k="tok-graph"]', 56, 60, 10);
      const cardNew = await floorAt('#rom-card [data-k="tok-graph"]', 56, 60, 59);
      assertEqual(cardOld.floor, cardOld.ground, "the card draws 12 minutes before the switch as a measured zero");
      assert(cardNew.floor !== cardNew.ground, "the card's newest stretch, counted and idle, lost its floor mark: " + JSON.stringify(cardNew));
      assertEqual(fresh.errors, [], "page errors");
      return "summary: " + summary.trim() + " / pointed: " + pointed.trim() + " / newest: " + newest.trim() + " / switch-on bar: " + before.trim() + " | " + after.trim() + " / memory: " + memPointed.trim();
    } finally { await fresh.close(); }
  });

  // The handover review at cbb69f6ab: Bust a bug started over Memory details opened its panel
  // over the readings ("1400px window: bug dock x=930..1382, right-aligned Highest readings end
  // at x=981"). The details leave the panel its room, as every other overlay does, and at the
  // smallest window (1024px) every reading still fits beside it, in both tabs. The second review
  // at e285e8258: at the 150% text size the app table's fixed columns left its names 0px at
  // 1024px and 1280px, so every app and chat name is held to showing in full there too.
  await run.check("Bust a bug over the details: its panel has its room and every reading stays in view beside it", async () => {
    const out = [];
    for (const [width, height, scale] of [[1400, 900, 100], [1024, 700, 100], [1280, 800, 150], [1024, 700, 150]]) {
      const p = await openApp(context);
      try {
        await p.setViewportSize({ width, height });
        await p.evaluate((sc) => document.documentElement.style.setProperty("--app-font-scale", String(sc / 100)), scale);
        await switchTo(p, true);
        await p.waitForFunction(() => window.RichosMonitor.state().rail);
        await p.evaluate(() => window.RichosMonitor.openSheet("memory"));
        await p.waitForFunction(() => document.querySelector('#rom-sheet [data-app="richos"] [data-c="now"]') && document.querySelector('#rom-sheet [data-app="richos"] [data-c="now"]').textContent);
        await p.click("#nr-bug");
        await p.waitForSelector("#bugdock");
        await p.waitForFunction(() => document.body.classList.contains("bug-dock-open"));
        assertEqual(await p.evaluate(() => window.RichosMonitor.state().sheet), "memory", "Bust a bug closed the details it reports");
        await p.evaluate(() => Promise.all(document.getAnimations().filter((a) => a.effect && a.effect.getTiming().iterations !== Infinity).map((a) => a.finished.catch(() => null))));
        // one more reading, so every graph is drawn at the width the details have now
        await p.evaluate(() => window.RichosMonitor.repaint());
        for (const tab of ["memory", "tokens"]) {
          if (tab === "tokens") {
            await p.click('#rom-sheet [data-tab="tokens"]');
            await p.waitForFunction(() => document.querySelector('#rom-sheet [data-s="t-where"] .rom-where-row'));
          }
          const place = await p.evaluate(() => ({ dock: document.getElementById("bugdock").getBoundingClientRect().left, sheet: document.getElementById("rom-sheet").getBoundingClientRect().right }));
          const at = width + "px at " + scale + "%, " + tab;
          assert(place.sheet <= place.dock, at + ": the details reach under Bust a bug's panel: details end at x=" + place.sheet + ", the panel starts at x=" + place.dock);
          // the header: its title and chip, its tabs and its close button stay on the details
          const head = await p.evaluate(() => {
            const r = (sel) => { const b = document.querySelector(sel).getBoundingClientRect(); return [Math.round(b.left), Math.round(b.right)]; };
            return { sheet: r("#rom-sheet"), tabs: r("#rom-sheet .rom-tabs"), close: r("#rom-close") };
          });
          assert(head.tabs[1] <= head.sheet[1] && head.close[0] >= head.sheet[0] && head.close[1] <= head.sheet[1], at + ": the tabs or the close button leave the details: " + JSON.stringify(head));
          assertEqual((await cutOff(p, "#rom-sheet .rom-sh-head", "#rom-sheet")).cut, [], at + ": the details' title or chip cut off");
          const fit = await cutOff(p, '#rom-sheet [data-pane="' + tab + '"]', "#rom-sheet .rom-sh-body");
          assertEqual(fit.cut, [], at + ": readings cut off at the details' edge (" + fit.left + ".." + fit.right + ")");
          assert(fit.sideways <= 1, at + ": the details need a sideways scroll of " + fit.sideways + "px");
          // every app's name shows whole; a chat's, whose title can be any length, keeps at least
          // 8em of room before round 109's ellipsis shortens it: none is squeezed to nothing
          const names = await p.evaluate((tab) => Array.from(document.querySelectorAll(tab === "memory" ? "#rom-sheet .rom-app-name" : "#rom-sheet .rom-where-chat b"),
            (n) => ({ name: n.textContent, shown: n.clientWidth, needs: n.scrollWidth, room: 8 * parseFloat(getComputedStyle(n).fontSize) })), tab);
          assert(names.length > 0, at + ": no names to measure");
          const short = (n) => (tab === "memory" ? n.needs > n.shown + 1 : n.shown + 1 < Math.min(n.needs, n.room));
          assertEqual(names.filter((n) => !n.shown || short(n)).map((n) => n.name + " " + n.shown + "/" + n.needs + "px"), [], at + ": names squeezed or cut short");
          out.push(at + ": details end x=" + Math.round(place.sheet) + ", panel starts x=" + Math.round(place.dock));
        }
        assertEqual(p.errors, [], "page errors");
      } finally { await p.close(); }
    }
    return out.join("; ");
  });

  // The second review at c49c010d5 (finding 938f#3, still open at cbb69f6ab): at the supported
  // 120% and 150% text sizes the card's app names and readings needed 346px and 427px of the
  // 306px a fixed card left them, and ran past its edge. Every text size the app offers from the
  // default up (theme-boot.js STEPS) keeps every reading inside the card, with no sideways scroll.
  await run.check("the card's readings stay inside it at every larger text size, 120% and 150% included", async () => {
    const out = [];
    const p = await openApp(context);
    try {
      await switchTo(p, true);
      await p.waitForFunction(() => window.RichosMonitor.state().rail);
      for (const scale of [100, 110, 120, 135, 150]) {
        await p.mouse.move(700, 300);
        await p.waitForFunction(() => !window.RichosMonitor.state().card);
        await p.evaluate((sc) => document.documentElement.style.setProperty("--app-font-scale", String(sc / 100)), scale);
        await p.hover("#rom-square");
        await p.waitForSelector("#rom-card.is-open");
        await p.waitForFunction(() => document.querySelector('#rom-card [data-k="apps"]').children.length > 0);
        await p.evaluate(() => window.RichosMonitor.repaint());
        const fit = await cutOff(p, "#rom-card", "#rom-card");
        assertEqual(fit.cut, [], scale + "%: readings past the card's edge (" + fit.left + ".." + fit.right + ")");
        assert(fit.sideways <= 1, scale + "%: the card needs a sideways scroll of " + fit.sideways + "px");
        out.push(scale + "% " + (fit.right - fit.left) + "px");
      }
      assertEqual(p.errors, [], "page errors");
    } finally { await p.close(); }
    return "card content width: " + out.join(", ");
  });

  await run.check("contrast, dark: the rail's figure, the card and the details clear WCAG AA", async () => {
    const out = {};
    out.speed = await contrastOf(page, '#rom-square [data-k="speed"]');
    out.bars = await tokenContrast(page, "--rom-flow", "--res-ground");
    await page.click("#rom-square");
    await page.waitForSelector("#rom-card.is-open");
    out.cardRow = await contrastOf(page, '#rom-card [data-k="wins"] span');
    out.cardApp = await contrastOf(page, '#rom-card [data-k="apps"] span');
    out.cardFoot = await contrastOf(page, '#rom-card .res-foot span');
    await page.click('#rom-card [data-go="memory"]');
    await page.waitForSelector("#rom-sheet:not([hidden])");
    out.sheetLine = await contrastOf(page, '#rom-sheet [data-s="m-line"]');
    out.sheetAvg = await contrastOf(page, '#rom-sheet .rom-app-row [data-c="avg"]');
    await page.keyboard.press("Escape");
    for (const [k, v] of Object.entries(out)) assert(v >= (k === "bars" ? 3 : 4.5), k + " is " + v.toFixed(2));
    return Object.entries(out).map(([k, v]) => k + " " + v.toFixed(2)).join(", ");
  });

  await run.check("in a 700-pixel window the whole card can be reached: it stays inside the window and scrolls", async () => {
    await page.setViewportSize({ width: 1000, height: 700 });
    await page.mouse.move(600, 300);
    await page.waitForFunction(() => !window.RichosMonitor.state().card);
    await page.hover("#rom-square");
    await page.waitForSelector("#rom-card.is-open");
    await page.waitForFunction(() => document.querySelector('#rom-card [data-k="apps"]').children.length > 0);
    const box = await page.evaluate(() => {
      const c = document.getElementById("rom-card");
      const r = c.getBoundingClientRect();
      c.scrollTop = c.scrollHeight;
      const foot = c.querySelector(".res-foot").getBoundingClientRect();
      return { top: r.top, bottom: r.bottom, scrolls: c.scrollHeight > c.clientHeight, footShown: foot.bottom <= r.bottom + 1 && foot.top >= r.top - 1 };
    });
    assert(box.top >= 0 && box.bottom <= 700, "the card leaves the window: " + JSON.stringify(box));
    assert(box.scrolls && box.footShown, "the card's foot cannot be scrolled to: " + JSON.stringify(box));
    await page.mouse.move(600, 300);
    await page.setViewportSize({ width: 1440, height: 900 });
    return JSON.stringify(box);
  });

  // Alex, 2026-12-10: "Is this gonna get fixed or not" ... "The dashes next to RichOS and
  // RichScribe only appear within the first 20 seconds or so." The handover review at e20100aa5:
  // the first hover painted the card before any memory had been asked for (blank total and rows),
  // or, with the sampler still starting, a dash and "Not open" for running apps.
  await run.check("the card's first paint shows the memory, also when hovered before the first answer after a start", async () => {
    // the switch is on (saved by the walk above): this page starts with My RichOS on, and its
    // first read is held, as the app's waits for the sampler's first reading
    const fresh = await openApp(context, { holdFirst: true });
    try {
      await fresh.waitForFunction(() => window.RichosMonitor.state().rail && window.firstHeld);
      // what the card shows at the moment it opens: the paint that goes with opening it
      await fresh.evaluate(() => {
        const card = document.getElementById("rom-card");
        const read = () => ({
          memNow: card.querySelector('[data-k="mem-now"]').textContent,
          apps: Array.from(card.querySelectorAll('[data-k="apps"] > *'), (n) => n.textContent).filter(Boolean),
        });
        window.firstPaint = null;
        new MutationObserver(() => { if (!window.firstPaint && card.classList.contains("is-open")) window.firstPaint = read(); })
          .observe(card, { attributes: true, attributeFilter: ["class"] });
      });
      await fresh.hover("#rom-square");
      await flushFrames(fresh);
      await fresh.evaluate(() => window.releaseFirst());
      await fresh.waitForFunction(() => window.firstPaint);
      const first = await fresh.evaluate(() => window.firstPaint);
      assertEqual(first.memNow, "3.8 GB", "the memory total at the card's first paint");
      assertEqual(first.apps.slice(0, 4), ["RichOS", "1.3 GB", "RichScribe", "612 MB"], "RichOS and RichScribe at the card's first paint");
      assert(!first.apps.includes("-"), "a dash at the card's first paint: " + first.apps.join(" | "));
      // every open app has its figure: "Not open" only for RichCleaner, RichGlance Capture and Codex
      assertEqual(first.apps.filter((t) => t === "Not open").length, 3, "apps called not open at the first paint: " + first.apps.join(" | "));
      // the rail's own reads, with the card closed, carry the memory too: a later open paints it at once
      await fresh.mouse.move(600, 300);
      await fresh.waitForFunction(() => !window.RichosMonitor.state().card);
      await fresh.evaluate(() => { window.firstPaint = null; });
      await fresh.hover("#rom-square");
      await fresh.waitForFunction(() => window.firstPaint);
      assertEqual((await fresh.evaluate(() => window.firstPaint)).memNow, "3.8 GB", "the memory total at a later first paint");
      assertEqual(fresh.errors, [], "page errors");
      return "first paint: " + first.memNow + ", " + first.apps.slice(0, 4).join(" ");
    } finally { await fresh.close(); }
  });

  /// What the card shows at the moment it opens (the paint that goes with opening it), into
  /// `window.firstPaint`, for the next open.
  const watchFirstPaint = (p) => p.evaluate(() => {
    const card = document.getElementById("rom-card");
    window.firstPaint = null;
    new MutationObserver(() => {
      if (window.firstPaint || !card.classList.contains("is-open")) return;
      window.firstPaint = {
        memNow: card.querySelector('[data-k="mem-now"]').textContent,
        apps: Array.from(card.querySelectorAll('[data-k="apps"] > *'), (n) => n.textContent).filter(Boolean),
      };
    }).observe(card, { attributes: true, attributeFilter: ["class"] });
  });

  // The review at 282cfe1a7: right after a start the rail can hold a reading from before
  // RichScribe started; the card painted that one ("RichScribe not open") before asking.
  await run.check("the card's first paint is the app's reading of now, never what the rail held from a moment before", async () => {
    const p = await openApp(context);
    try {
      // the rail's reads see RichScribe not yet started; the app's next read has it running
      await p.evaluate(() => {
        window.fixture.memory = (m, args) => {
          if (args.card) return m;
          const apps = m.apps.map((a) => (a.id === "richscribe" ? Object.assign({}, a, { processes: 0, now: 0, avg: 0, peak: 0, hist: [] }) : a));
          return Object.assign({}, m, { apps, all: Object.assign({}, m.all, { now: m.all.now - 604 * 1048576 }) });
        };
      });
      await p.waitForFunction((n) => (window.__richosMonitorReads || 0) >= n, (await reads(p)) + 2);
      await watchFirstPaint(p);
      await p.hover("#rom-square");
      await p.waitForFunction(() => window.firstPaint);
      const first = await p.evaluate(() => window.firstPaint);
      assertEqual(first.memNow, "3.8 GB", "the memory total at the card's first paint");
      assertEqual(first.apps.slice(0, 4), ["RichOS", "1.3 GB", "RichScribe", "612 MB"], "RichScribe at the card's first paint");
      assertEqual(p.errors, [], "page errors");
      return "first paint: " + first.memNow + ", " + first.apps.slice(0, 4).join(" ");
    } finally { await p.close(); }
  });

  // The review at 282cfe1a7: a first reading that failed answers "unavailable" with no
  // processes; the card said "-" and every app "Not open".
  await run.check("a first reading that failed: the card says Unavailable, never a dash or Not open for a running app", async () => {
    const p = await openApp(context);
    try {
      await p.evaluate(() => {
        window.fixture.memory = (m) => Object.assign({}, m, {
          status: "unavailable", detail: "fixture capture failed", at_ms: null,
          apps: m.apps.map((a) => Object.assign({}, a, { processes: 0, now: null, avg: null, peak: null, hist: [] })),
          all: { now: null, avg: null, peak: null, hist: [] },
        });
      });
      await p.waitForFunction((n) => (window.__richosMonitorReads || 0) >= n, (await reads(p)) + 2);
      await watchFirstPaint(p);
      await p.hover("#rom-square");
      await p.waitForFunction(() => window.firstPaint);
      const first = await p.evaluate(() => window.firstPaint);
      assertEqual(first.memNow, "Unavailable", "the memory total at the card's first paint");
      assert(!first.apps.includes("-") && !first.apps.includes("Not open"), "a dash or Not open with no reading: " + first.apps.join(" | "));
      assertEqual(first.apps.slice(0, 4), ["RichOS", "Unavailable", "RichScribe", "Unavailable"], "RichOS and RichScribe with no reading");
      assertEqual(p.errors, [], "page errors");
      return "first paint: " + first.memNow + ", " + first.apps.slice(0, 4).join(" ");
    } finally { await p.close(); }
  });

  await run.check("idle: the rail says Idle, the card says when tokens were last used", async () => {
    const idle = await openApp(context, { scene: "idle" });
    try {
      await idle.waitForFunction(() => window.RichosMonitor.state().rail && window.RichosMonitor.state().rail.state === "idle");
      const s = await state(idle);
      assertEqual([s.rail.speed, s.rail.label], ["Idle", "My RichOS: idle, no tokens being used"], "the idle rail");
      await idle.hover("#rom-square");
      await idle.waitForSelector("#rom-card.is-open");
      await idle.waitForFunction(() => document.querySelector('#rom-card [data-k="age"]').textContent.startsWith("Last used"));
      assertEqual(await idle.evaluate(() => [document.querySelector('#rom-card [data-k="chip"]').textContent, document.querySelector('#rom-card [data-k="age"]').textContent]),
        ["Idle", "Last used 22 minutes ago"], "the idle card");
      assertEqual(idle.errors, [], "page errors");
    } finally { await idle.close(); }
  });

  await run.check("light: the same text and indicators clear WCAG AA", async () => {
    const light = await browser.newContext({ viewport: { width: 1440, height: 900 }, colorScheme: "light", reducedMotion: "reduce" });
    const p = await openApp(light, { scene: "idle" });
    try {
      await switchTo(p, true);
      await p.waitForFunction(() => window.RichosMonitor.state().rail);
      const out = {};
      out.idle = await contrastOf(p, '#rom-square [data-k="speed"]');
      out.bars = await tokenContrast(p, "--rom-flow", "--res-ground");
      out.ring = await tokenContrast(p, "--nr-ink", "--res-ground");
      await p.click("#rom-square");
      await p.waitForSelector("#rom-card.is-open");
      await p.waitForFunction(() => document.querySelector('#rom-card [data-k="apps"] span'));
      out.cardRow = await contrastOf(p, '#rom-card [data-k="wins"] span');
      out.cardApp = await contrastOf(p, '#rom-card [data-k="apps"] span');
      out.cardOff = await contrastOf(p, '#rom-card [data-k="apps"] .is-off');
      out.cardFoot = await contrastOf(p, '#rom-card .res-foot span');
      for (const [k, v] of Object.entries(out)) assert(v >= (k === "bars" || k === "ring" ? 3 : 4.5), k + " is " + v.toFixed(2));
      assertEqual(await p.evaluate(() => document.documentElement.dataset.theme), "light", "the theme");
      return Object.entries(out).map(([k, v]) => k + " " + v.toFixed(2)).join(", ");
    } finally { await light.close(); }
  });

  await run.check("switched off: the square leaves the rail and the reads stop", async () => {
    await switchTo(page, false);
    const before = await reads(page);
    // load-bound: two timer periods with nothing expected; a slow host can only make it read fewer, never a false "read"
    await page.waitForTimeout(2200);
    const s = await state(page);
    assertEqual([s.on, s.timer, s.rail, s.card, s.sheet], [false, false, null, false, null], "after switching off");
    assertEqual(await reads(page), before, "the app was still asked after the switch went off");
    assertEqual(await page.locator("#rom-square").isVisible(), false, "the square is still on screen");
  });

  await run.check("a choice that could not be saved is put back and said", async () => {
    const failing = await openApp(context, { failSave: true });
    try {
      await openSettings(failing);
      await failing.click("#set-richosmon");
      await failing.waitForFunction(() => !document.getElementById("set-richosmon").checked);
      assertEqual((await state(failing)).on, false, "My RichOS stayed on over a save that failed");
      assertEqual(await failing.locator("#bug-toast").textContent(), "The My RichOS setting could not be saved.", "what was said");
      assertEqual(failing.errors, [], "page errors");
    } finally { await failing.close(); }
  });

  await run.check("no page error anywhere in the walk", async () => { assertEqual(page.errors, [], "page errors"); });
  await context.close();
  await browser.close();
  return run.report();
}
main().then((failed) => { process.exitCode = failed ? 1 : 0; });
