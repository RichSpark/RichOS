"use strict";

// Reuse the contrast drivers so new shell states participate automatically.
// Drive the browser's native down/up. Observe clicks in capture and suppress
// their actions so one press cannot navigate away from the rest of a fixture.
// redraw-click.js separately checks the resulting actions and keyboard focus.
const { loadPlaywright, createRun, assert } = require("./lib/harness");
const { SURFACES, openApp, declaredPanels, panelsOnScreen } = require("./contrast");

function instrument() {
  const timers = new Map();
  const install = window.setInterval, cancel = window.clearInterval;
  window.setInterval = (fn, delay, ...args) => {
    const handle = install(fn, delay, ...args);
    timers.set(handle, () => fn(...args));
    return handle;
  };
  window.clearInterval = handle => { timers.delete(handle); cancel(handle); };
  // Drive the actual one-shot pollers too, consuming each handle so it
  // never starts a second chain. Leave gesture and expiry delays alone.
  const schedule = window.setTimeout, clear = window.clearTimeout;
  const pollers = new Map();
  window.setTimeout = (fn, delay, ...args) => {
    if (!["loop","refresh","refreshSearchStatus","tickChecking"].includes(fn.name) && delay !== 1200) {
      return schedule(fn, delay, ...args);
    }
    const tick = () => {
      if (!pollers.delete(handle)) return;
      clear(handle);
      return fn(...args);
    };
    const handle = schedule(tick, delay);
    pollers.set(handle, tick);
    return handle;
  };
  window.clearTimeout = handle => { pollers.delete(handle); clear(handle); };
  window.tickControls = async () => {
    for (const tick of [...pollers.values()]) await tick();
    for (const tick of [...timers.values()]) await tick();
    const api = window.__RICHOS_MOCK__;
    const meeting = await window.RichBridge.invoke("meeting_state");
    const tree = structuredClone(await window.RichBridge.invoke("navigation_tree"));
    const row = tree.groups.flatMap(g => g.threads).find(r => r.id === "acme");
    if (row) {
      row.pinned = true;
      row.chat = {technical:true, detail:"Team", working_since: Date.now()};
    }
    api.emit("rich://chat-list-changed", tree);
    const turn = {threadId:timelineModel.threadId, entityId:timelineModel.entityId,
      turnId:"sweep", at:Date.now(), status:"working", startedAt:Date.now()};
    const message = {...turn, messageId:"sweep-message", phase:"unknown", text:"A reply", textDelta:"A reply"};
    api.emit("rich://turn-started", turn);
    api.emit("rich://turn-status", turn);
    api.emit("rich://message-started", message);
    api.emit("rich://message-delta", message);
    api.emit("rich://message-completed", message);
    api.emit("rich://activity-upserted", {...turn,id:"sweep-activity",kind:"activity",summary:"Reading"});
    api.emit("rich://worker-upserted", {...turn,id:"sweep-worker",kind:"worker",name:"Sam"});
    api.emit("rich://question-upserted", {...turn,id:"sweep-question",kind:"question",text:"Ready?",question:{
      id:"sweep-question", text:"Ready?", state:"answered", options:[], delivered:true,
      answer:{method:"typed", text:"Yes",option_ids:[]}
    }});
    // Check while the turn is still live too. A start and a finish in
    // the same task could otherwise conceal an intermediate layout shift.
    await new Promise(requestAnimationFrame);
    probe.measure();
    api.emit("rich://turn-status", {...turn,status:"completed"});
    api.emit("rich://turn-completed", turn);
    api.emit("rich://thread-summary-updated", turn);
    api.emit("rich://update", await window.RichBridge.invoke("update_state",{read:true}));
    api.emit("rich://context-meter", {...turn, rich:{used:4500}, team:{used:1100}});
    api.emit("rich://fable-quota-switch", fableQuota);
    api.emit("rich://proactive-message", turn);
    api.emit("rich://voice-model", {phase:"progress", received:42, total:100, totalLabel:"100 MB"});
    api.emit("rich://voice-state", {state:"listening", level:0.4});
    api.emit("rich://swearmeter", (await window.RichBridge.invoke("get_swearmeter")).result);
    api.emit("rich://home-field-changed", null);
    api.emit("rich://companies-changed", null);
    api.emit("rich://turn-error", {...turn, message:"Stopped"});
    api.emit("rich://turn-completed", turn);
    api.emit("rich://output", { threadId: activeThreadId });
    api.emit("rich://correction-staged", {});
    api.emit("rich://loro-proposed", {});
    api.emit("rich://dictation", {changed:true});
    api.emit("dictation-settings-changed", {});
    api.emit("rich://cleaner-status", null);
    api.emit("meeting-state", meeting);
    api.emit("meeting-agenda-changed", null);
    api.emit("meeting-check-changed", null);
    api.emit("meeting-notice-changed", null);
    api.emit("call-filing", "other");
    api.emit("call-notes-changed", {call:"other",source:"callPage"});
    api.emit("rich://richpass", await window.RichBridge.invoke("richpass_status"));
    api.emit("rich://glance-capture-status-changed", null);
    document.dispatchEvent(new Event("richos-questions-changed"));
    await new Promise(requestAnimationFrame);
  };
}

