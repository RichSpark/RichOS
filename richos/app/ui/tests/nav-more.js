// THE THREE DOTS, CUSTOMIZE SIDEBAR AND THE PAGES OF RICHMEET, RICHPLACE, RICHVISION AND RICHEXPORT
// (design rounds 177 to 177.2; the CEO's pick, 2027-01-01), driven through the real shell.
//
//   bar        RichMeet first and the dots last; the menu beside them by pointing and by pressing, its
//              order, the selection on the dots, Search (RichFinder) in the sidebar
//   customize  seven places, his sentence, checks, dragging and the keyboard
//   saved      the choice and the order after the app is opened again, and a choice that could not be
//              saved said so
//   absent     a tool this Mac does not have is neither on the bar nor in the menu nor in the list, and
//              its place comes back with it
//   doors      what leads to a tool still does while it is under the dots: its needs-you dot, the card of
//              tools, the keyboard
//   pages      every button and sentence: words go to the message box and nothing is sent, the person's own
//              words stay, with no chat open the company question comes first, and the addresses and the
//              settings are the app's own
//   contrast   the menu, the card and the pages in both themes, every word at 16px or more
//
// Run: node nav-more.js

"use strict";

const path = require("path");
const { loadPlaywright, createRun, assert, assertEqual, UI_DIR, leaveHome, pressTool, shellSettled, flushFrames,
  captureSettled, publishShot, SHOT_DIR } = require("./lib/harness");
const C = require("./lib/contrast");

const BAR = ["meet", "richdesktop", "richfiles", "glance", "cleaner", "scribe", "brief"];
const MENU = ["RichPlace", "RichVision", "RichPass", "RichFinder", "RichExport GPT Exporter", "Customize sidebar"];
const ALL = { richFiles: true, richDesktop: true, dictation: true, meetingNotes: { available: true } };

async function open(browser, { theme = "dark", preset = ALL, glance = true, context = null, size = { width: 1440, height: 900 } } = {}) {
  const own = context || await browser.newContext({ viewport: size, colorScheme: theme, reducedMotion: "reduce" });
  const page = await own.newPage();
  page.__errors = [];
  page.on("pageerror", (e) => page.__errors.push(String(e)));
  await page.addInitScript(([theme, preset, glance]) => {
    localStorage.setItem("richos-theme", theme);
    if (!localStorage.getItem("richos-mock-config")) localStorage.setItem("richos-mock-config", JSON.stringify({ theme, font_scale: 100, user_name: "Alex Booster", show_richos_monitor: true }));
    window.__RICHOS_MOCK_PRESET__ = preset;
    window.__calls = [];
    window.__answers = glance ? { glance_capture_status: { available: true, enabled: true, registered: true, shortcut: { code: "KeyC", control: true, shift: true, option: false, command: false } },
      glance_workflow_status: { opensEditor: false, keepsHistory: false } } : {};
    let bridge;
    Object.defineProperty(window, "RichBridge", { configurable: true, get: () => bridge, set(value) {
      const invoke = value.invoke.bind(value);
      bridge = { ...value, async invoke(command, args) {
        window.__calls.push({ command, args });
        const answer = window.__answers[command];
        if (answer && answer.refuse) throw answer.refuse;
        return answer === undefined ? invoke(command, args) : structuredClone(answer);
      } };
    } });
  }, [theme, preset, glance]);
  await page.goto("file://" + path.join(UI_DIR, "index.html"));
  await leaveHome(page);
  await shellSettled(page);
  return page;
}

const bar = (page) => page.evaluate(() => [...document.querySelectorAll("#nav-rail .nr-group:not(.nr-bottom) > .nr-item")]
  .filter((b) => b.getClientRects().length).map((b) => b.dataset.item));
