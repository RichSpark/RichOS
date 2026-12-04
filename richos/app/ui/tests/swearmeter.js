// SwearMeter: cached reveal over a conversation, hidden updates, ordered results,
// durable display preference, qualified partial history and failed saves.
// Runs the real renderer and settings shell in headless WebKit. All data is synthetic.
"use strict";
const path = require("path");
const { loadPlaywright, createRun, assert, assertEqual, UI_DIR, leaveHome, bootSettled, awaitSettled, flushFrames } = require("./lib/harness");
const APP = "file://" + path.join(UI_DIR, "index.html");
async function openApp(context, initialDelay = false) {
  const page = await context.newPage();
  page.errors = [];
  page.on("pageerror", error => page.errors.push(String(error)));
  await page.addInitScript(({ initialDelay }) => {
    const result = { detector_version: 1, count: 17, unknown_card_inputs: 0, unknown_message_inputs: 0, incomplete_history: false, available: true, revision: 1 };
    window.calls = [];
    window.fixture = { result, failSave: false, initialDelay };
    Object.defineProperty(window, "RichBridge", {
      configurable: true,
      set(bridge) {
        const invoke = bridge.invoke.bind(bridge), listen = bridge.listen.bind(bridge);
        bridge.listen = (name, callback) => {
          if (name === "rich://swearmeter") window.deliverSwearMeter = value => callback({ payload: value });
          return listen(name, callback);
        };
        bridge.invoke = async (name, args) => {
          if (name.includes("swearmeter")) window.calls.push(name);
          if (name === "get_swearmeter") {
            const initial = await invoke(name, args);
            if (window.fixture.initialDelay) await new Promise(resolve => { window.finishInitial = resolve; });
            return { show: initial.show, result: window.fixture.result };
          }
          if (name === "set_swearmeter_visible" && window.fixture.failSave) throw Error("fixture disk refused write");
          if (name === "retry_swearmeter") return { ...result, count: 25, revision: 20 };
          return invoke(name, args);
        };
        Object.defineProperty(window, "RichBridge", { value: bridge, writable: true, configurable: true });
      }
    });
  }, { initialDelay });
  await page.goto(APP);
  await leaveHome(page);
  await bootSettled(page);
  await page.evaluate(() => openThread("general"));
  await page.click("#set-btn");
  await page.waitForSelector("#set-swearmeter");
  await awaitSettled(page);
  await flushFrames(page);
  return page;
}
const rowText = page => page.locator("#set-swearmeter-result").textContent();
const resultVisible = page => page.locator("#set-swearmeter-result").evaluate(node => {
  const result = node.getBoundingClientRect(), menu = node.closest(".setmenu");
  const panel = menu.getBoundingClientRect(), foot = menu.querySelector(".sm-foot").getBoundingClientRect();
  return result.height > 0 && result.top >= Math.max(0, panel.top) && result.bottom <= Math.min(innerHeight, foot.top) + 1;
});
async function withRailHistory(browser, check, total = 24) {
  const context = await browser.newContext({ viewport: { width: 1024, height: 700 }, reducedMotion: "reduce" });
  try {
    const page = await openApp(context);
    await page.click("#set-swearmeter");
    await page.evaluate(total => {
      RichSettings.close();
      const months = Array.from({ length: total }, (_, i) => {
        const date = new Date(2026, 11 - i, 1);
        return { month: date.getFullYear() * 100 + date.getMonth() + 1, count: 10 };
      });
      deliverSwearMeter({ ...fixture.result, count: 10 * total, revision: 100,
        periods: { last_30_days: 10, undated: 0, months } });
    }, total);
    await page.click("#nr-swear");
    await check(page, page.locator("#swear-card"));
  } finally { await context.close(); }
}
async function main() {
  const run = createRun("SwearMeter maintained display");
  const { webkit } = loadPlaywright();
  const browser = await webkit.launch();
  const context = await browser.newContext({ viewport: { width: 1440, height: 1000 }, colorScheme: "dark" });
  let page = await openApp(context);
  await run.check("1 hidden by default; reveal is synchronous and starts no counting or history read", async () => {
    assertEqual(await page.locator("#set-swearmeter").isChecked(), false, "default off");
    assertEqual(await rowText(page), "", "no hidden number");
    const reveal = await page.evaluate(() => {
      window.calls.length = 0;
      const started = performance.now();
      document.getElementById("set-swearmeter").click();
      return { elapsed: performance.now() - started, text: document.getElementById("set-swearmeter-result").textContent,
        calls: [...window.calls], thread: activeThreadId, settingsOpen: document.getElementById("set-btn").getAttribute("aria-expanded") };
    });
    assertEqual(reveal.text, "SwearMeter: 17", "cached result on switch event");
    assert(await resultVisible(page), "cached result is visible within the scrolled settings column");
    assertEqual(reveal.calls, ["set_swearmeter_visible"], "only save display preference");
    // Record elapsed time as evidence; correctness is the cached text in this event.
    // Host load must not turn a timing target into a flaky assertion.
    assertEqual([reveal.thread, reveal.settingsOpen], ["general", "true"], "conversation and settings stay open");
    return JSON.stringify(reveal);
  });
  await run.check("all history, rolling 30 days and monthly counts use the maintained result", async () => {
    const view = await openApp(context);
    try {
      await view.evaluate(() => {
        deliverSwearMeter({ ...fixture.result, count: 73, history_loading: true, revision: 2,
          periods: { last_30_days: 73, months: [], undated: 0 } });
      });
      assert((await rowText(view)).includes("preparing your history"), "startup does not label a ledger subtotal as all history");
      await view.evaluate(() => {
        deliverSwearMeter({ ...fixture.result, count: 25, revision: 3, provider_history_incomplete: true,
          provider_history_stale: true, ambiguous_matches: 2, periods: { last_30_days: 8, months: [{ month: 202611, count: 8 }, { month: 202610, count: 0 }, { month: 202609, count: 17 }], undated: 0 } });
      });
      const counts = await rowText(view);
      assert(counts.includes("All history: 25") && counts.includes("Last 30 days: 8"), "shows both counts");
      assert(counts.includes("2 possible duplicate matches withheld"), "coverage qualification follows counts");
      assert(counts.includes("Saved provider history is over an hour old."), "an overdue cached total stays visible with its age qualification");
      assertEqual(await view.locator("#home-swearmeter .v").textContent(), "8", "Home keeps the overdue 30-day count");
      assertEqual(await view.locator("#home-swearmeter .l").textContent(), "in the last 30 days · saved history", "Home labels the saved count");
      await view.click("#set-swearmeter-block .swearmeter-months summary");
      assertEqual(await view.locator("#set-swearmeter-block .swearmeter-months li").allTextContents(),
        ["November 2026: 8", "October 2026: No verified matches", "September 2026: 17"], "month counts and qualified zero");
      await view.click("#set-swearmeter");
      assertEqual(await view.locator("#set-swearmeter-block .swearmeter-months").count(), 0, "display off hides monthly history");
      await view.click("#set-swearmeter");
    } finally { await view.close(); }
  });
  await run.check("2 hidden updates keep counting; stale notifications cannot overwrite newer results", async () => {
    await page.click("#set-swearmeter");
    await page.evaluate(() => {
      const periods = n => ({ last_30_days: n, months: [], undated: 0 });
      deliverSwearMeter({ ...fixture.result, count: 230, periods: periods(23), revision: 3 });
      deliverSwearMeter({ ...fixture.result, count: 180, periods: periods(18), revision: 2 });
    });
    assertEqual(await rowText(page), "", "hidden updated count remains undisplayed");
    await page.click("#set-swearmeter");
    assertEqual(await rowText(page), "All history: 230 · Last 30 days: 23", "reveal latest maintained result");
    // Round 73: the home signal is the 30-day number in the column's own two lines.
    const home = await page.evaluate(() => {
      const node = document.getElementById("home-swearmeter");
      return { n: node.querySelector(".n").textContent, l: node.querySelector(".l").textContent,
        last: node === document.getElementById("home-signals").lastElementChild };
    });
    assertEqual([home.n, home.l], ["23swear words", "in the last 30 days"], "home shows the same 30-day value");
    assert(home.last, "SwearMeter must sit after positive signals");
  });
  await run.check("3 partial zero remains qualified and unavailable never looks like zero", async () => {
    await page.click("#set-swearmeter");
    await page.evaluate(() => deliverSwearMeter({ ...fixture.result, count: 0, unknown_card_inputs: 2, unknown_message_inputs: 1, revision: 4 }));
    await page.click("#set-swearmeter");
    assert(await resultVisible(page), "the revealed partial subtotal and qualification are visible above the foot band");
    const partial = await rowText(page);
    assert(partial.includes("SwearMeter: 0") && partial.includes("Partial history") && partial.includes("2 records"), "qualified zero");
    // A count with no 30-day period is not ready for the home signal (round 73): no signal there.
    assertEqual(await page.locator("#home-swearmeter").count(), 0, "home shows no signal for a count that is not ready");
    await page.evaluate(() => deliverSwearMeter({ ...fixture.result, available: false, count: 0, revision: 5 }));
    assert((await rowText(page)).startsWith("SwearMeter unavailable"), "no false zero");
    assertEqual(await page.locator("#home-swearmeter").count(), 0, "unavailable never looks like zero on the home screen");
    await page.click("#set-swearmeter-retry");
    assertEqual(await rowText(page), "SwearMeter: 25", "explicit recovery");
  });
  await run.check("4 failed preference write restores the saved display choice and counting continues", async () => {
    await page.evaluate(() => { fixture.failSave = true; });
    await page.click("#set-swearmeter");
    await page.waitForFunction(() => document.getElementById("set-swearmeter").checked);
    assert((await page.locator("#bug-toast").textContent()).includes("not saved"), "honest save failure");
    await page.evaluate(() => deliverSwearMeter({ ...fixture.result, count: 26, revision: 21 }));
    assertEqual(await rowText(page), "SwearMeter: 26", "updates still arrive");
    await page.evaluate(() => { fixture.failSave = false; });
  });
  await run.check("5 preference survives a relaunch; keyboard toggling hides both results", async () => {
    await page.close();
    page = await openApp(context);
    assert(await page.locator("#set-swearmeter").isChecked(), "saved display choice");
    await page.locator("#set-swearmeter").focus();
    await page.keyboard.press("Space");
    assertEqual(await rowText(page), "", "settings hides number and qualifier");
    assertEqual(await page.locator("#home-swearmeter").count(), 0, "hidden home display adds no empty signal node");
    assertEqual(page.errors, [], "no renderer errors");
  });
  await run.check("6 a late initial snapshot cannot undo an event or a more recent display choice", async () => {
    await page.close();
    page = await openApp(context, true);
    await page.evaluate(() => deliverSwearMeter({ ...fixture.result, count: 99, revision: 40 }));
    await page.click("#set-swearmeter");
    await page.evaluate(() => finishInitial());
    await page.waitForFunction(() => !document.getElementById("set-swearmeter").disabled);
    assert(await page.locator("#set-swearmeter").isChecked(), "initial preference did not undo switch");
    assertEqual(await rowText(page), "SwearMeter: 99", "initial result did not undo latest event");
    assertEqual(page.errors, [], "no renderer errors");
  });
  await run.check("7 results remain readable in light and dark settings", async () => {
    await page.evaluate(() => deliverSwearMeter({ ...fixture.result, count: 1234, unknown_card_inputs: 3, revision: 41 }));
    for (const viewport of [{ width: 1440, height: 1000 }, { width: 1024, height: 700 }]) {
      await page.setViewportSize(viewport);
      for (const theme of ["light", "dark"]) {
        await page.evaluate(theme => RichTheme.setTheme(theme), theme);
        await page.click("#set-swearmeter");
        await page.click("#set-swearmeter");
        assert(await resultVisible(page), "the cached partial result is visible at " + viewport.width + "x" + viewport.height + " in " + theme);
        const geometry = await page.locator("#set-swearmeter-block").evaluate(node => {
          const box = node.getBoundingClientRect();
          const result = node.querySelector("#set-swearmeter-result");
          return { width: box.width, textWidth: result.scrollWidth, available: result.clientWidth,
            color: getComputedStyle(result).color, checkbox: node.querySelector("input").getBoundingClientRect().width };
        });
        assert(geometry.width > 100 && geometry.checkbox > 0, "settings row is laid out");
        assert(geometry.textWidth <= geometry.available + 1, "result must wrap within settings column");
      }
    }
    await page.setViewportSize({ width: 1440, height: 1000 });
  });
  await run.check("8 home places the maintained result below the positive statistics", async () => {
    await page.evaluate(() => deliverSwearMeter({ ...fixture.result, count: 7467, unknown_card_inputs: 3, revision: 42,
      periods: { last_30_days: 1234, months: [], undated: 0 } }));
    await page.evaluate(() => { RichSettings.close(); RichHome.show(); });
    await page.waitForSelector("#home-swearmeter", { state: "visible" });
    await page.waitForFunction(() => !document.getElementById("home").classList.contains("home-leaving") && getComputedStyle(document.getElementById("home")).opacity === "1");
    const layout = await page.evaluate(() => {
      const meter = document.getElementById("home-swearmeter");
      const previous = meter.previousElementSibling;
      return { y: meter.getBoundingClientRect().top, bottom: meter.getBoundingClientRect().bottom,
        previousBottom: previous?.getBoundingClientRect().bottom, door: document.getElementById("home-switch").getBoundingClientRect().top,
        n: meter.querySelector(".n").textContent, l: meter.querySelector(".l").textContent, width: meter.clientWidth, scroll: meter.scrollWidth };
    });
    assert(layout.previousBottom <= layout.y, "result follows positive statistics vertically");
    assert(layout.bottom <= layout.door, "the signal sits above Talk to Rich");
    assertEqual([layout.n, layout.l], ["1,234swear words", "in the last 30 days"], "home shows the current 30-day result");
    assert(layout.scroll <= layout.width + 1, "the signal fits the column");
  });
  await run.check("9 a late saved preference is restored after an early failed switch write", async () => {
    await page.close();
    // Earlier checks left the durable preference enabled.
    page = await openApp(context, true);
    await page.evaluate(() => { fixture.failSave = true; });
    await page.click("#set-swearmeter");
    await page.waitForFunction(() => !document.getElementById("set-swearmeter").disabled);
    await page.evaluate(() => finishInitial());
    await page.waitForFunction(() => document.getElementById("set-swearmeter").checked);
    assertEqual(await rowText(page), "SwearMeter: 17", "durable preference wins after failed write");
    assertEqual(page.errors, [], "no renderer errors");
  });
  await run.check("10 a pointer reveal at the footer exposes the complete count and partial-history qualification", async () => {
    for (const viewport of [{ width: 1440, height: 900 }, { width: 1280, height: 800 }, { width: 1024, height: 700 }]) {
      for (const colorScheme of ["light", "dark"]) for (const partial of [false, true]) {
        const edgeContext = await browser.newContext({ viewport, colorScheme });
        try {
          const edge = await openApp(edgeContext);
          await edge.evaluate(partial => {
            deliverSwearMeter({ ...fixture.result, unknown_card_inputs: partial ? 2 : 0, unknown_message_inputs: partial ? 1 : 0, revision: 60 });
            window.calls.length = 0;
          }, partial);
          const target = await edge.locator("#set-swearmeter").evaluate(input => {
            const menu = input.closest(".setmenu"), foot = menu.querySelector(".sm-foot");
            // Expose the switch just above the sticky band, as a person's scroll can do.
            // A locator click would auto-scroll it toward the middle and miss this case.
            menu.scrollTop += input.getBoundingClientRect().bottom - (foot.getBoundingClientRect().top - 4);
            const box = input.getBoundingClientRect(), panel = menu.getBoundingClientRect();
            return { x: box.x + box.width / 2, y: box.y + box.height / 2, top: box.top,
              bottom: box.bottom, panelTop: panel.top, footTop: foot.getBoundingClientRect().top };
          });
          assert(target.top >= target.panelTop && target.bottom <= target.footTop, "the pointer target itself must be exposed");
          await edge.mouse.click(target.x, target.y);
          assert(await edge.locator("#set-swearmeter").isChecked(), "the pointer enabled the display");
          assert(await resultVisible(edge), "the entire cached result is above the foot at " + JSON.stringify({ viewport, colorScheme, partial }));
          assert((await rowText(edge)).includes("SwearMeter: 17"), "the maintained count is revealed");
          assertEqual((await rowText(edge)).includes("Partial history"), partial, "coverage is visible with its subtotal");
          assertEqual(await edge.evaluate(() => window.calls), ["set_swearmeter_visible"], "pointer reveal only saves display preference");
          assertEqual(edge.errors, [], "no renderer errors near the footer");
        } finally { await edgeContext.close(); }
      }
    }
  });
  await run.check("11 the rail card fits when earlier months are revealed and resets on reopening", async () => {
    await page.evaluate(() => {
      RichSettings.close();
      deliverSwearMeter({ ...fixture.result, count: 110, revision: 100,
        periods: { last_30_days: 10, undated: 0,
          months: Array.from({ length: 11 }, (_, i) => ({ month: 202601 + i, count: 10 })) } });
    });
    const card = page.locator("#swear-card");
    const more = card.locator(".swear-more");
    const months = card.locator(".swear-months li");
    const scroll = card.locator(".swear-months");
    const wholeRows = () => scroll.evaluate(node => {
      const viewport = node.getBoundingClientRect();
      const rows = Array.from(node.children, row => row.getBoundingClientRect());
      const visible = rows.filter(row => row.bottom > viewport.top + 1 && row.top < viewport.bottom - 1);
      return visible.length > 0 && visible.every(row => row.top >= viewport.top - 1 && row.bottom <= viewport.bottom + 1);
    });
    const fits = async (stage) => {
      const geometry = await card.evaluate(node => {
        const { top, left, bottom, right } = node.getBoundingClientRect();
        return { top, left, bottom, right, width: innerWidth, height: innerHeight,
          title: node.querySelector(".swear-title").getBoundingClientRect().top };
      });
      assert(geometry.top >= 10 && geometry.left >= 0 && geometry.bottom <= geometry.height - 10 &&
        geometry.right <= geometry.width && geometry.title >= 0, stage + ": " + JSON.stringify(geometry));
    };

    await page.emulateMedia({ reducedMotion: "reduce" });
    await page.setViewportSize({ width: 1024, height: 700 });
    await page.click("#nr-swear");
    await fits("collapsed at the preferred minimum");
    assertEqual(await more.textContent(), "Show 5 earlier months", "the reported action is offered");
    await more.click();
    assertEqual(await months.count(), 11, "all eleven months were revealed");
    await fits("expanded at the preferred minimum");
    assert(await wholeRows(), "all visible month rows are fully inside the list");

    // The native window lowers its preferred floor on smaller displays.
    await page.setViewportSize({ width: 852, height: 644 });
    await flushFrames(page);
    await fits("expanded after resizing below the preferred minimum");
    await scroll.evaluate(node => { node.scrollTop = node.scrollHeight; });
    await flushFrames(page);
    const finalRow = await scroll.evaluate(node =>
      node.lastElementChild.getBoundingClientRect().bottom <= node.getBoundingClientRect().bottom + 1);
    assert(await wholeRows(), "the scrolled list also shows only whole rows");
    assert(finalRow, "the oldest revealed month is reachable");
    await page.keyboard.press("Escape");
    await page.click("#nr-swear");
    await fits("reopened at the smaller size");
    assertEqual(await months.count(), 6, "reopening restores six months");
    assertEqual(await scroll.evaluate(node => node.scrollTop), 0, "reopening starts at the newest month");
    await more.click();
    assert(await wholeRows(), "all visible month rows are fully inside the list");
  });
  await run.check("12 opening places the card for the full history before any press", async () => {
    await withRailHistory(browser, async (view, card) => {
      const position = await card.evaluate(node => {
        const bounds = node.getBoundingClientRect(), rail = document.getElementById("nr-swear").getBoundingClientRect();
        return { left: bounds.left, expectedLeft: Math.round(rail.right + 14),
          bottom: bounds.bottom, expectedBottom: innerHeight - 10, width: bounds.width };
      });
      assertEqual([position.left, position.width], [position.expectedLeft, 348], "round 128 rail gap and width");
      assertEqual(position.bottom, position.expectedBottom, "24-month history requires the full window budget at opening");
    });
  });
  await run.check("13 expansion and collapse keep the bottom edge and button fixed", async () => {
    await withRailHistory(browser, async (view, card) => {
      const geometry = () => card.evaluate(node => {
        const bounds = node.getBoundingClientRect(), more = node.querySelector(".swear-more").getBoundingClientRect();
        return { bottom: bounds.bottom, button: more.top, top: bounds.top,
          x: more.left + more.width / 2, y: more.top + more.height / 2 };
      });
      const initial = await geometry();
      for (const count of [12, 18, 24, 6]) {
        await view.mouse.click(initial.x, initial.y);
        const current = await geometry();
        assertEqual([current.bottom, current.button], [initial.bottom, initial.button], "stable edges at " + count + " months");
        assertEqual(await card.locator(".swear-months li").count(), count, "the same pointer location works for every press");
        assert(count === 6 ? current.top === initial.top : current.top < initial.top, "height changes at the top edge");
      }
    });
  });
  await run.check("14 every press reveals new months in view with context", async () => {
    await withRailHistory(browser, async (_view, card) => {
      for (const from of [6, 12, 18]) {
        await card.locator(".swear-more").click();
        const list = await card.locator(".swear-months").evaluate((node, previous) => {
          const row = node.firstElementChild.offsetHeight, bounds = node.getBoundingClientRect();
          const revealed = node.children[previous].getBoundingClientRect();
          return { actual: node.scrollTop, expected: Math.min(node.scrollHeight - node.clientHeight, (previous - 1) * row),
            visible: revealed.top >= bounds.top && revealed.bottom <= bounds.bottom };
        }, from);
        assertEqual(list.actual, list.expected, "scroll target after revealing months beyond " + from);
        assert(list.visible, "first newly revealed month is fully visible");
      }
    });
  });
  await run.check("15 hidden months get hairlines, a thin scrollbar and a keyboard stop", async () => {
    await withRailHistory(browser, async (view, card) => {
      const list = card.locator(".swear-months");
      const styling = () => list.evaluate(node => ({ shadow: getComputedStyle(node).boxShadow,
        scrollbar: getComputedStyle(node).scrollbarWidth, focusable: node.getAttribute("tabindex") }));
      assertEqual((await styling()).focusable, null, "six visible months need no scrollbar or keyboard stop");
      await card.locator(".swear-more").click();
      await card.locator(".swear-more").click();
      await list.evaluate(node => { node.scrollTop = 0; });
      await flushFrames(view);
      const top = await styling();
      assertEqual([top.scrollbar, top.focusable], ["thin", "0"], "scrollable history has a thin scrollbar and a keyboard stop");
      assert(top.shadow.includes("-1px"), "hidden months below have a bottom hairline");
      await list.evaluate(node => { node.scrollTop = node.scrollHeight; });
      await flushFrames(view);
      const bottom = await styling();
      assert(bottom.shadow.includes(" 1px") && !bottom.shadow.includes("-1px"), "hidden months above have a top hairline");
    });
  });
  await run.check("16 resizing repositions for full history and retains the top month when it fits", async () => {
    await withRailHistory(browser, async (view, card) => {
      for (let i = 0; i < 3; i++) await card.locator(".swear-more").click();
      const list = card.locator(".swear-months");
      await list.evaluate(node => { node.scrollTop = 150; });
      await flushFrames(view);
      const topMonth = () => list.evaluate(node => {
        const index = Math.round(node.scrollTop / node.firstElementChild.offsetHeight);
        return node.children[index].textContent;
      });
      const before = await topMonth();
      await view.setViewportSize({ width: 1200, height: 790 });
      await flushFrames(view);
      assertEqual(await topMonth(), before, "resize preserves the same top month");
      assertEqual(await card.evaluate(node => innerHeight - node.getBoundingClientRect().bottom), 10, "resize recalculates the full-history anchor");
    });
  });
  await run.check("17 six months hang from the rail without a reveal button", async () => {
    await withRailHistory(browser, async (_view, card) => {
      assert(!(await card.locator(".swear-more").isVisible()), "six months have no reveal control");
      const placement = await card.evaluate(node => {
        const rail = document.getElementById("nr-swear").getBoundingClientRect();
        return [node.getBoundingClientRect().bottom, Math.round(rail.bottom + 14)];
      });
      assertEqual(placement[0], placement[1], "six months keep the normal rail anchor");
    }, 6);
  });
  await context.close();
  await browser.close();
  return run.report();
}
main().then(failed => { process.exitCode = failed ? 1 : 0; });