async function enable(p, selector) {
  await p.click("#set-btn");
  for (const id of selector.split(" ")) await p.click("#set-" + id);
  await p.keyboard.press("Escape");
}
async function video(p) {
  await p.evaluate(() => {
    MediaDevices.prototype.getUserMedia = () => Promise.reject(new Error("NotAllowedError"));
  });
  await p.click("#set-btn");
  await p.click("#video-anywhere");
}
const extra = [
  ["meters", p => enable(p, "ctxmeter richosmon swearmeter"), "#ctx-meter"],
  ["monitor-card", async p => { await enable(p,"richosmon"); await p.hover("#rom-square"); }, "#rom-card.is-open"],
  ["monitor-detail", async p => { await enable(p,"richosmon"); await p.hover("#rom-square"); await p.click('#rom-card [data-go="tokens"]'); }, "#rom-sheet"],
  ["swear-card", async p => { await enable(p,"swearmeter"); await p.click("#nr-swear"); }, "#swear-card.is-open"],
  ["video-choices", video, "#video-anywhere-choices"],
  ["video-result", async p => {
    await video(p);
    await p.click("#video-anywhere-choices .rv-go");
    await p.waitForFunction(() => window.RichVideoAnywhere.state().frames >= 8);
    await p.click("#video-anywhere-stop");
  }, "#video-anywhere-sheet"],
  ["call-link", async p => {
    await p.evaluate(async () => {
      const api = window.RichBridge, invoke = api.invoke.bind(api);
      api.invoke = async (cmd, args) => cmd === "call_filing_state" ? {multi:true, calls:[
        {id:"link", title:"Weekly", startsAt:1800000000000, state:"filed",
          company:{id:"a", name:"Able"}, link:{id:"northwind",name:"Northwind"}}
      ]} : invoke(cmd, args);
      await window.RichCallFiling.refresh();
    });
    await p.click('[data-call-key="link:link"] button');
  }, "#cc-pointer", {meetingNotes:{}}],
  ["narrow-sidebar", async p => {
    await p.setViewportSize({width:800,height:830});
    if (await p.getAttribute("#rail-toggle","aria-expanded") === "false") await p.click("#rail-toggle");
  }, "#rail-scrim"],
  ["home", p => p.evaluate(() => window.RichHome.show("nav-rail")), "#home"],
  ["home-settings", p => p.evaluate(() => {window.RichHome.show("nav-rail"); window.RichHome.openSettings();}), ".home-prefs-row"],
  ["richdesktop", p => p.click("#nr-richdesktop"), "#richdesktop-page", {richDesktop:true}],
  ["richfiles", p => p.click("#nr-richfiles"), "#richfiles-page", {richFiles:true}],
  ["richpass", p => p.click("#nr-pass"), "#richpass-page"],
  ["dictation", p => p.click("#nr-scribe"), "#dictation-sheet", {dictation:true}],
  ["openings", p => p.evaluate(() => window.RichOpeningsPage.open()), "#openings-page"],
  ["folders", p => p.evaluate(() => window.RichFinderFolders.open()), ".rf-folder-tree"],
  ["spend", p => p.evaluate(() => window.RichSpend.open()), "#spend-body"],
  ["profile", p => p.click(".tl-rich-meta .tl-avatar"), ".rich-profile-now-row"],
  ["bug", p => p.click("#nr-bug"), "#bugdock"],
  ["output-menu", async p => {
    await SURFACES.find(s => s.name === "output-open").drive(p);
    await p.click('#op-body .og:first-child .og-head + .orow-wrap [data-act="menu"]');
  }, "#op-menu", {output:"round-17"}],
  ["narrow-output", async p => {
    await SURFACES.find(s => s.name === "output-open").drive(p);
    await p.setViewportSize({width:1040,height:850});
  }, "#outpanel-scrim", {output:"round-17"}],
  ["narrow-inspector", async p => {
    await p.setViewportSize({width:1040,height:830});
    await SURFACES.find(s => s.name === "inspector").drive(p);
  }, "#inspector-scrim"],
  ["brief-call", async p => {
    await p.click("#nr-brief");
    await p.click("[data-cc-row]");
  }, ".cc-sheet", {meetingNotes:{}}, SURFACES.find(s => s.name === "richbrief").nativeReplies],
  ["brief-settings", async p => {await p.click("#nr-brief");await p.click("#cc-settings");}, "#cc-preferences", {meetingNotes:{}}],
].map(([name, open, selector, preset, nativeReplies]) => ({name, preset, nativeReplies, async drive(p) {
  await open(p);
  await p.waitForSelector(selector);
}}));

