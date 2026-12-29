// MEETING NOTES' FLOATING PANEL (Granola PRD V4; the CEO's chosen design, richos-hq
// design/mockups/rounds/round-25.1, `#fl` and its script).
//
// The app opens `meeting-panel.html` in a window of its own over the meeting app
// (`src-tauri/src/meetings.rs`). This suite loads the page in WebKit with a stand-in for the Tauri
// bridge that records every call the page makes and lets the suite speak for Rust:
//
//   1. Every view, word for word against round 25.1: the scheduled and unscheduled prompts (Take
//      Notes, Not this one, the hairline that never expires), "Starting…", "Recording meeting"
//      with its running time and Finish meeting, a problem beside the call with its actions.
//   2. The answers reach Rust: Take Notes, Finish meeting (one press, no confirmation), Try again; Not this one and Escape put the prompt
//      ASIDE (the voice bar; nothing reaches Rust but the bar's window), and the bar's × is the
//      decline (`not-this-one`). Pointing at the bar for 200 ms brings the card back.
//   3. The window the page asks for is the panel plus its shadow room, and says when it is the bar.
//   4. The bar's level: at rest (6%) with no level from Rust, and moving with `meeting-level`
//      (the CEO, 2026-10-13: "move with the call's sound as designed").
//   5. The recording indicator folds after five seconds and opens while pointed at.
//   6. CONTRAST, computed in both themes over white and black grounds (the panel floats over any
//      app): every text run and every indicator the round declared.
//   7. Every line meant to be read is 16px or larger, the name "RichBrief" included (round 124).
//   8. Round 124's head: "RichBrief" set as a name (16px, weight 500, no capitals, no caps
//      tracking, the sub line's ink), the RichBrief icon in its own column two lines tall (a 50px
//      box showing its 40px tile), a hairline light edge on it in dark only, a 420px card, and
//      the card's buttons 40px tall as the round draws them. The edge is measured as painted in
//      the Mac's own webview (`lib/mac-webview.swift`, the app's engine) at 1x and 2x, against the
//      round's own ratio: Playwright's WebKit draws a sub-pixel blur that the Mac's drops.
//   9. The primary button keeps 4.5:1 while pointed at, in both themes: its label against its
//      fill as painted (opacity and the panel's surface composited), not only at rest.
//
// Run: node meeting-panel.js
"use strict";
const path = require("path");
const fs = require("fs");
const { loadPlaywright, createRun, assert, assertEqual, UI_DIR } = require("./lib/harness");
const C = require("./lib/contrast");
const { runPage } = require("./lib/mac-webview");
const png = require("./lib/png");

const PANEL = "file://" + path.join(UI_DIR, "meeting-panel.html");

const BRIDGE = `
  window.__calls = [];
  window.__listeners = {};
  window.__TAURI__ = {
    core: { invoke: (cmd, args) => { window.__calls.push([cmd, args || {}]); return Promise.resolve(null); } },
    event: { listen: (name, fn) => { window.__listeners[name] = fn; return Promise.resolve(() => {}); } },
  };
  window.__say = (name, payload) => window.__listeners[name]({ payload });
`;

async function open(browser, theme) {
  const page = await browser.newPage({ viewport: { width: 800, height: 260 } });
  page.__errors = [];
  page.on("pageerror", (e) => page.__errors.push(String(e)));
  page.on("console", (m) => { if (m.type() === "error") page.__errors.push("console: " + m.text()); });
  await page.addInitScript(BRIDGE);
  await page.addInitScript((t) => { try { localStorage.setItem("richos-theme", t); localStorage.setItem("richbrief-recording-notice", "seen"); } catch (e) { /* none */ } }, theme || "dark");
  await page.goto(PANEL);
  await page.waitForFunction("window.__calls && window.__calls.some(c => c[0] === 'meeting_panel_state')");
  return page;
}

async function say(page, name, payload) {
  await page.evaluate(([n, p]) => window.__say(n, p), [name, payload]);
  await page.evaluate(() => new Promise((r) => requestAnimationFrame(() => requestAnimationFrame(r))));
}
async function settle(page, ms) { await page.waitForTimeout(ms); }
async function text(page, sel) { return (await page.locator(sel).innerText()).replace(/\s+/g, " ").trim(); }
async function calls(page, cmd) { return page.evaluate((c) => window.__calls.filter((x) => x[0] === c).map((x) => x[1]), cmd); }

const SCHEDULED = { view: "prompt", title: "Acme pricing review", sub: "Starts in 1 minute." };
const UNSCHEDULED = { view: "prompt", title: "Call detected in Zoom.", sub: null };
const PART = { view: "problem", title: "Only part of this meeting was recorded.", sub: "The recorder stopped unexpectedly.",
  actions: [{ label: "Try again", act: "retry", primary: true }, { label: "Not this one", act: "aside", primary: false }] };

/// The contrast walk (as dictation-overlay.js does it for a transparent page): each text run over
/// the first ancestor that paints, composited over `ground`.
const WALK = `
  window.__walk = (ground, indicators) => {
    const M = window.__contrastMath;
    const parse = (s) => M.parseCssColor(s);
    const behind = (el) => {
      const layers = [];
      for (let e = el; e && e.nodeType === 1; e = e.parentElement) {
        const c = parse(getComputedStyle(e).backgroundColor);
        if (c && c.a > 0) layers.push(c);
        if (c && c.a === 1) break;
      }
      let painted = ground;
      for (let i = layers.length - 1; i >= 0; i--) painted = M.compositeOver(layers[i], painted);
      return painted;
    };
    const out = { text: [], indicators: [] };
    for (const el of document.querySelectorAll("#fl *")) {
      const own = Array.from(el.childNodes).some((n) => n.nodeType === 3 && n.textContent.trim());
      const r = el.getBoundingClientRect();
      if (!own || r.width === 0 || r.height === 0) continue;
      const s = getComputedStyle(el);
      if (parseFloat(s.opacity) === 0) continue;
      const bg = behind(el);
      const fg = M.compositeOver(parse(s.color), bg);
      out.text.push({ text: el.textContent.trim().slice(0, 50), cls: el.className, px: parseFloat(s.fontSize), weight: s.fontWeight,
        ratio: M.round2(M.contrastRatio(fg, bg)) });
    }
    for (const [name, sel, prop] of indicators) {
      const el = document.querySelector(sel);
      if (!el) { out.indicators.push({ name, missing: true }); continue; }
      const s = getComputedStyle(el);
      const bg = behind(el.parentElement);
      const fg = M.compositeOver(parse(s[prop]), bg);
      out.indicators.push({ name, ratio: M.round2(M.contrastRatio(fg, bg)) });
    }
    return out;
  };
`;
async function walk(page, ground, indicators) {
  await page.addScriptTag({ content: C.pageScript() });
  await page.addScriptTag({ content: WALK });
  return page.evaluate(([g, i]) => window.__walk(g, i), [ground, indicators || []]);
}
const WHITE = { r: 255, g: 255, b: 255, a: 1 };
const BLACK = { r: 0, g: 0, b: 0, a: 1 };
const LARGE = (t) => t.px >= 24 || (t.px >= 18.66 && Number(t.weight) >= 700);

