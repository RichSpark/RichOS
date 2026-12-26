"use strict";
// MEETING NOTES IN THE MAIN WINDOW: round 25 (richos-hq design/mockups/rounds/round-25/, with
// round 25.1, approved 2026-10-13): the two Settings rows under the Codex row ("Start meeting
// notes", which reads "Stop meeting notes" with "Recording · 0:42" while a recording runs, and
// "Pause meeting prompts"), the paused chip in the stage header ("Meeting prompts paused ·
// Resume") and the quiet status at the foot of the conversation ("Preparing your meeting
// notes…"). Each check is red on a tree without `meeting-notes.js`; then every state in both
// themes for contrast (text 4.5:1; the switch, the chip's dot and the working dot 3:1) and the
// 16px floor, computed in WebKit at 1440 by 900.
const path = require("path");
const contrast = require("./lib/contrast");
const { loadPlaywright, createRun, assert, assertEqual, UI_DIR, leaveHome, bootSettled, openThread } = require("./lib/harness");

const plain = s => s.replace(/[’‘]/g, "'").replace(/\s+/g, " ").trim();

async function main() {
  const run = createRun("Meeting notes in the main window (round 25)");
  const browser = await loadPlaywright().webkit.launch();
  const errors = [];
  async function open(theme, meetingNotes) {
    const page = await browser.newPage({ viewport: { width: 1440, height: 900 }, locale: "en-US" });
    page.setDefaultTimeout(30000); // a hang guard only; every wait below waits for a fact
    page.on("pageerror", e => errors.push(String(e)));
    await page.addInitScript(({ theme, meetingNotes }) => {
      localStorage.setItem("richos-theme", theme);
      localStorage.setItem("richos-mock-config", JSON.stringify({ theme, font_scale: 100 }));
      window.__RICHOS_MOCK_PRESET__ = { meetingNotes };
    }, { theme, meetingNotes });
    await page.goto("file://" + path.join(UI_DIR, "index.html"));
    // In a conversation, where the round draws the chip and the status (the stage header and the
    // conversation's foot).
    await leaveHome(page);
    await bootSettled(page);
    await openThread(page, "acme");
    await page.evaluate(t => document.documentElement.setAttribute("data-theme", t), theme);
    return page;
  }
  async function menu(page) {
    if (await page.locator("#set-menu").isHidden()) await page.click("#set-btn");
    await page.waitForSelector("#set-menu #mn-start");
  }
  const text = (page, sel) => page.locator(sel).innerText().then(plain);
  const calls = page => page.evaluate(() => window.__RICHOS_MOCK__.meetingCalls());

  await run.check("the two rows sit under the Codex row, in the round's words, then a rule", async () => {
    const page = await open("dark", {});
    await menu(page);
    const order = await page.evaluate(() => [...document.getElementById("set-codex").parentElement.children].map(e => e.id || e.className));
    const cx = order.indexOf("set-codex"), mn = order.indexOf("set-meeting");
    assert(cx >= 0 && mn === cx + 1, "the meeting rows follow the Codex row: " + order.join(", "));
    assertEqual(await text(page, "#mn-start-name"), "Start meeting notes");
    assertEqual(await text(page, "#mn-pause-label"), "Pause meeting prompts");
    assertEqual(await page.getAttribute("#mn-pause", "aria-checked"), "false");
    assert(await page.locator("#mn-start-state").isHidden(), "no state line before a recording");
    assert(await page.locator("#set-meeting .set-rule").count() === 1, "a rule closes the pair");
    await page.close();
  });

  for (const place of ["company overview", "New chat", "New chat while waiting for its ID"]) await run.check(
    "manual recording follows " + place, async () => {
    const page = await open("dark", {});
    try {
      const previous = await page.evaluate(() => RichBridge.invoke("active_context"));
      assertEqual([previous.entity_id, previous.thread_id], ["northwind", "acme"]);
      if (place === "company overview") {
        await page.click("#nav-label-lumen");
      } else {
        await page.click("#rail-new-thread");
        await page.click('#new-chat-menu [data-company="lumen"]');
      }
      await page.waitForFunction(() => draftEntityId === "lumen" && !activeThreadId);
      if (place === "New chat while waiting for its ID") {
        await page.evaluate(() => {
          const invoke = RichBridge.invoke.bind(RichBridge);
          RichBridge.invoke = (cmd, args) => cmd === "create_thread_in" ? new Promise(() => {}) : invoke(cmd, args);
        });
        await page.fill("#input", "First message");
        await page.press("#input", "Enter");
        await page.waitForFunction(() => launchCreating?.entityId === "lumen" && !activeThreadId);
      }
      await menu(page);
      await page.click("#mn-start");
      await page.waitForFunction(() => document.getElementById("mn-start").classList.contains("is-rec"));
      const starts = (await calls(page)).filter(c => c.cmd === "meeting_start_or_stop");
      assertEqual(starts.map(c => c.chat), [{ company: "lumen", thread: null }]);
    } finally {
      await page.close();
    }
  });

  await run.check("Start meeting notes starts a recording, and the row then reads Stop with its time", async () => {
    const page = await open("dark", {});
    await menu(page);
    await page.click("#mn-start");
    assertEqual((await calls(page)).filter(c => c.cmd === "meeting_start_or_stop").map(c => c.chat),
      [{ company: "northwind", thread: "acme" }]);
    await menu(page);
    await page.waitForFunction(() => document.getElementById("mn-start-name").textContent === "Stop meeting notes");
    assert(/^Recording · 0:0\d$/.test(await text(page, "#mn-start-state")), "the running time: " + await text(page, "#mn-start-state"));
    assert(await page.locator("#mn-start.is-rec").count() === 1, "the row is marked recording");
    await page.click("#mn-start");
    await menu(page);
    await page.waitForFunction(() => document.getElementById("mn-start-name").textContent === "Start meeting notes");
    await page.close();
  });

  await run.check("pausing shows the chip wherever the user is, and its Resume (or the switch) ends it", async () => {
    const page = await open("dark", {});
    assert(await page.locator("#mn-paused-chip").isHidden(), "no chip while prompts run");
    await menu(page);
    await page.click("#mn-pause");
    await page.waitForSelector("#mn-paused-chip:not([hidden])");
    assertEqual(await text(page, "#mn-paused-chip"), "Meeting prompts paused · Resume");
    assertEqual(await page.getAttribute("#mn-pause", "aria-checked"), "true");
    await page.keyboard.press("Escape");
    await page.click("#mn-paused-chip");
    await page.waitForSelector("#mn-paused-chip[hidden]", { state: "attached" });
    assertEqual((await calls(page)).filter(c => c.cmd === "meeting_set_paused").map(c => c.paused), [true, false]);
    await page.close();
  });

  await run.check("normal processing belongs to RichBrief and leaves the open conversation alone", async () => {
    const page = await open("dark", {});
    const before = await text(page, "#messages");
    for (const processing of ["preparing", "waiting-model", null]) {
      await page.evaluate(value => window.__RICHOS_MOCK__.meetingSet({processing:value}), processing);
      assertEqual(await text(page, "#messages"),before);
      assertEqual(await page.locator("#mn-status").count(),0);
    }
    await page.close();
  });

  await run.check("only the saved meeting's failure message can retry its notes", async () => {
    const page = await open("dark", {});
    const failed = await page.evaluate(() => {
      const mock = window.__RICHOS_MOCK__;
      mock.simulateAccountNote("other", "An unrelated proactive message.", "acme");
      const id = mock.simulateAccountNote("other", "Your transcript is saved. I couldn't prepare the notes.", "acme");
      mock.meetingSet({ retryTurns: [id] });
      return id;
    });
    const button = page.locator("[data-meeting-retry]:visible button");
    await button.waitFor();
    assertEqual(await button.count(), 1);
    await button.click();
    await page.locator("[data-meeting-retry]:visible").waitFor({ state: "hidden" });
    assertEqual((await calls(page)).filter(c => c.cmd === "meeting_retry_saved"), [{ cmd: "meeting_retry_saved", turnId: failed }]);
    assertEqual((await calls(page)).filter(c => c.cmd === "meeting_start_or_stop"), []);
    await page.close();
  });

  await run.check("both managed recovery banners show the notice before requesting calendar access", async () => {
    for (const [banner, level] of [["#mn-calendar-recovery","read"],["#bp-cal","manage"]]) {
      const account = "calendar@example.com";
      const page = await open("dark", {
        calendarManaged:true, calendarAccounts:[account], calendarCanEdit:true,
        calendarRecovery:[{vendor:"google",account}], recording:true
      });
      const attempts = async () => (await calls(page)).filter(c =>
        c.cmd === "meeting_reconnect_calendar" || c.cmd === "meeting_connect_calendar");
      if (banner === "#bp-cal") await page.click("#nr-brief");
      await page.click(banner + " button");
      assertEqual(await attempts(), []);
      assert(await page.locator("#rb-cal-notice").isVisible(), banner + " opens the data notice");
      assertEqual(await page.locator("#bp-calendar-row .rb-choice").count(), 2);
      await page.keyboard.press("Escape");
      assertEqual(await attempts(), []);
      assertEqual(await text(page, "#bp-calendar"), "Reconnect");
      await page.click(banner === "#bp-cal" ? "#cc-return" : "#nr-chats");
      await page.click(banner + " button");
      assertEqual(await attempts(), []);
      assert(await page.locator("#rb-cal-notice").isVisible());
      await page.click('.rb-choice[data-access="' + level + '"]');
      assertEqual(await attempts(), [{cmd:"meeting_connect_calendar",action:"reconnect-" + level}]);
      assert(await page.locator("#nr-brief-dot").isVisible(), "recording continues");
      await page.close();
    }
  });

  await run.check("a disconnected calendar can reconnect its saved account without changing recording", async () => {
    const notice = { vendor: "google", account: "calendar@example.com", reconnecting: false, failed: false };
    const page = await open("dark", { calendarRecovery: [notice], recording: true });
    const reconnect = page.getByRole("button", { name: "Reconnect Google Calendar (calendar@example.com)", exact: true });
    await reconnect.click();
    await page.waitForFunction(() => document.querySelector("#mn-calendar-recovery button")?.disabled === true);
    assertEqual((await calls(page)).filter(c => c.cmd === "meeting_reconnect_calendar"),
      [{ cmd: "meeting_reconnect_calendar", vendor: "google", account: "calendar@example.com" }]);
    const authorizationUrl = "https://accounts.google.com/o/oauth2/v2/auth?state=example";
    await page.evaluate(next => window.__RICHOS_MOCK__.meetingSet({ calendarRecovery: [next] }),
      { ...notice, reconnecting: true, authorizationUrl });
    const fallback = page.locator("#mn-calendar-recovery [role=status]").last();
    assert((await fallback.textContent()).includes(authorizationUrl));
    assertEqual(await fallback.evaluate(el => getComputedStyle(el).getPropertyValue("-webkit-user-select")), "text");
    await fallback.locator("span").click({ clickCount: 3 });
    const selected = await page.evaluate(() => String(window.getSelection()).trim());
    assertEqual(selected, authorizationUrl, "selection copies the address without its explanatory sentence");
    await page.evaluate(notice => window.__RICHOS_MOCK__.meetingSet({ calendarRecovery: [{ ...notice, failed: true }] }), notice);
    assert(!(await fallback.textContent()).includes(authorizationUrl));
    assert((await text(page, "#mn-calendar-recovery")).includes("Calendar sign-in didn't finish."));
    assert(await reconnect.isEnabled());
    await page.evaluate(() => window.__RICHOS_MOCK__.meetingSet({ calendarRecovery: [] }));
    assert(await page.locator("#mn-calendar-recovery").isHidden());
    await menu(page);
    assertEqual(await text(page, "#mn-start-name"), "Stop meeting notes");
    await page.close();
  });

  await run.check("another calendar waits visibly until the current sign-in finishes", async () => {
    const current = { vendor: "google", account: "first@example.com", reconnecting: true };
    const other = { vendor: "microsoft", account: "second@example.com" };
    const page = await open("dark", { calendarRecovery: [current, other] });
    const otherButton = page.locator("#mn-calendar-recovery").getByRole("button", { name: "Reconnect Microsoft Outlook (second@example.com)", exact: true, includeHidden: true });
    assert(await otherButton.isHidden());
    assert((await text(page, "#mn-calendar-recovery")).includes("Finish signing in to the other calendar first."));
    assertEqual(await page.locator("#mn-calendar-recovery button:visible").count(), 1);
    await page.evaluate(other => window.__RICHOS_MOCK__.meetingSet({ calendarRecovery: [other] }), other);
    assert(await otherButton.isVisible() && await otherButton.isEnabled());
    await otherButton.click();
    assertEqual((await calls(page)).filter(c => c.cmd === "meeting_reconnect_calendar"),
      [{ cmd: "meeting_reconnect_calendar", vendor: "microsoft", account: "second@example.com" }]);
    await page.close();
  });

  await run.check("a build without meeting notes shows no rows and no chip", async () => {
    const page = await open("dark", { available: false, paused: true });
    await page.click("#set-btn");
    await page.waitForSelector("#set-menu:not([hidden])");
    await page.evaluate(() => new Promise(r => setTimeout(r, 300)));
    assertEqual(await page.locator("#mn-start").count(), 0);
    assert(await page.locator("#mn-paused-chip").isHidden(), "no chip");
    await page.close();
  });

  await run.check("the recording time reads as the round writes it (0:42, 12:05, 1:02:09)", async () => {
    const page = await open("dark", {});
    assertEqual(await page.evaluate(() => [42, 725, 3729].map(window.RichMeetingNotes.clock)), ["0:42", "12:05", "1:02:09"]);
    await page.close();
  });

  for (const theme of ["dark", "light"]) {
    await run.check(theme + ": every state meets AA contrast (text 4.5:1; switch, chip dot, working dot 3:1) and the 16px floor", async () => {
      const worst = [];
      const states = [
        ["at rest", {}],
        ["recording", { recording: true, startedAt: Date.now() - 42000 }],
        ["paused", { paused: true }],
        ["preparing", { processing: "preparing" }],
      ];
      for (const [name, preset] of states) {
        const page = await open(theme, preset);
        await menu(page);
        await page.evaluate(() => Promise.all(document.getAnimations().filter(a => a.effect && a.effect.getTiming().iterations !== Infinity).map(a => a.finished.catch(() => null))));
        await page.addScriptTag({ content: contrast.pageScript() });
        const result = await page.evaluate(() => {
          const C = window.__contrastMath, failures = [];
          const parse = s => C.parseCssColor(s) || (m => m && { r: +m[1] * 255, g: +m[2] * 255, b: +m[3] * 255, a: m[4] === undefined ? 1 : +m[4] })(
            /^color\(srgb ([\d.e-]+) ([\d.e-]+) ([\d.e-]+)(?: \/ ([\d.e-]+))?\)$/.exec(String(s).trim()));
          const ground = el => { let bg = { r: 0, g: 0, b: 0, a: 0 }; const chain = []; for (let p = el; p; p = p.parentElement) chain.unshift(p);
            for (const p of chain) { const c = parse(getComputedStyle(p).backgroundColor); if (!c) failures.push({ unparsed: getComputedStyle(p).backgroundColor }); else bg = C.compositeOver(c, bg); } return bg; };
          const ratio = (paint, on) => { const bg = ground(on), c = parse(paint); if (!c) { failures.push({ unparsed: paint }); return 0; } return C.round2(C.contrastRatio(C.compositeOver(c, bg), bg)); };
          let worstText = 99, nodes = 0;
          const roots = ["set-meeting", "mn-paused-chip"].map(id => document.getElementById(id)).filter(e => e && !e.hidden);
          for (const root of roots) {
            for (const e of [root, ...root.querySelectorAll("*")]) {
              if (!e.getClientRects().length || e.closest("[hidden]")) continue;
              if (![...e.childNodes].some(n => n.nodeType === Node.TEXT_NODE && n.textContent.trim())) continue;
              const st = getComputedStyle(e), r = ratio(st.color, e), size = parseFloat(st.fontSize);
              nodes++; worstText = Math.min(worstText, r);
              if (r < 4.5) failures.push({ text: e.textContent.trim().slice(0, 50), ratio: r });
              if (size < 16) failures.push({ text: e.textContent.trim().slice(0, 50), size });
            }
          }
          const ind = {};
          const sw = document.getElementById("mn-pause"), sst = getComputedStyle(sw);
          ind.switch = sw.getAttribute("aria-checked") === "true" ? ratio(sst.backgroundColor, sw.parentElement) : ratio(sst.borderTopColor, sw.parentElement);
          const chip = document.getElementById("mn-paused-chip");
          if (!chip.hidden) ind.chipDot = ratio(getComputedStyle(chip.querySelector(".dot")).backgroundColor, chip);
          const glyph = document.querySelector("#mn-start svg");
          ind.glyph = ratio(getComputedStyle(glyph).color, glyph.parentElement);
          for (const [k, v] of Object.entries(ind)) if (v < 3) failures.push({ indicator: k, ratio: v });
          return { failures, worstText, nodes, ind };
        });
        assertEqual(result.failures, [], `${theme} ${name}`);
        assert(result.nodes >= 2, `${theme} ${name}: EMPTY INVENTORY (${result.nodes} text nodes)`);
        worst.push(`${name} text ${result.worstText}, ${Object.entries(result.ind).map(([k, v]) => k + " " + v).join(", ")}`);
        await page.close();
      }
      return worst.join("; ");
    });
  }

  await run.check("stable offers Outlook and Apple before any sign-in and explains the Google route", async () => {
    for (const theme of ["light","dark"]) {
      const page = await open(theme,{calendarSetup:{google:false,microsoft:true}});
      await page.click("#nr-brief");
      await page.click("#cc-settings");
      await page.click("#bp-calendar");
      const blocked = page.locator(".rb-cal-source[aria-disabled=true]");
      assert((await blocked.innerText()).includes("choose Apple Calendar"));
      assertEqual(await blocked.evaluate(n=>n.tagName),"DIV");
      assertEqual(await page.locator("button.rb-cal-source strong").allTextContents(),["Microsoft Outlook","Apple Calendar"]);
      assert(!(await page.locator("#rb-cal-also").innerText()).includes("Google or Microsoft"));
      await page.click(".rb-cal-source[data-src=microsoft]");
      assertEqual(await page.locator(".rb-cal-chip[data-src=google]").count(),0);
      await page.click(".rb-cal-pick[data-access=read]");
      assertEqual((await calls(page)).filter(c=>c.cmd==="meeting_connect_calendar"),
        [{cmd:"meeting_connect_calendar",action:"microsoft:connect-read"}]);
      await page.close();
    }
  });

  await run.check("nightly Google testing is visible before either permission choice", async () => {
    const page = await open("dark",{calendarSetup:{google:true,googleTesting:true,microsoft:true}});
    await page.click("#nr-brief");
    await page.click("#cc-settings");
    await page.click("#bp-calendar");
    const google = page.locator(".rb-cal-source[data-src=google]");
    assert((await google.innerText()).includes("Testing"));
    await google.click();
    assert((await page.locator(".rb-cal-ask:not(.rb-cal-src)").innerText()).includes("unverified app"));
    assertEqual(await page.locator("button.rb-cal-pick").count(),2);
    await page.close();
  });

  await run.check("saved Google permission can be narrowed but unavailable browser consent is never offered", async () => {
    const account = "saved@example.test";
    const page = await open("light",{calendarSetup:{google:false,microsoft:true},calendarManaged:true,
      calendarVendor:"google",calendarAccounts:[account],calendarCanEdit:true});
    await page.click("#nr-brief");
    await page.click("#cc-settings");
    await page.click("#bp-calendar-access");
    await page.click(".rb-cal-pick[data-access=read]");
    await page.locator(".rb-cal-acc").filter({hasText:"Read only"}).waitFor();
    await page.click("#bp-calendar-other");
    assertEqual(await page.locator("[data-src=google]").count(),0);
    await page.keyboard.press("Escape");
    await page.evaluate(()=>window.__RICHOS_MOCK__.meetingSet({calendarEditGranted:false}));
    assert(await page.locator("#bp-calendar-access").isHidden());
    await page.evaluate(()=>window.__RICHOS_MOCK__.meetingSet({calendarOff:true}));
    await page.click("#bp-calendar");
    await page.click("[data-src=google]");
    assertEqual(await page.locator("button.rb-cal-pick .rb-link").allTextContents(),["Check and reconnect"]);
    await page.keyboard.press("Escape");
    await page.evaluate(account=>window.__RICHOS_MOCK__.meetingSet({calendarOff:false,
      calendarRecovery:[{vendor:"google",account}],calendarConnect:{stage:"expired"}}),account);
    assertEqual(await text(page,"#bp-calendar"),"Choose another calendar");
    await page.click("#bp-calendar");
    assertEqual(await page.locator("button.rb-cal-source strong").allTextContents(),["Microsoft Outlook","Apple Calendar"]);
    assertEqual((await calls(page)).filter(c=>c.cmd==="meeting_connect_calendar"),
      [{cmd:"meeting_connect_calendar",action:"access-read"}]);
    await page.close();
  });

  await run.check("an updated Apple calendar shows how to restore its connection", async () => {
    const page = await open("dark", {calendarManaged:true, calendarReselectApple:true});
    await page.click("#nr-brief");
    await page.click("#cc-settings");
    assertEqual(await page.locator("#bp-calendar-status").innerText(),"After this update, choose your Apple calendar once more to reconnect it.");
    await page.click("#bp-calendar");
    assert((await page.locator(".rb-cal-source strong").allTextContents()).includes("Apple Calendar"));
    await page.close();
  });

  await run.check("first-time connect and cancel, local disconnect leaves recording and the account alone", async () => {
    const page = await open("dark", {});
    await page.click("#nr-brief");
    await page.click("#cc-settings");
    const primary = page.locator("#bp-calendar");
    assertEqual(await primary.innerText(),"Connect calendar");
    await primary.click();
    assertEqual(await page.locator(".rb-cal-source strong").allTextContents(),["Google Calendar","Microsoft Outlook","Apple Calendar"]);
    assertEqual(await page.locator(".rb-cal-pick").count(),0);
    await page.click(".rb-cal-source[data-src=google]");
    const ask = page.locator(".rb-cal-ask:not(.rb-cal-src)");
    assert((await ask.innerText()).includes("Choose one to continue"));
    assertEqual(await ask.locator("button.rb-choice").count(),2);
    assertEqual(await ask.locator("[aria-current]").count(),0);
    const notice = ask.locator("#rb-cal-notice");
    assertEqual(await ask.getAttribute("aria-describedby"),"rb-cal-need rb-cal-notice");
    assertEqual(await notice.locator("dt").allTextContents(),["Reads","Keeps","Uses","Sends"]);
    assert((await notice.innerText()).includes("AI provider"));
    assert((await notice.innerText()).includes("Disconnect removes downloaded events"));
    assertEqual(await ask.locator("#rb-cal-notice + .rb-cal-picks").count(),1);
    await page.waitForFunction(() => {
      const q = document.getElementById("rb-cal-q");
      return q.getBoundingClientRect().top >= document.querySelector("#cc-preferences .cc-backbar").getBoundingClientRect().bottom;
    });
    const policy = notice.getByRole("link",{name:"RichBrief privacy policy"});
    assertEqual(await policy.getAttribute("href"),"https://richos.ceo/richbrief/privacy");
    await page.keyboard.press("Tab");
    assert(await policy.evaluate(el=>el===document.activeElement));
    await page.keyboard.press("Enter");
    assertEqual(await page.evaluate(()=>window.__RICHOS_OPENED__.at(-1)),"richos.ceo/richbrief/privacy");
    assert(await ask.isVisible());
    assertEqual((await calls(page)).filter(c=>c.cmd==="meeting_connect_calendar"),[]);
    await page.keyboard.press("Escape");
    assert(await ask.isHidden());
    assert(await primary.evaluate(el=>el === document.activeElement));
    await primary.click();
    await page.click(".rb-cal-source[data-src=google]");
    await page.click(".rb-choice[data-access=read]");
    assertEqual(await primary.innerText(),"Cancel");
    assert((await page.locator("#bp-calendar-status").innerText()).includes("Finish in your browser."));
    await primary.click({clickCount:1});
    assertEqual(await primary.innerText(),"Connect calendar");
    assertEqual(await page.locator(".rb-next-demo .fl-earlier").innerText(),"Earlier calls");
    assert(!(await page.locator(".rb-next").innerText()).includes("not prepared"));
    await page.evaluate(()=>window.__RICHOS_MOCK__.meetingSet({calendarAccounts:["me@example.test"],recording:true,startedAt:Date.now()}));
    const control = page.locator("#bp-calendar");
    await page.getByRole("button",{name:"Disconnect",exact:true}).waitFor();
    await control.click();
    assertEqual(await control.innerText(),"Connect calendar");
    await control.click();
    assertEqual(await control.innerText(),"Disconnect");
    await page.click("#cc-return");
    await page.locator("#bp-stop").waitFor();
    assertEqual((await calls(page)).filter(c=>c.cmd!=="meeting_state"),[
      {cmd:"meeting_connect_calendar",action:"connect-read"},{cmd:"meeting_connect_calendar",action:"cancel"},
      {cmd:"meeting_use_calendar",enabled:false},{cmd:"meeting_use_calendar",enabled:true}
    ]);
    await page.close();
  });

  await run.check("A source choice alone never requests access and each provider receives the selected permission", async () => {
    for (const src of ["microsoft","apple"]) {
      const page = await open(src === "apple" ? "light" : "dark",{});
      await page.click("#nr-brief");
      await page.click("#cc-settings");
      await page.click("#bp-calendar");
      await page.click(".rb-cal-source[data-src=google]");
      await page.click(".rb-cal-chip[data-src=" + src + "]");
      assertEqual(await page.locator(".rb-cal-chip[aria-pressed=true]").count(),1);
      assertEqual(await page.locator(".rb-cal-pick[aria-current]").count(),0);
      assertEqual(await page.locator(".rb-cal-pick .rb-link").allTextContents(),Array(2).fill(src === "apple" ? "Continue in macOS" : "Continue in Microsoft"));
      assert((await page.locator("#rb-cal-notice").innerText()).includes(src === "apple" ? "Calendar on this Mac" : "Microsoft"));
      if (src === "apple") assert((await page.locator("#rb-cal-os").innerText()).includes("no read-only option"));
      assertEqual((await calls(page)).filter(c=>c.cmd==="meeting_connect_calendar"),[]);
      await page.click(".rb-cal-pick[data-access=manage]");
      assertEqual((await calls(page)).filter(c=>c.cmd==="meeting_connect_calendar"),[{cmd:"meeting_connect_calendar",action:src + ":connect-manage"}]);
      const status = await page.locator("#bp-calendar-status").innerText();
      assert(!status.includes("Google"));
      assert(status.includes(src === "apple" ? "macOS" : "Microsoft"));
      for (const [stage,message] of src === "apple" ? [
        ["empty","no calendars"],["readonly","no writable default"],["denied","Full Access"]
      ] : [["admin","organization must approve"],["nomailbox","Outlook calendar"]]) {
        await page.evaluate(({stage,src})=>window.__RICHOS_MOCK__.meetingSet({
          calendarConnect:{stage,vendor:src},appleCalendarPermission:"off"
        }),{stage,src});
        assert((await page.locator("#bp-calendar-status").innerText()).includes(message));
      }
      if (src === "apple") assertEqual(await page.locator("#bp-calendar").innerText(),"Open Privacy settings");
      await page.close();
    }
  });

  await run.check("Apple Calendar keeps both choices through Later, one reopen and a failed switch", async () => {
    for (const changing of [false,true]) {
      const page = await open(changing ? "light" : "dark", {
        calendarAccounts:changing ? ["first@example.test"] : [],calendarOff:!changing,calendarManaged:changing,
        calendarVendor:changing ? "google" : null,appleCalendarPermission:"off"
      });
      await page.setViewportSize({width:1024,height:700});
      await page.click("#nr-brief");
      await page.click("#cc-settings");
      const status = page.locator("#bp-calendar-status");
      for (const manage of [false,true]) {
        const wanted = manage ? "Read and manage events" : "Read only";
        const step = (stage,reopened,permission) => page.evaluate(v=>window.__RICHOS_MOCK__.meetingSet(v),{
          appleCalendarPermission:permission,calendarConnect:{stage,reopened,vendor:"apple",changing,manage}
        });
        await step("denied",false,"off");
        assert((await status.innerText()).includes("Quit & Reopen"));
        await page.click("#bp-calendar");
        assert((await status.innerText()).includes("Finish in System Settings"));
        await page.evaluate(()=>window.dispatchEvent(new Event("focus")));
        await page.waitForFunction(()=>document.querySelector("#bp-calendar-status").textContent.includes("Command-Q"));
        assert((await status.innerText()).includes(wanted));
        if (changing) {
          assertEqual(await page.locator("#bp-calendar-actions button:visible").allTextContents(),
            ["Open Privacy settings","Change access","Change calendar","Disconnect"]);
          assert((await status.innerText()).includes("first@example.test"));
        }
        assert(await page.locator("#bp-calendar-row").evaluate(row=>row.scrollWidth<=row.clientWidth+1),"Calendar row fits the window");
        assert(await page.locator("#bp-calendar-actions button:visible").evaluateAll(buttons=>{
          const boxes = buttons.map(b=>b.getBoundingClientRect());
          return boxes.every(b=>b.top<boxes[0].bottom && b.bottom>boxes[0].top);
        }),"Calendar controls stay together at minimum size");
        await step("checking",true,"full");
        assert((await status.innerText()).includes(wanted + ", as you chose."));
        await step("denied",true,"off");
        assert((await status.innerText()).includes("RichOS reopened, but macOS"));
        await step("failed",true,"full");
        assert((await status.innerText()).includes(wanted));
        assertEqual(await page.locator("#bp-calendar").innerText(),"Try again");
        if (changing) assert((await status.innerText()).includes("first@example.test"));
      }
      await page.close();
    }
  });

  await run.check("Change keeps the first calendar until the second one is checked", async () => {
    const page = await open("light", {calendarAccounts:["a@example.test"],calendarManaged:true});
    await page.click("#nr-brief");
    await page.click("#cc-settings");
    assert((await page.locator("#bp-calendar-status").innerText()).includes("Disconnect removes downloaded events"));
    await page.click("#bp-calendar-other");
    await page.click(".rb-cal-source[data-src=google]");
    assertEqual(await page.locator(".rb-choice[aria-current=true] strong").innerText(),"Read only");
    await page.click(".rb-choice[data-access=manage]");
    const status = page.locator("#bp-calendar-status");
    assert((await status.innerText()).includes("keeps using a@example.test"));
    assert((await status.innerText()).includes("Google Calendars that you own"));
    assertEqual(await page.locator(".rb-cal-acc").innerText(),"Read only");
    const stage = value => page.evaluate(stage => window.__RICHOS_MOCK__.meetingSet({
      calendarConnect:{stage,changing:true,account:"b@example.test"}
    }), value);
    await stage("checking");
    assert(await page.locator("#bp-calendar").isHidden());
    await stage("failed");
    assert((await status.innerText()).includes("Connected: a@example.test"));
    assertEqual(await page.locator("#bp-calendar").innerText(),"Try again");
    assertEqual(await page.locator("#bp-calendar-other").innerText(),"Disconnect");
    await page.evaluate(()=>window.__RICHOS_MOCK__.meetingSet({
      calendarConnect:{stage:"expired"}, calendarAccounts:["b@example.test"]
    }));
    assertEqual(await page.locator("#bp-calendar").innerText(),"Reconnect");
    assert(!(await status.innerText()).includes("a@example.test"));
    await page.close();
  });

  await run.check("Calendar choice distinguishes granted permission, access in use and a pending change", async () => {
    const page = await open("dark",{calendarAccounts:["m@example.test"],calendarManaged:true,calendarCanEdit:true});
    await page.click("#nr-brief");
    await page.click("#cc-settings");
    await page.click("#bp-calendar-access");
    assertEqual(await page.locator(".rb-choice.is-current").evaluate(n=>n.tagName),"DIV");
    assertEqual(await page.locator("button.rb-choice .rb-link").innerText(),"Switch now");
    await page.click("button.rb-choice");
    await page.locator(".rb-cal-acc").filter({hasText:"Read only"}).waitFor();
    await page.click("#bp-calendar-access");
    assertEqual(await page.locator("button.rb-choice .rb-link").innerText(),"Switch now");
    await page.click("button.rb-choice");
    await page.locator(".rb-cal-acc").filter({hasText:"Read and manage events"}).waitFor();
    await page.click("#bp-calendar");
    await page.click("#bp-calendar");
    await page.click(".rb-cal-source[data-src=google]");
    assertEqual(await page.locator("button.rb-choice .rb-link").allTextContents(),["Check and reconnect","Check and reconnect"]);
    await page.click("button.rb-choice[data-access=manage]");
    await page.evaluate(()=>window.__RICHOS_MOCK__.meetingSet({calendarConnect:{stage:"idle"},calendarOff:false,calendarCanEdit:false,calendarEditGranted:false}));
    assert((await page.locator("#bp-calendar-status").innerText()).includes("Google allowed reading only"));
    assertEqual(await page.locator(".rb-cal-acc").innerText(),"Read only");
    await page.close();
  });

  await run.check("Meeting help separates the default, the active level and the CEO’s choice", async () => {
    const page = await open("light", {});
    await page.click("#nr-brief");
    await page.click("#cc-settings");
    const table = page.locator("#bp-choices table");
    const active = table.locator('[aria-pressed="true"]');
    assertEqual(await active.getAttribute("data-level"),"proactive");
    assertEqual(await table.getByText("Your choice").count(),0);
    assertEqual(await table.getByText("Default").count(),1);
    for (const level of ["on-demand","quietly-proactive","proactive"]) {
      await table.locator('[data-level="'+level+'"]').click();
      assertEqual(await active.getAttribute("data-level"),level);
      if (level === "on-demand") {
        assert((await page.locator(".rb-next").innerText()).includes("nothing else. What was said before stays one question away"));
        assertEqual(await page.locator(".rb-next-demo .fl-earlier").count(),0);
      }
      assertEqual(await table.locator("th.is-on").getByText("Your choice").count(),1);
      assertEqual(await table.locator("thead th").last().getByText("Default").count(),1);
      assertEqual(await table.getByText("In use").count(),1);
    }
    const matrix = await table.locator("tbody tr").evaluateAll(rows=>rows.map(r=>Array.from(r.querySelectorAll("td"),c=>c.textContent)));
    assertEqual(matrix.slice(0,3), Array(3).fill(["Yes","Yes","Yes"]));
    assertEqual(matrix[3],["No","Yes","Yes"]);
    assertEqual(matrix[5],["No","Yes","Yes"]);
    assertEqual(matrix[6],["No","No","Yes"]);
    assertEqual(matrix.length,7);
    await page.evaluate(()=>window.__RICHOS_MOCK__.meetingSet({automaticPreparation:true}));
    await table.getByText("Prepare for upcoming meetings automatically").waitFor();
    assertEqual(await table.getByText("Have previous decisions and outstanding commitments ready before a call").count(),1);
    assertEqual(await table.getByText("Give a daily briefing when something deserves attention").count(),1);
    const full = await table.locator("tbody tr").evaluateAll(rows=>rows.map(r=>Array.from(r.querySelectorAll("td"),c=>c.textContent)));
    assertEqual(full,[...matrix.slice(0,4),matrix[3],...matrix.slice(4),matrix[6]]);
    assertEqual(await table.locator("tbody tr").last().locator("th").textContent(),"Flag conflicting decisions proactively");
    await page.evaluate(()=>{
      const bridge=window.RichBridge, invoke=bridge.invoke.bind(bridge);
      bridge.invoke=(cmd,args)=>cmd==="meeting_set_help" ? Promise.reject(Error()) : invoke(cmd,args);
    });
    await table.locator('[data-level="on-demand"]').click();
    await page.locator("#bp-choices [role=status]").filter({hasText:"saved"}).waitFor();
    assertEqual(await active.getAttribute("data-level"),"proactive");
    await page.close();
  });

  await run.check("RichBrief sits below RichScribe and controls the same recording and pause", async () => {
    const page = await open("dark", {});
    assertEqual(await page.locator("#nr-brief").count(), 1);
    assertEqual(await page.locator("#nr-scribe + #nr-brief + #nr-pass").count(), 1);
    await page.click("#nr-brief");
    assertEqual(await page.getAttribute("#nr-brief", "aria-current"), "page");
    await page.click("#bp-start");
    await page.locator("#bp-stop").waitFor();
    await page.locator("#nr-brief-dot").waitFor();
    assert((await text(page, "#bp-live")).startsWith("Recording · "), "the page shows the recording clock");
    await page.click("#cc-settings");
    await page.click("#bp-pause");
    await page.locator("#mn-paused-chip").waitFor();
    await page.click("#nr-chats");
    assert(await page.locator("#nr-brief-dot").isVisible(), "recording stays visible outside the page");
    await page.click("#nr-brief");
    await page.click("#bp-stop");
    await page.locator("#nr-brief-dot").waitFor({ state: "hidden" });
    await page.click("#mn-paused-chip");
    await page.click("#cc-settings");
    await page.locator("#bp-pause[aria-checked=false]").waitFor();
    await page.click("#cc-return");
    await page.waitForSelector("#cc-settings:focus");
    assertEqual((await calls(page)).filter(c => c.cmd !== "meeting_state"), [
      { cmd: "meeting_start_or_stop", intent: "start" },
      { cmd: "meeting_set_paused", paused: true },
      { cmd: "meeting_start_or_stop", intent: "finish" },
      { cmd: "meeting_set_paused", paused: false },
    ]);
    await page.close();
  });


  // Review rv-20261214T091902Z-04c957d8-279a #2: Finish puts Start where Stop was, so a double
  // click or a repeated key there must not start another recording.
  await run.check("a repeated Finish press on RichBrief's page never starts another recording", async () => {
    const page = await open("dark", {});
    await page.click("#nr-brief");
    await page.click("#bp-start");
    await page.locator("#bp-stop").waitFor();
    await page.waitForTimeout(1600);
    const box = await page.locator("#bp-stop").boundingBox();
    await page.mouse.dblclick(box.x + box.width / 2, box.y + box.height / 2);
    await page.locator("#bp-start").waitFor();
    await page.keyboard.press("Enter");
    await page.keyboard.press("Space");
    const presses = (await calls(page)).filter(c => c.cmd === "meeting_start_or_stop").map(c => c.intent);
    assertEqual(presses, ["start", "finish"], "one start, one finish, nothing after");
    assert(await page.evaluate(() => document.activeElement?.id !== "bp-start"), "the focus is not left on Start");
    // A Start of its own, a moment later, starts at once.
    await page.waitForTimeout(1000);
    await page.click("#bp-start");
    await page.locator("#bp-stop").waitFor();
    const after = (await calls(page)).filter(c => c.cmd === "meeting_start_or_stop").map(c => c.intent);
    assertEqual(after, ["start", "finish", "start"], "a deliberate Start one second after Finish starts");
    await page.close();
  });

  await run.check("RichBrief shows preparation, opens the delivered chat and reconnects a calendar", async () => {
    const notice = { vendor: "google", account: "calendar@example.com" };
    const page = await open("light", { calendarRecovery: [notice] });
    assertEqual(await page.locator("#nr-brief").count(), 1);
    await page.click("#nr-brief");
    await page.locator("#bp-cal button").click();
    await page.locator("#bp-cal").getByText("Finish signing in in your browser…").waitFor();
    await page.evaluate(() => window.__RICHOS_MOCK__.meetingSet({ processing: "preparing" }));
    assertEqual(await text(page, "#bp-status"), "Preparing your meeting notes…");
    assert(await page.locator("#bp-ready").isHidden(), "preparation alone does not prove delivery");
    await page.evaluate(() => {
      const mock = window.__RICHOS_MOCK__;
      const turn = mock.simulateAccountNote("other", "Here are your meeting notes.", "acme");
      mock.meetingSet({ processing: null, notesReady: { thread: "acme", turn } });
    });
    await page.click("#bp-open");
    await page.getByText("Here are your meeting notes.", { exact: true }).waitFor();
    assertEqual(await page.getAttribute("#nr-chats", "aria-current"), "page");
    await page.close();
  });

  await run.check("RichBrief is absent when meeting notes are unavailable", async () => {
    const page = await open("light", { available: false });
    assertEqual(await page.locator("#nr-brief[hidden]").count(), 1);
    await page.close();
  });

  await run.check("a saved reply restores working controls and a late resize leaves the composer clear", async () => {
    const page = await open("dark",{});
    await page.evaluate(() => {
      const thread = window.RichBriefThread();
      window.__RICHOS_MOCK__.meetingSet({recording:true,conversation:{thread,entity:"acme"}});
      const timeline = window.RichTimeline, model = timeline.createModel();
      const host = document.createElement("div");
      document.querySelector("#meeting-checks").before(host);
      const common = {threadId:thread,entityId:"acme",turnId:"saved",visibility:"ceo",createdAt:1000};
      const answer = "Select your draft. `brief-watch launch date`";
      const draw = state => {
        timeline.applySnapshot(model,{...common,items:[
          {...common,id:"saved:text:0",kind:"rich_message",slot:"stream",sequence:0,text:answer},
          {...common,id:"saved:duration",kind:"work_duration",slot:"terminal",state,startedAt:1000,activeMs:1500}
        ]});
        timeline.render(model,host,{now:3000,isExpanded:()=>true,copy:text=>{window.copied=text;}});
      };
      draw("working");
      if (host.textContent.includes("brief-watch") || host.querySelector(".rb-card")) throw Error("raw or actionable while streaming");
      draw("completed");
      if (!host.querySelector(".rb-card button")) throw Error("missing picker on reload");
      host.querySelector(".tl-rich-actions button").click();
      if (window.copied !== "Select your draft.") throw Error("copied internal control");
    });
    await page.setViewportSize({width:600,height:740});
    await page.waitForFunction(() => document.body.classList.contains("bp-narrow"));
    assert(await page.evaluate(() => document.body.classList.contains("rail-closed")),"drawer covers the meeting");
    await page.close();
  });

  await run.check("a meeting job follows its accepted turn through replay, stop and late delivery", async () => {
    const page = await open("light",{});
    await page.evaluate(() => window.RichBriefOpenThread("acme"));
    const result = await page.evaluate(() => {
      const root = document.createElement("div");
      const stopped = [];
      function reopen() {
        root.innerHTML = '<section class="tl-turn" data-turn-id="ask"><code class="tl-md-code">brief-job</code></section>';
        window.RichMeetingNotes.decorate(root);
      }
      const job = {id:"comparison",turnRef:"ledger:acme:ask",kind:"work",title:"Compare plans",state:"running",canStop:true};
      const unrelated = [
        {...job,id:"other-thread",turnRef:"ledger:other:ask"},
        {...job,id:"other-turn",turnRef:"ledger:acme:elsewhere"},
        {...job,id:"read-only",kind:"check"}
      ];
      const show = rows => window.RichMeetingNotes.jobs(root,"acme",{rows},id => stopped.push(id));
      reopen();
      show(unrelated);
      const pending = root.textContent;
      show([...unrelated,job]);
      show([...unrelated,job]);
      const running = root.textContent;
      const controls = root.querySelectorAll("button");
      controls[0].click();
      show([{...job,state:"interrupted",canStop:false}]);
      const canceled = root.textContent;
      // Rebuild the saved reply. Only the ordinary register can establish a late finish.
      reopen();
      show([{...job,state:"settled",canStop:false}]);
      return {pending,running,count:controls.length,stopped,canceled,late:root.textContent,
        canStop:!!root.querySelector("button")};
    });
    assert(result.pending.includes("confirm a job") && !result.pending.includes("Running."),"no invented acceptance");
    assert(result.running.includes("Running.") && result.count === 1,"one live control on repeated delivery");
    assertEqual(result.stopped,["comparison"],"stop targets the accepted job");
    assert(result.canceled.includes("Stopped.") && !result.canceled.includes("Running."),"cancellation replaces running");
    assert(result.late.includes("Finished.") && !result.canStop,"reopened reply uses the final register state");
    await page.close();
  });

  for (const theme of ["dark","light"]) await run.check("cancel restores the event picker, " + theme, async () => {
    const page = await open(theme,{});
    await page.setViewportSize({width:600,height:740});
    await page.evaluate(() => window.RichBriefOpenThread("acme"));
    await page.evaluate(() => {
      const bridge = window.RichBridge, invoke = bridge.invoke;
      window.selectedEvent = false;
      bridge.invoke = async (cmd,args) => {
        if (cmd === "meeting_check" && args.action === "events") return [{title:"Supplier check",
          start:Date.now()+720000,vendor:"google",account:"test",organizer:"Dana",people:["Dana"]}];
        if (cmd === "meeting_check" && args.action === "event") window.selectedEvent = true;
        return invoke(cmd,args);
      };
      const host = document.createElement("div");
      host.id = "fixture-picker";
      document.querySelector("#messages").append(host);
      const code = document.createElement("code");
      code.className = "tl-md-code";
      code.textContent = "brief-event";
      host.append(code);
      window.RichMeetingNotes.decorate(host);
    });
    const host = page.locator("#fixture-picker");
    const picker = host.getByRole("button",{name:"Choose the calendar occurrence"});
    await picker.click();
    await host.getByRole("button",{name:/Supplier check/}).click();
    await host.getByRole("button",{name:"Cancel",exact:true}).click();
    await picker.waitFor();
    assert(await picker.evaluate(b => document.activeElement === b),"cancel restores keyboard access");
    assert(!await page.evaluate(() => window.selectedEvent),"cancel never arms an event");
    await page.close();
  });

  await run.check("rejoined evidence uses elapsed coverage and recording-local quotes", async () => {
    const page = await open("light",{});
    await page.evaluate(() => window.RichBriefOpenThread("acme"));
    await page.evaluate(() => {
      const bridge = window.RichBridge, invoke = bridge.invoke;
      bridge.invoke = async (cmd,args) => cmd === "meeting_coverage" ? {
        meeting:"Review",rejoined:true,segments:[{recording:"first"},{recording:"second"}],
        fromMs:0,throughMs:103050,gaps:[[73000,79071],[79071,83000],[98000,103050]],
        matched:args.quotes.map(([stamp,words,session]) => session === "first" && stamp === "00:16" && words === "Approved.")
      } : invoke(cmd,args);
      const host = document.createElement("div");
      host.id = "joined-evidence";
      document.querySelector("#meeting-checks").before(host);
      for (const line of ['brief-live first 00:16 "Approved."','brief-live second 00:16 "Approved."','brief-coverage second id']) {
        const code = document.createElement("code");
        code.className = "tl-md-code";
        code.textContent = line;
        host.append(code);
      }
      window.RichMeetingNotes.decorate(host);
    });
    const host = page.locator("#joined-evidence");
    await host.getByText(/Elapsed across recordings/).waitFor();
    assert((await host.innerText()).includes("Missing 1:13 to 1:23, 1:38 to 1:44."),"adjacent gaps share one label and a later gap stays separate");
    assert((await host.innerText()).includes("0:00 to 1:44"),"the displayed interval includes the rounded end of the last gap");
    assertEqual(await host.locator(".rb-bar > span").count(),3,"the bar retains all measured intervals");
    assert(!(await host.innerText()).includes("only the rejoined segment"),"coverage includes the earlier segment");
    assert((await host.locator(".rb-live").first().innerText()).includes("Provisional"),"earlier citation matched");
    assert((await host.locator(".rb-live").last().innerText()).includes("Source unverified"),"wrong segment cannot borrow a match");
    await page.close();
  });

  await run.check("an open finding rechecks the occurrence before preparing a quote", async () => {
    const page = await open("light",{});
    await page.evaluate(() => window.RichBriefOpenThread("acme"));
    await page.evaluate(() => {
      const bridge = window.RichBridge, invoke = bridge.invoke;
      window.prepared = [];
      window.RichBriefPrepare = (_,text) => window.prepared.push(text);
      bridge.invoke = async (cmd,args) => {
        if (cmd === "meeting_check" && args.action === "list") return [{id:"invite",found:true}];
        if (cmd === "meeting_check" && args.action === "review") {
          if (window.inviteChanged) throw Error("This finding is no longer current. Ask directly.");
          return {summary:"Quote promised",invite:{title:"Renewal",start:Date.now()+600000,people:["dana@example.test"]},
            evidence:{source:"brief-live call 00:11",words:"I promised a quote.",meeting:"Pricing"}};
        }
        return invoke(cmd,args);
      };
      return window.RichMeetingNotes.refreshChecks(true);
    });
    await page.getByRole("button",{name:"Review finding"}).click();
    const draft = page.getByRole("button",{name:"Draft quote"});
    await draft.click();
    await page.waitForFunction(() => window.prepared.length === 1);
    await page.evaluate(() => { window.prepared = []; window.inviteChanged = true; });
    await draft.click();
    await page.getByText(/finding is no longer current/).waitFor();
    assertEqual(await page.evaluate(() => window.prepared),[],"no stale address reaches the composer");
    await page.close();
  });

  for (const theme of ["dark","light"]) await run.check("meeting evidence, selection and separate review in a narrow chat, " + theme, async () => {
    const page = await open(theme,{});
    await page.setViewportSize({width: 600,height: 740});
    await page.evaluate(() => window.RichBriefOpenThread("acme"));
    await page.evaluate(() => {
      const bridge = window.RichBridge;
      const original = bridge.invoke;
      window.testMeetingCalls = [];
      bridge.invoke = async (cmd,args) => {
        if (cmd === "meeting_passage") return {title:"Supplier terms",date:"24 November",speaker:"Speaker not identified",
          words:"We would consider it.",available:true,recording:false,approximate:true};
        if (cmd === "meeting_coverage") return {meeting:"Planning",matched:args.quotes.map(([stamp,words]) => stamp==="04:10" && words==="What about March 3?"),fromMs:0,throughMs:720000,gaps:[[60000,180000]],limited:false};
        if (cmd === "meeting_check") {
          window.testMeetingCalls.push(args);
          if (args.action === "list") return [{id:"selected",found:true}];
          if (args.action === "review") return {summary:"The date changed.",old:"March 3",new:"April 14",count:2,
            evidence:{source:"brief-live call 01:12",words:"Launch April 14"},path:"draft.md",revision:"old"};
          if (args.action === "preview") return {path:"draft.md",revision:"new",changed:true,manual:true,
            parts:["Launch ",". Unrelated event ","."],old:"March 3",new:"April 14"};
          if (args.action === "copy") {
            if (window.changedAgain || args.data.picks[1]) throw Error("The draft changed. Review the latest version before copying or saving.");
            window.copiedSelection = args.data;
            return {copied:true};
          }
          if (args.action === "saveQuote") return {saved:"quote.md"};
          if (args.action === "save") return {saved:"separate.md",copy:"Launch April 14. Unrelated event March 3."};
        }
        return original(cmd,args);
      };
      const body = document.createElement("div");
      body.id = "fixture-answer";
      document.querySelector("#meeting-checks").before(body);
      const q = {recipient:"Dana West",email:"dana@example.test",prices:"Approved v3 row 2",
        subject:"Your quote",terms:"Net 30",tax:"none",agreement:"24 November 00:07",currency:"USD",
        items:[{name:"Unit",quantity:125,unitCents:3200}],totalCents:400000};
      for (const text of ["brief-source session 3 00:01","brief-coverage session receipt",
        'brief-live session 04:10 "What about March 3?"','brief-live session 04:11 "Unmatched"',
        "brief-quote " + JSON.stringify({...q,agreement:{meeting:"Terms",date:"24 November",timestamp:"00:07"},
          prices:{file:"Approved",revision:"v3",rows:"row 2"}}),
        "brief-quote " + JSON.stringify({...q,tax:undefined}),
        "brief-quote " + JSON.stringify({...q,tax:"unknown"}),
        "brief-quote " + JSON.stringify({...q,prices:{file:"Approved",revision:"v3"}}),
        "brief-quote " + JSON.stringify({...q,totalCents:400001})]) {
        const code = document.createElement("code");
        code.className = "tl-md-code";
        code.textContent = text;
        body.append(code);
      }
      window.__RICHOS_MOCK__.meetingSet({recording:true,audioBusy:true});
      window.RichMeetingNotes.decorate(body,{});
      return window.RichMeetingNotes.refreshChecks(true);
    });
    const answer = await text(page,"#fixture-answer");
    assert(answer.includes("would consider") && answer.includes("Playback available after recording."),answer);
    assert(answer.includes("Missing 1:00 to 3:00") && answer.includes("Quote incomplete"),answer);
    const live = page.locator(".rb-live");
    await live.first().getByText("Planning · Provisional").waitFor();
    assert((await live.last().innerText()).includes("Source unverified"),"an unmatched quote stays unverified");
    assert(!(await live.first().innerText()).includes("March 3"),"quote folds away");
    await live.first().getByRole("button").click();
    assert((await live.first().innerText()).includes("What about March 3?"),"time reveals the words");
    assertEqual(await page.locator("#fixture-answer button").count(),3,"no in-call Play or inconsistent quote action");
    await page.evaluate(() => window.__RICHOS_MOCK__.meetingSet({recording:false,audioBusy:true}));
    assertEqual(await page.getByRole("button",{name:/^Play from /}).count(),0,"no playback while the recorder drains");
    await page.evaluate(() => window.__RICHOS_MOCK__.meetingSet({audioBusy:false}));
    await page.getByRole("button",{name:"Play from 00:01"}).waitFor();
    await page.getByText(/Approximate playback/).waitFor();
    const reviewQuote = page.getByRole("button",{name:"Review quote",exact:true});
    const gap = await reviewQuote.evaluate(button => {
      const label = button.parentElement.querySelector("strong");
      const range = document.createRange();
      range.selectNodeContents(label);
      const control = button.getBoundingClientRect();
      return Math.min(...Array.from(range.getClientRects(), line =>
        Math.max(control.left - line.right, control.top - line.bottom,
          line.left - control.right, line.top - control.bottom)));
    });
    assert(gap >= 5, `The quote summary and Review quote need visible spacing (gap ${gap}px)`);
    await reviewQuote.click();
    const copy = page.getByRole("button",{name:"Copy quote",exact:true});
    assert(await copy.isDisabled(),"review required");
    await page.locator(".rb-review input").check();
    assert(await copy.isEnabled(),"review enables manual handoff");
    assertEqual(await page.locator(".rb-items li").count(),1);
    assert(await page.locator(".rb-items span, .rb-total").evaluateAll(nodes =>
      nodes.length === 4 && nodes.every(n => {
        const range = document.createRange();
        range.selectNodeContents(n);
        return range.getClientRects().length === 1;
      })), "each quantity and monetary amount stays on one line in narrow Output");
    await page.getByRole("button",{name:"Save a copy",exact:true}).click();
    await page.locator(".rb-review [role=status]").filter({hasText:"quote.md"}).waitFor();
    const quote = await page.evaluate(() => window.testMeetingCalls.find(x => x.action === "saveQuote").data);
    assert(quote.mail.includes("dana@example.test") && quote.mail.includes("No tax applies.") && !quote.mail.includes("Approved"),"mail is separate from evidence");
    assertEqual(quote.sources,["Terms · 24 November · 00:07","Approved · v3 · row 2"]);
    await page.click("#op-close");
    await page.evaluate(() => document.getElementById("fixture-answer").remove());
    assert(!(await text(page,"#meeting-checks")).includes("April"),"no finding details before review");
    await page.getByRole("button",{name:"Review finding"}).click();
    await page.getByRole("button",{name:"Review 2 changes"}).click();
    await page.getByText("The draft changed. Review this version.",{exact:true}).waitFor();
    assertEqual(await page.locator(".rb-change input:checked").count(),0,"old positions cannot select dates in an edited revision");
    assert(await page.getByRole("button",{name:"Copy corrected text"}).isDisabled(),"choose the changed passages first");
    await page.locator(".rb-change input").first().check();
    await page.locator(".rb-change input").last().check();
    await page.getByRole("button",{name:"Copy corrected text"}).click();
    await page.getByText(/Review the latest version before copying/).waitFor();
    assert(!await page.evaluate(() => window.copiedSelection),"stale copy released no text");
    await page.locator(".rb-change input").last().uncheck();
    await page.getByRole("button",{name:"Copy corrected text"}).click();
    await page.getByText(/Copied[.] Paste into the original/).waitFor();
    assertEqual(await page.getByText(/Review the latest version before copying/).count(),0,"the old error cleared");
    assertEqual(await page.evaluate(() => window.copiedSelection),{id:"selected",revision:"new",picks:[true,false]});
    await page.evaluate(() => { window.changedAgain = true; });
    await page.getByRole("button",{name:"Copy corrected text"}).click();
    await page.getByText(/Review the latest version before copying/).waitFor();
    assertEqual(await page.getByText(/Copied[.] Paste into the original/).count(),0,"no paste instruction after a rejected copy");
    await page.evaluate(() => { window.changedAgain = false; });
    await page.getByRole("button",{name:"Save corrected copy"}).click();
    await page.locator(".rb-review [role=status]").filter({hasText:"separate.md"}).waitFor();
    const save = await page.evaluate(() => window.testMeetingCalls.filter(x => x.action === "save"));
    assertEqual(save.length,1);
    assertEqual(save[0].data,{id:"selected",revision:"new",picks:[true,false]});
    await page.close();
  });

  for (const [theme, width, height] of [["light", 1440, 900], ["dark", 1280, 720],
      ["light", 1280, 720], ["dark", 1440, 900]]) {
    await run.check("Your calls uses a window of rows and reads only the chosen call, " + theme + " " + width, async () => {
      const page = await open(theme, {});
      await page.setViewportSize({ width, height });
      await page.evaluate(() => {
        const bridge = window.RichBridge, invoke = bridge.invoke.bind(bridge);
        window.historyReads = [];
        bridge.invoke = async (cmd, args) => {
          if (cmd === "call_history_rendered") { window.rowsReady = args; return; }
          if (cmd === "call_history_rows") return {
            rows: Array.from({length: 1300}, (_, i) => ({
              id: String(i), title: "Review " + i, companyId: "acme", companyName: "Acme",
              startsAt: Date.UTC(2026, 11, 1 - i), endsAt: Date.UTC(2026, 11, 1 - i) + 30000,
              missing: 0, recordings: 1, ready: true
            }))
          };
          if (cmd === "call_history_notes") {
            window.historyReads.push(args);
            return "Selected call " + args.call;
          }
          return invoke(cmd, args);
        };
      });
      await page.click("#nr-brief");
      await page.waitForSelector(".cc-call");
      await page.waitForFunction(() => window.rowsReady?.rows === 1300);
      assertEqual(await page.evaluate(() => Object.keys(window.rowsReady).sort()), ["elapsedMs","rows"]);
      assertEqual(await page.textContent("#cc-calls-h span"), "1300");
      const layout = await page.evaluate(() => {
        const css = selector => getComputedStyle(document.querySelector(selector));
        const query = css("#cc-query");
        return {
          edge: query.borderTopColor, radius: query.borderRadius, input: query.height,
          size: query.fontSize, day: css(".cc-day").height, row: css(".cc-call").height,
          selected: css(".cc-filter[aria-pressed=true]").backgroundColor === css("#bp-start").backgroundColor,
          marker: css(".cc-call-st.is-ok i").width, company: css(".cc-call-co").display !== "none",
          label: document.querySelector("#bp-start").textContent.trim(),
          overflow: document.querySelector("#brief-page").scrollWidth > document.querySelector("#brief-page").clientWidth,
        };
      });
      assertEqual(layout, {
        edge: theme === "light" ? "rgb(118, 124, 141)" : "rgb(107, 126, 168)",
        radius: "10px", input: "48px", size: "17px", day: "50px", row: "70px",
        selected: true, marker: "10px", company: true, label: "Take Notes", overflow: false,
      });
      assert(await page.locator(".cc-call").count() < 40, "a year of calls stays out of the DOM");
      assertEqual(await page.evaluate(() => window.historyReads), []);
      await page.locator(".cc-call").first().focus();
      await page.keyboard.press("End");
      await page.waitForSelector('[data-index="1299"]:focus');
      const scroll = await page.locator(".cc-scroll").evaluate(el => el.scrollTop);
      assert(scroll > 0, "End reaches the oldest call");
      await page.keyboard.press("Enter");
      await page.locator(".cc-sheet .tl-prose").filter({hasText:"Selected call 1299"}).waitFor();
      assertEqual(await page.evaluate(() => window.historyReads), [{call:"1299",company:"acme"}]);
      await page.click("[data-cc-back]");
      await page.waitForSelector('[data-index="1299"]:focus');
      assertEqual(await page.locator(".cc-scroll").evaluate(el => el.scrollTop), scroll);
      await page.keyboard.press("Home");
      await page.waitForSelector('[data-index="0"]:focus');
      await page.close();
    });
  }

  await run.check("a dated passage resolves the precise rejoin, without sending a folder or opening a chat", async () => {
    const page = await open("light", {});
    await page.evaluate(() => {
      const bridge = window.RichBridge, invoke = bridge.invoke.bind(bridge);
      window.sources = [];
      window.Audio = class {
        set src(url) { this.duration = 23; this.onloadedmetadata(); }
        play() { window.seek = this.currentTime; this.onplaying(); return Promise.resolve(); }
        pause() {}
        removeAttribute() {}
        load() {}
      };
      bridge.invoke = async (cmd, a) => {
        if (cmd === "call_history_rows") {
          const first = { id: "first", title: "My title", companyId: "a",
            companyName: "Acme", startsAt: 1, endsAt: 1000, missing: 1, recordings: 2, ready: true };
          const rows = [first];
          if (window.otherFiled) rows.push({ ...first, id: "other", title: "Another call", startsAt: 2000, endsAt: 3000 });
          return { rows };
        }
        if (cmd === "call_history_notes") return "Decision `meeting-source second 3 00:10`\n\nUnrelated `meeting-source other 3 00:10`";
        if (cmd === "call_history_transcript") {
          window.sources.push(a);
          return [{session:"first", date:"June 1", startsAt:1, lines:[]},
            {session:"second", date:"June 2", startsAt:1000, available:true, lines:[
              {line:2, stamp:"00:10", speaker:"Speaker not identified", words:"Earlier."},
              {line:3, stamp:"00:10", speaker:"Speaker not identified", words:"We could consider it."}]}];
        }
        if (cmd === "call_history_play") {
          window.sources.push(a);
          return {id:"rb_clip", startMs:10500, endMs:12500};
        }
        if (cmd === "call_history_close") { window.closedId = a.id; return; }
        if (cmd === "output_preview") return {view:"audio",url:"mock"};
        if (cmd === "media_moment_playback") return;
        return invoke(cmd,a);
      };
    });
    await page.click("#nr-brief");
    await page.click(".cc-call");
    await page.waitForSelector(".cc-source");
    assertEqual(await page.textContent(".cc-sheet h2"), "My title");
    assertEqual(await page.evaluate(() => window.sources), []);
    await page.locator(".cc-source").first().click();
    await page.waitForSelector(".cc-passages p:focus");
    assert((await page.textContent(".cc-passages p:focus")).includes("We could consider it."), "same second, correct line");
    const text = await page.textContent(".cc-passages");
    assert(text.includes("June 2") && text.includes("Transcript unavailable."), "each part states date and availability");
    await page.click(".cc-passages p:focus button");
    await page.waitForFunction(() => window.seek === 10.5);
    const count = "#cc-calls-h span";
    assertEqual(await page.textContent(count), "1");
    await page.evaluate(() => {
      window.beforeRefresh = document.querySelector('[data-cc-row="first"]');
      window.otherFiled = true;
      window.__RICHOS_MOCK__.callFiled("other");
    });
    // The count proves a fresh history landed even while the transcript is open.
    await page.waitForFunction(selector => document.querySelector(selector)?.textContent === "2", count);
    assert(await page.evaluate(() => window.beforeRefresh?.isConnected &&
      window.beforeRefresh === document.querySelector('[data-cc-row="first"]')), "the original call stayed mounted");
    assertEqual(await page.evaluate(() => !!window.closedId), false);
    assert(await page.locator(".cc-passages").isVisible());
    assertEqual(await page.evaluate(() => window.sources), [{call:"first",company:"a"},
      {call:"first",company:"a",session:"second",line:3,stamp:"00:10"}]);
    await page.click(".cc-transcript");
    await page.waitForFunction(() => window.closedId === "rb_clip");
    await page.locator(".cc-source").last().click();
    assert((await page.textContent(".cc-passages")).includes("That passage is unavailable."), "no guessing at a rejoin");
    await page.close();
  });

  await run.check("notes keep source links on their own lines through Correct, Done and Undo", async () => {
    const page = await open("dark", {});
    await page.evaluate(() => {
      const bridge = window.RichBridge, invoke = bridge.invoke.bind(bridge);
      const row = {id:"test", companyId:"west", companyName:"West", title:"Review", startsAt:100, endsAt:200, ready:true, missing:0, recordings:1};
      let notes = "**Review · March 4**\n\n**Decisions:** Offer only. `meeting-source test 1 00:05`\n\n**Your actions:**\n- Send the file by March 7.\n- Read the proposal.\n\n**Other commitments:** None recorded.\n\n**Open questions:** What changes on March 8?";
      const changes = [];
      window.pageEditRefreshes = [];
      const refresh = window.RichSearch.refreshCalls;
      window.RichSearch.refreshCalls = id => { window.pageEditRefreshes.push(id); refresh(); };
      bridge.invoke = async (cmd, args) => {
        if (cmd === "call_history_rows") return {rows:[row]};
        if (cmd === "call_history_notes") return notes;
        if (cmd === "call_history_transcript") return [];
        if (cmd === "call_notes_changes") return {status:"read", changes:structuredClone(changes)};
        if (cmd === "call_notes_change") {
          const e = args.change;
          if (e.action === "undo") {
            const old = changes.find(c => c.id === e.change);
            notes = notes.replace(old.after,old.before);
            old.undoneAt = Date.now();
            window.__RICHOS_MOCK__.callNotesChanged(row.id);
            return {status:"saved",undone:true,change:old.id};
          }
          const before = e.before || e.item;
          const after = e.after || before + " (Done March 6.)";
          const id = String(changes.length+1);
          notes = notes.replace(before,after);
          window.__RICHOS_MOCK__.callNotesChanged(row.id);
          changes.push({id,before,after,lineIndex:notes.split("\n").findIndex(s=>s.includes(after)),line:notes.split("\n").find(s=>s.includes(after)),at:Date.now(),
            kind:e.action, said:e.action === "done" ? "Sent it yesterday." : null});
          return {status:"saved",change:id,before,after,kind:e.action};
        }
        return invoke(cmd,args);
      };
    });
    await page.click("#nr-brief");
    await page.click("button.cc-call");
    await page.waitForSelector(".ca-acts");
    assertEqual(await page.locator(".ca-section h4").allTextContents(),["Decisions","Your actions","Other commitments","Open questions"]);
    assertEqual(await page.locator(".ca-line").count(),5);
    assertEqual(await page.locator(".ca-line .cc-source").count(),1);
    assertEqual(await page.locator(".cc-record .cc-transcript").count(),0);
    await page.locator(".cc-record").scrollIntoViewIfNeeded();
    await page.locator(".cc-passages").waitFor();
    assertEqual(await page.getByRole("button",{name:"Done",exact:true}).count(),1);
    await page.getByRole("button",{name:"Done",exact:true}).click();
    const notice = page.locator(".ca-said");
    await notice.getByText("Closed: Send the file by March 7.").waitFor();
    await page.locator(".ca-tagline").filter({hasText:"Sent it yesterday."}).waitFor();
    await page.getByText("1 closed on your word. Undo is on the line.").waitFor();
    await page.locator(".ca-tagline button").click();
    await notice.getByText(/Reopened: Send the file/).waitFor();
    await page.locator(".ca-line").first().getByText("Correct").click();
    const field = page.getByLabel("Correct this line");
    assertEqual(await field.inputValue(),"Offer only.");
    assert(await field.evaluate(el => el.selectionStart === 0 && el.selectionEnd === el.value.length));
    await field.fill("Offer pending review.");
    await field.press("Enter");
    await page.locator(".ca-tagline").filter({hasText:"Corrected by you"}).waitFor();
    assert(await notice.evaluate(el => {
      const back = el.parentElement.querySelector("[data-cc-back]")?.getBoundingClientRect();
      const box = el.getBoundingClientRect();
      return back && (box.left >= back.right || box.top >= back.bottom);
    }), "Undo leaves the return link visible");
    await notice.getByText("Undo").click();
    await notice.getByText("Put back as it was.").waitFor();
    assertEqual(await page.locator(".ca-line .cc-source").count(),1);
    assertEqual(await page.locator(".ca-tagline").count(),0);
    assertEqual(await page.evaluate(()=>window.pageEditRefreshes),["test","test","test","test"]);
    await page.close();
  });

  await run.check("older notes keep their links and editable items even with missing or mismatched sections", async () => {
    const page = await open("light", {});
    for (const partial of [false,true]) {
      await page.evaluate(async partial => {
        const host = document.createElement("div");
        host.id = "old-record";
        const first = '<p><strong>Decisions:</strong> Agreed. <button class="cc-source">Source 02:04</button></p>';
        const other = partial ? '<p><strong>Your actions:</strong></p><ul><li>Send both</li></ul>' : '<p>Send both</p>';
        host.innerHTML = '<div class="tl-prose">' + first + other + '</div><div class="actions"></div>';
        document.body.append(host);
        const actions = host.querySelector(".actions");
        const notes = "**Decisions:** Agreed. Source 02:04\n\n**Your actions:**\n- Send by May 4.\n- Send the rest.";
        await window.RichCallActions.notes(actions, {id:"old",companyId:"west",title:"Review"}, notes);
      },partial);
      const host = page.locator("#old-record");
      assertEqual(await host.locator(".cc-source").count(),1);
      assertEqual(await host.getByRole("button",{name:"Correct",exact:true}).count(),3);
      assertEqual(await host.getByRole("button",{name:"Done",exact:true}).count(),1);
      const dated = host.locator(".ca-line").filter({hasText:"Send by May 4."});
      assertEqual(await dated.getByText("Done",{exact:true}).count(),1);
      await dated.getByText("Correct",{exact:true}).click();
      assertEqual(await host.getByLabel("Correct this line").inputValue(),"Send by May 4.");
      await host.evaluate(n=>n.remove());
    }
    await page.close();
  });

  await run.check("search separates similar invitation names without mixing companies", async () => {
    const page = await open("dark", {});
    await page.evaluate(() => {
      const bridge = window.RichBridge, invoke = bridge.invoke.bind(bridge);
      const rows = ["Lee Masters", "Lee Masterson"].map((name,i) => ({
        companyId:["a","b"][i], companyName:["East","West"][i], id:String(i), people:[name], invited:name,
        title:"Planning", startsAt:10, endsAt:20, missing:0, recordings:1, ready:true
      }));
      bridge.invoke = async (cmd,args) => {
        if (cmd === "call_history_rows") return {rows};
        if (cmd === "call_history_search") return {rows:rows.filter(r=>!args.company || args.company === r.companyId)};
        return invoke(cmd,args);
      };
    });
    await page.click("#nr-brief");
    await page.fill("#cc-query","Master");
    await page.waitForSelector(".cc-person");
    assertEqual(await page.locator(".cc-res .cc-ask").count(),0);
    assertEqual(await page.locator(".cc-person b").allTextContents(), ["Lee Masters","Lee Masterson"]);
    await page.locator(".cc-person").last().click();
    await page.waitForSelector(".cc-person");
    assertEqual(await page.locator(".cc-person b").allTextContents(), ["Lee Masterson"]);
    assertEqual(await page.inputValue("#cc-query"), "Lee Masterson");
    assertEqual(await page.locator(".cc-filter[aria-pressed=true]").textContent(),"West");
    await page.close();
  });

  await run.check("calendar and live entries stay separate from saved calls", async () => {
    const page = await open("light", {});
    await page.evaluate(() => {
      const bridge = window.RichBridge, invoke = bridge.invoke.bind(bridge);
      const at = new Date().setHours(10,0,0,0);
      const company = {companyName:"West", companyId:"west"};
      bridge.invoke = async (cmd, args) => {
        if (cmd === "call_history_rows") return {
          rows:[{...company, id:"prior", title:"Planning", startsAt:at - 60000, endsAt:at, ready:true, recordings:1, missing:0}],
          agenda:[{...company, live:true, title:"Review", startsAt:at},
            {...company, onCalendar:true, title:"Budget", startsAt:at + 3600000, invited:"Pat Lee"}]
        };
        return invoke(cmd,args);
      };
    });
    await page.click("#nr-brief");
    await page.waitForSelector(".cc-call-st.is-sched");
    assertEqual(await page.locator(".cc-call-h b").allTextContents(), ["Planning","Review","Budget"]);
    assertEqual(await page.locator(".cc-call-st").allTextContents(), ["complete","recording now","on your calendar"]);
    assertEqual(await page.locator(".cc-call-s").last().textContent(),"Pat Lee (invited)");
    assertEqual(await page.locator("button.cc-call").count(),1);
    await page.getByRole("button",{name:"Without full notes"}).click();
    assertEqual(await page.locator(".cc-call").count(),0);
    await page.close();
  });

  await run.check("an interrupted recording shows one receipt with only the material actually saved", async () => {
    for (const missing of [0, 1]) {
      const page = await open(missing ? "light" : "dark", {});
      await page.evaluate(missing => {
        const bridge = window.RichBridge, invoke = bridge.invoke.bind(bridge);
        const at = new Date().setHours(10,0,0,0);
        bridge.invoke = async (cmd,args) => {
          if (cmd === "call_history_rows") return {rows:[{id:"first",title:"Planning",companyId:"a",
            companyName:"West",startsAt:at,endsAt:at+720000,ready:false,recordings:1,missing,
            failed:true,interrupted:true,breaks:[[at+720000,null]]}]};
          if (cmd === "meeting_retry_call") return;
          return invoke(cmd,args);
        };
      },missing);
      await page.click("#nr-brief");
      await page.click(".cc-call");
      const receipt = page.locator(".cc-sheet .cc-box");
      await receipt.waitFor();
      assertEqual(await receipt.count(),1);
      assertEqual(await page.locator(".cc-sheet .cc-notes-heading").count(),0);
      assertEqual(await page.locator(".cc-sheet .cc-transcript").count(),missing ? 0 : 1);
      const text = await receipt.innerText();
      assert(text.includes("10:00:00") && text.includes("Not saved: anything after 10:12:00"),text);
      assertEqual(text.includes("Saved: audio and transcript"),!missing);
      assert(text.includes("12 minutes"),text);
      await receipt.getByRole("button",{name:"Try again"}).click();
      await receipt.getByText("Writing your notes…").waitFor();
      assert((await receipt.innerText()).includes("The recording failed at"),"the receipt remains during retry");
      await page.close();
    }
  });

  await run.check("a resumed call still identifies the recording break on its page", async () => {
    const page = await open("light", {});
    await page.evaluate(() => {
      const bridge = window.RichBridge, invoke = bridge.invoke.bind(bridge);
      const at = new Date().setHours(10,0,0,0);
      bridge.invoke = async (cmd,args) => {
        if (cmd === "call_history_rows") return {rows:[{id:"first",title:"Planning",companyId:"a",
          companyName:"West",startsAt:at,endsAt:at+600000,ready:true,recordings:2,missing:0,
          interrupted:true,breaks:[[at+61000,at+184000]]}]};
        if (cmd === "call_history_notes") return "A saved note.";
        return invoke(cmd,args);
      };
    });
    await page.click("#nr-brief");
    await page.getByRole("button",{name:"Without full notes"}).click();
    await page.waitForSelector(".cc-call .is-part");
    assert((await page.locator(".cc-call-st").innerText()).includes("partial"),"unresolved break");
    await page.click(".cc-call");
    await page.waitForSelector(".cc-sheet .cc-box.is-bad");
    const text = await page.locator(".cc-box.is-bad").innerText();
    assert(text.includes("10:01:01") && text.includes("10:03:04"),"both observed boundaries");
    await page.close();
  });

  await run.check("unrecorded calls stay out of companies and On purpose removes the invitation", async () => {
    const page = await open("dark", {});
    await page.evaluate(() => {
      const bridge = window.RichBridge, invoke = bridge.invoke.bind(bridge);
      const at = new Date().setHours(10,0,0,0);
      let tries = 0;
      const gaps = ["private","unknown","unanswered","failed"].map((gap,i) =>
        ({gap,startsAt:at+i*600000,endsAt:at+i*600000+300000}));
      Object.assign(gaps[2],{app:"Zoom",calendarTitle:"Review <draft>"});
      bridge.invoke = async (cmd,args) => {
        if (cmd === "call_history_rows") return {
          gaps:structuredClone(gaps),
          rows:[{id:"original",title:"Planning",companyId:"a",companyName:"West",startsAt:at-60000,endsAt:at,ready:true,recordings:1,missing:0}]
        };
        if (cmd === "meeting_gap_private" && args.start === gaps[2].startsAt) {
          if (++tries === 1) throw Error();
          gaps[2] = {gap:"private", startsAt:args.start,endsAt:gaps[2].endsAt};
          return;
        }
        return invoke(cmd,args);
      };
    });
    await page.click("#nr-brief");
    await page.waitForSelector(".cc-call.is-unanswered");
    await page.getByRole("button",{name:"West",exact:true}).click();
    assertEqual(await page.locator(".cc-call-h b").allTextContents(),["Planning"]);
    await page.getByRole("button",{name:"Without full notes"}).click();
    assertEqual(await page.locator(".cc-call-h b").allTextContents(),["Private","Call","Call in Zoom","Call"]);
    assertEqual(await page.locator(".cc-call-co svg").count(),0);
    for (const kind of ["private","unknown","failed"]) {
      await page.click(".cc-call.is-"+kind);
      await page.waitForSelector(".cc-sheet .cc-box");
      assertEqual(await page.locator(".cc-box button").count(),0);
      assertEqual(await page.locator(".cc-sheet .cc-record").count(),0);
      await page.click(".cc-sheet [data-cc-back]");
    }
    await page.click(".cc-call.is-unanswered");
    await page.waitForSelector(".cc-box");
    assert((await page.locator(".cc-box").textContent()).includes("Review <draft>"));
    await page.click(".cc-box button");
    await page.waitForSelector('.cc-box [role="alert"]');
    await page.click(".cc-box button");
    await page.waitForSelector(".cc-sheet h2:text-is('Private')");
    assertEqual(await page.locator(".cc-box button").count(),0);
    assertEqual(await page.locator(".cc-sheet").textContent().then(t => /Zoom|Review/.test(t)),false);
    await page.click(".cc-sheet [data-cc-back]");
    assertEqual(await page.locator(".cc-call.is-private").count(),2);
    assertEqual(await page.locator(".cc-call.is-unanswered").count(),0);
    await page.close();
  });

  await run.check("call search keeps the company, scroll, title and draft across both ways in", async () => {
    const page = await open("light", {});
    await page.evaluate(() => {
      const rows = Array.from({length:120}, (_, i) => ({
        id:"r"+i, title:"Weekly " + i, companyId:i%2 ? "b" : "a", companyName:i%2 ? "Baker" : "Able",
        startsAt:Date.UTC(2026, 11, 1 - i), endsAt:Date.UTC(2026, 11, 1 - i) + 30000,
        missing:i===0 ? 1 : 0, recordings:1, ready:true
      }));
      const bridge=window.RichBridge, invoke=bridge.invoke.bind(bridge);
      bridge.invoke=async (cmd,args) => {
        if (cmd==="call_history_rows") return {rows, unavailable:1};
        if (cmd==="call_history_notes") return "Confirmed " + args.call;
        if (cmd==="call_history_rendered") return;
        if (cmd==="call_history_search") {
          if (args.query==="broken" && !window.triedBroken) { window.triedBroken=true; return {rows:[], unavailable:1}; }
          if (args.query==="old") return new Promise(r=>{window.finishOld=()=>r({rows:[]});});
          return {incomplete:true, rows:args.query==="launch" ? rows.filter(r=>!args.company || args.company===r.companyId) : []};
        }
        return invoke(cmd,args);
      };
    });
    await page.click("#nr-brief");
    const q = page.locator("#cc-query");
    await q.evaluate(el => { window.originalQuery = el; });
    await q.pressSequentially("old");
    await page.waitForFunction(()=>!!window.finishOld);
    await q.fill("launch");
    await page.locator(".cc-filters button").filter({hasText:"Baker"}).click();
    await page.waitForFunction(()=>document.querySelector("#cc-calls-h span")?.textContent==="60");
    await page.evaluate(()=>window.finishOld());
    assert(await q.evaluate(el => el === window.originalQuery), "typing and a late search must keep the original field");
    await page.locator(".cc-call").first().focus();
    await page.keyboard.press("End");
    await page.waitForSelector('[data-cc-row="r119"]:focus');
    const scroll=await page.locator(".cc-scroll").evaluate(n=>n.scrollTop);
    await page.keyboard.press("Enter");
    await page.locator(".cc-sheet .tl-prose").filter({hasText:"Confirmed r119"}).waitFor();
    await page.click("[data-cc-back]");
    assertEqual(await q.inputValue(),"launch");
    assertEqual(await page.textContent('.cc-filters [aria-pressed="true"]'),"Baker");
    assertEqual(await page.locator(".cc-scroll").evaluate(n=>n.scrollTop),scroll);
    await q.fill("broken");
    await page.waitForSelector(".cc-search-retry");
    await page.click(".cc-search-retry");
    await page.locator(".cc-calls").getByText(/No calls match/).waitFor();
    assertEqual(await page.locator(".cc-search-retry").count(), 0);
    assertEqual(await page.getByText(/Some calls could not be read/).count(), 1);
    await page.locator(".cc-calls").getByText(/No calls match/).waitFor();
    await page.locator(".cc-search button").click();
    assertEqual(await q.inputValue(),"");
    // A stale ID, one in another company and a duplicate cannot widen
    // the prompt's selection. Typing within it keeps that selection.
    await page.evaluate(() => window.RichCallFiling.openEarlier("a", ["r2", "r119", "r2", "missing"]));
    await page.waitForSelector('[data-cc-row="r2"]');
    assertEqual(await page.textContent("#cc-calls-h span"),"1");
    await q.fill("launch");
    await page.waitForSelector('[data-cc-row="r2"]');
    assertEqual(await page.textContent("#cc-calls-h span"),"1");
    await page.evaluate(() => window.RichCallFiling.openEarlier("a", []));
    await page.getByText("No calls in this view.").waitFor();
    assertEqual(await page.textContent("#cc-calls-h span"),"0");
    await page.getByRole("button",{name:"All calls", exact:true}).click();
    assertEqual(await page.textContent("#cc-calls-h span"),"120");
    await page.click("#nr-chats");
    await page.locator("#input").fill("Keep this draft.");
    await page.evaluate(()=>window.RichSearch.open());
    await page.fill("#search-input","unmatched");
    await page.getByText("Call list incomplete.",{exact:true}).waitFor();
    assertEqual(await page.locator(".srch-call").count(),0);
    assertEqual(await page.getByText("Search calls again",{exact:true}).count(),0);
    await page.fill("#search-input","launch");
    await page.locator(".srch-call").first().waitFor();
    await page.getByText("Call list incomplete.",{exact:true}).waitFor();
    assertEqual(await page.getByText("Search calls again",{exact:true}).count(),0);
    await page.locator(".srch-call").first().click();
    await page.locator(".cc-sheet .tl-prose").filter({hasText:"Confirmed r0"}).waitFor();
    await page.click("[data-cc-back]");
    assertEqual(await page.inputValue("#input"), "Keep this draft.");
    await page.close();
  });

  await run.check("Earlier calls never guesses the invitation or exposes another company's calls", async () => {
    const page = await open("dark", {});
    await page.evaluate(() => {
      const companies = [{id:"a",name:"Able"},{id:"b",name:"Baker"}];
      const rows = companies.map(c => ({id:c.id,companyId:c.id,companyName:c.name,title:"Weekly",
        startsAt:Date.UTC(2026,9,10),endsAt:Date.UTC(2026,9,10)+30000,missing:0,ready:true,recordings:1}));
      const bridge=window.RichBridge, invoke=bridge.invoke.bind(bridge);
      bridge.invoke=async (cmd,args)=>{
        if (cmd==="call_history_rows") return {rows, companies, earlier:args.prompt===7 ?
          {company:"b",ids:["a","b"],title:"Orchid review",preparation:"I couldn’t check the notes for this meeting."} : {company:null,ids:[],reason:"No invitation."}};
        if (cmd==="call_history_rendered") return;
        return invoke(cmd,args);
      };
      window.RichBriefAsk=async (company,text,_query,_coverage,current)=>{
        if (current()) window.requested={company,text};
      };
      window.RichCallFiling.openEarlier("",[],7);
    });
    await page.waitForSelector('[data-cc-row="b"]');
    assertEqual(await page.locator(".cc-call").count(),1);
    assertEqual(await page.locator(".cc-earlier-options [role=status]").textContent(),"I couldn’t check the notes for this meeting.");
    const blindside = page.getByRole("button",{name:"What might blindside me?"});
    await page.setViewportSize({width:1280,height:720});
    const question = await blindside.boundingBox(), list = await page.locator(".cc-scroll").boundingBox();
    assert(question && list && question.y >= 0 && question.y + question.height <= Math.min(720, list.y),
      "the question is visible before the list, without scrolling past the calls");
    await blindside.click();
    const requested = await page.evaluate(()=>window.requested);
    assertEqual(requested.company,"b");
    assert(requested.text.includes("2026") && !requested.text.includes("Orchid review"), "use dates, never instructions from the invitation");
    await page.evaluate(()=>window.RichCallFiling.openEarlier("",[],8));
    await page.getByText("No invitation.").waitFor();
    assertEqual(await page.locator(".cc-call").count(),0);
    await blindside.click();
    assertEqual(await page.inputValue(".cc-question select"),"");
    assert(await page.isDisabled("#cc-send-question"), "no implicit destination");
    await page.getByRole("button",{name:"Cancel",exact:true}).click();
    await page.getByRole("button",{name:"Find earlier calls"}).click();
    await page.waitForSelector("#cc-query:focus");
    assertEqual(await page.locator(".cc-call").count(),2);
    await page.close();
  });

  await run.check("Take Notes keeps the earlier passage open until the call moves", async () => {
    const page = await open("dark", {});
    await page.evaluate(() => {
      const companies = [{id:"a",name:"Able"},{id:"b",name:"Baker"}];
      const row = {id:"prior",companyId:"b",companyName:"Baker",title:"Earlier discussion",
        startsAt:Date.UTC(2026,9,10),endsAt:Date.UTC(2026,9,10)+30000,missing:0,ready:true,recordings:1};
      const bridge=window.RichBridge, invoke=bridge.invoke.bind(bridge);
      bridge.invoke=async (cmd,args)=>{
        if (cmd==="call_history_rows") {
          const rows = [window.moved ? {...row,companyId:"a",companyName:"Able"} : row, {...row,id:"other"}];
          return {rows, companies, earlier:!args.prompt ? null : window.started ?
            {expired:true,company:null,ids:[],reason:"Expired"} : {company:"b",ids:["prior"]}};
        }
        if (cmd==="call_history_notes") return "Confirmed offer";
        if (cmd==="call_history_rendered") return;
        return invoke(cmd,args);
      };
      window.RichCallFiling.openEarlier("",[],9);
    });
    await page.click('[data-cc-row="prior"]');
    const note = page.locator(".cc-sheet .tl-prose").filter({hasText:"Confirmed offer"});
    await note.waitFor();
    await page.evaluate(()=>{
      window.started=true;
      window.__RICHOS_MOCK__.meetingSet({recording:true,startedAt:Date.now()});
    });
    await page.locator(".cc-earlier-options").waitFor({state:"detached"});
    assert(await note.isVisible(),"recording closed the passage");
    await page.click("[data-cc-back]");
    assertEqual(await page.textContent("#cc-calls-h span"), "1");
    assertEqual(await page.locator('.cc-filters [aria-pressed="true"]').textContent(),"Baker");
    await page.click('[data-cc-row="prior"]');
    await note.waitFor();
    await page.evaluate(()=>{
      window.moved=true;
      window.__RICHOS_MOCK__.callFiled("prior");
    });
    await page.locator(".cc-sheet").waitFor({state:"hidden"});
    assertEqual(await page.locator(".cc-call").count(),0);
    await page.close();
  });

  await run.check("Taking notes on a first meeting keeps the reason and a way to find calls", async () => {
    const page = await open("light", {});
    await page.evaluate(() => {
      const bridge=window.RichBridge, invoke=bridge.invoke.bind(bridge);
      bridge.invoke=async (cmd,args)=>{
        if (cmd==="call_history_rows") return {
          companies:[{id:"a",name:"Able"},{id:"b",name:"Baker"}],
          rows:["a","b"].map(id=>({id,companyId:id,title:"Other",startsAt:10,endsAt:20,ready:true,recordings:1})),
          earlier:window.started ? {expired:true,company:null,ids:[],reason:"Changed"} :
            {company:"b",ids:[],reason:"No reliable match."}};
        if (cmd==="call_history_rendered") return;
        return invoke(cmd,args);
      };
      window.RichCallFiling.openEarlier("",[],7);
    });
    const question=page.getByRole("button",{name:"What might blindside me?"});
    await question.waitFor();
    await page.evaluate(()=>{
      window.started=true;
      window.__RICHOS_MOCK__.meetingSet({recording:true,startedAt:Date.now()});
    });
    await question.waitFor({state:"detached"});
    await page.evaluate(()=>window.RichCallFiling.loadHistory());
    assertEqual(await page.locator(".cc-call").count(),0);
    assertEqual(await page.locator(".cc-earlier-options [role=status]").textContent(),"No reliable match.");
    await page.getByRole("button",{name:"Find earlier calls"}).click();
    await page.waitForSelector("#cc-query:focus");
    assertEqual(await page.locator(".cc-call").count(),1);
    assertEqual(await page.locator(".cc-call").getAttribute("data-cc-row"),"b");
    assertEqual(await page.locator(".cc-earlier-options").count(),0);
    await page.close();
  });

  await run.check("a quiet count waits on the shelf with no names until explicitly opened",async () => {
    const page = await open("dark",{});
    await page.evaluate(() => {
      const bridge = window.RichBridge, invoke=bridge.invoke.bind(bridge);
      bridge.invoke=async (cmd,args) => {
        if(cmd==="meeting_show_count") {window.openedCount=true;return;}
        return invoke(cmd,args);
      };
      window.__RICHOS_MOCK__.meetingSet({unansweredCount:2});
    });
    const row=page.locator("#rail-nav .cc-needs-row button").filter({hasText:"2 calls today have no notes."});
    await row.waitFor();
    await row.click();
    assert(await page.evaluate(()=>window.openedCount));
    await page.evaluate(()=>window.__RICHOS_MOCK__.meetingSet({recording:true,unansweredCount:0}));
    await row.waitFor({state:"detached"});
    await page.close();
  });

  await run.check("Retry stays on the saved call with or without a conversation", async () => {
    for (const companyId of [null, "co"]) {
      const page = await open("dark", {});
      await page.evaluate(companyId => {
        const bridge = window.RichBridge, invoke = bridge.invoke.bind(bridge);
        window.retries = [];
        const at = Date.now()-60000;
        bridge.invoke = async (cmd,args) => {
          if (cmd === "call_history_rows") return {
            rows:[{id:"one",title:"Workshop",startsAt:at,endsAt:at+1000,companyId,recordings:1,missing:0,failed:true}]
          };
          if (cmd === "call_history_notes") return null;
          if (cmd === "meeting_retry_call") {
            window.retries.push(args);
            if (window.retries.length === 1) throw Error();
            return;
          }
          return invoke(cmd,args);
        };
      },companyId);
      await page.click("#nr-brief");
      await page.click(".cc-call");
      const request = page.locator(".cc-sheet .cc-box.is-bad button");
      await request.click();
      await page.getByText(/Could not restart these notes/).waitFor();
      await request.click();
      await page.locator(".cc-sheet .cc-box.is-bad").getByText(/Writing your notes/).waitFor();
      const attempt = {call:"one",company:companyId};
      assertEqual(await page.evaluate(()=>window.retries),[attempt,attempt]);
      assertEqual(await request.count(),0);
      await page.close();
    }
  });


  await run.check("the daily briefing stays behind one shelf item and names each company separately", async () => {
    const page = await open("dark",{});
    await page.evaluate(() => {
      const bridge = window.RichBridge, invoke = bridge.invoke.bind(bridge);
      const briefing = ["A","B","C"].map((company,i)=>({company,at:Date.UTC(2026,7,2,13+i),title:"Meeting "+i,
        line:"Earlier note "+i,points:[{id:"r"+i,companyId:company,at:Date.UTC(2026,7,1),title:"Original "+i}]}));
      let shown = true;
      bridge.invoke = async (cmd,args) => {
        if (cmd!=="meeting_notice") return invoke(cmd,args);
        if (!shown) return null;
        if (!args.key) return {key:"day-1"};
        if (args.dismiss) {shown=false;return {dismissed:true};}
        return {key:"day-1",briefing};
      };
      window.__RICHOS_MOCK__.raiseNotice();
    });
    const route=page.locator("#rail-nav .cc-needs-row button").filter({hasText:"From Rich today"});
    await route.waitFor();
    assert(!(await page.innerText("body")).includes("Earlier note"));
    await route.click();
    const entries=page.locator(".cc-brief-i");
    await entries.first().waitFor();
    assertEqual(await entries.count(),3);
    for (let i=0;i<3;i++) {
      const text=await entries.nth(i).innerText();
      assert(text.startsWith("ABC"[i]+" · ") && text.includes("Earlier note "+i) && text.includes("Original "+i),text);
    }
    await page.locator(".cc-brief").getByText("Got it").click();
    await route.waitFor({state:"detached"});
    await page.close();
  });

  await run.check("a decision opens from Needs you over a previous search without taking the memo", async () => {
    const page = await open("light",{});
    await page.evaluate(() => {
      const bridge = window.RichBridge, invoke = bridge.invoke.bind(bridge);
      let raised = false;
      const rows = [2,1].map(i => ({id:"c"+i, title:"Change "+i, companyId:"acme",companyName:"Acme",
        startsAt:Date.UTC(2026,5,i),endsAt:Date.UTC(2026,5,i)+30000,recordings:1,ready:true}));
      window.raiseChange = () => {raised = true; window.__RICHOS_MOCK__.raiseNotice();};
      bridge.invoke = async (cmd,args) => {
        if (cmd==="meeting_notice") {
          if (!raised) return null;
          if (!args.key) return {key:"pair"};
          if (args.dismiss) {raised=false; return {dismissed:true};}
          return {key:"pair",points:rows.map((row,i)=>({...row,at:row.startsAt,words:i?"Prior schedule":"Changed schedule",
            passage:{line:1,stamp:"00:03",session:row.id}}))};
        }
        if (cmd==="call_history_rows") return {rows,companies:[{id:"acme",name:"Acme"}]};
        if (cmd==="call_history_search") return {rows:[]};
        if (cmd==="call_history_notes") return "Call";
        if (cmd==="call_history_transcript") return [{session:args.call,lines:[{line:1,stamp:"00:03",words:"Actual wording"}]}];
        return invoke(cmd,args);
      };
    });
    await page.click("#nr-brief");
    await page.fill("#cc-query","Unrelated");
    await page.getByText(/No calls match/).waitFor();
    await page.evaluate(()=>window.RichNavRail.showPage("chats"));
    await page.fill("#input","Pricing memo");
    await page.evaluate(()=>window.raiseChange());
    const route = page.locator("#rail-nav .cc-needs-row button").filter({hasText:"From Rich today"});
    await route.waitFor();
    assert(await page.evaluate(()=>document.activeElement.id==="input"));
    assertEqual(await page.inputValue("#input"),"Pricing memo");
    assert(!(await page.innerText("body")).includes("Changed schedule"));
    await route.click();
    await page.locator(".cc-brief").waitFor();
    const note=await page.innerText(".cc-brief");
    assert(note.includes("Changed schedule") && note.indexOf("Changed schedule")<note.indexOf("Prior schedule"), note);
    await page.locator(".cc-brief-src").first().click();
    await page.locator(".cc-sheet").getByText("Actual wording").waitFor();
    await page.locator(".cc-sheet .cc-back").click();
    await page.locator(".cc-brief").getByText("Got it").click();
    await route.waitFor({state:"detached"});
    assertEqual(await page.inputValue("#cc-query"),"Unrelated");
    await page.evaluate(()=>window.RichNavRail.showPage("chats"));
    assertEqual(await page.inputValue("#input"),"Pricing memo");
    await page.close();
  });

  await run.check("Ask Rich fixes the company before sending, including for an empty search", async () => {
    const page = await open("light", {});
    await page.evaluate(() => {
      const companies=[{id:"northwind", name:"Northwind Traders"},{id:"lumen",name:"Lumen Labs"}];
      const rows = Array.from({length:5}, (_,i)=>({
        id:"r"+i, companyId:i<3?"lumen":"northwind",companyName:i<3?"Lumen Labs":"Northwind Traders",
        title:"Weekly",startsAt:Date.UTC(2026,9,10-i), endsAt:Date.UTC(2026,9,10-i)+30000,
        missing:i===1?1:0, ready:true, recordings:1
      }));
      const bridge=window.RichBridge, invoke=bridge.invoke.bind(bridge);
      window.sentQuestions=[];
      bridge.invoke=async (cmd,args)=>{
        if (cmd==="call_history_rows") return {companies,rows,gaps:[
          {gap:"private",startsAt:Date.UTC(2026,9,9,11),calendarTitle:"Not for a chat"},
          {gap:"unknown",startsAt:Date.UTC(2026,9,9,12)},
          {gap:"unanswered",startsAt:Date.UTC(2026,9,9,13),calendarTitle:"Another company"},
          {gap:"failed",startsAt:Date.UTC(2026,9,9,14)},
          {gap:"private",startsAt:Date.UTC(2026,8,1)}
        ]};
        if (cmd==="call_history_search") return {rows:[]};
        if (cmd==="call_history_rendered") return;
        if (cmd==="send_message") {
          window.sentQuestions.push(args);
          await new Promise(r=>window.acceptQuestion=r);
          return;
        }
        return invoke(cmd,args);
      };
    });
    await page.locator("#input").fill("Draft for Northwind");
    await page.click("#nr-brief");
    await page.fill("#cc-query","Unmatched");
    await page.getByText(/No calls match/).waitFor();
    await page.click(".cc-ask");
    assertEqual(await page.locator(".cc-question select").inputValue(),"");
    assert(await page.locator(".cc-question [type=submit]").isDisabled());
    await page.locator(".cc-question").getByText("Cancel").click();
    await page.locator(".cc-filters button").filter({hasText:"Lumen Labs"}).click();
    await page.getByText(/No calls match/).waitFor();
    await page.click(".cc-ask");
    assertEqual(await page.locator(".cc-question select").inputValue(),"lumen");
    assert(await page.locator(".cc-question select").isDisabled());
    await page.fill(".cc-question input","Did we agree?");
    await page.evaluate(() => {
      window.blurCount = 0;
      document.querySelector(".cc-question input").addEventListener("blur", () => window.blurCount++);
    });
    await page.evaluate(() => window.RichCallFiling.loadHistory());
    assertEqual(await page.inputValue(".cc-question input"),"Did we agree?");
    assertEqual(await page.evaluate(() => window.blurCount),0);
    assertEqual(await page.locator(".cc-ask").count(),1);
    await page.click(".cc-question [type=submit]");
    await page.waitForFunction(()=>window.sentQuestions.length);
    assertEqual(await page.evaluate(()=>window.sentQuestions[0].text),"Did we agree?");
    assertEqual(await page.evaluate(()=>window.RichBriefCompany(window.sentQuestions[0].threadId)),"Lumen Labs");
    await page.waitForSelector(".cc-pending .tl-duration-label");
    assertEqual(await page.locator(".cc-pending .tl-duration-label").textContent(),"Searching Lumen Labs’s calls");
    assertEqual(await page.locator(".cc-coverage").count(),0);
    const counted = await page.evaluate(()=>currentCallQuestion().coverage.full);
    assert(counted.includes("2 available · 0 partial or flagged · 1 missing"));
    assert(counted.includes("actually searched unknown"));
    assert(counted.includes("company unknown: 1 private, 1 reason unknown, 1 prompt unanswered, 1 recording failed"), counted);
    assert(!/Not for a chat|Another company|Oct 9|11:00/.test(counted), counted);
    await page.evaluate(() => window.__RICHOS_MOCK__.meetingSet({recording:true,audioBusy:true}));
    await page.waitForFunction(()=>!document.querySelector(".cc-pending .tl-duration-label")?.textContent.includes("Lumen Labs"));
    await page.evaluate(() => window.__RICHOS_MOCK__.meetingSet({recording:false,audioBusy:false}));
    await page.evaluate(()=> {
      const q = currentCallQuestion();
      q.started=Date.now()-20001;
      renderWaitBand();
    });
    await page.waitForSelector(".cc-open-related");
    const where = await page.evaluate(() => {
      const q = currentCallQuestion();
      const host = document.createElement("div");
      host.innerHTML = ["first", "later"].map(id => '<section class="tl-turn" data-turn-id="' + id + '"><article class="tl-rich"><div class="tl-prose"><div class="rb-dated"><details class="rb-more"></details></div></div></article></section>').join("");
      document.querySelector("#messages").append(host);
      q.answered = true;
      q.turn = "first";
      paintCallCoverage();
      paintCallCoverage();
      const line = host.querySelector(".cc-coverage");
      const result = [host.querySelectorAll(".cc-coverage").length, line.closest(".tl-turn").dataset.turnId,
        line.nextElementSibling.className, line.textContent];
      host.remove();
      delete q.answered;
      delete q.turn;
      return result;
    });
    assertEqual(where, [1,"first","rb-more",counted]);
    await page.click(".cc-open-related");
    await page.waitForSelector('.cc-filters [aria-pressed="true"]');
    assertEqual(await page.textContent('.cc-filters [aria-pressed="true"]'),"Lumen Labs");
    assertEqual(await page.inputValue("#cc-query"),"Unmatched");
    await page.click("#nr-chats");
    await openThread(page,"acme");
    assertEqual(await page.inputValue("#input"),"Draft for Northwind");
    await page.evaluate(()=>window.acceptQuestion());
    assertEqual(await page.locator(".cc-coverage").count(),0);
    assertEqual(await page.evaluate(()=>window.sentQuestions.length),1);
    await page.close();
  });

  await run.check("a filing question keeps focus through a slow list, a missing row and a retry", async () => {
    const page = await open("dark", {});
    await page.evaluate(async () => {
      const bridge = window.RichBridge, invoke = bridge.invoke.bind(bridge);
      const held = {id:"saved", startsAt:1, title:"Review", state:"held", question:{question:{
        id:"q1", state:"open", text:"Which company?", options:[{id:"a",label:"Example"}], revision:1
      }}};
      bridge.invoke = async (cmd, args) => {
        if (cmd === "call_filing_state") return {multi:true, calls:[held], companies:[{id:"a", name:"Example"}]};
        if (cmd === "call_history_rows") return new Promise((resolve,reject) => {
          window.readList = result => result ? resolve(result) : reject(Error());
        });
        if (cmd === "call_history_notes") return "Verified note";
        return invoke(cmd,args);
      };
      await window.RichCallFiling.refresh();
      window.RichCallFiling.openQuestion();
    });
    const focus = ".cc-sheet .question-card button:focus";
    await page.waitForSelector(focus);
    await page.evaluate(() => { window.firstOption = document.activeElement; window.readList(null); });
    await page.waitForSelector(".cc-sheet [data-cc-read]");
    assert(await page.evaluate(() => window.firstOption === document.activeElement), "option kept after a failed read");
    await page.evaluate(() => { window.RichCallFiling.loadHistory(); window.readList({rows:[]}); });
    await page.waitForSelector(".cc-empty", { state: "attached" });
    assert(await page.evaluate(() => window.firstOption === document.activeElement), "option kept after an empty list");
    await page.evaluate(() => {
      window.RichCallFiling.loadHistory();
      window.readList({rows:[{id:"saved",companyId:null,startsAt:1,endsAt:100,title:"Review",filed:true,ready:true}]});
    });
    await page.locator(".cc-sheet .tl-prose").filter({hasText:"Verified note"}).waitFor();
    assert(await page.evaluate(() => window.firstOption === document.activeElement), "option kept after a successful read");
    await page.close();
  });

  await run.check("The review and receipt name the actual Outlook or local Apple calendar", async () => {
    for (const mode of ["microsoft","apple","invitation"]) {
      const invitation = mode === "invitation";
      const vendor = invitation ? "apple" : mode;
      const apple = vendor === "apple";
      const account = apple ? "iCloud · Work" : "owner@example.org";
      const page = await open("light",{calendarAccounts:[account],calendarCanEdit:true,calendarManaged:true,calendarVendor:vendor});
      await page.evaluate(({vendor,account,invitation})=>{
        const bridge = window.RichBridge, invoke = bridge.invoke.bind(bridge);
        const event = {title:"Planning",start:"2026-12-18T09:00:00Z",end:"2026-12-18T09:30:00Z"};
        const proposal = {vendor,account,event,guests:vendor==="apple" ? [] : ["guest@example.org"],action:"create"};
        if (vendor === "microsoft") {
          event.location = "https://meet.richos.ceo/alex/tg5b4-7kf9mx";
          proposal.joining = "Open the RichMeet link to join the video call in your browser.";
        }
        if (invitation) proposal.inviteInCalendar = ["guest@example.org"];
        bridge.invoke = async (cmd,args) => cmd !== "meeting_calendar_review" ? invoke(cmd,args) :
          {proposal,revision:"current",stage:args.action === "approve" ? "ready" : "review",
            guestStatus:invitation ? {listed:[],hasGuests:false} : null};
        const answer = document.createElement("div");
        answer.id = "provider-review";
        document.querySelector("#meeting-checks").before(answer);
        window.RichTimeline.renderMarkdownInto(answer,"`brief-calendar " + "7".repeat(64) + "`");
        window.RichMeetingNotes.decorate(answer);
      },{vendor,account,invitation});
      const row = page.locator("#provider-review");
      await row.getByText(apple ? "Work (iCloud)" : "main Outlook calendar of owner@example.org",{exact:false}).waitFor();
      if (invitation) assert((await row.innerText()).includes("connect Google or Microsoft directly"),"Show where guest invitations are supported");
      else assert(!(await row.innerText()).includes("Google"),"The notification must name the selected provider");
      if (!apple) {
        const after = await row.locator(".is-now").innerText();
        assert(after.includes("join the video call in your browser."));
        assert(after.indexOf("Planning") >= 0 && after.indexOf("Planning") < after.indexOf("https://"));
        const parts = row.locator(".is-now .rb-address-part");
        assertEqual(await parts.allTextContents(),["https://meet.richos.ceo/","alex/","tg5b4-7kf9mx"]);
        assert(await parts.evaluateAll(nodes=>nodes.every(node=>{
          const range = document.createRange();
          range.selectNodeContents(node);
          return range.getClientRects().length === 1 && node.scrollWidth <= node.clientWidth + 1;
        })),"each part of a RichMeet link fits without splitting a word");
        assert((await row.locator(".is-now").textContent()).includes("https://meet.richos.ceo/alex/tg5b4-7kf9mx"));
      }
      if (invitation) assert((await row.innerText()).includes("without guests"));
      await row.getByRole("button",{name:invitation ? "Create, then open in Calendar" : "Create event",exact:true}).click();
      if (invitation) await row.getByRole("button",{name:"Open in Calendar to invite guest@example.org"}).waitFor();
      await row.locator(".rb-state").filter({hasText:apple ? "Saved on this Mac" : "Done in Outlook."}).waitFor();
      assert(!(await row.innerText()).includes("Google"));
      await page.close();
    }
  });

  await run.check("Apple receipts recheck the saved appointment on return without repeating a write", async () => {
    const page = await open("dark",{calendarVendor:"apple",calendarAccounts:["iCloud · Work"]});
    await page.evaluate(() => {
      const bridge = window.RichBridge, invoke = bridge.invoke.bind(bridge);
      const event = {title:"Planning",start:"2026-12-18T09:00:00Z",end:"2026-12-18T09:30:00Z"};
      const proposal = {vendor:"apple",account:"iCloud · Work",event,guests:[],action:"create",
        inviteInCalendar:["dana@example.org","lee@example.org"]};
      window.reads = [];
      window.listed = ["dana@example.org"];
      bridge.invoke = async (cmd,args) => {
        if (cmd !== "meeting_calendar_review") return invoke(cmd,args);
        window.reads.push(args.action);
        if (window.pauseRead && args.action === "show") {
          window.pauseRead = false;
          await new Promise(resolve=>{window.releaseRead = resolve;});
          return {proposal,revision:"current",stage:"ready",guestStatus:{listed:[],hasGuests:false}};
        }
        return {proposal,revision:"current",stage:"ready",
          guestStatus:window.listed && {listed:window.listed,hasGuests:!!window.listed.length}};
      };
      const answer = document.createElement("div");
      answer.id = "guest-receipt";
      document.querySelector("#meeting-checks").before(answer);
      window.RichTimeline.renderMarkdownInto(answer,"`brief-calendar " + "8".repeat(64) + "`");
      window.RichMeetingNotes.decorate(answer);
    });
    const row = page.locator("#guest-receipt");
    const update = listed => page.evaluate(value => {
      window.listed = value;
      window.dispatchEvent(new Event("focus"));
    },listed);
    await row.getByRole("button",{name:"Open in Calendar to invite lee@example.org",exact:true}).waitFor();
    assert((await row.innerText()).includes("Calendar shows dana@example.org as a guest"));
    assert(!(await row.innerText()).includes("without guests"));
    // With no read access the CEO can still open the saved item. Keep the
    // last missing person, without asserting anything about the current list.
    await update(null);
    const check = row.getByRole("button",{name:"Open in Calendar to check lee@example.org",exact:true});
    await check.waitFor();
    assert((await row.innerText()).includes("I can’t check the guest list in Calendar."));
    assert(!/invited yet|without|Calendar shows/.test(await row.innerText()));
    assert((await page.evaluate(()=>window.reads)).every(action=>action==="show"));
    await check.click();
    await page.waitForFunction(()=>window.reads.includes("calendar"));
    await update(["dana@example.org","lee@example.org"]);
    await row.locator(".rb-state.is-closed").filter({hasText:"as guests and sends the invitations when it syncs to iCloud."}).waitFor();
    assertEqual(await row.locator("button").count(),0);
    assert(!/without|received|invited yet/.test(await row.innerText()));
    await update(null);
    await row.getByText("I can’t check the guest list in Calendar.",{exact:false}).waitFor();
    assert(!/as guests|invited yet/.test(await row.innerText()));
    await update([]);
    await row.getByRole("button",{name:"Open in Calendar to invite dana@example.org, lee@example.org"}).waitFor();
    // A click that also activates RichOS must win over a slow focus read.
    await page.evaluate(()=>{window.reads=[]; window.pauseRead=true;});
    await update(["dana@example.org"]);
    await page.waitForFunction(()=>!!window.releaseRead);
    await row.getByRole("button",{name:"Open in Calendar to invite dana@example.org, lee@example.org"}).click();
    await page.waitForFunction(()=>window.reads.includes("calendar"));
    await page.evaluate(async ()=>{window.releaseRead(); await new Promise(requestAnimationFrame);});
    assertEqual(await page.evaluate(()=>window.reads),["show","calendar"]);
    await row.getByRole("button",{name:"Open in Calendar to invite lee@example.org",exact:true}).waitFor();
    await page.close();
  });

  await run.check("only an explicit current Calendar approval can change an event", async () => {
    const page = await open("light", {calendarAccounts:["owner@example.org"],calendarCanEdit:true,calendarManaged:true});
    await page.evaluate(() => {
      const bridge = window.RichBridge, invoke = bridge.invoke.bind(bridge);
      const before = {title:"Planning <draft>",start:"2026-12-18T09:00:00Z",end:"2026-12-18T09:30:00Z",location:"Room A"};
      const event = {...before,start:"2026-12-18T10:00:00Z",end:"2026-12-18T10:30:00Z"};
      const proposal = {account:"owner@example.org",before,event,guests:["guest@example.org"],action:"edit"};
      window.approvals = [];
      bridge.invoke = async (cmd,args) => {
        if (cmd !== "meeting_calendar_review") return invoke(cmd,args);
        window.approvals.push([args.action,args.revision]);
        if (window.joint) {
          const call = {...before,location:"https://meet.richos.ceo/alex/tg5b4-7kf9mx"};
          const after = proposal.action === "cancel" ? call :
            {...event,title:"Packaging review",location:call.location};
          return {proposal:{...proposal,before:call,event:after,richmeet:{link:call.location}},
            revision:"joint",stage:args.action === "show" ? "review" :
              args.action === "decline" ? "declined" : window.joint};
        }
        if (args.action === "decline") return {proposal,stage:"declined"};
        if (args.action === "approve" && args.revision === "old") {
          return {proposal:{...proposal,before:{...before,location:"Room B"},event:{...event,location:"Room B"}},stage:"stale",revision:"new"};
        }
        return {proposal,revision:"old",stage:args.action === "show" ? "review" : "ready"};
      };
      const answer = document.createElement("div");
      answer.id = "event-answer";
      document.querySelector("#meeting-checks").before(answer);
      window.calendarFixture = (control,action) => {
        proposal.action = action;
        const note = window.joint && action === "cancel" ? "If you cancel, tell your guest." : "";
        const source = (note ? note + "\n\n" : "") + "`brief-calendar " + control + "`";
        if (window.RichMeetingNotes.copyText(source) !== note) throw Error("calendar control exposed");
        answer.replaceChildren();
        window.RichTimeline.renderMarkdownInto(answer,source);
        window.RichMeetingNotes.decorate(answer);
      };
      window.calendarFixture("a".repeat(64),"edit");
    });
    const row = page.locator("#event-answer");
    for (const theme of ["dark","light"]) {
      await page.evaluate(t=>document.documentElement.setAttribute("data-theme",t),theme);
      assert(await row.locator(".desk-btn--primary").evaluate(b=>{
        const ref = document.createElement("span");
        ref.style.backgroundColor = "var(--gold)";
        ref.style.color = "var(--on-gold)";
        b.parentElement.append(ref);
        const style = getComputedStyle(b), expected = getComputedStyle(ref);
        const matches = style.backgroundColor === expected.backgroundColor && style.color === expected.color &&
          style.backgroundColor !== getComputedStyle(b.nextElementSibling).backgroundColor;
        ref.remove();
        return matches;
      }),theme + " approval uses the primary action colors");
    }
    await row.getByText("Move event",{exact:true}).evaluate(b=>b.click());
    assertEqual(await page.evaluate(()=>window.approvals),[["show",null]]);
    assert((await row.innerText()).includes("Planning <draft>"),"title is plain text");
    await row.getByText("Move event",{exact:true}).click();
    await row.getByText("Room B",{exact:false}).first().waitFor();
    await row.getByText("Move event",{exact:true}).click();
    await row.getByText("Done on Google Calendar.",{exact:false}).waitFor();
    assertEqual(await page.evaluate(()=>window.approvals),[["show",null],["approve","old"],["approve","new"]]);
    for (const [action,no] of [["create","Don’t create"],["cancel","Keep event"]]) {
      await page.evaluate(a=>window.calendarFixture("b".repeat(64),a),action);
      await row.getByText(no,{exact:true}).click();
      await row.getByText("Nothing changed.",{exact:true}).waitFor();
      assertEqual(await row.locator("button").count(),0);
    }
    const joint = async (result,action="cancel") => {
      await page.evaluate(([stage,kind])=>{
        window.joint = stage;
        window.approvals = [];
        window.calendarFixture("c".repeat(64),kind);
      },[result,action]);
      await row.getByText(action === "cancel" ? /This cancels the RichMeet call/ : /This changes both/).waitFor();
      assertEqual(await page.evaluate(()=>window.approvals),[["show",null]]);
    };
    for (const [kind,no] of [["cancel","Keep event"],["edit","Don’t change"]]) {
      await joint("ready",kind);
      await row.getByRole("button",{name:no}).click();
      await row.getByText("The RichMeet call and calendar event are unchanged.").waitFor();
      assertEqual(await row.locator(".rb-l1").innerText(),kind === "cancel" ?
        "You kept the event. No need to send a cancellation." : "Nothing changed.");
      if (kind === "cancel") assertEqual(await row.locator(".tl-md-p").first().innerText(),"If you cancel, tell your guest.");
      assertEqual(await page.evaluate(()=>window.approvals),[["show",null],["decline","joint"]]);
      assertEqual(await row.locator(".is-now").count(),0);
    }
    for (const [stage,detail,kind="cancel"] of [
      ["ready","The RichMeet call is canceled."],
      ["call-unconfirmed","I left the calendar event alone."],
      ["call-running","The RichMeet call is still in progress."],
      ["calendar-failed","The calendar change failed."],
      ["calendar-unconfirmed","I couldn’t confirm the calendar change."],
      ["uncertain","Check the RichMeet call and Google Calendar"],
      ["rename-only","Renamed the RichMeet call to Packaging review.","edit"],
      ["call-conflict","Review the opening first.","edit"],
      ["ready","The RichMeet call is updated.","edit"]
    ]) {
      await joint(stage,kind);
      await row.getByRole("button",{name:kind === "cancel" ? "Cancel event" : "Save changes"}).click();
      await row.getByText(detail,{exact:false}).first().waitFor();
      assertEqual(await page.evaluate(()=>window.approvals),[["show",null],["approve","joint"]]);
      assertEqual(await row.locator("button").count(),0);
      if (stage !== "ready") {
        assert(!(await row.innerText()).includes("Nothing changed."),"a partial write must not look like a refusal");
        assertEqual(await row.locator(".is-now").count(),0);
      }
    }
    await page.evaluate(()=>{window.joint=null; window.calendarFixture("read-only");});
    await row.getByText("Open RichBrief settings",{exact:true}).click();
    await page.locator("#bp-calendar-access").waitFor();
    await page.close();
  });

  await run.check("the saved calendar receipt keeps the new time and hides a RichMeet link used as a location", async () => {
    const page = await open("light",{calendarAccounts:["owner@example.test"],calendarCanEdit:true});
    const receipts = await page.evaluate(async () => {
      const bridge = window.RichBridge, invoke = bridge.invoke.bind(bridge);
      const before = {title:"Old name",start:"2026-12-18T09:00:00Z",end:"2026-12-18T09:30:00Z"};
      const moved = {...before,start:"2026-12-18T10:00:00Z",end:"2026-12-18T10:30:00Z"};
      const receipts = [];
      for (const event of [moved,{...moved,title:"New name",location:"https://meet.richos.ceo/alex/qqqqq-wwwww"},
          {...moved,title:"New name",location:"Room B"},{...before,title:"New name",location:"Room B"}]) {
        bridge.invoke = async (cmd,args) => cmd !== "meeting_calendar_review" ? invoke(cmd,args) :
          {stage:"ready",proposal:{before,event,action:"edit",account:"owner@example.test",guests:[]}};
        const answer = document.createElement("div");
        document.querySelector("#meeting-checks").before(answer);
        window.RichTimeline.renderMarkdownInto(answer,"`brief-calendar " + String(receipts.length).repeat(64) + "`");
        window.RichMeetingNotes.decorate(answer);
        await new Promise(requestAnimationFrame);
        receipts.push(answer.querySelector(".rb-l1").innerText);
        answer.remove();
      }
      return receipts;
    });
    const when = receipts[0].split(" is now ")[1].slice(0,-1);
    assert(when.includes(":"),"pure move includes time");
    assertEqual(receipts[1],"Saved. New name is now " + when + ".");
    assertEqual(receipts[2],"Saved. New name is now " + when + ", in Room B.");
    assertEqual(receipts[3],"Saved. The event is now New name, in Room B.");
    await page.close();
  });

  await run.check("only a successful calendar connection returns to the requesting chat, once", async () => {
    for (const mode of ["connected","cancel","denied","leave","changed","settings"]) {
      const page = await open("light",{});
      await page.evaluate(() => {
        const bridge = window.RichBridge, invoke = bridge.invoke.bind(bridge);
        window.connectTurns = [];
        bridge.invoke = async (cmd,args) => {
          if (cmd === "send_message") { window.connectTurns.push(args); return []; }
          return invoke(cmd,args);
        };
        const answer = document.createElement("div");
        answer.id = "calendar-return";
        answer.className = "tl-turn";
        answer.dataset.turnId = "source-turn";
        document.querySelector("#meeting-checks").before(answer);
        window.RichTimeline.renderMarkdownInto(answer,"`brief-calendar settings`");
        window.RichMeetingNotes.decorate(answer);
      });
      const thread = await page.evaluate(()=>window.RichBriefThread());
      await page.fill("#input","Keep this draft");
      if (mode === "settings") {
        await page.click("#nr-brief");
        await page.click("#cc-settings");
      } else await page.click("#calendar-return button");
      await page.click("#bp-calendar");
      await page.click(".rb-cal-source[data-src=google]");
      await page.click(".rb-choice[data-access=read]");
      assertEqual(await page.innerText("#bp-calendar"),"Cancel");
      assertEqual(await page.evaluate(()=>window.connectTurns.length),0);
      if (mode === "cancel") await page.click("#bp-calendar");
      if (mode === "denied") await page.evaluate(()=>window.__RICHOS_MOCK__.meetingSet({calendarConnect:{vendor:"google",stage:"denied"}}));
      if (mode === "leave") await page.click("#cc-return");
      if (mode === "changed") await page.evaluate(()=>{window.RichBriefThread = () => "another";});
      await page.evaluate(async () => {
        const state = {calendarConnect:{stage:"idle"},calendarVendor:"google",calendarOff:false,
          calendarAccounts:["private@example.test"],calendarCanEdit:false};
        window.__RICHOS_MOCK__.meetingSet(state);
        window.__RICHOS_MOCK__.meetingSet(state);
        await new Promise(resolve=>requestAnimationFrame(()=>requestAnimationFrame(resolve)));
      });
      const turns = await page.evaluate(()=>window.connectTurns);
      assertEqual(turns.length,mode === "connected" ? 1 : 0,mode);
      if (mode === "connected") {
        assertEqual(await page.evaluate(()=>document.body.dataset.page),"chats");
        assertEqual(turns[0].threadId,thread);
        assertEqual(turns[0].pressed,true);
        assert(turns[0].text.endsWith("[source-turn]"),"bound to the original calendar request");
        assert(!turns[0].text.includes("@") && turns[0].text.includes("read only"),"only the access level, never the address");
        assertEqual(await page.inputValue("#input"),"Keep this draft");
      }
      await page.close();
    }
  });

  await run.check("RichMeet keeps the link above the calendar settings button", async () => {
    const page = await open("light",{});
    await page.evaluate(() => {
      const answer = document.createElement("div");
      answer.id = "meet-answer";
      document.querySelector("#meeting-checks").before(answer);
      const source = "No invitation sent. https://meet.richos.ceo/alex/qqqqq-wwwwww\n\n`brief-calendar settings`";
      window.RichTimeline.renderMarkdownInto(answer,source);
      window.RichMeetingNotes.decorate(answer);
      if (window.RichMeetingNotes.copyText(source).includes("brief-calendar")) throw Error("control exposed");
    });
    const row = page.locator("#meet-answer");
    assertEqual((await row.innerText()).replace(/\s+/g," ").trim(),
      "No invitation sent. https://meet.richos.ceo/alex/qqqqq-wwwwww Open RichBrief settings");
    await row.getByText("Open RichBrief settings",{exact:true}).click();
    await page.locator("#bp-calendar-row").waitFor();
    await page.close();
  });

  await run.check("only a current dated promise can be closed and reopened from its passage", async () => {
    const page = await open("light",{});
    await page.evaluate(() => {
      const bridge = window.RichBridge, invoke = bridge.invoke.bind(bridge);
      window.writes = [];
      window.words = "Send the draft by May 14.";
      let closed;
      bridge.invoke = async (cmd, a) => {
        if (cmd === "meeting_passage") {
          const item = window.words + " `meeting-source part 7 02:15`";
          return {title:"Review",date:"April 4",companyId:"northwind",call:"first",startsAt:20,
            speaker:"Speaker not identified",words:"I will send it.",available:false,action:{item,closed}};
        }
        if (cmd === "call_notes_change") {
          window.writes.push(a);
          closed = a.change.action === "done" ? {change:"c3",at:1800000000000} : null;
          return {status:"saved"};
        }
        return invoke(cmd,a);
      };
      const answer = document.createElement("div");
      answer.id = "promised";
      document.querySelector("#meeting-checks").before(answer);
      window.RichTimeline.renderMarkdownInto(answer,"On the record.\n\n`brief-source part 7 02:15`");
      window.RichMeetingNotes.decorate(answer);
    });
    const row = page.locator("#promised .rb-state");
    await row.getByText("Done",{exact:true}).click();
    await row.getByText("Closed on your word",{exact:false}).waitFor();
    await row.getByText("Undo",{exact:true}).click();
    await row.getByText("Done",{exact:true}).waitFor();
    await page.evaluate(()=>window.words="Read the draft.");
    await row.getByText("Done",{exact:true}).click();
    await row.waitFor({state:"detached"});
    await page.locator("#promised .rb-open-transcript").waitFor();
    assertEqual(await page.evaluate(()=>window.writes),[
      {call:"first",company:"northwind",change:{action:"done",item:"Send the draft by May 14. `meeting-source part 7 02:15`"}},
      {call:"first",company:"northwind",change:{action:"undo",change:"c3"}}
    ]);
    await page.close();
  });

  await run.check("meeting answers lead with the newer verified passage and open the exact rejoin", async () => {
    const page = await open("light", {});
    await page.fill("#input", "Keep this draft");
    await page.evaluate(() => {
      const bridge = window.RichBridge, invoke = bridge.invoke.bind(bridge);
      const first = {id:"base", companyId:"northwind", companyName:"Northwind Traders",
        startsAt:10, endsAt:20, title:"Revised offer", missing:0, recordings:2, ready:true};
      bridge.invoke = async (cmd, a) => {
        if (cmd === "meeting_passage") {
          const late = a.session === "rejoin";
          return {title:late ? "Revised offer" : "Original offer", date:late ? "April 4" : "April 1",
            companyId:"northwind", call:late ? "base" : "prior", startsAt:late ? 20 : 5,
            speaker:"Speaker not identified", words:late ? "Changed." : "Prior.", available:false};
        }
        if (cmd === "call_history_rows") return {rows:[first]};
        if (cmd === "call_history_notes") return "Revised.";
        if (cmd === "call_history_transcript") {
          window.resolvedCall = a;
          return [{session:"rejoin", date:"April 4", startsAt:20, lines:[
            {line:1, stamp:"00:05", words:"Other words."},
            {line:2, stamp:"00:05", speaker:"Speaker not identified", words:"Changed."}]}];
        }
        return invoke(cmd,a);
      };
      const answer = document.createElement("div");
      answer.id = "test-terms";
      document.querySelector("#meeting-checks").before(answer);
      window.RichTimeline.renderMarkdownInto(answer,
        "The term changed.\n\nOriginal terms `brief-source prior 8 00:08`\n\nRevised terms `brief-source rejoin 2 00:05`\n\nMore information here.\n\n- One\n- Two");
      window.RichMeetingNotes.decorate(answer);
    });
    const cards = page.locator("#test-terms .rb-dated .rb-source");
    await cards.first().waitFor();
    assertEqual(await cards.count(),2);
    assert((await cards.first().innerText()).includes("Revised offer"), "newer record first");
    assertEqual(await page.locator("#test-terms > .tl-md-p").allTextContents(), ["The term changed."]);
    assertEqual(await cards.evaluateAll(nodes=>nodes.map(n=>n.previousSibling.textContent.trim())), ["Revised terms","Original terms"]);
    const change = page.locator("#test-terms .rb-change");
    assertEqual(await change.locator("div span").allTextContents(),["Prior.","Changed."]);
    assertEqual(await change.locator(".is-now span").innerText(),"Changed.");
    // A real answer can include other passages from both conversations.
    for (const ambiguous of [false,true]) {
      const id = ambiguous ? "two-originals" : "extra-passages";
      await page.evaluate(({ambiguous,id}) => {
        const answer = document.createElement("div");
        answer.id = id;
        document.querySelector("#meeting-checks").before(answer);
        window.RichTimeline.renderMarkdownInto(answer,[
          "The term changed.",
          "Revised terms\n`brief-source rejoin 2 00:05`",
          "`brief-source rejoin 3 00:09`",
          "`brief-source rejoin 4 00:15`",
          (ambiguous ? "Original terms\n" : "") + "`brief-source prior 5 00:01`",
          "Original terms\n`brief-source prior 8 00:08`",
          "`brief-source prior 9 00:14`"
        ].join("\n\n"));
        window.RichMeetingNotes.decorate(answer);
      },{ambiguous,id});
      const answer = page.locator("#"+id);
      await answer.locator(".rb-dated").waitFor();
      assertEqual(await answer.locator(".rb-change").count(),ambiguous ? 0 : 1);
      assertEqual(await answer.locator(".rb-source").count(),6);
      assertEqual(await answer.locator(".rb-more .rb-source").count(),3);
      await answer.evaluate(el => el.remove());
    }
    const details = page.locator("#test-terms .rb-more");
    assertEqual(await details.evaluate(el => el.open), false);
    await details.locator("summary").click();
    assert((await details.innerText()).includes("More information here."), "extra context can be read");
    assertEqual(await details.locator("li").count(),2);
    await details.locator("summary").click();
    await cards.first().locator(".rb-open-transcript").click();
    await page.waitForSelector(".cc-passages p:focus");
    assert((await page.textContent(".cc-passages p:focus")).includes("Changed."), "precise passage");
    assertEqual(await page.evaluate(()=>window.resolvedCall),{call:"base",company:"northwind"});
    await page.click("[data-cc-back]");
    assertEqual(await page.inputValue("#input"),"Keep this draft");
    await page.waitForSelector("#test-terms .rb-open-transcript:focus");
    await page.close();
  });

  await run.check("no renderer errors", async () => assertEqual(errors, []));
  await browser.close();
  process.exitCode = run.report() ? 1 : 0;
}
main().catch(e => { console.error(e); process.exitCode = 1; });