function collect() {
  const controls = 'button, input, textarea, select, a[href], summary, label, [role=button], [role=option], [role=menuitem], [role=tab], [role=switch], [role=listitem][tabindex], [contenteditable=true]';
  const path = el => el.id ? "#" + CSS.escape(el.id) : el.parentElement ?
    path(el.parentElement) + " > :nth-child(" + (Array.prototype.indexOf.call(el.parentElement.children,el)+1) + ")" : "html";
  const candidates = [...document.querySelectorAll(controls)].filter(el =>
    el.getClientRects().length && !el.closest("[hidden],[inert],:disabled") &&
    !(el.localName === "label" && !el.control) && getComputedStyle(el).visibility === "visible");
  // Walk transient panels before any press outside can dismiss them.
  const front = el => el.closest("#op-menu") ? 2 : Number(!!el.closest(".is-open,[role=menu],[role=listbox],[role=dialog],[role=alertdialog],#set-menu,#video-anywhere-choices,#thread-menu,#new-chat-menu"));
  candidates.sort((a,b) => front(b) - front(a));
  window.targets = candidates.map(el => ({el, selector:path(el)}));
  window.addEventListener("click", e => {
    if (!window.probe) return;
    // Effort is a slider made of radio buttons. It captures the pointer
    // on the group and chooses on down. Verify the selected step as well.
    const step = probe.target.matches(".ef-step");
    const receiver = step ? probe.target.closest(".ef-steps") : probe.target;
    if (e.isTrusted && e.composedPath().includes(receiver)) probe.clicks++;
    if (step && probe.target.getAttribute("aria-checked") !== "true") probe.error = "wrong effort";
    e.stopImmediatePropagation();
    e.preventDefault();
  }, true);
  // Keep a native select popup or a drag from taking over the mouse.
  window.addEventListener("mousedown", e => { if (window.probe) e.preventDefault(); }, true);
  return candidates.length;
}