const menu = (page) => page.evaluate(() => [...document.querySelectorAll("#nr-menu:not([hidden]) .nr-menu-item")].map((i) => i.textContent));
const listed = (page) => page.evaluate(() => [...document.querySelectorAll("#nr-card .nr-row-name")].map((n) => n.textContent));
const says = (page) => page.evaluate(() => [document.querySelector(".nr-say-line").textContent, document.querySelector(".nr-count").textContent]);
const where = (page) => page.evaluate(() => [document.body.dataset.page, document.getElementById("input").value]);
const selected = (page) => page.evaluate(() => [...document.querySelectorAll("#nav-rail [aria-current=page]")].map((b) => b.dataset.item));
const centerOf = async (page, selector) => {
  const b = await page.locator(selector).boundingBox();
  return [b.x + b.width / 2, b.y + b.height / 2];
};
const customize = async (page) => {
  await pressTool(page, "customize");
  await page.waitForSelector("#nr-card");
};
/// A row dragged to where another stands, as a hand drags it.
async function drag(page, k, to) {
  const [x, y] = await centerOf(page, `.nr-row[data-k=${k}] .nr-row-name`);
  const [, end] = await centerOf(page, `.nr-row[data-k=${to}]`);
  await page.mouse.move(x, y);
  await page.mouse.down();
  await page.mouse.move(x + 3, end, { steps: 20 });
}
const calls = (page, command) => page.evaluate((c) => window.__calls.filter((x) => x.command === c).map((x) => x.args), command);

async function contrast(page, theme, selector, what, least) {
  await page.evaluate(C.pageScript());
  const walk = await page.evaluate((t) => window.__contrastProbe({ surface: "nav-more", theme: t }), theme);
  const mine = (o) => Object.values(o || {}).filter((x) => new RegExp(selector).test(x.selector || x.path || ""));
  assertEqual(mine(walk.failures), [], what + " has a failing contrast pair");
  assertEqual(mine(walk.unresolvable), [], what + " has a pair that could not be measured");
  const seen = (walk.measuredPaths || []).filter((p) => new RegExp(selector).test(p)).length;
  assert(seen >= least, what + ": only " + seen + " pairs were measured");
  return seen;
}

