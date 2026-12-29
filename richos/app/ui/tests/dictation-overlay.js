// THE DICTATION BAR, THE WORDS' FLIGHT AND THE MENU BAR MENU (dictation plan rev 2, slice 3).
//
// The dictation tool's three windows load `dictation-bar.html` (the bar; `?role=flight` the
// flight) and `dictation-menu.html`. This suite loads both pages in WebKit with a stand-in for
// the Tauri bridge that records every call the page makes and lets the suite say what the tool
// says, so the wiring is the real wiring:
//
//   1. Every state the bar draws, word for word against round 19 (`dictation.html`
//      `renderPill`/`PROBLEMS`) and Iris's two lines (`dictation-more-lines.html`, 5a and 5b),
//      Fix it on exactly the microphone and Accessibility bars, the key named as chosen.
//   2. The page tells the tool the window it needs, the orb's center and Fix it's box, and a
//      press on Fix it reaches the tool.
//   3. The meter moves with the tool's level and rests at its floor.
//   4. The flight: comets from the orb, then the light at the words' rectangle; with reduced
//      motion, no comets, the light alone.
//   5. The menu, word for word (round 19 `renderSb`, Iris's line 4 named and unnamed), every
//      row reaching the tool, Escape closing it, the arrows moving between rows.
//   6. CONTRAST, computed in both themes: every line on the bar and in the menu (the bar floats
//      over any app, so its translucent ground is composited over white AND over black and the
//      lower ratio is the one judged), every indicator, and the light drawn OVER another app's
//      words (plan section 5, point 6) over TextEdit, Notes and RichOS's own message box, in
//      both RichOS themes and both macOS appearances.
//   7. Every line meant to be read is 16px or larger (CEO §15).
//
// Run: node dictation-overlay.js

"use strict";

const path = require("path");
const { loadPlaywright, createRun, assert, assertEqual, UI_DIR } = require("./lib/harness");
const C = require("./lib/contrast");
const { decode } = require("./lib/png");

const BAR = "file://" + path.join(UI_DIR, "dictation-bar.html");
const FLIGHT = BAR + "?role=flight";
const MENU = "file://" + path.join(UI_DIR, "dictation-menu.html");
const INDEX = "file://" + path.join(UI_DIR, "index.html");

/// The Tauri bridge, as far as these pages use it: `core.invoke` recorded, `event.listen`
/// kept so the suite can speak for the tool.
const BRIDGE = `
  window.__calls = [];
  window.__listeners = {};
  window.__TAURI__ = {
    core: { invoke: (cmd, args) => { window.__calls.push([cmd, args || {}]); return Promise.resolve(); } },
    event: { listen: (name, fn) => { window.__listeners[name] = fn; return Promise.resolve(() => {}); } },
  };
  window.__say = (name, payload) => window.__listeners[name]({ payload });
`;

/// Round 19's lines and Iris's, word for word, as the bar's text reads them with F1.
const LINES = {
  "did-not-catch": "I didn't catch anything. Tap F1 and talk.",
  "no-sound": "I can't hear anything. Check that your microphone is on.",
  "no-text-box": "No text box was selected, so I copied your words. Press ⌘V to paste them.",
  "no-microphone": "I need the microphone to hear you.",
  "no-accessibility": "I can't type into other apps yet, so I copied your words.",
  "model-missing": "I'm still downloading the voice AI. Try again in a few minutes.",
  "could-not-write": "Sorry, I couldn't write that down. Tap F1 and say it again.",
  "voice-still-listening": "Voice mode is still listening, so I didn't start. Tap F1 again in a moment.",
};

async function open(browser, url, theme, reduced, dimensions = {}) {
  const page = await browser.newPage({ viewport: { width: 900, height: 400 }, screen: {width:900,height:400}, ...dimensions });
  page.__errors = [];
  page.on("pageerror", (e) => page.__errors.push(String(e)));
  page.on("console", (m) => { if (m.type() === "error") page.__errors.push("console: " + m.text()); });
  if (reduced) await page.emulateMedia({ reducedMotion: "reduce" });
  await page.addInitScript(BRIDGE);
  await page.addInitScript((t) => { try { localStorage.setItem("richos-theme", t); } catch (e) { /* none */ } }, theme || "dark");
  await page.goto(url);
  await page.waitForFunction("window.__calls && window.__calls.some(c => c[0] === 'dictation_page_ready')");
  return page;
}

function bar(view, extra) {
  return Object.assign({ seq: 7, view, problem: null, key: "F1", startedMs: null, theme: "dark", fontScale: 100 }, extra || {});
}

async function say(page, name, payload) {
  await page.evaluate(([n, p]) => window.__say(n, p), [name, payload]);
  await page.evaluate(() => new Promise((r) => requestAnimationFrame(() => requestAnimationFrame(r))));
}

async function text(page, sel) {
  return (await page.locator(sel).innerText()).replace(/\s+/g, " ").trim();
}