async function sweep(page) {
  const count = await page.evaluate(collect);
  const problems = [];
  let checked = 0, covered = 0;
  for (let i=0; i<count; i++) {
    const point = await page.evaluate(i => {
      const {el, selector} = targets[i];
      const target = el.isConnected ? el : document.querySelector(selector);
      if (!target || !target.getClientRects().length) return;
      target.scrollIntoView({block:"nearest",inline:"nearest",behavior:"instant"});
      const r = target.getBoundingClientRect();
      for (const dx of [0.5,0.2,0.8]) {
        const x = Math.floor(r.left+r.width*dx), y = Math.floor(r.top+r.height/2);
        const hit = document.elementFromPoint(x,y);
        if (!target.contains(hit) || (target.matches("label") && hit.closest("input,select"))) continue;
        window.probe = {target, clicks:0};
        return {x,y,max:target.matches('.ef-step[data-l="max"]')};
      }
    }, i);
    if (!point) { covered++; continue; }
    await page.mouse.move(point.x,point.y);
    const ready = await page.evaluate(({x,y}) => {
      const b = probe.target;
      // Hover transitions (notably the Openings posters) are part of
      // entering the control. Finish them before measuring the press.
      for (const a of b.getAnimations()) {
        if (a.playState === "running" && a.effect.getComputedTiming().iterations !== Infinity) a.finish();
      }
      if (!b.contains(document.elementFromPoint(x,y))) { window.probe = null; return false; }
      return true;
    },point);
    if (!ready) { covered++; continue; }
    await page.mouse.down();
    try {
      await page.evaluate(async () => {
        for (const a of probe.target.getAnimations()) {
          if (a.playState === "running" && a.effect.getComputedTiming().iterations !== Infinity) a.finish();
        }
        probe.rect = probe.target.getBoundingClientRect();
        probe.measure = () => {
          const {target,rect} = probe;
          const r = target.getBoundingClientRect();
          if (!target.isConnected) probe.error = "detached";
          else if (r.x !== rect.x || r.y !== rect.y || r.width !== rect.width || r.height !== rect.height) {
            probe.error ||= "moved " + [r.x-rect.x,r.y-rect.y,r.width-rect.width,r.height-rect.height].join(",");
          }
        };
        await tickControls();
        probe.measure();
      });
    } finally { await page.mouse.up(); }
    const failure = await page.evaluate(() => {
      const {target,clicks,error} = probe;
      window.probe = null;
      return (error || clicks !== 1) && [(target.id || target.className || target.tagName), error, clicks];
    });
    if (point.max && await page.isVisible(".efw.is-open")) {
      await page.keyboard.press("Escape");
      await page.waitForSelector(".efw",{state:"hidden"});
    }
    checked++;
    if (failure) problems.push(failure);
  }
  return {checked,covered,problems};
}

async function main() {
  const run = createRun("Press across background repaints");
  const browser = await loadPlaywright().webkit.launch();
  const panels = new Set(await declaredPanels(browser));
  let tour;
  const driver = {async newPage(options) {
    const p = await browser.newPage({...options,reducedMotion:tour ? "no-preference" : "reduce"});
    await p.addInitScript(instrument);
    return p;
  }};
  for (const state of [...extra,...SURFACES]) {
    await run.check(state.name, async () => {
      tour = state.name === "setup-r19-ask";
      const p = await openApp(driver, "dark", state.holdSplash, state.preset, state.nativeReplies);
      try {
        p.setDefaultTimeout(6000);
        await state.drive(p);
        await p.evaluate(async () => {
          await document.fonts.ready;
          for (const a of document.getAnimations()) {
            if (a.effect.getComputedTiming().iterations !== Infinity && a.playState === "running") a.finish();
          }
        });
        for (const id of await panelsOnScreen(p,[...panels])) panels.delete(id);
        const result = await sweep(p);
        console.log("PRESS",state.name,JSON.stringify(result));
        assert(result.checked || state.holdSplash,"no reachable controls");
        assert(!result.problems.length,JSON.stringify(result.problems));
        assert(!p.__errors.length,p.__errors.join(" | "));
      } finally { await p.close(); }
    });
  }
  await run.check("interactive panels in the shell inventory", async () => {
    const passive = ["bug-subtip","kca-tip","nr-tip"];
    const missed = [...panels].filter(id => !passive.includes(id));
    assert(!missed.length,"unreached panels " + missed.join(", "));
  });
  await browser.close();
  if (run.report()) process.exitCode = 1;
}
main().catch(err => { console.error(err); process.exitCode=1; });