async function main() {
  const run = createRun("meeting notes' floating panel");
  const browser = await loadPlaywright().webkit.launch();

  await run.check("picking the company already shown confirms the filing during recording", async () => {
    const page = await open(browser);
    const filing = {key:"Recording for", button:"Acme", current:"acme", companies:[{id:"acme",name:"Acme"}]};
    await say(page, "meeting-panel", {view:"recording", startedAt:Date.now(), company:"acme", filing});
    await page.click('[data-act="pick"]');
    await page.click('[data-pick="acme"][aria-selected="true"]');
    assertEqual(await calls(page, "meeting_call_company"), [{choice:"acme"}]);
    assertEqual(await page.locator(".fl-pick").count(), 0);
    await page.close();
  });

  await run.check("the first live recording explains transcript processing once and keeps Finish meeting available", async () => {
    const page = await open(browser);
    await page.evaluate(() => localStorage.removeItem("richbrief-recording-notice"));
    const startedAt = Date.now();
    await say(page, "meeting-panel", {view:"recording",startedAt,note:null});
    await page.locator(".fl-first").filter({hasText:"AI provider"}).waitFor();
    assert(await page.locator('[data-act="finish"]').isVisible(), "the notice cannot replace Finish meeting");
    for (const company of ["", "Harbor", "A very long company name ".repeat(6)]) {
      const filing = company ? {key:"Recording for", button:company, current:"c", companies:[]} : null;
      await say(page, "meeting-panel", {view:"recording",startedAt,note:null,filing});
      const bounds = await page.evaluate(() => {
        const box = document.querySelector("#fl").getBoundingClientRect();
        const buttons = [...document.querySelectorAll("#fl button")].map(b => {
          const r = b.getBoundingClientRect();
          return r.left >= box.left && r.right <= box.right && r.height > 0 && r.bottom <= box.bottom;
        });
        return {buttons, width:box.width, words:document.querySelector(".fl-first p").offsetWidth};
      });
      assert(bounds.width <= 800 && bounds.words >= 320, JSON.stringify(bounds));
      assertEqual(bounds.buttons, Array(company ? 4 : 3).fill(true), "all recording actions inside the panel");
    }
    await page.click('[data-act="first-ok"]');
    assertEqual(await page.locator(".fl-first").count(),0);
    assertEqual(await calls(page,"meeting_answer"),[]);
    await say(page, "meeting-panel", {view:"hidden"});
    await say(page, "meeting-panel", {view:"recording",startedAt:startedAt+1,note:null});
    assertEqual(await page.locator(".fl-first").count(),0);
    await page.close();
  });

  await run.check("every view keeps round 25.1 actions and RichBrief branding", async () => {
    const page = await open(browser);
    await say(page, "meeting-panel", SCHEDULED);
    assertEqual(await text(page, "#fl .fl-app-name"), "RichBrief", "the name, as written (round 124)");
    const icon = page.locator("#fl .fl-appicon");
    await icon.evaluate(img => img.decode());
    assertEqual(await icon.evaluate(img => img.naturalWidth), 128, "the bundled RichBrief icon (assets/app-icons/richbrief-128.png) loads");
    assertEqual(await text(page, "#fl .fl-title"), "Acme pricing review", "the calendar title");
    assertEqual(await text(page, "#fl .fl-sub"), "Starts in 1 minute.", "the start line");
    assertEqual(await text(page, "#fl .fl-actions"), "Take Notes Not this one", "the two answers");
    assertEqual(await page.locator("#fl .fl-life i").count(), 1, "the hairline");
    const anim = await page.evaluate(() => getComputedStyle(document.querySelector(".fl-life i")).animation);
    assert(/15s/.test(anim) && /infinite/.test(anim) && /alternate/.test(anim), "the hairline sweeps back and forth for ever: " + anim);
    await say(page, "meeting-panel", UNSCHEDULED);
    assertEqual(await text(page, "#fl .fl-title"), "Call detected in Zoom.", "the unscheduled prompt");
    assertEqual(await page.locator("#fl .fl-sub").count(), 0, "no start line for an unscheduled call");
    await say(page, "meeting-panel", { ...UNSCHEDULED, title: "Studio <plans>", sub: "RichMeet" });
    assertEqual(await text(page, "#fl .fl-title"), "Studio <plans>", "recent RichMeet meeting");
    assertEqual(await text(page, "#fl .fl-sub"), "RichMeet", "no guessed calendar time");
    assertEqual(await text(page, "#fl .fl-actions"), "Take Notes Not this one", "same consent choices");
    await say(page, "meeting-panel", { view: "starting" });
    assertEqual(await text(page, "#fl .fl-rec"), "Starting… Finish meeting", "Starting…");
    await say(page, "meeting-panel", { view: "recording", startedAt: Date.now() - 42_000, note: null });
    const rec = await text(page, "#fl .fl-rec");
    assert(/^Recording meeting Finish meeting 0:4[2-3] Ask Rich$/.test(rec), "Recording meeting with its time: " + rec);
    await say(page, "meeting-panel", { view: "problem", title: "Only part of this meeting was recorded.", sub: "The recorder stopped unexpectedly.",
      actions: [{ label: "Try again", act: "retry", primary: true }, { label: "Not this one", act: "aside", primary: false }] });
    assertEqual(await text(page, "#fl .fl-title"), "Only part of this meeting was recorded.", "a problem beside the call");
    assertEqual(await text(page, "#fl .fl-sub"), "The recorder stopped unexpectedly.", "an unexplained exit is visible");
    assertEqual(await text(page, "#fl .fl-actions"), "Try again Not this one", "its actions");
    await page.locator("button", { hasText: "Try again" }).click();
    assertEqual(JSON.stringify((await calls(page, "meeting_answer")).pop()), JSON.stringify({ answer: "retry" }), "capture retry");
    assertEqual(page.__errors.length, 0, page.__errors.join(" | "));
    await page.close();
    return "scheduled and unscheduled prompts, Starting…, Recording meeting 0:42, a problem";
  });

  await run.check("The one-time meeting comparison yields to the next prompt", async () => {
    const page = await open(browser,"light");
    await page.setViewportSize({width:1280,height:720});
    await say(page, "meeting-panel", {view:"comparison",helpChoice:null});
    const table = page.locator("#fl .rb-cmp");
    assertEqual(await table.locator("tbody tr").count(),7);
    await say(page, "meeting-panel", {view:"comparison",helpChoice:null,automaticPreparation:true});
    assertEqual(await table.locator("tbody tr").count(),9);
    assertEqual(await table.locator('[aria-pressed="true"]').getAttribute("data-level"),"proactive");
    assert(await page.locator("#fl").evaluate(el=>el.offsetHeight<650 && el.scrollWidth<=el.clientWidth), "comparison fits the panel");
    const alignment = await table.locator(".rb-cmp-pick").evaluateAll(buttons => buttons.map(b => {
      const dot = b.querySelector(".rb-radio").getBoundingClientRect();
      const label = b.querySelector("b").getBoundingClientRect();
      return dot.right <= label.left && Math.abs(dot.top + dot.height/2 - label.top - label.height/2) < 2;
    }));
    assertEqual(alignment,[true,true,true],"each indicator sits beside its heading");
    await page.click(".rb-close");
    assertEqual(await calls(page, "meeting_close_comparison"),[{}]);
    await say(page, "meeting-panel", SCHEDULED);
    assertEqual(await table.count(),0);
    assertEqual(await page.locator(".fl-earlier").count(),0, "an on-demand prompt is still actionable");
    assertEqual(await text(page, "#fl .fl-actions"), "Take Notes Not this one");
    await page.close();
  });

  await run.check("Earlier calls uses the current prompt without accepting or declining", async () => {
    const page = await open(browser);
    await say(page, "meeting-panel", {...UNSCHEDULED, prompt:7});
    assertEqual(await text(page, ".fl-earlier"), "Earlier calls");
    assert(await page.locator(".fl-actions").evaluate(row => {
      const buttons = [...row.querySelectorAll("button")];
      return buttons.length === 3 && buttons.every(b => b.offsetTop === buttons[0].offsetTop && b.scrollWidth <= b.clientWidth);
    }), "All three prompt actions should fit on one line");
    await page.click(".fl-earlier");
    const startsAt = new Date().setHours(9,0,0,0);
    await say(page, "meeting-panel", {...SCHEDULED, startsAt, prompt:8});
    assertEqual(await text(page, ".fl-title"), "9:00 AM · Acme pricing review");
    assertEqual(await page.locator(".fl-actions [data-act]").evaluateAll(buttons=>buttons.map(b=>b.dataset.act)),
      ["take", "aside", "earlier"]);
    await page.locator('[data-act="take"]').focus();
    await say(page, "meeting-panel", {...SCHEDULED, startsAt, prompt:8, earlierReady:true});
    assertEqual(await page.evaluate(() => document.activeElement.dataset.act), "take");
    assertEqual(await text(page, ".fl-earlier"), "Earlier calls");
    await page.click(".fl-earlier");
    assertEqual(await calls(page, "meeting_earlier"), [{prompt:7},{prompt:8}]);
    assertEqual(await calls(page, "meeting_answer"), []);
    await page.close();
  });

  for (const theme of ["dark","light"]) {
    await run.check("An unmarked prompt keeps an answer across unrelated refreshes and explains a real change in " + theme, async () => {
      const page = await open(browser,theme);
      const prompt = {...SCHEDULED, prompt:13, number:13, earlierRevision:1};
      await page.evaluate(() => {
        const invoke = window.__TAURI__.core.invoke;
        window.requests = [];
        window.__TAURI__.core.invoke = (cmd,args) => {
          if (cmd === "meeting_earlier" && args.revision != null) {
            window.requests.push(args);
            if (args.revision === 1) return {reason:"No reliable match."};
            return {version:args.revision < 4 ? "same" : "changed",count:2,last:1700000000000,gaps:[1690000000000],line:"Nothing of the three kinds I prepare."};
          }
          if (cmd === "meeting_question_passage") {
            window.cited = args;
            return {startsAt:1700000000000,title:"Terms",words:"Subject to approval."};
          }
          if (cmd === "meeting_blindside") {
            window.requests.push(args);
            return new Promise(resolve => { window.reply = () => resolve({
              company:"north", thread:"rich",answer:"Check the latest terms <img src=x> `meeting-source old 2 00:45`"
            }); });
          }
          return invoke(cmd,args);
        };
      });
      await say(page,"meeting-panel",prompt);
      await page.click(".fl-earlier");
      assertEqual(await text(page,".fl-lead"),"No reliable match.");
      assertEqual(await page.locator(".fl-pp").count(),0);
      await page.getByRole("button",{name:"Ask Rich",exact:true}).click();
      assertEqual(await page.evaluate(()=>window.requests),[{prompt:13,revision:1},{prompt:13,revision:1,ask:true}]);
      await say(page,"meeting-panel",{...prompt,earlierRevision:2});
      assertEqual(await page.locator(".fl-page").count(),0);
      await page.click(".fl-earlier");
      assert((await text(page,".fl-pp")).includes("2 earlier recordings"));
      assert((await text(page,".fl-pp")).includes("Incomplete records"));
      await page.getByRole("button",{name:"What might blindside me?"}).click();
      assertEqual(await page.evaluate(()=>window.requests.at(-1)),{prompt:13,version:"same"});
      await say(page,"meeting-panel",{...prompt,earlierRevision:3});
      await page.locator(".fl-wait").waitFor();
      await page.evaluate(()=>window.reply());
      assertEqual(await text(page,".fl-answer .rb-l1"),"Check the latest terms <img src=x>");
      assertEqual(await page.locator(".fl-page img").count(),0);
      await page.click(".fl-answer .rb-src");
      assertEqual(await page.evaluate(()=>window.cited),{page:{prompt:13,version:"same"},company:"north",thread:"rich",
        citation:{session:"old",line:2,stamp:"00:45"},open:true});
      assertEqual(await page.evaluate(()=>window.requests.filter(r=>r.version).length),1);
      await say(page,"meeting-panel",{...prompt,earlierRevision:4});
      assertEqual(await page.locator(".fl-page").count(),0);
      assert((await text(page,".fl-error")).includes("Open Earlier calls again"));
      await page.click(".fl-earlier");
      await page.getByRole("button",{name:"What might blindside me?"}).click();
      await say(page,"meeting-panel",{...prompt,earlierRevision:5,title:"Rescheduled"});
      await page.evaluate(()=>window.reply());
      assertEqual(await page.locator(".fl-answer").count(),0);
      assert((await text(page,".fl-error")).includes("Open Earlier calls again"));
      assertEqual(await calls(page,"meeting_answer"),[]);
      await page.close();
    });
    await run.check("A prepared line stays private and only opens on the current revision in " + theme, async () => {
      const page = await open(browser,theme);
      await page.setViewportSize({width:800,height:760});
      const prompt = {...SCHEDULED,prompt:12,number:12,earlierMark:4};
      await page.evaluate(() => {
        const invoke = window.__TAURI__.core.invoke;
        window.__TAURI__.core.invoke = (cmd,args) => {
          if (cmd !== "meeting_earlier" || !args.revision) return invoke(cmd,args);
          return new Promise(resolve => { window.release = () => resolve({
            title:"<b>Private</b>",count:2,last:1700000000000,line:"Private terms <img src=x>",
            points:[{id:"prior",at:1700000000000,title:"Source"}]
          }); });
        };
      });
      await say(page,"meeting-panel",prompt);
      assertEqual(await page.locator(".rb-mark").count(),1);
      assertEqual(await page.locator(".fl-page").count(),0);
      await page.click(".fl-earlier");
      await say(page,"meeting-panel",{...prompt,earlierMark:null});
      await page.evaluate(()=>window.release());
      assertEqual(await page.locator(".fl-page,.rb-mark").count(),0);
      await say(page,"meeting-panel",{...prompt,earlierMark:6});
      await page.click(".fl-earlier");
      await page.evaluate(()=>window.release());
      assertEqual(await text(page,".fl-lead"),"Private terms <img src=x>");
      assertEqual(await page.locator(".fl-page img").count(),0);
      await page.click(".fl-srcs button");
      assertEqual(await calls(page,"meeting_open_call"),[{call:"prior"}]);
      await page.click('[data-act="find-earlier"]');
      assertEqual(await calls(page,"meeting_earlier"),[{prompt:12}]);
      await say(page,"meeting-panel",{...prompt,earlierMark:7});
      assertEqual(await page.locator(".fl-page").count(),0);
      await page.close();
    });

    await run.check("saved recording, notes, retry and next call in " + theme, async () => {
      const page = await open(browser,theme);
      const saved = {view:"saved",call:"first",company:null,ready:false,failed:false};
      await say(page,"meeting-panel",saved);
      assertEqual(await text(page,".fl-title"),"Recording saved");
      assertEqual(await text(page,".fl-sub"),"Notes being written…");
      assertEqual(await page.locator(".cc-pulse").count(),1);
      await page.click('[data-act="open-saved"]');
      assertEqual(await calls(page,"meeting_open_saved"),[{call:"first"}]);
      await say(page,"meeting-panel",{...saved,view:"retained",startedAt:1000,stoppedAt:18000});
      assertEqual(await text(page,".fl-sub"),"Saved: the first 0:17. Nothing after that.");
      await page.getByRole("button",{name:"Open what was saved"}).click();
      assertEqual((await calls(page,"meeting_open_saved")).length,2);
      await say(page,"meeting-panel",{...saved,failed:true});
      await page.click('[data-act="retry-saved"]');
      assertEqual(await calls(page,"meeting_retry_call"),[{call:"first",company:null}]);
      await say(page,"meeting-panel",{...saved,ready:true});
      assertEqual(await text(page,'[data-act="open-saved"]'),"Open the notes");
      await page.click('[data-act="take-manual"]');
      assertEqual(await calls(page,"meeting_start_or_stop"),[{intent:"start"}]);
      await page.close();
    });

    await run.check("a stopped recording shows the saved interval and safe actions in " + theme, async () => {
      const page = await open(browser,theme);
      const startedAt = Date.now() - 125000;
      await say(page, "meeting-panel", {view:"recording",startedAt});
      await say(page, "meeting-panel", {view:"failed",startedAt,stoppedAt:startedAt+100000,saved:true});
      assertEqual(await text(page, ".fl-rec-label"), "Not recording");
      assertEqual(await text(page, ".fl-rec-time"), "1:40");
      assert((await text(page,'[role=alert]')).includes("1:40 of audio was saved."), "verified duration only");
      const fits = await page.evaluate(() => {
        const panel = document.querySelector("#fl").getBoundingClientRect();
        return Array.from(document.querySelectorAll("#fl button")).every(el=>{
          const r = el.getBoundingClientRect();
          return r.x >= panel.x && r.right <= panel.right && r.bottom <= panel.bottom;
        });
      });
      assert(fits,"Finish meeting, Ask Rich and Try again fit the panel");
      await page.locator('[data-act=retry]').click();
      assertEqual((await calls(page,"meeting_answer")).pop(),{answer:"retry",startedAt});
      await say(page, "meeting-panel", {view:"failed",startedAt,stoppedAt:startedAt+120000,saved:true});
      assert((await text(page,'[role=alert]')).includes("The first 2 minutes were saved."));
      await say(page, "meeting-panel", {view:"failed",startedAt,stoppedAt:startedAt+2000,saved:false});
      assert((await text(page,'[role=alert]')).includes("No saved audio could be verified."), "no fabricated duration");
      await page.locator('[data-act=finish]').click();
      assertEqual((await calls(page,"meeting_answer")).pop(),{answer:"finish",startedAt});
      await page.close();
    });
  }

  await run.check("the answers reach Rust, and Not this one or Escape puts the prompt aside, never away", async () => {
    const page = await open(browser);
    await say(page, "meeting-panel", SCHEDULED);
    await page.locator("button", { hasText: "Take Notes" }).click();
    assertEqual(JSON.stringify(await calls(page, "meeting_answer")), JSON.stringify([{ answer: "take" }]), "Take Notes");
    await say(page, "meeting-panel", { view: "hidden" });
    await say(page, "meeting-panel", {...UNSCHEDULED, number: 42});
    await page.locator("button", { hasText: "Not this one" }).click();
    await settle(page, 700);
    assert(await page.locator("#fl.is-bar").count() === 1, "Not this one made the voice bar");
    assertEqual((await calls(page, "meeting_answer")).length, 1, "putting it aside tells Rust nothing but the window");
    const aside = (await calls(page, "meeting_panel_laid_out")).pop();
    assertEqual(aside.number, 42, "only the prompt actually set aside is private");
    assertEqual(aside.aside, true, "the bar's window says it is the bar");
    // Pointing at the bar's main part for 200 ms brings the card back.
    await page.locator(".fl-vb-main").hover();
    await settle(page, 900);
    assertEqual(await page.locator("#fl.is-bar").count(), 0, "the card came back");
    assertEqual(await text(page, "#fl .fl-title"), "Call detected in Zoom.", "the same prompt");
    // Leave the hover target before the keyboard test. Otherwise Escape can
    // put the bar right under the pointer and trigger another 200 ms reopen.
    await page.mouse.move(5, 250);
    // Escape with the card focused does what Not this one does.
    await page.locator("button", { hasText: "Take Notes" }).focus();
    await page.keyboard.press("Escape");
    await settle(page, 700);
    assertEqual(await page.locator("#fl.is-bar").count(), 1, "Escape put it aside");
    await page.locator(".fl-vb-x").click();
    assertEqual(JSON.stringify((await calls(page, "meeting_answer")).pop()), JSON.stringify({ answer: "not-this-one" }), "the × is the decline");
    await say(page, "meeting-panel", { view: "recording", startedAt: Date.now(), note: null });
    const stop = page.locator(".fl-stop");
    const ask = page.locator(".fl-ask");
    const before = await stop.boundingBox(), right = await ask.boundingBox();
    assert(right.x - before.x - before.width >= 60, "clock separates the actions");
    await ask.click();
    assertEqual(await page.locator(".fl-askbox input").count(), 1, "Ask opens here");
    assertEqual((await calls(page, "meeting_question_focus")).at(-1).open, true);
    await page.keyboard.press("Escape");
    assertEqual(await page.locator(".fl-askbox").count(), 0, "Escape closes the question");
    assertEqual((await calls(page, "meeting_question_focus")).at(-1).open, false);
    await say(page,"meeting-panel",{view:"recording",startedAt:Date.now(),note:null,finding:"opaque"});
    assert((await page.locator(".fl-finding").innerText()).includes("RichBrief has a finding."),"only generic copy");
    await page.locator(".fl-finding [data-act=dismiss]").click();
    assertEqual((await calls(page,"meeting_finding")).at(-1).dismiss,true);
    // Everyday-meetings PRD line 33: one press on Finish meeting, no confirmation, naming the
    // recording on the panel (Rust ignores a press for any other recording).
    assertEqual(await stop.innerText(), "Finish meeting", "round 148's name for the old Stop");
    const earlier = (await calls(page, "meeting_answer")).length;
    await stop.click();
    const pressed = (await calls(page, "meeting_answer")).slice(earlier);
    assertEqual(pressed.length, 1, "one press, one Finish");
    assert(pressed[0].answer === "finish" && pressed[0].startedAt > 0, "Finish names the recording: " + JSON.stringify(pressed[0]));
    assertEqual(await page.locator("#fl .fl-stop-yes, #fl.is-confirm").count(), 0, "no confirmation step");
    assertEqual(page.__errors.length, 0, page.__errors.join(" | "));
    await page.close();
    return "take, the bar (hover back, Escape), the × as the decline, one-press Finish meeting";
  });

  await run.check("the inline question stays on its recording, shows verified words and discards stale answers", async () => {
    const page = await open(browser, "light");
    await page.setViewportSize({width:1000, height:720});
    await page.evaluate(() => {
      const original = window.__TAURI__.core.invoke;
      window.__TAURI__.core.invoke = async (name,args) => {
        await original(name,args);
        if (name === "meeting_question_send") return new Promise(resolve => {window.replyToQuestion = resolve;});
        if (name === "meeting_question_passage" && args.citation.session === "gone") throw Error("stale");
        if (name === "meeting_question_passage" && args.citation.session === "old") return {startsAt:Date.UTC(2026,4,1,12),title:"May",words:"Earlier terms."};
        if (name === "meeting_question_passage") return {startsAt:Date.UTC(2026,9,6,12), title:"Company review",speaker:"Speaker not identified",words:"Only if they sign."};
      };
    });
    const at = Date.now();
    const call = {view:"recording",startedAt:at,company:"first",note:null};
    await say(page,"meeting-panel",call);
    await page.click(".fl-ask");
    assertEqual((await calls(page,"meeting_answer")).length,0);
    assertEqual(await page.evaluate(() => document.activeElement.id),"fl-q");
    const input = page.locator("#fl-q");
    await input.fill("Was that an offer?");
    await input.press("Enter");
    await page.waitForSelector(".fl-wait");
    assertEqual((await calls(page,"meeting_question_send"))[0], {startedAt:at,company:"first",text:"Was that an offer?"});
    await page.evaluate(() => window.replyToQuestion({thread:"one",coverage:{company:"First",full:1183,partial:0,missing:16},answer:"Conditional. `brief-source old 3 00:02` `brief-source abc 7 00:14`"}));
    await page.waitForSelector(".fl-answer > .rb-pass");
    assert((await text(page,".rb-cov")).includes("First · 1,183 transcripts available · 0 partial or flagged · 16 missing · Number actually searched unknown"));
    assertEqual(await page.locator(".fl-answer > .rb-pass").count(),1);
    assertEqual(await page.locator(".rb-more .rb-pass").count(),1);
    assertEqual(await page.locator(".rb-more .rb-pass").isVisible(),false);
    assertEqual(await text(page, ".fl-answer > .rb-pass blockquote"), "“Only if they sign.”");
    assert((await text(page,".fl-answer > .rb-pass .rb-src")).includes("Company review · Speaker not identified · 00:14"));
    assertEqual(await text(page,".fl-rec-label"),"Recording meeting");
    await page.click(".rb-src");
    const opened = (await calls(page,"meeting_question_passage")).at(-1);
    assertEqual(opened.open,true);
    assertEqual(opened.citation,{session:"abc",line:7,stamp:"00:14"});
    await input.fill("Where is that recorded?");
    await input.press("Enter");
    await page.waitForSelector(".fl-wait");
    await page.evaluate(() => window.replyToQuestion({thread:"one",answer:"Conditional. `brief-source gone 1 00:14`"}));
    await page.waitForSelector(".fl-error:visible");
    assertEqual(await text(page,".fl-error"),"Rich could not verify one or more sources for this answer.");
    assertEqual(await page.locator(".rb-pass").count(),0);
    await input.fill("And now?");
    await input.press("Enter");
    await page.waitForSelector(".fl-wait");
    await say(page,"meeting-panel",{...call,company:"second"});
    await page.evaluate(() => window.replyToQuestion({thread:"one",answer:"Never show this."}));
    assertEqual(await page.locator(".fl-askbox").count(),0);
    assert(!(await text(page, "#fl")).includes("Never show this."));
    assertEqual((await calls(page, "meeting_question_focus")).at(-1).open, false);
  });

  await run.check("one discreet count and only times on request", async () => {
    const page = await open(browser,"dark");
    await page.setViewportSize({width:800,height:620});
    const at = Date.now();
    await say(page,"meeting-panel",{view:"missed",number:81,starts:[at,at+60000]});
    assertEqual(await text(page,".fl-title"),"2 calls today have no notes.");
    assertEqual(await page.locator(".fl-gaps").count(),0);
    const width = async () => Math.round((await page.locator("#fl").boundingBox()).width);
    await settle(page, 500);
    assertEqual(await width(),420);
    await page.click('[data-act="show-count"]');
    await settle(page, 500);
    assertEqual(await width(),500);
    assertEqual(await page.locator("[data-purpose]").count(),2);
    await page.locator("[data-purpose]").first().click();
    assertEqual((await calls(page,"meeting_gap_private")).at(-1).start,at);
    await say(page,"meeting-panel",{view:"missed",number:81,starts:[at+60000]});
    assertEqual(await text(page,".fl-title"),"1 call today has no notes.");
    assertEqual(await page.locator("[data-purpose]").count(),1);
    await page.click('[data-act="close-count"]');
    assertEqual((await calls(page,"meeting_close_count")).at(-1).number,81);
    assertEqual(page.__errors,[]);
    await page.close();
  });

  await run.check("a window never yet on screen still asks to be shown: the size goes out in the same turn, no animation frame", async () => {
    // The installed app (walk run 7, 2026-10-13): the panel window is built hidden and only this
    // report shows it, and WebKit runs no animation frame for a window that has never been on
    // screen. The report waited for one, so the prompt never appeared. Here no frame ever runs.
    const page = await open(browser);
    const sent = await page.evaluate((view) => {
      window.requestAnimationFrame = () => 0;
      window.__calls.length = 0;
      window.__say("meeting-panel", view);
      return window.__calls.filter((c) => c[0] === "meeting_panel_laid_out").map((c) => c[1]);
    }, SCHEDULED);
    assertEqual(sent.length, 1, "one layout report, sent before any frame");
    assert(sent[0].w > 300 && sent[0].h > 100, `a real size: ${JSON.stringify(sent[0])}`);
    await page.close();
    return `${sent[0].w} x ${sent[0].h} with no animation frame`;
  });

  await run.check("the window asked for is the panel plus its shadow room", async () => {
    const page = await open(browser);
    await say(page, "meeting-panel", SCHEDULED);
    await settle(page, 500);
    const l = (await calls(page, "meeting_panel_laid_out")).pop();
    const box = await page.locator("#fl").boundingBox();
    assert(Math.abs(l.w - (Math.ceil(box.width) + 34)) <= 1, `width: the 420px card and 24 + 10 for its shadow: ${l.w} for ${box.width}`);
    assert(Math.abs(l.h - (Math.ceil(box.height) + 46)) <= 1, `height: the card and 6 + 40: ${l.h} for ${box.height}`);
    assertEqual(Math.round(box.width), 420, "the card is round 124's 420px");
    await say(page, "meeting-panel", { view: "hidden" });
    await settle(page, 500);
    const gone = (await calls(page, "meeting_panel_laid_out")).pop();
    assertEqual(gone.w, 0, "hidden asks for no window");
    await page.close();
    return `${l.w} x ${l.h} for a ${Math.round(box.width)} x ${Math.round(box.height)} card`;
  });

  await run.check("the bar rests with no level and moves with the call's sound", async () => {
    const page = await open(browser);
    await say(page, "meeting-panel", {...UNSCHEDULED, number: 42});
    await page.locator("button", { hasText: "Not this one" }).click();
    await settle(page, 700);
    const rest = await page.evaluate(() => document.querySelector(".fl-vb-lvl").style.height || getComputedStyle(document.querySelector(".fl-vb-lvl")).height);
    assert(rest === "" || /^6(\.0)?%$/.test(rest) || parseFloat(rest) <= 6, "at rest with no level: " + rest);
    for (let i = 0; i < 20; i++) await say(page, "meeting-level", { rms: 0.1, peak: 0.3 });
    await settle(page, 300);
    const moving = await page.evaluate(() => parseFloat(document.querySelector(".fl-vb-lvl").style.height));
    assert(moving > 50, "-20 dBFS of call sound lifts the level well up: " + moving + "%");
    const levelOf = await page.evaluate(() => [0, 0.00316, 0.1, 0.316, 1].map((r) => window.RichMeetingPanel.levelOf(r)));
    assertEqual(JSON.stringify(levelOf.map((v) => Math.round(v * 100) / 100)), JSON.stringify([0, 0, 0.75, 1, 1]), "the dB mapping (-50 rests, -10 fills)");
    await page.close();
    return `rests at ${rest || "6%"}, ${moving.toFixed(1)}% at -20 dBFS`;
  });

  await run.check("the recording indicator folds after five seconds and opens while pointed at", async () => {
    const page = await open(browser);
    await page.mouse.move(5, 250);
    await say(page, "meeting-panel", { view: "recording", startedAt: Date.now(), note: null });
    await settle(page, 5600);
    assertEqual(await page.locator("#fl.is-compact").count(), 1, "folded after five seconds");
    await page.locator("#fl").hover();
    await settle(page, 200);
    assertEqual(await page.locator("#fl.is-compact").count(), 0, "pointing at it opens it");
    await page.close();
    return "folded at 5 s, open while pointed at";
  });

  for (const theme of ["dark", "light"]) {
    await run.check(`contrast in the ${theme} theme, over white and black: text 4.5:1 (3:1 large), indicators 3:1`, async () => {
      const page = await open(browser, theme);
      const fails = [];
      let n = 0;
      for (const view of [SCHEDULED, { view: "recording", startedAt: Date.now(), note: null }]) {
        await say(page, "meeting-panel", view);
        await settle(page, 600);
        for (const ground of [WHITE, BLACK]) {
          const r = await walk(page, ground, [
            ["hairline", ".fl-life i", "backgroundColor"], ["recording dot", ".fl-rec-dot", "backgroundColor"],
          ]);
          for (const t of r.text) {
            n++;
            const floor = LARGE(t) ? 3 : 4.5;
            if (t.ratio < floor) fails.push(`${t.text} ${t.ratio}:1 < ${floor}`);
          }
          for (const i of r.indicators) if (!i.missing && i.ratio < 3) fails.push(`${i.name} ${i.ratio}:1 < 3`);
        }
      }
      await say(page, "meeting-panel", UNSCHEDULED);
      await page.locator("button", { hasText: "Not this one" }).click();
      await settle(page, 700);
      for (const ground of [WHITE, BLACK]) {
        const r = await walk(page, ground, [["the bar's level", ".fl-vb-lvl", "backgroundColor"]]);
        for (const i of r.indicators) if (i.missing || i.ratio < 3) fails.push(`${i.name} ${i.ratio}:1 < 3`);
      }
      assertEqual(fails, [], `${theme}: below the floor`);
      await page.close();
      return `${n} text runs and the indicators, ${theme}`;
    });
  }

  await run.check("every line meant to be read is 16px or larger, the name RichBrief included", async () => {
    const page = await open(browser);
    const small = [];
    for (const view of [SCHEDULED, { view: "recording", startedAt: Date.now(), note: "Recording continues while setup finishes" }]) {
      await say(page, "meeting-panel", view);
      await settle(page, 400);
      const r = await walk(page, WHITE, []);
      for (const t of r.text) if (t.px < 16) small.push(`${t.text} ${t.px}px`);
    }
    assertEqual(small, [], "under 16px");
    await page.close();
    return "all 16px or larger";
  });

  await run.check("a silent microphone is named on the recording panel, wrapped at its own width", async () => {
    const page = await open(browser);
    const note = "The microphone (Capture card) is giving RichOS only silence; microphone access may be turned off for RichOS in System Settings.";
    const startedAt = Date.now();
    await say(page, "meeting-panel", { view: "recording", startedAt, note: null });
    await settle(page, 700);
    const plain = await page.evaluate(() => Math.round(document.getElementById("fl").getBoundingClientRect().width));
    await say(page, "meeting-panel", { view: "recording", startedAt, note: null, warning: note });
    await settle(page, 700);
    const seen = await page.evaluate(() => {
      const line = document.querySelector("#fl .fl-note"), panel = document.getElementById("fl");
      return { text: line.textContent, panel: Math.round(panel.getBoundingClientRect().width),
        inside: line.getBoundingClientRect().right <= panel.getBoundingClientRect().right };
    });
    assertEqual(seen.text, note, "the whole warning");
    assert(seen.inside && seen.panel === plain, "the note changed the panel's width from " + plain + ": " + JSON.stringify(seen));
    await page.close();
    return seen.panel + " px wide";
  });

  await run.check("the panel stays open while the microphone is silent and folds again once it is heard", async () => {
    const page = await open(browser);
    const startedAt = Date.now(), warning = "The microphone (Capture card) is giving RichOS only silence.";
    const folded = () => page.locator("#fl.is-compact").count();
    await page.mouse.move(5, 250);
    await say(page, "meeting-panel", { view: "recording", startedAt, note: "Recording again." });
    await settle(page, 5600);
    assertEqual(await folded(), 1, "the premise: it folds by itself");
    await say(page, "meeting-panel", { view: "recording", startedAt, note: "Recording again.", warning });
    await settle(page, 6500);
    assertEqual(await folded(), 0, "it folded over a warning that still holds");
    assertEqual(await text(page, "#fl .fl-note"), warning, "the warning is on it");
    // Pointed at and left again: still open.
    await page.locator("#fl").hover();
    await page.mouse.move(5, 250);
    await settle(page, 5600);
    assertEqual(await folded(), 0, "leaving it folded it");
    await say(page, "meeting-panel", { view: "recording", startedAt, note: "Recording again." });
    assertEqual(await text(page, "#fl .fl-note"), "Recording again.", "its own note is back");
    await settle(page, 5600);
    assertEqual(await folded(), 1, "it folds as before");
    await page.close();
  });

  for (const theme of ["dark", "light"]) {
    await run.check(`round 124's head in the ${theme} theme: the name set as a name, the icon in its own column`, async () => {
      const page = await open(browser, theme);
      const got = [];
      for (const view of [SCHEDULED, { view: "problem", title: "Only part of this meeting was recorded.", sub: "The recorder stopped unexpectedly.",
        actions: [{ label: "Try again", act: "retry", primary: true }, { label: "Not this one", act: "aside", primary: false }] }]) {
        await say(page, "meeting-panel", view);
        await settle(page, 500);
        await page.locator("#fl .fl-appicon").evaluate(img => img.decode());
        const m = await page.evaluate(() => {
          const name = document.querySelector("#fl .fl-app-name"), sub = document.querySelector("#fl .fl-sub");
          const icon = document.querySelector("#fl .fl-appicon"), title = document.querySelector("#fl .fl-title");
          const fl = document.getElementById("fl");
          const ns = getComputedStyle(name), is = getComputedStyle(icon), fs = getComputedStyle(fl);
          const nb = name.getBoundingClientRect(), ib = icon.getBoundingClientRect(), tb = title.getBoundingClientRect(), fb = fl.getBoundingClientRect();
          // The tile is 824/1024 of the picture's box, centered: its visible edges.
          const inset = ib.width * (1 - 824 / 1024) / 2;
          // The title's first line: its line box is the font's line height.
          const titleLine = parseFloat(getComputedStyle(title).lineHeight);
          return {
            transform: ns.textTransform, tracking: ns.letterSpacing, px: parseFloat(ns.fontSize), weight: ns.fontWeight,
            color: ns.color, subColor: sub ? getComputedStyle(sub).color : null,
            iconW: ib.width, iconH: ib.height, filter: is.filter,
            tileLeft: ib.left + inset - (fb.left + parseFloat(fs.borderLeftWidth) + parseFloat(fs.paddingLeft)),
            gap: nb.left - (ib.right - inset),
            tileTop: ib.top + inset - nb.top, tileFoot: ib.bottom - inset - (tb.top + titleLine),
            titleLines: Math.round(tb.height / titleLine), width: fb.width,
          };
        });
        got.push(m);
        assertEqual(m.transform, "none", "no capitals");
        assert(m.tracking === "normal" || parseFloat(m.tracking) === 0, "no caps tracking: " + m.tracking);
        assertEqual(m.px, 16, "the name is 16px");
        assertEqual(m.weight, "500", "the name's weight");
        if (m.subColor) assertEqual(m.color, m.subColor, "the name is in the sub line's ink");
        assertEqual([m.iconW, m.iconH], [50, 50], "a 50px box showing a 40px tile");
        assert(Math.abs(m.tileLeft) <= 0.6, "the tile's left edge is on the card's padding: " + m.tileLeft.toFixed(2));
        assert(Math.abs(m.gap - 12) <= 0.6, "12px of visible gap from tile to text: " + m.gap.toFixed(2));
        // round 124 README: tile from 3.1px, capitals from 4.2px, the title's line to 45.9px, in the name's line box
        assert(m.tileTop > 1.5 && m.tileTop < 4.5, "the tile's top sits on the name's capitals (about 3px into its line box): " + m.tileTop.toFixed(2));
        assert(m.tileFoot > -4 && m.tileFoot < 0.5, "the tile's foot at the foot of the title's first line: " + m.tileFoot.toFixed(2));
        assertEqual(m.titleLines, 1, "the title fits one line beside the icon");
        assertEqual(Math.round(m.width), 420, "the 420px card");
        if (theme === "dark") assert(/drop-shadow/.test(m.filter), "a hairline light edge in dark: " + m.filter);
        else assertEqual(m.filter, "none", "no edge in light");
      }
      assertEqual(page.__errors.length, 0, page.__errors.join(" | "));
      await page.close();
      return got.map((m) => `tile ${m.tileTop.toFixed(1)}px below the name's line top, foot ${m.tileFoot.toFixed(1)}px from the title's line, gap ${m.gap.toFixed(1)}px`).join("; ");
    });
  }

  await run.check("round 124's light edge on the icon SHOWS in dark, as the Mac's own webview paints it, at 1x and 2x", async () => {
    // The declaration alone proved nothing: the round's `drop-shadow(0 0 .6px …)` is drawn by
    // Playwright's WebKit (the round's captures, 1.54–1.55:1 at 1x) and dropped by the Mac's own
    // (the app's window): it truncates a drop-shadow's blur to whole CSS pixels, so under 1px there
    // is no blur and the shadow hides under the tile (the signed-VM captures of 64f04e226, 1.15:1).
    // So the card is painted in the Mac's WKWebView (lib/mac-webview.swift) and the tile's left
    // edge is measured as the review measured the round: the brightest of the edge columns against
    // the card beside it, the median over rows clear of the corners. Round 124 at the same scales,
    // Playwright WebKit: 1.55:1 at 1x, 1.46:1 at 2x.
    // WHAT THIS HOLDS: the edge is DRAWN and is a hairline, not a frame. An offscreen picture of the
    // webview is softer than the app's real window: the 1x alpha that lands on the round in the
    // test VM's window (meeting-panel.css) measures between 1.4:1 and 1.45:1 here. So the floor is 1.3:1,
    // clear of what no edge measures (1.16:1 at 1x, 1.21:1 at 2x: 64f04e226, and no filter at
    // all), and the ceiling 1.8:1; the match to the round is measured on the real window in the VM.
    const ROUND = { 1: 1.55, 2: 1.46 };
    const FLOOR = 1.3, CEILING = 1.8;
    const init = BRIDGE + `
      try { localStorage.setItem("richos-theme", "dark"); } catch (e) { /* none */ }
      window.addEventListener("load", async () => {
        const post = (o) => window.webkit.messageHandlers.suite.postMessage(JSON.stringify(o));
        const sleep = (ms) => new Promise((r) => setTimeout(r, ms));
        try {
          for (let i = 0; !window.__calls.some((c) => c[0] === "meeting_panel_state"); i++) {
            if (i > 600) throw new Error("the panel never reported its state");
            await sleep(50);
          }
          window.__say("meeting-panel", ${JSON.stringify(UNSCHEDULED)});
          const img = document.querySelector("#fl .fl-appicon");
          await img.decode();
          await sleep(900);   // the card's .4s entrance has ended
          const b = img.getBoundingClientRect();
          const shots = {};
          const ratios = {};
          for (const scale of [1, 2]) {
            // painted as a display of this scale paints it (a Retina display is 2), media queries included
            post({ deviceScale: scale });
            for (let i = 0; window.devicePixelRatio !== scale; i++) {
              if (i > 200) throw new Error("the webview never painted at " + scale + "x");
              await sleep(25);
            }
            await new Promise((r) => requestAnimationFrame(() => requestAnimationFrame(r)));
            ratios[scale] = window.devicePixelRatio;
            const name = "edge-" + scale + "x.png";
            const got = new Promise((r) => { window.__suiteSnapped = r; });
            post({ snapshot: { name, x: b.left - 10, y: b.top, width: b.width + 20, height: b.height } });
            shots[scale] = { file: await got, dpr: ratios[scale], filter: getComputedStyle(img).filter };
          }
          post({ done: { shots, box: [b.left, b.top, b.width, b.height], theme: document.documentElement.dataset.theme } });
        } catch (e) {
          post({ done: { error: String(e) } });
        }
      });`;
    const ran = await runPage(path.join(UI_DIR, "meeting-panel.html"), init, 60);
    try {
      assertEqual(ran.said.filter((m) => m.became_active), [], "the program became the active app");
      assert(ran.code === 0 && ran.done && !ran.done.error, "the page did not finish (exit " + ran.code + "): " + JSON.stringify(ran.said.slice(-4)) + " " + (ran.stderr || "").slice(-300));
      assertEqual(ran.done.theme, "dark", "the card is in the dark theme");
      const lum = (r, g, b) => [r, g, b].map((v) => { v /= 255; return v <= 0.04045 ? v / 12.92 : ((v + 0.055) / 1.055) ** 2.4; })
        .reduce((s, v, i) => s + v * [0.2126, 0.7152, 0.0722][i], 0);
      const out = [];
      for (const scale of [1, 2]) {
        const shot = ran.done.shots[scale];
        assertEqual([shot.file, shot.dpr], [`edge-${scale}x.png`, scale], `the ${scale}x picture was taken at devicePixelRatio ${scale}`);
        const p = png.decode(fs.readFileSync(path.join(ran.dir, `edge-${scale}x.png`)));
        assertEqual(p.width, Math.round((ran.done.box[2] + 20) * scale), `the ${scale}x picture's width`);
        const at = (x, y) => { const i = (y * p.width + x) * p.channels; return lum(p.data[i], p.data[i + 1], p.data[i + 2]); };
        // The tile is 824/1024 of the 50px box, centered: its left edge is 10px (the picture's
        // margin) + 4.88px in. The edge columns are the CSS pixel it falls in and the next one
        // (the review's columns 33 and 34 in its 16px-padded crop), at this scale.
        const edge = 10 + ran.done.box[2] * (1 - 824 / 1024) / 2;
        const cols = [];
        for (let x = Math.floor(edge) * scale; x < (Math.floor(edge) + 2) * scale; x++) cols.push(x);
        const surfaceX = Math.floor((edge - 4) * scale);
        const mid = ran.done.box[3] / 2;
        const ratios = [];
        for (let y = Math.round((mid - 7) * scale); y < Math.round((mid + 7) * scale); y++) {
          const e = Math.max(...cols.map((x) => at(x, y)));
          ratios.push((e + 0.05) / (at(surfaceX, y) + 0.05));
        }
        ratios.sort((a, b) => a - b);
        const median = ratios[Math.floor(ratios.length / 2)];
        out.push(`${scale}x ${median.toFixed(2)}:1 (round ${ROUND[scale]}:1)`);
        assert(median >= FLOOR && median <= CEILING, `the icon's light edge at ${scale}x measures ${median.toFixed(2)}:1 against the card in the Mac's webview, outside ${FLOOR}–${CEILING}:1; round 124 draws ${ROUND[scale]}:1 (${shot.filter})`);
      }
      return out.join("; ");
    } finally {
      if (ran.dir) fs.rmSync(ran.dir, { recursive: true, force: true });
    }
  });

  await run.check("the card's buttons are 40px tall, as round 124 draws them; the pill's Finish meeting is 34px, as round 148 draws it", async () => {
    const page = await open(browser);
    const got = [];
    for (const view of [UNSCHEDULED, PART]) {
      await say(page, "meeting-panel", view);
      await settle(page, 500);
      got.push(...await page.evaluate(() => Array.from(document.querySelectorAll("#fl .fl-actions .desk-btn")).map((b) => b.getBoundingClientRect().height)));
    }
    assertEqual(got.map(Math.round), [40, 40, 40, 40], "button heights");
    await say(page, "meeting-panel", { view: "recording", startedAt: Date.now(), note: null });
    await settle(page, 500);
    const stop = await page.locator("#fl .fl-stop").evaluate((b) => b.getBoundingClientRect().height);
    assertEqual(Math.round(stop), 34, "the pill's Finish meeting (round 148)");
    await page.close();
    return `card buttons ${got.map(Math.round).join(", ")}px; Finish meeting ${Math.round(stop)}px`;
  });

  for (const theme of ["dark", "light"]) {
    await run.check(`the primary button keeps 4.5:1 while pointed at, ${theme} theme`, async () => {
      const page = await open(browser, theme);
      const got = [];
      for (const view of [UNSCHEDULED, PART]) {
        await say(page, "meeting-panel", view);
        await settle(page, 500);
        const btn = page.locator("#fl .desk-btn--primary");
        await btn.hover();
        await settle(page, 300);
        const m = await btn.evaluate((b) => {
          // Any CSS color (rgb, color(srgb ...), color-mix) as painted: through a canvas pixel.
          const cv = document.createElement("canvas"); cv.width = cv.height = 1;
          const cx = cv.getContext("2d", { willReadFrequently: true });
          const rgba = (css) => { cx.clearRect(0, 0, 1, 1); cx.fillStyle = "#000"; cx.fillStyle = css; cx.fillRect(0, 0, 1, 1);
            const d = cx.getImageData(0, 0, 1, 1).data; return { r: d[0], g: d[1], b: d[2], a: d[3] / 255 }; };
          const over = (f, g) => ({ r: f.r * f.a + g.r * (1 - f.a), g: f.g * f.a + g.g * (1 - f.a), b: f.b * f.a + g.b * (1 - f.a), a: 1 });
          const lum = (c) => { const l = (v) => { v /= 255; return v <= 0.04045 ? v / 12.92 : Math.pow((v + 0.055) / 1.055, 2.4); };
            return 0.2126 * l(c.r) + 0.7152 * l(c.g) + 0.0722 * l(c.b); };
          let op = 1;
          for (let e = b; e && e.nodeType === 1; e = e.parentElement) op *= parseFloat(getComputedStyle(e).opacity);
          const s = getComputedStyle(b);
          const panel = rgba(getComputedStyle(document.getElementById("fl")).backgroundColor);
          // Opacity fades the button as ONE group: its label is painted on its fill first, and
          // the pair is then laid over the panel at that opacity (label and fill both fade).
          const fill = rgba(s.backgroundColor), ink = rgba(s.color);
          const onFill = over(ink, over(fill, panel));
          const bg = over({ ...over(fill, panel), a: op }, panel), fg = over({ ...onFill, a: op }, panel);
          const L1 = lum(fg), L2 = lum(bg);
          return { hovered: b.matches(":hover"), label: b.textContent.trim(), ratio: Math.round((Math.max(L1, L2) + 0.05) / (Math.min(L1, L2) + 0.05) * 100) / 100 };
        });
        got.push(m);
        assert(m.hovered, m.label + " is pointed at");
        assert(m.ratio >= 4.5, `${m.label} while pointed at: ${m.ratio}:1 < 4.5`);
      }
      await page.close();
      return got.map((m) => `${m.label} ${m.ratio}:1`).join(", ");
    });
  }

  await browser.close();
  process.exitCode = run.report() ? 1 : 0;
}

main().catch((e) => { console.error(e); process.exit(1); });