async function main() {
  const run = createRun("The three dots on the navigation rail, Customize sidebar and the pages of RichMeet, RichPlace, RichVision and RichExport (rounds 177 to 177.2)");
  const browser = await loadPlaywright().webkit.launch();
  const check = (name, f) => run.check(name, async () => {
    const pages = [];
    try {
      const said = await f(async (o) => { const p = await open(browser, o); pages.push(p); return p; });
      for (const p of pages) assertEqual(p.__errors, [], "page errors");
      return said;
    } finally {
      for (const p of pages) await p.context().close();
    }
  });

  await check("the bar: RichMeet first, the dots last; pointing opens the menu beside them, pressing keeps it, and a tool opened from it selects the dots", async (open) => {
    const page = await open();
    assertEqual(await bar(page), ["home", "chats", ...BAR, "more"], "the bar");
    await page.hover("#nr-meet");
    assertEqual(await page.locator("#nr-tip").innerText(), "RichMeet", "RichMeet's tooltip");
    assertEqual(await page.locator("#nav-search").innerText().then((t) => t.replace(/\s+/g, " ").trim()), "Search (RichFinder) ⌘K", "Search in the sidebar");
    await page.hover("#nr-more");
    assertEqual(await menu(page), MENU, "the menu by pointing");
    const at = await page.evaluate(() => {
      const d = document.getElementById("nr-more").getBoundingClientRect(), m = document.getElementById("nr-menu").getBoundingClientRect();
      const i = document.querySelector(".nr-menu-item").getBoundingClientRect();
      return { gap: m.left - d.right, level: Math.abs(i.top + i.height / 2 - d.top - d.height / 2) };
    });
    assert(at.gap <= 6 && at.level <= 1, "the menu is not close beside the dots: " + JSON.stringify(at));
    await page.mouse.move(900, 400);
    await page.waitForSelector("#nr-menu", { state: "hidden" });
    await page.click("#nr-more");
    await page.mouse.move(900, 400);
    // load-bound: a menu by pointing goes after 280 ms; a busy host only waits longer, and this one has to stay
    await page.waitForTimeout(450);
    assertEqual(await menu(page), MENU, "a press keeps the menu");
    assertEqual(await page.getAttribute("#nr-more", "aria-expanded"), "true");
    await page.keyboard.press("Escape");
    assertEqual(await menu(page), [], "Escape closes it");
    await page.click("#nr-more");
    await page.click("#nr-more");
    assertEqual(await menu(page), [], "a second press closes it");
    await page.mouse.move(900, 400);
    await page.hover("#nr-more");
    await page.hover("#nr-brief");
    assertEqual(await menu(page), [], "another icon closes it");
    for (const k of ["place", "vision", "pass", "export"]) {
      await pressTool(page, k);
      await flushFrames(page);
      assertEqual([await page.evaluate(() => document.body.dataset.page), await selected(page)], [k, ["more"]], k + " opens and the dots are selected");
      const beside = await page.evaluate(() => {
        const c = (n) => { const r = n.getBoundingClientRect(); return r.top + r.height / 2; };
        return Math.abs(c(document.querySelector(".nr-ind")) - c(document.getElementById("nr-more")));
      });
      assert(beside <= 1, "the gold bar stands beside the dots");
    }
    await page.click("#nr-more");
    assertEqual(await page.locator(".nr-menu-item.is-sel").getAttribute("aria-current"), "page", "the open tool is marked in the menu");
    await page.keyboard.press("Escape");
    await page.click("#nr-meet");
    await flushFrames(page);
    assertEqual(await selected(page), ["meet"], "a tool on the bar selects itself");
    return "the bar " + BAR.join(", ") + "; the menu " + MENU.join(", ");
  });

  await check("RichFinder opens the same search from the dots, from Search (RichFinder) and with Command-K, and the dots carry the selection", async (open) => {
    const page = await open();
    for (const way of [() => pressTool(page, "finder"), () => page.click("#nav-search"), () => page.keyboard.press("Meta+k")]) {
      await way();
      await page.waitForSelector("#search-overlay", { state: "visible" });
      await flushFrames(page);
      assertEqual([await page.evaluate(() => document.activeElement.id), await selected(page)], ["search-input", ["more"]]);
      await page.keyboard.press("Escape");
      await page.waitForSelector("#search-overlay", { state: "hidden" });
    }
  });

  await check("Customize sidebar: his sentence, seven places, an eighth is refused, a drag shows on the bar at once, and all of it is there when the app is opened again", async (open) => {
    const page = await open();
    await customize(page);
    assertEqual(await says(page), ["Choose up to 7. Drag to rearrange.", "7 of 7"]);
    assertEqual(await listed(page), ["RichMeet", "RichDesktop", "RichFiles", "RichGlance", "RichCleaner", "RichScribe", "RichBrief", ...MENU.slice(0, 5)], "the list");
    await page.click(".nr-row[data-k=place] .nr-pick");
    assertEqual([await says(page), await bar(page)], [["Uncheck one first.", "7 of 7"], ["home", "chats", ...BAR, "more"]], "an eighth");
    await drag(page, "scribe", "richfiles");
    assertEqual(await bar(page), ["home", "chats", "meet", "richdesktop", "scribe", "richfiles", "glance", "cleaner", "brief", "more"], "the bar while the row is still held");
    await page.mouse.up();
    await page.click(".nr-row[data-k=cleaner] .nr-pick");
    assertEqual(await says(page), ["Choose up to 7. Drag to rearrange.", "6 of 7"]);
    await page.click(".nr-row[data-k=place] .nr-pick");
    await drag(page, "place", "meet");
    await page.mouse.up();
    await page.waitForSelector(".nr-row.is-lifted", { state: "detached" });
    assertEqual(await page.getAttribute(".nr-row[data-k=place] .nr-pick", "aria-checked"), "true", "a drag is not a press");
    const mine = ["home", "chats", "place", "meet", "richdesktop", "scribe", "richfiles", "glance", "brief", "more"];
    assertEqual(await bar(page), mine, "the bar he made");
    await page.keyboard.press("Escape");
    await page.waitForSelector("#nr-card", { state: "hidden" });
    assertEqual(await page.evaluate(() => document.activeElement.id), "nr-more", "Escape goes back to the dots");
    const again = await open({ context: page.context() });
    assertEqual(await bar(again), mine, "the bar after the app is opened again");
    await again.click("#nr-more");
    assertEqual(await menu(again), ["RichCleaner", "RichVision", "RichPass", "RichFinder", "RichExport GPT Exporter", "Customize sidebar"], "the menu after the app is opened again");
    await again.keyboard.press("Escape");
    await again.evaluate(() => showEntityView("northwind", "new"));
    assertEqual(await bar(again), mine, "another company has the same bar");
  });

  await check("with the keyboard alone: the menu, a check, a move and back", async (open) => {
    const page = await open();
    await page.focus("#nr-more");
    await page.keyboard.press("Enter");
    await page.keyboard.press("ArrowDown");
    assertEqual(await page.evaluate(() => document.activeElement.dataset.k), "vision");
    await page.keyboard.press("Enter");
    assertEqual(await page.evaluate(() => [document.body.dataset.page, document.activeElement.id]), ["vision", "vision-title"], "Enter opens RichVision");
    await page.focus("#nr-more");
    await page.keyboard.press("ArrowRight");
    await page.keyboard.press("End");
    await page.keyboard.press("Enter");
    await page.keyboard.press("Space");
    assertEqual((await bar(page)).includes("meet"), false, "Space takes RichMeet off");
    await page.focus(".nr-row[data-k=brief] .nr-grip");
    await page.keyboard.press("ArrowUp");
    assertEqual((await bar(page)).slice(-3), ["brief", "scribe", "more"], "the arrow moves RichBrief up");
    assertEqual((await says(page))[0], "RichBrief: 6 of 12", "and the move is said");
    await page.click("#nr-done");
    await page.focus("#nr-chats");
    const seen = [];
    for (let i = 0; i < 7; i++) { await page.keyboard.press("ArrowDown"); seen.push(await page.evaluate(() => document.activeElement.id)); }
    assertEqual(seen.at(-1), "nr-more", "Down along the bar reaches the dots: " + seen.join(" "));
  });

  await check("the menu and Customize sidebar stand over whatever is open beside the rail, and what is open steps aside", async (open) => {
    const page = await open({ preset: { ...ALL } });
    await page.waitForSelector("#rom-square", { state: "visible" });
    await page.evaluate(() => window.RichosMonitor.openSheet("tokens"));
    await page.waitForSelector("#rom-sheet", { state: "visible" });
    await pressTool(page, "customize");
    await page.waitForSelector("#rom-sheet", { state: "hidden" });
    await page.click("#nr-done");
    await page.click("#nr-scribe");
    await page.waitForSelector("#dictation-sheet", { state: "visible" });
    await pressTool(page, "customize");
    await page.waitForSelector("#dictation-sheet", { state: "hidden" });
    await page.waitForSelector("#nr-card", { state: "visible" });
    await page.click(".nr-scrim", { position: { x: 1200, y: 500 } });
    await page.waitForSelector("#nr-card", { state: "hidden" });
  });

  await check("Command-K and Command-N with Customize sidebar open: the card closes and what they open stands in front", async (open) => {
    const page = await open();
    for (const [key, opens] of [["Meta+k", "#search-overlay"], ["Meta+n", "#new-chat-menu"]]) {
      await customize(page);
      await page.keyboard.press(key);
      await page.waitForSelector(opens, { state: "visible" });
      assert(await page.locator("#nr-card").isHidden() && await page.locator("#nr-scrim").isHidden(), "the card is still there with " + key);
      await page.keyboard.press("Escape");
      await page.waitForSelector(opens, { state: "hidden" });
    }
  });

  await check("the gold mark goes with the selected tool while it is dragged and rests beside it", async (open) => {
    const page = await open();
    await page.emulateMedia({ reducedMotion: "no-preference" });
    await page.click("#nr-meet");
    await customize(page);
    const apart = () => page.evaluate(() => {
      const mid = (n) => { const r = n.getBoundingClientRect(); return r.top + r.height / 2; };
      return Math.abs(mid(document.querySelector(".nr-ind")) - mid(document.getElementById("nr-meet")));
    });
    const rests = (what) => page.waitForFunction(() => {
      const moving = document.getElementById("nav-rail").getAnimations({ subtree: true }).some((a) => a.playState === "running");
      return !moving;
    }).then(flushFrames.bind(null, page)).then(apart).then((d) => assert(d <= 1, `the mark is ${d}px from RichMeet ${what}`));
    for (const to of ["richdesktop", "glance"]) {
      await drag(page, "meet", to);
      await rests("held over " + to);
      await page.mouse.up();
      await page.waitForSelector(".nr-row.is-lifted", { state: "detached" });
      await rests("dropped at " + to);
    }
  });

  await check("a choice that could not be saved is said", async (open) => {
    const page = await open();
    await page.evaluate(() => { window.__answers.set_sidebar_tools = { refuse: "This order could not be saved: the disk is full." }; });
    await customize(page);
    await page.click(".nr-row[data-k=brief] .nr-pick");
    await page.getByText("This order could not be saved: the disk is full.").waitFor();
  });

  await check("a tool this Mac does not have is nowhere, keeps its place and comes back to it", async (open) => {
    const page = await open({ preset: { ...ALL, richDesktop: false, meetingNotes: { available: false } }, glance: false });
    assertEqual(await bar(page), ["home", "chats", "meet", "richfiles", "cleaner", "scribe", "more"], "three tools this Mac does not have");
    await customize(page);
    assertEqual(await says(page), ["Choose up to 7. Drag to rearrange.", "4 of 7"], "only what is there is counted");
    assertEqual((await listed(page)).filter((n) => /RichDesktop|RichGlance|RichBrief/.test(n)), [], "nor in the list");
    await drag(page, "scribe", "cleaner");
    await page.mouse.up();
    await page.waitForSelector(".nr-row.is-lifted", { state: "detached" });
    await page.click("#nr-done");
    await page.evaluate(() => window.__RICHOS_MOCK__.meetingSet({ available: true }));
    await page.waitForSelector("#nr-brief", { state: "visible" });
    assertEqual((await bar(page)).slice(-4), ["scribe", "cleaner", "brief", "more"], "RichBrief comes back to its place");
    // Every place filled while it was gone: it waits under the dots, never as an eighth, also after the
    // app is opened again, and takes its place as soon as one is free.
    await page.evaluate(() => window.__RICHOS_MOCK__.meetingSet({ available: false }));
    await page.waitForSelector("#nr-brief", { state: "hidden" });
    await customize(page);
    for (const k of ["place", "pass", "export"]) await page.click(`.nr-row[data-k=${k}] .nr-pick`);
    assertEqual((await says(page))[1], "7 of 7");
    await page.click("#nr-done");
    await page.evaluate(() => window.__RICHOS_MOCK__.meetingSet({ available: true }));
    await page.waitForFunction(() => !document.getElementById("nr-brief").hidden);
    await flushFrames(page);
    assertEqual((await bar(page)).length, 10, "never more than seven tools: " + (await bar(page)).join(" "));
    await page.click("#nr-more");
    assert((await menu(page)).includes("RichBrief"), "RichBrief is under the dots");
    await page.keyboard.press("Escape");
    const again = await open({ context: page.context(), preset: { ...ALL, richDesktop: false }, glance: false });
    await flushFrames(again);
    assertEqual((await bar(again)).includes("brief"), false, "it still waits when the app is opened again");
    await customize(again);
    await again.click(".nr-row[data-k=pass] .nr-pick");
    const back = await bar(again);
    assertEqual([back.length, back.slice(back.indexOf("cleaner"), back.indexOf("cleaner") + 2)], [10, ["cleaner", "brief"]], "a place is free: RichBrief is where it was: " + back.join(" "));
    assertEqual(await again.getAttribute(".nr-row[data-k=brief] .nr-pick", "aria-checked"), "true", "and its check says so");
  });

  await check("a tool that comes while a row is dragged is taken in once the row has landed", async (open) => {
    const page = await open();
    await page.evaluate(() => window.RichNavRail.setScribeTools(false)); // its voice tools are still installing
    await page.waitForSelector("#nr-scribe", { state: "hidden" });
    await customize(page);
    await drag(page, "cleaner", "meet");
    await page.evaluate(() => window.RichNavRail.setScribeTools(true));
    await flushFrames(page);
    assertEqual((await bar(page))[2], "cleaner", "the bar still shows where the row is held");
    await page.mouse.up();
    await page.waitForSelector(".nr-row[data-k=scribe]");
    assertEqual(await bar(page), ["home", "chats", "cleaner", "meet", "richdesktop", "richfiles", "glance", "scribe", "brief", "more"], "the drop and the newcomer");
    await page.click(".nr-row[data-k=meet] .nr-pick");
    await page.click(".nr-row[data-k=place] .nr-pick");
    assertEqual(await bar(page), ["home", "chats", "cleaner", "richdesktop", "richfiles", "glance", "scribe", "brief", "place", "more"], "and every check works");
    assertEqual((await calls(page, "set_sidebar_tools")).length, 3, "the drop and both checks were saved");
  });

  await check("a tool that needs the user shows its dot on the three dots and in their menu while it is under them", async (open) => {
    const page = await open({ preset: { ...ALL, dictationView: { on: true, mic: "allowed", ax: "denied", owner: "self" } } });
    await page.waitForFunction(() => !document.querySelector("#nr-scribe .nr-dot").hidden);
    assert(await page.locator("#nr-more .nr-dot").isHidden(), "RichScribe is on the bar with its own dot");
    await customize(page);
    await page.click(".nr-row[data-k=scribe] .nr-pick");
    await page.click("#nr-done");
    assert(await page.locator("#nr-more .nr-dot").isVisible(), "the dots carry it");
    assertEqual(await page.getAttribute("#nr-more", "aria-label"), "More, a tool in here needs you");
    await page.click("#nr-more");
    assertEqual(await page.getAttribute('.nr-menu-item[data-k="scribe"]', "aria-label"), "RichScribe, needs a Mac permission");
    await page.click('.nr-menu-item[data-k="scribe"]');
    await page.waitForSelector("#dictation-sheet", { state: "visible" });
    await flushFrames(page);
    assertEqual(await selected(page), ["more"], "its sheet opens and the dots are selected");
  });

  await check("a sentence on a page lands in the message box, nothing is sent, and the person's own words are never replaced", async (open) => {
    const page = await open();
    await page.click("#nr-meet");
    await page.click("#meet-page .tp-say >> nth=1");
    assertEqual(await where(page), ["chats", "Set up a call with Lee and Sam on Thursday at 3 PM"]);
    assertEqual(await page.evaluate(() => [document.activeElement.id, document.getElementById("input").selectionStart]), ["input", 50], "the keyboard is at its end");
    await pressTool(page, "place");
    await page.click("#place-page .gp-btn-gold");
    assertEqual(await where(page), ["chats", "Redesign this place for me: "], "a sentence left as it was gives way");
    await page.keyboard.type("the corner by the window");
    await pressTool(page, "vision");
    await page.click("#vision-page .gp-btn-gold");
    assertEqual(await where(page), ["vision", "Redesign this place for me: the corner by the window"], "his own words stay");
    assertEqual(await page.locator("#vision-page .tp-told").innerText(), "Finish the message in your message box first.");
    assertEqual(await calls(page, "send_message"), [], "nothing was sent");
  });

  await check("with no chat open the new chat's company comes first, and then the sentence is there", async (open) => {
    const page = await open();
    await page.evaluate(() => showUnboundView(null, ""));
    await page.click("#nr-meet");
    await page.click("#meet-page .tp-say >> nth=0");
    await page.waitForSelector("#entity-picker", { state: "visible" });
    assertEqual((await where(page))[0], "chats");
    await page.click('#entity-picker .picker-item[data-company="northwind"]');
    assertEqual(await where(page), ["chats", "Host a video call with Dana right now"]);
    assertEqual(await page.evaluate(() => draftEntityId), "northwind", "in a new chat of the company he picked");
    // No company chosen for this copy of Rich yet: that question, then the sentence.
    const first = await open({ preset: { ...ALL, chosenEntity: null } });
    await first.evaluate(() => closeEntityPicker());
    await first.click("#nr-meet");
    await first.click("#meet-page .tp-say >> nth=2");
    await first.waitForSelector("#entity-picker", { state: "visible" });
    await first.click("#entity-picker .picker-item >> nth=0");
    await first.waitForFunction(() => document.getElementById("input").value === "Which video calls are coming up?");
    assertEqual([await calls(page, "send_message"), await calls(first, "send_message")], [[], []], "nothing was sent");
  });

  await check("the other controls are the app's own: RichBrief settings, RichVision's permission and what shows, Codex, and RichExport's two addresses", async (open) => {
    const page = await open({ preset: { ...ALL, visionAllowed: { allowed: "time", until: "4:30 PM", seconds: 600 } } });
    await page.click("#nr-meet");
    await page.click("#meet-page [data-go=brief]");
    await page.waitForSelector("#cc-preferences", { state: "visible" });
    await pressTool(page, "vision");
    await page.waitForSelector("#vision-end", { state: "visible" });
    assertEqual(await page.locator("#vision-now").innerText(), "Rich uses your Mac without asking until 4:30 PM.");
    await page.click("#vision-end");
    await page.waitForSelector("#vision-end", { state: "hidden" });
    assertEqual(await page.locator("#vision-now").innerText(), "Rich asks before each job. You can allow that job, every job for a time or every job always.");
    await page.click("#vision-page [data-show=bar]");
    await page.waitForSelector('#vision-page [data-show=bar][aria-pressed="true"]');
    assertEqual(await calls(page, "vision_show"), [{ what: "bar" }]);
    await page.evaluate(() => { window.__answers.vision_show = false; });
    await page.click("#vision-page [data-show=nothing]");
    await page.getByText("RichOS couldn’t save this. Press it once more.").waitFor();
    await pressTool(page, "export");
    const opened = [];
    for (const link of ["#export-page .rp-more", "#export-get"]) {
      await page.click(link);
      opened.push(await page.evaluate(() => window.__RICHOS_OPENED__.at(-1)));
    }
    assertEqual(opened, ["github.com/RichSpark/RichExport-GPT-Exporter", "github.com/RichSpark/RichExport-GPT-Exporter/archive/refs/heads/main.zip"]);
    for (const [codex, start] of [["ready", "Codex on this Mac is signed in to ChatGPT, so Rich can use them."], ["missing", "Rich can use them once Codex on this Mac is signed in to ChatGPT."]]) {
      await page.evaluate((codex) => { window.__answers.codex_reviews_status = { on: false, codex }; }, codex);
      await pressTool(page, "place");
      await page.waitForFunction((t) => document.getElementById("place-codex").textContent.startsWith(t), start);
      await page.click("#nr-chats");
    }
    const without = await open({ preset: { ...ALL, meetingNotes: { available: false } } });
    await without.click("#nr-meet");
    assertEqual(await without.locator("#meet-page [data-brief]:visible").count(), 0, "RichMeet's page offers nothing of RichBrief where RichBrief is not there");
  });

  await check("with the largest text in the smallest window and every tool off the bar, the menu scrolls to Customize sidebar", async (open) => {
    const page = await open({ size: { width: 1024, height: 700 } });
    await page.evaluate(() => window.RichTheme.setScale(150));
    await customize(page);
    for (const k of BAR) await page.click(`.nr-row[data-k=${k}] .nr-pick`);
    await page.click("#nr-done");
    assertEqual(await bar(page), ["home", "chats", "more"], "every tool is under the dots");
    await page.click("#nr-more");
    const box = await page.evaluate(() => { const r = document.getElementById("nr-menu").getBoundingClientRect(); return [r.top, innerHeight - r.bottom]; });
    assert(box[0] >= 8 && box[1] >= 8, "the menu runs out of the window: " + box);
    await page.click('.nr-menu-item[data-k="customize"]');
    await page.waitForSelector("#nr-card", { state: "visible" });
  });

  for (const theme of ["dark", "light"]) {
    await check(`${theme}: the menu, Customize sidebar and the four pages are readable, at 16px or more, and fit the window at 1440 x 900 and the smallest one`, async (open) => {
      const page = await open({ theme });
      const counts = [];
      const shot = async (name) => publishShot(await captureSettled(page, { animations: "disabled" }), path.join(SHOT_DIR, "nav-more", theme + "-" + name + ".png"));
      await page.click("#nr-more");
      counts.push("menu " + await contrast(page, theme, "nr-menu", "the menu", 6));
      await shot("menu");
      await page.click('.nr-menu-item[data-k="customize"]');
      counts.push("card " + await contrast(page, theme, "nr-card|nr-row|nr-pick|nr-say", "Customize sidebar", 15));
      await shot("customize");
      await page.click("#nr-done");
      for (const k of ["meet", "place", "vision", "export"]) {
        await pressTool(page, k);
        await page.waitForSelector(`#${k}-page`);
        await page.mouse.move(700, 890);
        counts.push(k + " " + await contrast(page, theme, "gp-|tp-|rp-more|" + k + "-", k + "'s page", 15));
        const fits = () => page.evaluate((k) => {
          const s = document.getElementById(k + "-page");
          const words = [...s.querySelectorAll("*")].filter((n) => n.getClientRects().length && [...n.childNodes].some((c) => c.nodeType === 3 && c.textContent.trim()));
          return { wide: s.scrollWidth - s.clientWidth, tall: s.scrollHeight - s.clientHeight, small: words.filter((n) => parseFloat(getComputedStyle(n).fontSize) < 16).map((n) => n.textContent),
            cut: words.filter((n) => getComputedStyle(n).display !== "inline" && n.scrollWidth > n.clientWidth + 1).map((n) => n.textContent) };
        }, k);
        const whole = await fits();
        assertEqual([whole.wide <= 0, whole.tall <= 0, whole.small, whole.cut], [true, true, [], []], k + " at 1440 x 900: " + JSON.stringify(whole));
        await shot(k);
        await page.setViewportSize({ width: 1024, height: 700 });
        const least = await fits();
        assertEqual([least.wide <= 0, least.small, least.cut], [true, [], []], k + " at 1024 x 700: " + JSON.stringify(least));
        await page.setViewportSize({ width: 1440, height: 900 });
      }
      await page.setViewportSize({ width: 1024, height: 700 });
      await page.click("#nr-more");
      const room = await page.evaluate(() => {
        const r = (s) => document.querySelector(s).getBoundingClientRect();
        return { menu: innerHeight - r("#nr-menu").bottom, foot: r(".nr-bottom").top - r("#nr-more").bottom };
      });
      assert(room.menu >= 8 && room.foot >= 4, "the menu and the bar fit the smallest window: " + JSON.stringify(room));
      await page.click('.nr-menu-item[data-k="customize"]');
      const card = await page.evaluate(() => { const r = document.getElementById("nr-card").getBoundingClientRect(); return [r.top, innerHeight - r.bottom]; });
      assert(card[0] >= 8 && card[1] >= 8, "the card fits the smallest window: " + card);
      return counts.join(", ") + " pairs measured";
    });
  }

  await browser.close();
  process.exitCode = run.report() ? 1 : 0;
}

main().catch((e) => { console.error(e); process.exit(1); });