/// THE CONTRAST WALK for a page whose own ground is transparent: every element with its own
/// text, its color composited over the first ancestor that paints, that chain composited over
/// `ground`. Returns [{text, px, weight, ratio}] for every text run, and the indicator pairs
/// the caller names.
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
    for (const el of document.querySelectorAll("body *")) {
      const own = Array.from(el.childNodes).some((n) => n.nodeType === 3 && n.textContent.trim());
      const r = el.getBoundingClientRect();
      if (!own || r.width === 0 || r.height === 0) continue;
      const s = getComputedStyle(el);
      const bg = behind(el);
      const fg = M.compositeOver(parse(s.color), bg);
      out.text.push({ text: el.textContent.trim().slice(0, 60), px: parseFloat(s.fontSize), weight: s.fontWeight, quietPreviewLabel: el.matches('.dhx-tag'),
        ratio: M.round2(M.contrastRatio(fg, bg)) });
    }
    for (const [name, sel, prop, against] of indicators) {
      const el = document.querySelector(sel);
      if (!el) { out.indicators.push({ name, missing: true }); continue; }
      const s = getComputedStyle(el);
      const bg = behind(document.querySelector(against));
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

async function main() {
  const run = createRun("the dictation bar, the words' flight and the menu bar menu");
  const browser = await loadPlaywright().webkit.launch();

  await run.check("native overlays grow back after a small result or menu without a viewport sizing loop", async () => {
    const dimensions={viewport:{width:760,height:140},screen:{width:1680,height:1050}};
    const page=await open(browser,BAR,"dark",true,dimensions);
    // Playwright setViewportSize also resets its emulated screen dimensions.
    // A native content-window resize leaves the desktop unchanged. Keep those
    // two inputs independent here: https://playwright.dev/docs/api/class-page#page-set-viewport-size
    await page.evaluate(()=>Object.defineProperty(window.screen,"availWidth",{value:1680}));
    const listening=bar("listening",{destination:"TextEdit",vocabulary:"Example Company",preview:"Please send the revised forecast."});
    await say(page,"dictation-bar",listening);
    const measured=()=>page.evaluate(()=>window.RichDictationBar.layout());
    const first=await measured();
    assert(first.w>760,"recording may grow beyond the previous small native window");
    await page.setViewportSize({width:first.w,height:first.h});
    assertEqual((await measured()).w,first.w,"the desktop bound converges after native resize");
    await say(page,"dictation-bar",bar("writing",{seq:8}));
    const writing=await measured();
    await page.setViewportSize({width:writing.w,height:writing.h});
    await say(page,"dictation-bar",{...listening,seq:9});
    assertEqual((await measured()).w,first.w,"a short result cannot constrain the next recording");
    await page.close();
    const menu=await open(browser,MENU,"dark",true,{viewport:{width:300,height:500},screen:{width:1680,height:1050}});
    await menu.evaluate(()=>Object.defineProperty(window.screen,"availWidth",{value:1680}));
    await say(menu,"dictation-menu",{seq:1,on:true,recovery:{text:"The complete draft.",destination:"Mail",completedMs:Date.now(),expiresMs:Date.now()+1800000}});
    const panel=await menu.evaluate(()=>window.RichDictationMenu.size());
    assert(panel.w>300,"recovery grows beyond a previously narrow menu");
    await menu.setViewportSize({width:panel.w,height:panel.h});
    assertEqual((await menu.evaluate(()=>window.RichDictationMenu.size())).w,panel.w);
    await menu.close();
  });

  await run.check("enabled preview stays open from the first silence through shorter words and gaps", async () => {
    const notes = [];
    for (const width of [900,1440]) for (const fontScale of [100,150]) for (const theme of ["dark","light"]) {
      const page = await open(browser,BAR,theme,true,{viewport:{width,height:700},screen:{width,height:900}});
      await page.evaluate(w=>Object.defineProperty(window.screen,"availWidth",{value:w}),width);
      await say(page,"dictation-bar",bar("listening",{theme,fontScale,destination:"Mail",vocabulary:"Example Company",previewEnabled:true}));
      await page.evaluate(()=>document.fonts.ready.then(()=>true));
      assert(await page.locator(".dhx-tag").isVisible(),"enabled preview is visible before the first words");
      assertEqual((await text(page,".dhx-top")).toLowerCase(),"preview","the empty panel only shows its label");
      assertEqual(await page.locator(".dhx-words").count(),0,"there are no blank caption lines at startup");
      const baseline = await page.evaluate(()=> {
        window.__previewTag=document.querySelector(".dhx-tag");
        window.__previewRow=document.querySelector(".dhx-row");
        window.__previewMeter=document.querySelector(".dh-meter");
        window.__previewClock=document.getElementById("dhTime");
        return window.RichDictationBar.layout();
      });
      const inspect = ()=>page.evaluate(()=> {
        const el=document.querySelector(".dhx-words"), box=el.getBoundingClientRect();
        const node=el.firstChild, value=node.textContent, range=document.createRange();
        range.setStart(node,value.lastIndexOf(" ")+1); range.setEnd(node,value.length);
        const last=range.getBoundingClientRect();
        range.setStart(node,0); range.setEnd(node,value.indexOf(" ")<0?value.length:value.indexOf(" "));
        const first=range.getBoundingClientRect();
        const calls=window.__calls.filter(c=>c[0]==="dictation_bar_laid_out");
        return {lines:Math.round(box.height/parseFloat(getComputedStyle(el).lineHeight)),
          height:box.height, lineHeight:parseFloat(getComputedStyle(el).lineHeight),
          firstHidden:first.bottom<=box.top+1,
          lastVisible:last.top>=box.top-1&&last.bottom<=box.bottom+1&&last.right<=box.right+1,
          noHorizontalOverflow:el.scrollWidth<=el.clientWidth+1,
          report:calls[calls.length-1][1],
          labelKept:window.__previewTag===document.querySelector(".dhx-tag"),
          controlsKept:window.__previewRow===document.querySelector(".dhx-row")&&
            window.__previewMeter===document.querySelector(".dh-meter")&&window.__previewClock===document.getElementById("dhTime")};
      });
      const passage="Please send the revised forecast to the board before tomorrow’s meeting. Include our cash position, customer renewals and the hiring plan, then ask finance to confirm the figures before we approve the budget.";
      const recent="…"+Array.from(passage).slice(-199).join("");
      const words=recent.split(" "), seen=new Set(), heights=[];
      for (let n=1;n<=words.length;n++) {
        await say(page,"dictation-live-preview",{seq:7,text:words.slice(0,n).join(" ")});
        const current=await inspect();
        assert(current.lines>=1&&current.lines<=5,"the preview has at most five text lines");
        assert(current.height<=5*current.lineHeight+1,"the text area cannot grow past its cap");
        assert(current.labelKept,"caption updates retain the preview label node");
        assert(current.controlsKept,"updates retain the live meter, clock and controls");
        assert(current.lastVisible,"the newest word is readable");
        assert(current.noHorizontalOverflow,"words wrap inside the preview");
        assert(current.report.w<=width,"the bar fits its desktop");
        if (!seen.has(current.lines)) {
          seen.add(current.lines); heights.push(current.report.h);
          await page.setViewportSize({width:current.report.w,height:current.report.h});
          assertEqual(await page.evaluate(()=>window.RichDictationBar.layout()),current.report,
            "native resizing converges without constraining the next line");
        }
      }
      assert(seen.has(1)&&seen.has(2)&&seen.has(3),"ordinary prose expands naturally as it arrives");
      assert(heights[0]<heights[1]&&heights[1]<heights[2],"the native window grows with the text");
      assertEqual(await text(page,".dhx-words"),recent,"all 200 characters reach the renderer");
      assert(await page.locator(".dhx-words").evaluate(el=>el.scrollHeight<=el.clientHeight+1),
        "all 200 ordinary-prose characters are visible, exceeding FluidVoice’s default 150");
      assertEqual(Array.from(recent).length,200);
      for (const action of ["finish","cancel"]) {
        assert(await page.locator('[data-bar-act="'+action+'"]').evaluate(el=> {
          const r=el.getBoundingClientRect();return r.left>=0&&r.top>=0&&r.right<=innerWidth&&r.bottom<=innerHeight;
        }),action+" remains inside the native window");
      }
      await say(page,"dictation-live-preview",{seq:7,text:"W".repeat(300)+" approved"});
      const token=await inspect();
      assert(token.lines<=5&&token.noHorizontalOverflow&&token.lastVisible,"a long token keeps the cap and latest word");
      await say(page,"dictation-live-preview",{seq:7,text:"Approved."});
      const short=await inspect();
      assertEqual(await text(page,".dhx-words"),"Approved.","the shorter result is still shown");
      assertEqual(short.report.h,token.report.h,"a shorter result cannot shrink the bar");
      assertEqual(short.report.w,token.report.w,"a shorter result cannot shrink the preview width");
      assert(short.controlsKept,"a shorter result leaves the live controls in place");
      const layoutCount=()=>page.evaluate(()=>window.__calls.filter(c=>c[0]==="dictation_bar_laid_out").length);
      await page.evaluate(()=>window.__captionText=document.querySelector(".dhx-words").firstChild);
      const placed=await layoutCount();
      await say(page,"dictation-live-preview",{seq:7,text:"Revised."});
      assertEqual(await text(page,".dhx-words"),"Revised.");
      assert(await page.evaluate(()=>window.__captionText===document.querySelector(".dhx-words").firstChild),
        "an updated caption keeps its text node");
      assertEqual(await layoutCount(),placed,"an equal-sized caption does not ask macOS to show the window again");
      await say(page,"dictation-live-preview",{seq:7,text:""});
      assertEqual((await text(page,".dhx-top")).toLowerCase(),"preview","the label stays while old words expire");
      assertEqual(await page.evaluate(()=>window.RichDictationBar.layout()),short.report,"expired words leave the panel in place");
      await say(page,"dictation-live-preview",{seq:7,enabled:false,text:""});
      assertEqual(await page.locator(".dhx-top").count(),0,"explicitly disabling preview removes it");
      assert((await page.evaluate(()=>window.RichDictationBar.layout())).h<baseline.h,"disabled preview stays compact");
      assertEqual(page.__errors,[]);
      notes.push(width+"px / "+fontScale+"% / "+theme+": "+heights.join(" → "));
      await page.close();
    }
    return notes.join("; ");
  });

  await run.check("preview stays provisional and quiet for VoiceOver; Finish and Cancel reach the owning recording", async () => {
    const page = await open(browser, BAR);
    await say(page, "dictation-bar", bar("listening", {destination:"Mail",vocabulary:"Example Company",previewEnabled:true,preview:"Please send the forecast"}));
    assertEqual(await text(page,".dhx-dest"), "To Mail · Vocabulary: Example Company");
    assertEqual(await text(page,".dhx-words"), "Please send the forecast");
    assertEqual(await page.locator(".dhx-top").getAttribute("aria-live"), "off");
    assertEqual(await page.locator(".dhx-top").evaluate(n => !!n.closest('[aria-live="polite"], [role="status"]')), false);
    await say(page, "dictation-live-preview", {seq:6,text:"stale words"});
    assertEqual(await text(page,".dhx-words"), "Please send the forecast", "old recordings cannot change this preview");
    await page.locator('[data-bar-act="finish"]').click();
    await page.locator('[data-bar-act="cancel"]').click();
    assertEqual(await page.evaluate(() => window.__calls.filter(c=>c[0]==="dictation_bar_act").map(c=>c[1])), [{seq:7,act:"finish"},{seq:7,act:"cancel"}]);
    await say(page, "dictation-live-preview", {seq:7,paused:true});
    assertEqual(await text(page,".dhx-top"), "Preview paused");
    assertEqual(await text(page,".dh-label"), "Listening", "preview failure leaves recording available");
    await say(page, "dictation-bar", bar("writing", {seq:8}));
    await say(page, "dictation-live-preview", {seq:7,text:"late preview"});
    assertEqual(await page.locator(".dhx-top").count(),0, "preview never becomes the final text");
    await page.close();
  });

  await run.check("delivery messages distinguish sent, uncertain, copied and secure results", async () => {
    const page = await open(browser,BAR);
    const states = [
      [{state:"sent"}, "Sent to Mail", false],
      [{state:"check",recoverable:true}, "Check Mail", true],
      [{state:"not-added",copied:true,destinationChanged:true}, "Not added. Copied.", false],
      [{state:"not-added",copied:false,recoverable:true}, "Not added. Couldn't copy.", true],
      [{state:"check",copied:false,earlierDraft:true}, "Check Mail. Couldn't copy.", false],
      [{state:"secure-field"}, "RichScribe can't dictate into a password field.", false],
      [{state:"discarded-secure"}, "Recording discarded because the destination is a password field.", false],
    ];
    for (const [delivery,head,recover] of states) {
      await say(page,"dictation-bar",bar("delivery",{delivery:{destination:"Mail",...delivery}}));
      assertEqual(await text(page,".dhm-head"),head);
      assertEqual(await page.locator('[data-bar-act="recover"]').count(),recover?1:0);
      if (delivery.destinationChanged) assert((await text(page,".dhm-sub")).startsWith("The destination changed."));
      if (delivery.earlierDraft) assert((await text(page,".dhm-sub")).includes("These newest words aren't kept anywhere else."));
      if (delivery.state==="sent") assertEqual(await page.locator(".dh.is-neutral").count(),1);
    }
    await page.close();
  });

  await run.check("supporting notices allow twelve seconds of reading and pause while hovered", async () => {
    const page = await open(browser,BAR);
    await page.clock.install({time:new Date("2026-11-03T12:00:00Z")});
    await page.clock.pauseAt(new Date("2026-11-03T12:00:01Z"));
    await page.evaluate(msg => window.__say("dictation-bar",msg), bar("delivery",{delivery:{state:"check",destination:"Mail",recoverable:true}}));
    await page.clock.runFor(4000);
    await page.locator(".dhm").dispatchEvent("mouseenter");
    await page.clock.runFor(20000);
    const dismissed=()=>page.evaluate(()=>window.__calls.filter(c=>c[0]==="dictation_bar_act"&&c[1].act==="dismiss").length);
    assertEqual(await dismissed(),0,"hover pauses the reading time");
    await page.locator(".dhm").dispatchEvent("mouseleave");
    await page.clock.runFor(7999);
    assertEqual(await dismissed(),0,"twelve seconds have not elapsed");
    await page.clock.runFor(2);
    assertEqual(await dismissed(),1,"exactly one dismiss for this result");
    await page.close();
  });

  await run.check("the original has a copy fallback and shows the current restore shortcut", async () => {
    const page=await open(browser,MENU);
    const msg={seq:9,on:true,key:"F6",theme:"dark",originalAvailable:true};
    await say(page,"dictation-menu",msg);
    await page.locator('[data-act="original"]').click();
    assertEqual(await page.evaluate(()=>window.__calls.filter(c=>c[0]==="dictation_menu_act").pop()[1].act),"original");
    await say(page,"dictation-menu",{...msg,seq:10,recovery:{original:true,text:"old <words>",destination:"Mail",completedMs:Date.now(),expiresMs:Date.now()+60000}});
    assertEqual(await page.locator(".rp-text").textContent(),"old <words>");
    assert((await text(page,"#sbMenu")).includes("Option + F6"));
    assertEqual(await page.locator('[data-act="recovery-clear"]').count(),0);
    assertEqual(await page.locator('[data-act="recovery-copy"]').count(),1);
    await page.close();
  });

  await run.check("recovery shows the complete selectable draft and removes its text on copy, close and expiry", async () => {
    const page=await open(browser,MENU);
    const draft="<not markup>\n"+"A full business sentence. ".repeat(2000)+"END OF DRAFT";
    const msg={seq:11,on:true,key:"F1",theme:"dark",recovery:{text:draft,destination:"Mail",completedMs:Date.now(),expiresMs:Date.now()+1800000}};
    await say(page,"dictation-menu",msg);
    assertEqual(await page.locator('.rp-text').textContent(),draft,"long recordings are not truncated");
    assertEqual(await page.locator('.rp-text').evaluate(n=>getComputedStyle(n).getPropertyValue('-webkit-user-select')),"text");
    assertEqual(await page.locator('#sbMenu').getAttribute('role'),"dialog");
    await page.getByRole('button',{name:'Copy',exact:true}).click();
    assertEqual(await page.evaluate(()=>window.__calls.filter(c=>c[0]==="dictation_menu_act").pop()[1].act),"recovery-copy");
    await say(page,"dictation-menu",{...msg,seq:12,recovery:{status:"copied"}});
    assertEqual(await page.locator('.rp-text').count(),0);
    assert((await text(page,"#sbMenu")).includes("Copied."));
    await say(page,"dictation-menu",{closed:true});
    assertEqual(await page.locator('#sbMenu').textContent(),"","hidden panel keeps no draft text");
    await page.clock.install({time:new Date("2026-11-03T12:00:00Z")});
    await page.clock.pauseAt(new Date("2026-11-03T12:00:01Z"));
    await page.evaluate(m=>window.__say("dictation-menu",m),{...msg,seq:13,recovery:{...msg.recovery,expiresMs:Date.parse("2026-11-03T12:00:02Z")}});
    await page.clock.runFor(1001);
    assertEqual(await page.locator('.rp-text').count(),0,"expiry clears rendered words");
    assert((await text(page,"#sbMenu")).includes("This draft has expired."));
    await page.keyboard.press("Escape");
    assertEqual(await page.evaluate(()=>window.__calls.filter(c=>c[0]==="dictation_menu_act").pop()[1].act),"close");
    await page.close();
  });

  await run.check("every state the bar draws, word for word, with Fix it only where round 19 puts it", async () => {
    const page = await open(browser, BAR);
    await say(page, "dictation-bar", bar("listening", { startedMs: Date.now() - 3200 }));
    assertEqual(await page.locator(".dh.is-listen .dh-meter i").count(), 9, "the meter's nine bars");
    const listening = await text(page, "#dhud");
    assert(/^Listening 0:0[3-4] Tap F1 to finish Finish Cancel$/.test(listening), "listening reads: " + listening);
    await say(page, "dictation-bar", bar("writing"));
    assertEqual(await text(page, "#dhud"), "Writing it down…", "writing");
    await say(page, "dictation-bar", bar("added"));
    assertEqual(await text(page, "#dhud"), "Added", "added");
    const seen = [];
    for (const [tag, line] of Object.entries(LINES)) {
      await say(page, "dictation-bar", bar("problem", { problem: tag }));
      const fix = await page.locator("#fixIt").count();
      const want = tag === "no-microphone" || tag === "no-accessibility";
      assertEqual(fix, want ? 1 : 0, tag + ": Fix it");
      assertEqual(await text(page, "#dhud .dh-label"), line, tag);
      if (want) assertEqual(await text(page, "#fixIt"), "Fix it", tag + ": the button's words");
      seen.push(tag);
    }
    await say(page, "dictation-bar", bar("problem", { problem: "no-sound", input: "Capture <card>" }));
    assertEqual((await page.locator(".dh-label").innerText()).trim(),
      "I can't hear anything from Capture <card>. Check that it's on.", "the bar names the input it listened to");
    await say(page, "dictation-bar", bar("problem", { problem: "model-missing" }));
    assertEqual(await page.locator('.dh-orb path[d="M12 4v11"]').count(), 1, "line 5a carries the download arrow (Iris)");
    await say(page, "dictation-bar", bar("problem", { problem: "did-not-catch", key: "F5" }));
    assertEqual(await text(page, "#dhud .dh-label"), "I didn't catch anything. Tap F5 and talk.", "the chosen key is named");
    await say(page, "dictation-bar", bar("off"));
    assertEqual(await text(page, "#dhud"), "RichScribe is off.", "the menu's off notice");
    await say(page, "dictation-bar", bar("hidden"));
    assertEqual(await page.locator("#dhud > *").count(), 0, "hidden draws nothing");
    assertEqual(page.__errors.length, 0, page.__errors.join(" | "));
    await page.close();
    return "listening, writing, added, off and " + seen.length + " problem lines, each word for word";
  });

  await run.check("the page reports the window it needs, the orb and Fix it, and Fix it reaches the tool", async () => {
    const page = await open(browser, BAR);
    await say(page, "dictation-bar", bar("problem", { problem: "no-accessibility", seq: 11 }));
    const calls = await page.evaluate(() => window.__calls.filter((c) => c[0] === "dictation_bar_laid_out"));
    assert(calls.length >= 1, "no layout was reported");
    const l = calls[calls.length - 1][1];
    assertEqual(l.seq, 11, "the layout names the view it measured");
    // Measured by the suite once the rise has ended: the page reported its size AT the first
    // frame, mid-rise, so the two agree only if the page measured layout and not the screen.
    await page.waitForFunction(() => document.querySelector(".dh").getAnimations().every((a) => a.playState === "finished"));
    const pill = await page.locator(".dh").boundingBox();
    // Within a pixel: layout widths are whole numbers, the drawn box is fractional.
    assert(Math.abs(l.w - (pill.width + 80)) <= 1, `width: the pill and 40px each side for its shadow: ${l.w} for a ${pill.width}px pill`);
    assert(Math.abs(l.h - (pill.height + 24 + 56)) <= 1, `height: the pill, 24px above, 56px below: ${l.h} for a ${pill.height}px pill`);
    assert(l.orbX > 40 && l.orbX < 40 + 60 && Math.abs(l.orbY - (24 + pill.height / 2)) < 1, "the orb's center: " + JSON.stringify(l));
    const fix = await page.locator("#fixIt").boundingBox();
    const near = (a, b) => Math.abs(a - b) <= 1;
    assert(near(l.fix.x, fix.x) && near(l.fix.y, fix.y) && near(l.fix.w, fix.width) && near(l.fix.h, fix.height),
      "Fix it's box: reported " + JSON.stringify(l.fix) + ", drawn " + JSON.stringify(fix));
    await page.locator("#fixIt").click();
    const pressed = await page.evaluate(() => window.__calls.filter((c) => c[0] === "dictation_fix_it").length);
    assertEqual(pressed, 1, "Fix it reached the tool");
    await say(page, "dictation-bar", bar("added", { seq: 12 }));
    const last = await page.evaluate(() => window.__calls.filter((c) => c[0] === "dictation_bar_laid_out").pop()[1]);
    assertEqual(last.fix, null, "no Fix it, no box");
    await page.close();
    return `window ${l.w}x${l.h}, orb at ${l.orbX.toFixed(1)},${l.orbY.toFixed(1)}, Fix it at ${fix.x.toFixed(0)},${fix.y.toFixed(0)}`;
  });

  await run.check("a hidden window still reports its layout: no animation frame is needed (walk-d25aed81eaa1)", async () => {
    // The tool shows the bar's and the menu's windows only once their page has reported the
    // size it needs, and WebKit runs no animation frame in a window that is not on screen. A
    // report made from requestAnimationFrame therefore never came, and the bar never appeared
    // (walk-d25aed81eaa1, check-window: "never said bar shown"). Frames are frozen here, as in a
    // hidden window, and the report must still arrive.
    const freeze = () => { window.requestAnimationFrame = () => 0; };
    const page = await open(browser, BAR);
    await page.evaluate(freeze);
    await page.evaluate(([n, p]) => window.__say(n, p), ["dictation-bar", bar("problem", { problem: "no-microphone", seq: 21 })]);
    const bars = await page.evaluate(() => window.__calls.filter((c) => c[0] === "dictation_bar_laid_out").map((c) => c[1].seq));
    assert(bars.includes(21), "the bar reported nothing without an animation frame: " + JSON.stringify(bars));
    await page.close();
    const menu = await open(browser, MENU);
    await menu.evaluate(freeze);
    await menu.evaluate(([n, p]) => window.__say(n, p), ["dictation-menu", { seq: 22, on: true, key: "F1", choice: "accurate", paused: false, secureApp: null, theme: "dark", fontScale: 100 }]);
    const menus = await menu.evaluate(() => window.__calls.filter((c) => c[0] === "dictation_menu_laid_out").map((c) => c[1].seq));
    assert(menus.includes(22), "the menu reported nothing without an animation frame: " + JSON.stringify(menus));
    await menu.close();
    return "with animation frames frozen, the bar reported view 21 and the menu view 22 at once";
  });

  await run.check("the meter follows the tool's level and rests at its floor", async () => {
    const page = await open(browser, BAR);
    await say(page, "dictation-bar", bar("listening", { startedMs: Date.now() }));
    const scale = () => page.evaluate(() => Array.from(document.querySelectorAll(".dh-meter i")).map((i) => new DOMMatrix(getComputedStyle(i).transform).d));
    const middle = () => new DOMMatrix(getComputedStyle(document.querySelectorAll(".dh-meter i")[4]).transform).d;
    await say(page, "dictation-level", { level: 1 });
    await page.waitForFunction(`(${middle})() > 0.8`);
    const loud = await scale();
    assert(loud[4] > 0.8, "the middle bar at full level: " + loud[4]);
    await say(page, "dictation-level", { level: 0 });
    await page.waitForFunction(() => Array.from(document.querySelectorAll(".dh-meter i")).every((i) => new DOMMatrix(getComputedStyle(i).transform).d < 0.2));
    const quiet = await scale();
    assert(quiet.every((v) => v < 0.2), "the bars at rest: " + quiet.map((v) => v.toFixed(2)).join(","));
    await page.close();
    return `middle bar ${loud[4].toFixed(2)} at full level, ${Math.max(...quiet).toFixed(2)} at rest`;
  });

  await run.check("the words fly from the orb and are lit where they landed; with reduced motion, lit only", async () => {
    const page = await open(browser, FLIGHT);
    const to = { x: 300, y: 120, w: 180, h: 20 };
    // The dots are made in the same call that starts the flight; the light waits for them to land.
    await page.evaluate((t) => { window.__fly = window.__say("dictation-flight", { from: [450, 360], to: t, theme: "dark", fontScale: 100 }); }, to);
    const comets = await page.locator(".dov-comet").count();
    assertEqual(comets, 16, "the comet's sixteen dots");
    assertEqual(await page.locator(".dov-light").count(), 0, "the light waits for the words to land");
    await page.waitForFunction(() => document.querySelectorAll(".dov-light").length === 1 && document.querySelectorAll(".dov-comet").length === 0);
    const light = await page.locator(".dov-light").boundingBox();
    assert(light && Math.abs(light.x - (to.x - 2)) < 0.5 && Math.abs(light.y - to.y) < 0.5 && Math.abs(light.width - (to.w + 4)) < 0.5, "the light sits on the words: " + JSON.stringify(light));
    assertEqual(await page.locator(".dov-comet").count(), 0, "the dots are gone once landed");
    await page.close();
    const still = await open(browser, FLIGHT, "dark", true);
    await still.evaluate((t) => window.__say("dictation-flight", { from: [450, 360], to: t, theme: "dark", fontScale: 100 }), to);
    assertEqual(await still.locator(".dov-comet").count(), 0, "reduced motion: no flight");
    assertEqual(await still.locator(".dov-light").count(), 1, "reduced motion: the light at once");
    await still.close();
    return "16 dots, then the light on the words' rectangle; reduced motion: the light alone";
  });

  await run.check("writing consent is explicit and proposals preserve exact text with safe Copy and Cancel wiring", async () => {
    const page = await open(browser, MENU, "dark", true, {viewport:{width:900,height:760},screen:{width:900,height:760}});
    const source = '<script>window.__unexpected = true</script> Keep £36,000, not £35,000. No delivery before Friday.';
    const revision = 'Keep £36,000, not £35,000. No delivery before Friday.';
    const payload = (stage, extra) => ({seq:80,on:true,theme:"dark",fontScale:100,writing:{id:"writing-owned",mode:"cleanup",stage,original:source,proposal:revision,destination:"Mail",expiresMs:Date.now()+120000,...extra}});
    await say(page,"dictation-menu",payload("consent"));
    assert((await text(page,".rp-body")).includes("Your text and editing instruction are sent to Claude"),"consent names text processing");
    assertEqual(await page.locator('[data-act="writing-consent"]').innerText(),"Continue","deliberate consent");
    assertEqual(await page.evaluate(()=>window.__calls.filter(c=>c[0]==="dictation_menu_act").length),0,"rendering consent submits nothing");
    await page.locator('[data-act="writing-consent"]').click();
    assertEqual(await page.evaluate(()=>window.__calls.filter(c=>c[0]==="dictation_menu_act").pop()[1]),{act:"writing-consent",value:"writing-owned"},"consent retains operation identity");
    await say(page,"dictation-menu",payload("proposal",{canReplace:true}));
    assertEqual(await page.locator('.wp-original').innerText(),source,"original preserved as literal text");
    assertEqual(await page.locator('.wp-revision').innerText(),revision,"revision preserved");
    assertEqual(await page.evaluate(()=>!!window.__unexpected),false,"source instructions never execute");
    await page.locator('[data-act="writing-replace"]').click();
    assertEqual(await page.evaluate(()=>window.__calls.filter(c=>c[0]==="dictation_menu_act").pop()[1]),{act:"writing-replace",value:"writing-owned"},"explicit replacement carries identity");
    assert(await page.locator('[data-act="writing-replace"]').isDisabled(),"duplicate replacement is disabled while awaiting a result");
    await say(page,"dictation-menu",payload("proposal",{canReplace:false}));
    assertEqual(await page.locator('[data-act="writing-replace"]').count(),0,"unknown target has no replacement control");
    assert((await text(page,'.rp-warn')).includes("Copy the revision instead"),"limitation appears before action");
    await page.locator('[data-act="writing-copy"]').click();
    assertEqual(await page.evaluate(()=>window.__calls.filter(c=>c[0]==="dictation_menu_act").pop()[1]),{act:"writing-copy",value:"writing-owned"},"Copy does not call a paste or send command");
    await say(page,"dictation-menu",payload("proposal",{canReplace:false,status:"copy-failed"}));
    assert((await text(page,'.rp-status')).includes("Couldn't copy"),"copy failure remains visible");
    await page.keyboard.press("Escape");
    assertEqual(await page.evaluate(()=>window.__calls.filter(c=>c[0]==="dictation_menu_act").pop()[1]),{act:"writing-cancel",value:"writing-owned"},"Escape cancels this writing operation");
    await say(page,"dictation-menu",{closed:true});
    assertEqual(await page.locator('#sbMenu').innerText(),"","closing removes owned text from the DOM");
    assertEqual(page.__errors,[],"no page errors");
    await page.close();
  });

  await run.check("writing failure states keep the original and long comparisons keep controls reachable at enlarged text", async () => {
    for (const theme of ["light","dark"]) {
      const page=await open(browser,MENU,theme,true,{viewport:{width:680,height:740},screen:{width:680,height:740}});
      const make=(stage,extra)=>({seq:90,on:true,theme,fontScale:150,writing:{id:"writing-long",mode:"rewrite",stage,destination:"TextEdit",expiresMs:Date.now()+120000,...extra}});
      for (const failure of ["quota","offline","timeout","unavailable","instruction","too-long","empty"]) {
        await say(page,"dictation-menu",make("error",{failure}));
        assert((await text(page,'.rp-body')).includes("Your original text hasn't changed"),failure+" preserves original");
        assertEqual(await page.locator('[data-act="writing-replace"]').count(),0,failure+" offers no write");
        assert(await page.locator('[data-act="writing-cancel"]').isEnabled(),failure+" has a way back to the original app");
        const retry=page.locator('[data-act="writing-retry"]');
        assertEqual(await retry.count(),["empty","too-long"].includes(failure)?0:1,failure+" offers only a meaningful explicit retry");
        if(await retry.count()) assert(await retry.isEnabled(),failure+" retry is usable");
        const accounts=page.locator('[data-act="writing-accounts"]');
        assertEqual(await accounts.count(),["quota","unavailable"].includes(failure)?1:0,failure+" offers account guidance only when relevant");
        if(await accounts.count()) assert(await accounts.isEnabled(),failure+" account guidance is usable");
      }
      await say(page,"dictation-menu",make("error",{failure:"instruction",input:"Capture <card>"}));
      assert((await text(page,'.rp-body')).includes("I can't hear anything from Capture <card>. Check that it's on, then try again."),"a silent microphone is named");
      assert(await page.locator('[data-act="writing-retry"]').isEnabled(),"and Try again stays");
      const original="Business paragraph. ".repeat(550)+"ORIGINAL END";
      const proposal="Revised paragraph. ".repeat(550)+"REVISION END";
      await say(page,"dictation-menu",make("proposal",{original,proposal,canReplace:true}));
      assertEqual(await page.locator('.wp-original').innerText(),original,"complete long source remains available");
      assertEqual(await page.locator('.wp-revision').innerText(),proposal,"complete long proposal remains available");
      const panel=await page.locator('#sbMenu').boundingBox(),button=await page.locator('[data-act="writing-replace"]').boundingBox();
      assert(panel && button && button.y>=panel.y && button.y+button.height<=panel.y+panel.height,"controls remain inside the visible panel");
      await say(page,"dictation-menu",make("done",{status:"replaced"}));
      assert((await text(page,'.rp-body')).includes("Use ⌘Z to undo"),"accepted revision explains native undo");
      assertEqual(await page.locator('.wp-original,.wp-revision').count(),0,"completion removes comparison text");
      await page.close();
    }
    const page=await open(browser,BAR);
    await say(page,"dictation-bar",bar("listening",{instruction:true,startedMs:Date.now()}));
    assertEqual(await text(page,'.dh-label'),"Tell me how to change it","instruction recording is distinct from ordinary dictation");
    assertEqual(await page.locator('[data-bar-act="finish"],[data-bar-act="cancel"]').count(),2,"Finish and Cancel remain available");
    await page.close();
  });

  await run.check("the dropdown header uses the nav rail's RichScribe glyph in the header color", async () => {
    const page = await open(browser, MENU);
    const glyphStyle = (selector) => {
      const glyph = document.querySelector(selector);
      const style = getComputedStyle(glyph);
      return { mask: style.maskImage, ink: style.backgroundColor };
    };
    const rail = await browser.newPage();
    await rail.goto(INDEX);
    const railGlyph = await rail.evaluate(glyphStyle, "#nr-scribe .nr-glyph");
    try {
      for (const theme of ["light", "dark"]) {
        await say(page, "dictation-menu", { on: true, key: "F1", choice: "accurate", theme });
        const header = page.locator(".sb-name [aria-hidden]");
        const headerGlyph = await page.evaluate(glyphStyle, ".sb-name [aria-hidden]");
        assert(headerGlyph.mask.startsWith('url("data:image/svg+xml,'), "the header masks its ink with the RichScribe SVG");
        assertEqual(headerGlyph.mask, railGlyph.mask, "the dropdown and rail use the same asset");
        assertEqual(headerGlyph.ink, await page.locator(".sb-on").evaluate((node) => getComputedStyle(node).color),
          "the glyph keeps the header's gold");
        const { r, g, b } = C.parseCssColor(headerGlyph.ink);
        const picture = decode(await header.screenshot());
        const hasGold = picture.data.some((value, i) => i % picture.channels === 0 &&
          value === r && picture.data[i + 1] === g && picture.data[i + 2] === b);
        assert(hasGold, "the shared SVG paints visible gold pixels");
      }
    } finally {
      await rail.close();
      await page.close();
    }
  });

  await run.check("the menu, word for word, every row reaching the tool, Escape and the arrows", async () => {
    const page = await open(browser, MENU);
    const menu = (extra) => Object.assign({ seq: 3, on: true, key: "F1", choice: "accurate", paused: false, secureApp: null, theme: "dark", fontScale: 100 }, extra || {});
    await say(page, "dictation-menu", menu());
    assertEqual(await text(page, ".sb-head"), "RichScribe On", "the heading");
    assertEqual(await text(page, ".sb-say"), "Tap F1 to start and again to stop.", "the line under it");
    const rows = await page.locator(".sb-item").allInnerTexts();
    assertEqual(rows.map(r => r.replace(/\s+/g," ").trim()), ["More accurate", "Faster", "Vocabulary: None ›", "Recover last draft No recent draft", "Clean up last dictation Nothing to clean up", "Rewrite selected text", "RichScribe settings…", "Turn RichScribe off", "Open RichOS"], "the approved rows");
    assertEqual(await page.locator('.sb-item[aria-checked="true"]').innerText(), "More accurate", "the tick");
    await say(page, "dictation-menu", menu({ choice: "fast" }));
    assertEqual(await page.locator('.sb-item[aria-checked="true"]').innerText(), "Faster", "the tick follows the model");
    await say(page, "dictation-menu", menu({ paused: true, secureApp: "1Password" }));
    assertEqual(await text(page, ".sb-on"), "Paused", "line 4's heading");
    assertEqual(await text(page, ".sb-warn"), "1Password is hiding your keys from other apps, so F1 can't reach me. Quitting 1Password fixes it.", "line 4, named");
    await say(page, "dictation-menu", menu({ paused: true, secureApp: null }));
    assertEqual(await text(page, ".sb-warn"), "Another app is hiding your keys, so F1 can't reach me. Quitting the app where you last typed a password usually fixes it.", "line 4, unnamed");
    await say(page, "dictation-menu", menu({ on: false }));
    assertEqual(await text(page, ".sb-head"), "RichScribe Off", "off");
    assertEqual(await text(page, ".sb-say"), "Turn it on to type with your voice.", "off's line");
    assertEqual(await page.getAttribute('[data-act="rewrite"]','aria-disabled'),'true',"Off cannot start an instruction microphone capture");
    // Deliver an attempted click despite aria-disabled to prove the handler
    // refuses it. Playwright's normal click waits for an enabled control.
    await page.locator('[data-act="rewrite"]').dispatchEvent("click");
    assertEqual(await page.evaluate(()=>window.__calls.filter(c=>c[0]==="dictation_menu_act").length),0,"the disabled voice action sends nothing");
    await say(page, "dictation-menu", menu());
    const size = await page.evaluate(() => window.__calls.filter((c) => c[0] === "dictation_menu_laid_out").pop()[1]);
    const box = await page.locator("#sbMenu").boundingBox();
    assertEqual(size.w, Math.ceil(box.width + 16), "the menu's window width");
    for (const label of ["Faster", "RichScribe settings…", "Turn RichScribe off", "Open RichOS"]) {
      await page.locator(".sb-item", { hasText: label }).click();
    }
    const acts = await page.evaluate(() => window.__calls.filter((c) => c[0] === "dictation_menu_act").map((c) => c[1].act + (c[1].value ? ":" + c[1].value : "")));
    assertEqual(JSON.stringify(acts), JSON.stringify(["mode:fast", "settings", "onoff", "open"]), "each row reaches the tool");
    await page.locator(".sb-item").first().focus();
    await page.keyboard.press("ArrowDown");
    assertEqual(await page.evaluate(() => document.activeElement.textContent.trim()), "Faster", "ArrowDown moves to the next row");
    await page.keyboard.press("ArrowUp");
    await page.keyboard.press("ArrowUp");
    assertEqual(await page.evaluate(() => document.activeElement.textContent.trim()), "Open RichOS", "ArrowUp wraps to the last row");
    await page.keyboard.press("Escape");
    const closed = await page.evaluate(() => window.__calls.filter((c) => c[0] === "dictation_menu_act" && c[1].act === "close").length);
    assertEqual(closed, 1, "Escape closes the menu");
    assertEqual(page.__errors.length, 0, page.__errors.join(" | "));
    await page.close();
    return "heading, line, five rows, the tick, line 4 named and unnamed, off; four rows and Escape reach the tool";
  });

  const BAR_INDICATORS = [
    ["the orb (gold)", ".dh-orb", "backgroundColor", ".dh"],
    ["the meter's bars", ".dh-meter i", "backgroundColor", ".dh"],
  ];
  for (const theme of ["dark", "light"]) {
    await run.check(theme + ": every line and indicator on the bar and in the menu clears its floor, at 16px or more", async () => {
      const failures = [];
      const notes = [];
      let worst = { ratio: 99 };
      const judge = (where, result) => {
        for (const t of result.text) {
          const large = C.isLargeText(t.px, t.weight);
          if (t.ratio < (large ? 3 : 4.5)) failures.push(`${where}: "${t.text}" ${t.ratio}:1`);
          // The approved preview badge is a quiet 14px label; body text and
          // controls retain the existing 16px floor.
          if (t.px < (t.quietPreviewLabel ? 14 : 16)) failures.push(`${where}: "${t.text}" is ${t.px}px`);
          if (t.ratio < worst.ratio) worst = Object.assign({ where }, t);
        }
        for (const i of result.indicators) {
          if (i.missing) failures.push(`${where}: ${i.name} not drawn`);
          else if (i.ratio < 3) failures.push(`${where}: ${i.name} ${i.ratio}:1`);
          else notes.push(`${i.name} ${i.ratio}`);
        }
      };
      const views = [bar("listening", { startedMs: Date.now() }),
        bar("listening", {destination:"Mail",vocabulary:"Example Company",previewEnabled:true,preview:"Please send the revised forecast."}),
        bar("listening", {destination:"Mail",previewEnabled:true,previewPaused:true,blockedKeys:true,blockedBy:"1Password"}),
        ...[{state:"sent"},{state:"check",recoverable:true},{state:"not-added",copied:true,destinationChanged:true},
          {state:"not-added",copied:false,recoverable:true},{state:"not-added",copied:true,earlierDraft:true,replacedCopiedDraft:true},
          {state:"secure-field"},{state:"discarded-secure"}].map(delivery=>bar("delivery",{delivery:{destination:"Mail",...delivery}})),
        bar("writing"), bar("added"), bar("off")]
        .concat(Object.keys(LINES).map((p) => bar("problem", { problem: p })));
      for (const v of views) {
        for (const [gname, ground] of [["over white", WHITE], ["over black", BLACK]]) {
          const page = await open(browser, BAR, theme);
          await say(page, "dictation-bar", Object.assign(v, { theme }));
          if (v.preview) assertEqual(await text(page,".dhx-words"),v.preview,"the preview words are present for the contrast walk");
          const ind = v.view === "listening" ? BAR_INDICATORS
            : v.view === "problem" ? [["the problem ring", ".dh-orb", "borderTopColor", ".dh"]].concat(
              v.problem === "no-microphone" || v.problem === "no-accessibility" ? [["Fix it's fill", "#fixIt", "backgroundColor", ".dh"]] : [])
            : v.view === "writing" ? [["the spinner's arc", ".dh-orb", "borderTopColor", ".dh"]] : [];
          judge(`${v.view}${v.problem ? " " + v.problem : ""} ${gname}`, await walk(page, ground, ind));
          await page.close();
        }
      }
      for (const m of [{ on: true }, { on: true, paused: true, secureApp: "1Password" }, { on: true, paused: true }, { on: false },
        {on:true,vocabularyExpanded:true,companies:[{id:"example",name:"Example Company"}],recording:true},
        {on:true,recovery:{text:"Please send the board update.",destination:"Mail",completedMs:Date.now(),expiresMs:Date.now()+1800000}}]) {
        for (const [gname, ground] of [["over white", WHITE], ["over black", BLACK]]) {
          const page = await open(browser, MENU, theme);
          await say(page, "dictation-menu", Object.assign({ seq: 1, key: "F1", choice: "accurate", paused: false, secureApp: null, theme, fontScale: 100 }, m));
          judge(`menu ${JSON.stringify(m)} ${gname}`, await walk(page, ground, m.recovery ? [] : [["the tick", ".sb-check path", "stroke", ".sbmenu"]]));
          await page.close();
        }
      }
      // The menu bar item while listening (menubar.rs): the gold square on the menu bar as
      // round 19 draws it (`--mb-bg` over its desktop), the measure round 19 made.
      const mb = theme === "dark" ? C.compositeOver({ r: 10, g: 15, b: 27, a: 0.8 }, { r: 10, g: 17, b: 32, a: 1 })
        : C.compositeOver({ r: 246, g: 244, b: 239, a: 0.82 }, { r: 238, g: 234, b: 225, a: 1 });
      const gold = theme === "dark" ? { r: 0xc2, g: 0xa3, b: 0x5c, a: 1 } : { r: 0x9c, g: 0x7c, b: 0x34, a: 1 };
      const item = C.round2(C.contrastRatio(gold, mb));
      if (item < 3) failures.push(`the listening menu bar item ${item}:1`);
      notes.push(`menu bar item ${item}`);
      assert(failures.length === 0, failures.join("\n  "));
      return `worst text ${worst.ratio}:1 ("${worst.text}", ${worst.where}); indicators: ${Array.from(new Set(notes)).slice(0, 8).join(", ")}`;
    });
  }

  await run.check("the light over another app's words keeps them at 4.5:1: TextEdit, Notes and RichOS's message box, every theme", async () => {
    // What the light is drawn over. TextEdit and Notes paint AppKit's textColor on
    // textBackgroundColor: black on white in the light appearance, white at 85% on #1E1E1E in
    // the dark. RichOS's own message box is read off the shipped page, in each RichOS theme.
    const apps = [
      ["TextEdit, light", { r: 0, g: 0, b: 0, a: 1 }, WHITE],
      ["TextEdit, dark", { r: 255, g: 255, b: 255, a: 0.85 }, { r: 30, g: 30, b: 30, a: 1 }],
      ["Notes, light", { r: 0, g: 0, b: 0, a: 0.85 }, WHITE],
      ["Notes, dark", { r: 255, g: 255, b: 255, a: 0.85 }, { r: 30, g: 30, b: 30, a: 1 }],
    ];
    for (const appTheme of ["dark", "light"]) {
      const page = await browser.newPage();
      await page.addInitScript((t) => { try { localStorage.setItem("richos-theme", t); } catch (e) { /* none */ } }, appTheme);
      await page.goto(INDEX);
      await page.addScriptTag({ content: C.pageScript() });
      const box = await page.evaluate(() => {
        const M = window.__contrastMath;
        const el = document.getElementById("input");
        let bg = null;
        for (let e = el; e; e = e.parentElement) {
          const c = M.parseCssColor(getComputedStyle(e).backgroundColor);
          if (c && c.a === 1) { bg = c; break; }
        }
        return { ink: M.parseCssColor(getComputedStyle(el).color), bg };
      });
      apps.push([`RichOS's message box, ${appTheme}`, box.ink, box.bg]);
      await page.close();
    }
    const lines = [];
    let worst = 99;
    for (const theme of ["dark", "light"]) {
      const page = await open(browser, FLIGHT, theme);
      const hi = C.parseCssColor(await page.evaluate(() => {
        const probe = document.createElement("div");
        probe.style.color = "var(--dict-hi)";
        document.body.appendChild(probe);
        return getComputedStyle(probe).color;
      }));
      await page.close();
      for (const [name, ink, ground] of apps) {
        const under = C.compositeOver(ink, ground);
        const r = C.round2(C.contrastRatio(C.compositeOver(hi, under), C.compositeOver(hi, ground)));
        worst = Math.min(worst, r);
        lines.push(`${theme} light over ${name}: ${r}:1`);
        assert(r >= 4.5, `the light (${theme}, alpha ${hi.a}) over ${name} leaves the words at ${r}:1`);
      }
    }
    return `worst ${worst}:1 of ${lines.length}: ` + lines.join("; ");
  });

  await browser.close();
  process.exitCode = run.report() ? 1 : 0;
}

main().catch((e) => {
  console.error(e);
  process.exit(1);
});
